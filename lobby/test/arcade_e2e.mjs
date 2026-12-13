// CS Party daily XP end to end (PHA-4096 / PHA-5028) against a REAL arcade: the live arcade image with its own empty
// Postgres, not a fake. The lobby Worker runs under `wrangler dev`; this script plays the PHATT ID hub (its /key, signed
// assertions and /api/results/csparty) and the pool-agent (seat_result lines as the plugin sends them).
// The hub stand-in forwards every CS Party result to the arcade the way the real hub does (clubhouse-games server/progress.js
// ArcadeEmitter: one Clubhouse `result` per finished match, xp_award = the hub's XP), so the arcade sees both paths at
// once and the double-count question is answered by the arcade's own ledger.
//
//   arcade:  docker run arcade:<live tag> with SURFACE_SECRETS={"csparty":{"k1":"$ARCADE_SECRET"},"clubhouse":{"k1":"$CLUB_SECRET"}}
//   worker:  npx wrangler dev --port 8789 --local-upstream 127.0.0.1:8789 --var 'POOL:[]' --var AUTOSTART_SECS:3 \
//              --var PHATT_HUB:http://127.0.0.1:18099 --var CSPARTY_RESULT_KEY:dev-hub-key \
//              --var ARCADE_URL:$ARCADE --var ARCADE_KID:k1 --var ARCADE_SECRET:$ARCADE_SECRET
//   ARCADE=http://host:port ARCADE_SECRET=… CLUB_SECRET=… ARCADE_SQL='psql … -At' node test/arcade_e2e.mjs
// ARCADE_SQL is a shell command that reads one SQL statement on stdin and prints rows (psql -At) against the arcade's DB;
// the script uses it to seed two members and to read the ledger. Restart wrangler dev between runs (hub key cache).
import crypto from "node:crypto";
import http from "node:http";
import { execSync } from "node:child_process";
import { createRequire } from "node:module";
import { signedHeaders } from "../src/arcade.js";
const { WebSocket: WS } = createRequire(import.meta.url)("../../web/node_modules/ws");

const LOBBY = process.env.LOBBY || "http://127.0.0.1:8789";
const ARCADE = process.env.ARCADE, ARCADE_SECRET = process.env.ARCADE_SECRET, CLUB_SECRET = process.env.CLUB_SECRET, SQL = process.env.ARCADE_SQL;
if (!ARCADE || !ARCADE_SECRET || !CLUB_SECRET || !SQL) { console.error("set ARCADE, ARCADE_SECRET, CLUB_SECRET, ARCADE_SQL"); process.exit(2); }
const SECRET = process.env.LOBBY_SECRET || "dev-secret-change-me", HUB_KEY = process.env.CSPARTY_RESULT_KEY || "dev-hub-key";
const HOST = "arce2e", AUD = new URL(LOBBY).hostname, A = crypto.randomUUID(), B = crypto.randomUUID(), TAG = A.slice(0, 8);
const HUB_XP = 40; // what the hub stand-in says a match was worth; any number works, it only has to show up once per match
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let failed = 0;
const check = (ok, what) => { console.log(`${ok ? "PASS" : "FAIL"}  ${what}`); if (!ok) failed++; };
const until = async (pred, ms = 8000) => { const end = Date.now() + ms; while (Date.now() < end) { const v = await pred(); if (v) return v; await sleep(100); } return null; };
const sql = (q) => execSync(SQL, { input: q, encoding: "utf8" }).trim();
const rows = (q) => sql(q).split("\n").filter(Boolean);

// --- two arcade members (A plays well, B times out most of the match); fresh ids each run
sql(`INSERT INTO identity.member (arcade_id, username, display_name) VALUES ('${A}','e2e_a_${TAG}','E2E A'),('${B}','e2e_b_${TAG}','E2E B')`);
const actor = (id) => sql(`SELECT actor_id FROM identity.member WHERE arcade_id='${id}'`);
const aA = actor(A), aB = actor(B);
const ledger = (act, game) => rows(`SELECT source_ref || '=' || amount FROM record.xp_ledger WHERE actor_id='${act}' AND game='${game}' ORDER BY source_ref`);
const xpSum = (act) => Number(sql(`SELECT coalesce(sum(amount),0) FROM record.xp_ledger WHERE actor_id='${act}'`));
const evCount = (act, game, type) => Number(sql(`SELECT count(*) FROM record.event WHERE actor_id='${act}' AND game='${game}' AND type='${type}'`));

