// Browser pass for PHA-4096 finding 12: five people open one party. Seats 1-4 play; the 5th gets no seat and no Ready
// button, and the page tells them why. Nobody readies up and everyone leaves at the end, so no match starts; safe to
// point at the live lobby. Needs playwright (or playwright-core with a Chromium in PLAYWRIGHT_BROWSERS_PATH).
//   LOBBY=http://127.0.0.1:8787 OUT=/tmp node test/spectator_e2e.cjs        (wrangler dev, any POOL)
//   LOBBY=https://party.phatt.vip OUT=/tmp node test/spectator_e2e.cjs      (live)
//   CHROME=<path to a chromium / headless shell> when playwright's own browser is not installed, or
//   CDP=ws://10.0.0.100:3000 to drive the RAID's browserless Chrome (then LOBBY must be reachable from there)
let pw; try { pw = require("playwright"); } catch { pw = require("playwright-core"); }
const LOBBY = (process.env.LOBBY || "http://127.0.0.1:8787").replace(/\/+$/, "");
const OUT = process.env.OUT || "/tmp";
const TAG = "e2e" + Math.random().toString(36).slice(2, 5);
let failed = 0;
const check = (ok, what) => { console.log(`${ok ? "PASS" : "FAIL"}  ${what}`); if (!ok) failed++; };
const status = (p) => p.textContent("#lobby-status").then((t) => t.trim());

(async () => {
  // one browser per person (five separate devices); over CDP each connection is its own browserless session
  const launch = () => (process.env.CDP ? pw.chromium.connectOverCDP(process.env.CDP) : pw.chromium.launch({ executablePath: process.env.CHROME || undefined, args: ["--use-angle=swiftshader", "--enable-unsafe-swiftshader"] }));
  const pages = [], browsers = [];
  const open = async (i, phone) => {
    const browser = await launch(); browsers.push(browser);
    const ctx = await browser.newContext(phone ? { viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true } : { viewport: { width: 1280, height: 900 } });
    const p = await ctx.newPage();
    p.on("pageerror", (e) => console.log(`page ${i} error: ${String(e).slice(0, 200)}`));
    await p.goto(LOBBY + "/", { waitUntil: "domcontentloaded" });   // the arcade dock can hold "load" open
    // On a first visit the arcade dock (party/phatt-party.js) asks the hub who this is and may make a silent PHATT ID round
    // trip (hub and back), which reloads the page and wipes anything typed. Wait until we are back and it has settled.
    await p.waitForFunction((host) => location.host === host && document.readyState !== "loading", new URL(LOBBY).host, { timeout: 20000 });
    await p.waitForTimeout(4000);
    await p.waitForFunction((host) => location.host === host && document.readyState !== "loading", new URL(LOBBY).host, { timeout: 20000 });
    await p.fill("#name", `${TAG}p${i}`);
    pages.push(p);
    return p;
  };
  try {
    const host = await open(1);
    await host.fill("#title", "PHA-4096 e2e");
    await host.click("#create");
    await host.waitForSelector("#lobby:not([hidden])", { timeout: 30000 });
    await host.waitForFunction(() => /^[A-Z0-9]{5}$/.test(document.querySelector("#lobby-code").textContent.trim()), null, { timeout: 15000 });
    const code = (await host.textContent("#lobby-code")).trim();
    console.log(`party ${code} on ${LOBBY}`);

    for (let i = 2; i <= 5; i++) {
      const p = await open(i, i === 5);
      await p.fill("#code", code);
      await p.press("#code", "Enter");
      await p.waitForSelector("#lobby:not([hidden])", { timeout: 30000 })
        .catch(async (e) => { await p.screenshot({ path: `${OUT}/4096-join-fail-p${i}.png`, fullPage: true }).catch(() => {}); throw new Error(`player ${i} never got into the lobby: "${(await p.textContent("#home-status").catch(() => "")).trim()}" (${String(e).split("\n")[0]})`); });
    }
    const fifth = pages[4];
    await fifth.waitForFunction(() => /watching this one/.test(document.querySelector("#lobby-status").textContent), null, { timeout: 15000 }).catch(() => {});

    const seats = await host.$$eval("#seats li", (li) => li.map((x) => x.textContent));
    const seated = seats.filter((t) => t.includes(TAG)).length;
    check(seated === 4, `4 seats taken by the first four (${seated} of ${seats.length} seats show a test player)`);
    check(!seats.some((t) => t.includes(`${TAG}p5`)), "the 5th joiner has no seat");
    const st5 = await status(fifth);
    check(/All 4 seats are taken, so you're watching this one\./.test(st5), `the 5th is told why ("${st5}")`);
    check(await fifth.isHidden("#ready"), "the 5th has no Ready button");
    const specs = (await host.textContent("#spectators").catch(() => "")) || "";
    check(specs.includes(`${TAG}p5`) && (await host.isVisible("#spectators")), `everyone sees the 5th as a spectator ("${specs.trim()}")`);
    for (let i = 0; i < 4; i++) {
      const s = await status(pages[i]);
      check(!/watching this one/.test(s) && (await pages[i].isVisible("#ready")), `player ${i + 1} is seated with a Ready button, no "watching" line ("${s}")`);
    }
    await host.screenshot({ path: `${OUT}/4096-lobby-host.png`, fullPage: true });
    await fifth.screenshot({ path: `${OUT}/4096-lobby-5th-phone.png`, fullPage: true });

    // a seat frees up: player 4 leaves, the 5th moves into the seat and the "watching" line goes away
    await pages[3].click("#leave");
    await fifth.waitForSelector("#ready:not([hidden])", { timeout: 10000 }).catch(() => {});
    const st5b = await status(fifth), ready5 = await fifth.isVisible("#ready");
    check(ready5 && !/watching this one/.test(st5b), `a seat frees: the 5th is seated with a Ready button, no "watching" line ("${st5b}")`);
  } catch (e) {
    check(false, `run: ${String(e).slice(0, 300)}`);
  } finally {
    for (const p of pages) await p.click("#leave", { timeout: 2000 }).catch(() => {});
    for (const b of browsers) await b.close().catch(() => {});
  }
  console.log(failed ? `\n${failed} FAILED` : "\nall passed");
  process.exit(failed ? 1 : 0);
})();