// --- the hub: Ed25519 key + assertions (clubhouse-games server/phattid.js), and /api/results/csparty forwarded on as the
// real hub forwards it: one signed Clubhouse `result` per run (ids ch1-<ref>-<n>; a repeated run is `duplicate`)
const { publicKey, privateKey } = crypto.generateKeyPairSync("ed25519");
const x = publicKey.export({ format: "jwk" }).x;
const assertion = (sub, name, claims = {}) => {
  const t = Math.floor(Date.now() / 1000), body = Buffer.from(JSON.stringify({ sub, aud: AUD, iat: t, exp: t + 300, name, ...claims })).toString("base64url");
  return `pa1.${body}.${crypto.sign(null, Buffer.from("pa1." + body), privateKey).toString("base64url")}`;
};
const hubRuns = new Map(), hubGot = [];
let hubBad = 0, hubSeq = 0;
const clubPost = async (lines) => {
  const body = lines.map((l) => JSON.stringify(l)).join("\n"), ts = String(Math.floor(Date.now() / 1000));
  const sig = crypto.createHmac("sha256", CLUB_SECRET).update(`${ts}.${body}`).digest("base64url");
  const r = await fetch(`${ARCADE}/api/events`, { method: "POST", headers: { "content-type": "application/x-ndjson", "x-arcade-surface": "clubhouse", "x-arcade-kid": "k1", "x-arcade-ts": ts, "x-arcade-sig": sig }, body });
  return r.json();
};
http.createServer((req, res) => {
  let raw = ""; req.on("data", (c) => (raw += c));
  req.on("end", async () => {
    if (req.url === "/auth/phatt-id/key") return res.end(JSON.stringify({ alg: "Ed25519", kid: "t", x }));
    if (req.url !== "/api/results/csparty") { res.statusCode = 404; return res.end(); }
    const want = crypto.createHmac("sha256", HUB_KEY).update(`${req.headers["x-csp-ts"]}.${raw}`).digest("base64url");
    if (req.headers["x-csp-sig"] !== want) { hubBad++; res.statusCode = 401; return res.end("{}"); }
    const b = JSON.parse(raw);
    hubGot.push(b);
    if (hubRuns.has(`${b.sub}|${b.run}`)) return res.end(JSON.stringify({ error: "duplicate" }));
    hubRuns.set(`${b.sub}|${b.run}`, 1);
    const ref = crypto.createHash("sha256").update(`ref|${b.sub}`).digest("hex").slice(0, 16);
    await clubPost([{ id: `ch1-${ref}-${++hubSeq}`, game: "clubhouse", type: "result", arcade_id: b.sub, at: Date.now(), payload: { score: b.score, rank: b.placement, xp_award: HUB_XP, coins_delta: 0 } }]);
    res.end(JSON.stringify({ ok: true, xp: HUB_XP }));
  });
}).listen(18099, "127.0.0.1");

class Member {
  constructor(code, pid, name, pa) {
    this.states = [];
    const q = new URLSearchParams({ pid, name }); if (pa) q.set("pa", pa);
    this.ws = new WebSocket(`${LOBBY.replace(/^http/, "ws")}/api/lobbies/${code}/ws?${q}`);
    this.ws.onmessage = (e) => { const m = JSON.parse(e.data); if (m.t === "state") this.states.push(m); };
    this.open = new Promise((r, j) => { this.ws.onopen = r; this.ws.onerror = j; });
  }
  get s() { return this.states.at(-1); }
  send(m) { this.ws.send(JSON.stringify(m)); }
  until(pred, ms = 8000) { return until(() => this.s && pred(this.s) && this.s, ms); }
}
class Agent {
  constructor() {
    const ts = Math.floor(Date.now() / 1000), sig = crypto.createHmac("sha256", SECRET).update(`csp-agent|${HOST}|${ts}`).digest("base64url");
    this.got = [];
    this.ws = new WS(`${LOBBY.replace(/^http/, "ws")}/api/agent?host=${HOST}`, { headers: { Authorization: `CSP-Agent ${ts}.${sig}` } });
    this.ws.on("message", (d) => { const s = d.toString(); if (s !== "pong") this.got.push(JSON.parse(s)); });
    this.status = new Promise((r) => { this.ws.on("open", () => r(101)); this.ws.on("unexpected-response", (q, res) => r(res.statusCode)); });
  }
  send(o) { this.ws.send(JSON.stringify(o)); }
  take(pred, ms = 8000) { return until(() => { const i = this.got.findIndex(pred); return i >= 0 ? this.got.splice(i, 1)[0] : null; }, ms); }
}

const ag = new Agent();
check((await ag.status) === 101, "agent connects");
ag.send({ t: "hello", host: HOST, version: "test", url: "http://127.0.0.1:1", max: 2, drain: false, lobbies: [] });
ag.send({ t: "cap", running: 0, max: 2, load: 0, cpu: 0, upKbps: 0, lobbies: [] });
await sleep(300);

// one match: A hosts, B and a guest join, the agent starts it, then each seat's result comes back as the plugin sends it
async function match(label, seats) {
  const code = (await (await fetch(`${LOBBY}/api/lobbies`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ pid: `pid-a-${label}-${TAG}`, name: "x" }) })).json()).code;
  const mA = new Member(code, `pid-a-${label}-${TAG}`, "x", assertion(A, "E2E A")); await mA.open;
  const mB = new Member(code, `pid-b-${label}-${TAG}`, "x", assertion(B, "E2E B")); await mB.open;
  const mG = new Member(code, `pid-g-${label}-${TAG}`, "Guesty", null); await mG.open;
  await mA.until((s) => s.members.length === 3);
  mA.send({ t: "start" });
  check(!!(await ag.take((m) => m.t === "start" && m.code === code)), `${label}: host start -> agent told to start (lobby ${code})`);
  ag.send({ t: "started", code, url: "http://127.0.0.1:1" });
  const pids = {};
  for (const [k, m] of [["A", mA], ["B", mB], ["G", mG]]) { const s = await m.until((s) => s.state === "in_match" && s.go); pids[k] = s && new URL(s.go).searchParams.get("pid"); }
  check(Object.values(pids).every(Boolean), `${label}: all three seats have game pids`);
  const at = Date.now();
  for (const [k, o] of Object.entries(seats)) ag.send({ t: "seat_result", code, at, data: { pid: pids[k], seat: o.place, stars: 4 - o.place, money: 40, awards: 0, turns: 10, secs: 900, ...o } });
  ag.send({ t: "ev", code, name: "match_finished", data: { winner: "GSG-9", secs: 900 }, at });
  for (const m of [mA, mB, mG]) m.ws.close();
  return { code, at };
}
const settle = async (n) => { // the lobby drains on an alarm; wait until it shows n seats sent and nothing queued
  const hz = await until(async () => { const j = await (await fetch(`${LOBBY}/healthz`)).json(); return j.arcade && j.arcade.queued === 0 && j.arcade.sent >= n && j.arcade; }, 30000);
  check(!!hz, `lobby sender drained (${JSON.stringify(hz)})`);
  return hz;
};

// --- match 1: A wins with 3 minigames and 1 timeout; B times out 6 of 10 turns; a guest comes 3rd
const m1 = await match("m1", { A: { place: 1, mg_wins: 3, timeouts: 1 }, B: { place: 2, mg_wins: 0, timeouts: 6 }, G: { place: 3, mg_wins: 1, timeouts: 0 } });
const hz1 = await settle(2);
check(hubGot.length === 2 && hubBad === 0 && hubGot.every((r) => r.sub === A || r.sub === B), `hub got the 2 members' results, nothing about the guest (${hubGot.length}, ${hubBad} bad sigs)`);
const ledA1 = ledger(aA, "csparty"), ledB1 = ledger(aB, "csparty");
console.log("      A csparty ledger:", ledA1.join(" "));
console.log("      B csparty ledger:", ledB1.join(" "));
check(evCount(aA, "csparty", "match_end") === 1 && evCount(aA, "csparty", "turn_timeout") === 1 && evCount(aA, "csparty", "daily_complete") === 2, "A: arcade stored match_end, 1 turn_timeout, 2 daily_complete");
check(ledA1.some((l) => /^daily:.*:csparty:finish_match:.*=150$/.test(l)) && ledA1.some((l) => /^daily:.*:csparty:win_minigame:.*=100$/.test(l)), "A: both dailies paid (finish_match 150, win_minigame 100)");
check(["winner_winner", "clean_sweep", "hat_trick", "asleep_at_the_wheel"].every((k) => ledA1.some((l) => l.includes(k))), "A: the four match achievements unlocked (win, clean sweep, hat trick, asleep at the wheel)");
check(evCount(aA, "csparty", "result") === 0 && evCount(aB, "csparty", "result") === 0, "no csparty `result`: match XP is only the hub's Clubhouse result");
check(evCount(aA, "clubhouse", "result") === 1 && evCount(aB, "clubhouse", "result") === 1, "each member: exactly one Clubhouse result for the match (the hub's)");
check(evCount(aB, "csparty", "daily_complete") === 0 && !ledB1.some((l) => l.startsWith("daily:")), "B: timed out 6 of 10 turns and won no minigame, so no daily");
check(evCount(aB, "csparty", "turn_timeout") === 6 && ledB1.some((l) => l.includes("slow_poke")), "B: 6 turn_timeouts stored, Slow Poke unlocked");
check(Number(sql("SELECT count(*) FROM record.event WHERE game='csparty' AND actor_id IS NULL")) === 0, "the guest left no trace in the arcade");
const xpA1 = xpSum(aA), xpB1 = xpSum(aB);
console.log(`      XP after match 1: A ${xpA1}, B ${xpB1}`);

// --- the exact batch again, as a lobby retry would send it: every line a duplicate, nothing paid twice
// (the stored lines themselves, re-signed: the queue item's `at` is the Worker's receipt time, so a retry carries the same ids)
const again = rows(`SELECT json_build_object('id', e.id, 'game', e.game, 'type', e.type, 'arcade_id', m.arcade_id, 'at', round(extract(epoch FROM e.at) * 1000)::bigint,
  'run_id', e.run_id, 'payload', e.payload) FROM record.event e JOIN identity.member m ON m.actor_id = e.actor_id WHERE e.game = 'csparty' AND e.run_id = 'csp-${m1.code}' ORDER BY e.id`).map((l) => JSON.parse(l));
check(again.length === 11, `match 1 left 11 csparty lines (A: match_end, 1 timeout, 2 dailies; B: match_end, 6 timeouts) (${again.length})`);
const body = again.map((e) => JSON.stringify(e)).join("\n");
const rr = await (await fetch(`${ARCADE}/api/events`, { method: "POST", headers: await signedHeaders({ ARCADE_KID: "k1", ARCADE_SECRET }, body), body })).json();
check(rr.accepted === 0 && rr.duplicate === again.length && !(rr.rejected || []).length, `replaying match 1 (${again.length} lines): all duplicate (${JSON.stringify({ a: rr.accepted, d: rr.duplicate, r: rr.rejected })})`);
check(xpSum(aA) === xpA1 && xpSum(aB) === xpB1, "XP unchanged after the replay");

// --- match 2, same day: A comes 2nd and wins a minigame, B wins
await match("m2", { A: { place: 2, mg_wins: 1, timeouts: 0 }, B: { place: 1, mg_wins: 1, timeouts: 0 }, G: { place: 3, mg_wins: 0, timeouts: 0 } });
await settle(4);
const ledA2 = ledger(aA, "csparty");
check(evCount(aA, "csparty", "match_end") === 2, "A: second match_end stored");
check(ledA2.filter((l) => l.startsWith("daily:")).length === 2, "A: dailies already paid today, the second match pays none");
check(evCount(aA, "clubhouse", "result") === 2 && xpSum(aA) === xpA1 + HUB_XP, `A: only the hub's match XP added (${xpA1} -> ${xpSum(aA)}, +${HUB_XP})`);
const ledB2 = ledger(aB, "csparty");
check(ledB2.some((l) => /finish_match:.*=150$/.test(l)) && ledB2.some((l) => /win_minigame:.*=100$/.test(l)) && ledB2.some((l) => l.includes("winner_winner")), "B: finished this one, so both dailies paid, and Winner Winner");
check(evCount(aB, "clubhouse", "result") === 2, "B: one Clubhouse result per match (2)");

console.log(`      XP after match 2: A ${xpSum(aA)}, B ${xpSum(aB)}`);
console.log(failed ? `\n${failed} FAILED` : "\nall passed");
process.exit(failed ? 1 : 0);
