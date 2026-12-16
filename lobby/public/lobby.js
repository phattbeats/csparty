// CS Party lobby page (#3989): create or join a party by code, pick a character, ready up. When the match
// starts the lobby hands every member a link to the game server with the party's own key, and this page
// takes them there.
(() => {
  // PHA-4091: the lobby lives at party.phatt.vip, same-site with the PHATT ID hub so members are recognised.
  // The old workers.dev address (links, the dock catalog) lands there with the same code.
  if (/\.workers\.dev$/.test(location.hostname)) { location.replace("https://party.phatt.vip" + location.pathname + location.search + location.hash); return; }
  const $ = (id) => document.getElementById(id);
  // same order and names as the plugin's SKIN_* tables and the game page (web/public/boot.js)
  const CHARS = [
    { n: "Phoenix Connexion", c: "#e6603f" }, { n: "Elite Crew", c: "#e3b52b" }, { n: "Arctic Avengers", c: "#a7d5e4" },
    { n: "Guerilla Warfare", c: "#9bad54" }, { n: "SEAL Team 6", c: "#6b9fd4" }, { n: "GSG-9", c: "#b5b9c1" },
    { n: "SAS", c: "#b98ad9" }, { n: "GIGN", c: "#e2e2d4" },
  ];
  const atlas = (i) => `--atlas-x:${(i % 4) * 100 / 3}%;--atlas-y:${i < 4 ? 0 : 100}%`;
  const esc = (s) => String(s).replace(/[&<>"']/g, (ch) => `&#${ch.charCodeAt(0)};`);
  const store = { get: (k) => { try { return localStorage.getItem(k); } catch { return null; } }, set: (k, v) => { try { localStorage.setItem(k, v); } catch {} } };

  let pid = store.get("csp_pid");
  if (!/^[A-Za-z0-9-]{8,64}$/.test(pid || "")) { pid = crypto.randomUUID?.() || Array.from(crypto.getRandomValues(new Uint8Array(16)), (b) => b.toString(16).padStart(2, "0")).join(""); store.set("csp_pid", pid); }
  $("name").value = store.get("csp_name") || "";
  let myChar = +(store.get("csp_char") ?? -1);
  if (!CHARS[myChar]) myChar = -1;
  const myName = () => $("name").value.trim().slice(0, 20) || "Player";

  // Cloudflare Turnstile (#3992): making a party needs a token when /api/status names a site key. The widget is
  // invisible unless Cloudflare wants a click, and loads only then. Tokens are single use: one per create.
  let tsKey = "", tsWidget = null, tsWait = null, statusP = null;
  const tsLoad = () => tsLoad.p ||= new Promise((ok, no) => {
    const sc = document.createElement("script");
    sc.src = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit"; sc.async = true;
    sc.onload = ok; sc.onerror = () => { tsLoad.p = null; no(new Error("Couldn't load the human check. Check your connection.")); };
    document.head.append(sc);
  });
  async function humanToken() {
    await statusP;   // the site key comes with /api/status
    if (!tsKey) return "";
    await tsLoad();
    return new Promise((ok, no) => {
      tsWait = { ok, no };
      const done = (f, v) => { const w = tsWait; tsWait = null; w?.[f](v); };
      if (tsWidget == null) tsWidget = turnstile.render("#turnstile", { sitekey: tsKey, action: "create", execution: "execute", appearance: "interaction-only",
        callback: (t) => done("ok", t), "error-callback": () => { done("no", new Error("The human check failed. Try again.")); return true; },
        "expired-callback": () => turnstile.reset(tsWidget), "timeout-callback": () => done("no", new Error("The human check timed out. Try again.")) });
      else turnstile.reset(tsWidget);
      turnstile.execute(tsWidget);
    });
  }

  const homeStatus = (t, err) => { $("home-status").textContent = t; $("home-status").className = "status" + (err ? " err" : ""); };
  const CODE_RE = /^[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{5}$/;

  // ------------------------------------------------------------------ home
  $("create").addEventListener("click", async () => {
    store.set("csp_name", myName());
    $("create").disabled = true; homeStatus("Making a party…");
    try {
      const ts = await humanToken();
      const r = await fetch("/api/lobbies", { method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ pid, name: myName(), char: myChar, public: $("public").checked, title: $("title").value, ts }) });
      const j = await r.json();
      if (!r.ok) throw new Error(j.error || `HTTP ${r.status}`);
      enter(j.code, "create");
    } catch (e) { homeStatus(String(e.message || e), true); }
    $("create").disabled = false;
  });
  $("quick").addEventListener("click", async () => {
    store.set("csp_name", myName());
    $("quick").disabled = true; homeStatus("Looking for a party…");
    try {
      const ts = await humanToken();   // used only if quick play ends up making a party
      const r = await fetch("/api/quickplay", { method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ pid, name: myName(), char: myChar, ts }) });
      const j = await r.json();
      if (!r.ok) throw new Error(j.error || `HTTP ${r.status}`);
      enter(j.code, j.created ? "create" : "quick");
    } catch (e) { homeStatus(String(e.message || e), true); }
    $("quick").disabled = false;
  });
  $("join-form").addEventListener("submit", (e) => { e.preventDefault(); tryJoin($("code").value, "code"); });
  $("code").addEventListener("input", () => { $("code").value = $("code").value.toUpperCase().replace(/[^A-Z0-9]/g, ""); });

  // via: how they got here (code typed, invite link, public list), counted on join (no other effect)
  async function tryJoin(raw, via) {
    const code = String(raw || "").trim().toUpperCase();
    if (!CODE_RE.test(code)) { homeStatus("Codes are 5 letters and numbers, like K7XQ2.", true); return; }
    store.set("csp_name", myName());
    homeStatus("Looking for the party…");
    try {
      const r = await fetch(`/api/lobbies/${code}`);
      if (r.status === 404) { homeStatus(`No party with code ${code}. It may have ended.`, true); history.replaceState(null, "", keepParty("/")); return; }
      if (!r.ok) throw new Error((await r.json().catch(() => ({}))).error || `HTTP ${r.status}`);
      enter(code, via);
    } catch (e) { homeStatus(String(e.message || e), true); }
  }

  async function loadPublic() {
    try {
      const { lobbies } = await (await fetch("/api/public")).json();
      $("public-panel").hidden = !lobbies.length;
      $("public-list").innerHTML = lobbies.map((l) => `<li><button type="button" class="alt" data-code="${esc(l.code)}"><span>${l.title ? esc(l.title) + " · " : ""}${esc(l.code)}</span><span>${l.seeking ? "LOOKING " : ""}${l.players}/4</span></button></li>`).join("");
    } catch {}
  }
  $("public-list").addEventListener("click", (e) => { const b = e.target.closest("button[data-code]"); if (b) tryJoin(b.dataset.code, "public"); });

  // ------------------------------------------------------------------ lobby
  let ws = null, code = "", via = "code", last = null, sawStart = false, retry = 0, countdown = 0, leaving = false;

  function enter(c, how) {
    code = c; via = how || "code"; leaving = false; sawStart = false; last = null;
    $("ready").hidden = true;   // until the lobby's first state: a click before the socket opens would be lost
    history.replaceState(null, "", keepParty(`/?code=${code}`));
    $("home").hidden = true; $("lobby").hidden = false;
    $("lobby-code").textContent = code;
    $("eyebrow").textContent = "PARTY " + code;
    $("headline").textContent = "Ready up.";
    $("subline").textContent = "Send the code or the invite link. Bots fill the empty seats.";
    connect();
  }

  // PHATT ID (PHA-4091): on a *.phatt.vip host, ask the hub for a 5-minute assertion for this host and hand it to the
  // lobby as ?pa=; the lobby checks it and seats us as the member. Anywhere else, or signed out: a guest, as before.
  const HUB = "https://clubhouse.phatt.vip";
  async function hubAssertion() {
    if (!/\.phatt\.vip$/.test(location.hostname)) return "";
    try {
      const r = await fetch(`${HUB}/auth/phatt-id/assert?aud=${encodeURIComponent(location.hostname)}`, { credentials: "include" });
      return r.ok ? String((await r.json()).assertion || "") : "";
    } catch { return ""; }
  }

  async function connect() {
    const proto = location.protocol === "https:" ? "wss" : "ws";
    const q = new URLSearchParams({ pid, name: myName(), char: String(myChar), via });
    const pa = await hubAssertion();
    if (pa) q.set("pa", pa);
    ws = new WebSocket(`${proto}://${location.host}/api/lobbies/${code}/ws?${q}`);
    const sock = ws;
    sock.onopen = () => { retry = 0; $("conn").textContent = "CONNECTED"; $("conn").className = ""; };
    sock.onmessage = (e) => {
      let m; try { m = JSON.parse(e.data); } catch { return; }
      if (m.t === "state") render(m);
      else if (m.t === "error") {
        lobbyStatus(m.msg, true);
        // a refused name: clear it here, and keep the reason up past the roster update that follows
        if (m.name) { $("name").value = ""; store.set("csp_name", ""); nameNote = { msg: m.msg, until: Date.now() + 8000 }; }
      } else if (m.t === "closed") closedMsg = m.msg;
    };
    sock.onclose = (e) => {
      if (sock !== ws || leaving) return;
      $("conn").textContent = "RECONNECTING"; $("conn").className = "off";
      if (e.code === 4000) { lobbyStatus("This party is open in another tab.", true); $("conn").textContent = "OTHER TAB"; return; }
      // an admin closed the party or removed us (or we can't join right now): don't reconnect
      if (e.code === 4003 || e.code === 4010 || e.code === 4029) { $("conn").textContent = ""; backHome(closedMsg || e.reason || "You left the party."); return; }
      setTimeout(async () => {
        // a lobby that expired answers 404: back to the start screen
        try { if ((await fetch(`/api/lobbies/${code}`)).status === 404) { backHome(`Party ${code} has ended.`); return; } } catch {}
        if (sock === ws && !leaving) connect();
      }, Math.min(10000, 500 * 2 ** retry++));
    };
  }
  let closedMsg = "", nameNote = null;
  setInterval(() => { if (ws?.readyState === 1) ws.send("ping"); }, 30000);
  const send = (m) => { if (ws?.readyState === 1) ws.send(JSON.stringify(m)); };

  function backHome(msg) {
    leaving = true; try { ws?.close(); } catch {}
    ws = null; code = ""; clearInterval(countdown);
    history.replaceState(null, "", keepParty("/"));
    $("lobby").hidden = true; $("home").hidden = false;
    $("eyebrow").textContent = "PARTY LOBBY"; $("headline").textContent = "Make a party, send the code."; $("subline").textContent = "Up to 4 players. Bots fill the empty seats.";
    homeStatus(msg || "", !!msg);
    closedMsg = "";
    loadPublic(); statusP = loadStatus();
    partyWhere();
  }
  $("leave").addEventListener("click", () => { send({ t: "leave" }); backHome(""); });
  $("copy").addEventListener("click", async () => {
    const link = `${location.origin}/?code=${code}`;
    try { await navigator.clipboard.writeText(link); $("copy").textContent = "Copied!"; } catch { prompt("Invite link:", link); }
    setTimeout(() => { $("copy").textContent = "Copy invite link"; }, 1500);
  });
  $("ready").addEventListener("click", () => send({ t: "ready", ready: $("ready").getAttribute("aria-pressed") !== "true" }));
  $("start").addEventListener("click", () => send({ t: "start" }));
  $("end").addEventListener("click", () => { if (confirm("End the match for everyone and go back to the lobby?")) send({ t: "end" }); });
  $("lobby-public").addEventListener("change", () => send({ t: "public", public: $("lobby-public").checked }));
  $("lobby-seeking").addEventListener("change", () => send({ t: "seeking", seeking: $("lobby-seeking").checked }));
  // match length (PHA-5930): the host picks; everyone else sees the pick
  const turnRadios = [...document.querySelectorAll('input[name="turns"]')];
  for (const r of turnRadios) r.addEventListener("change", () => { if (r.checked) send({ t: "turns", turns: +r.value }); });
  const TURN_LABEL = { 10: "Short: 10 turns, about 20 min", 15: "Standard: 15 turns, about 30 min" };

  function lobbyStatus(t, err) { $("lobby-status").textContent = t; $("lobby-status").className = "status big" + (err ? " err" : ""); }

  // character grid: 8 characters + random; ones another member holds are greyed out
  $("char-grid").innerHTML = CHARS.map((ch, i) =>
    `<label class="char" style="--char-color:${ch.c}"><input type="radio" name="char" value="${i}"><span class="portrait" style="${atlas(i)}" aria-hidden="true"></span><span class="nm">${esc(ch.n)}</span></label>`).join("") +
    `<label class="char"><input type="radio" name="char" value="-1"><span class="rnd" aria-hidden="true">?</span><span class="nm">Random</span></label>`;
  const radios = [...$("char-grid").querySelectorAll("input")];
  const checkChar = (c) => { for (const r of radios) r.checked = +r.value === c; };
  checkChar(myChar);
  $("char-grid").addEventListener("change", (e) => {
    const c = +e.target.value;
    if (e.target.closest(".char.taken")) { checkChar(myChar); return; }
    myChar = c; store.set("csp_char", String(c)); send({ t: "char", char: c });
  });

  // maintenance and admin messages, above everything
  const banner = (t) => { $("banner").textContent = t || ""; $("banner").hidden = !t; };
  async function loadStatus() {
    try {
      const st = await (await fetch("/api/status")).json();
      banner(st.message || st.notice);
      tsKey = st.turnstile || "";
      // queue up front: a new party would wait too, so say so before they make one
      $("busy").hidden = !st.queued || !!st.message;
      $("busy").textContent = st.queued ? `Every game server is busy: ${st.queued} ${st.queued === 1 ? "party is" : "parties are"} waiting for one. You can still make a party; it gets a place in line.` : "";
    } catch {}
  }

  function render(s) {
    $("eyebrow").textContent = "PARTY " + s.code + (s.title ? " · " + s.title : "");
    const prev = last; last = s;
    banner(s.notice);
    const me = s.members.find((m) => m.n === s.you), isHost = s.you === s.host;
    const players = s.members.filter((m) => m.role === "player");
    // seats
    $("seats").innerHTML = Array.from({ length: s.seats }, (_, i) => {
      const m = players[i];
      if (!m) return `<li class="seat empty"><div class="art"><span class="q">+</span></div><div class="cap"><span class="who">Open seat</span><span class="tag wait">BOT IF EMPTY</span></div></li>`;
      const ch = CHARS[m.char];
      const tag = !m.online ? (s.state === "in_match" ? `<span class="tag wait">IN GAME</span>` : `<span class="tag off">AWAY</span>`)
        : m.ready ? `<span class="tag ready">READY</span>` : `<span class="tag wait">NOT READY</span>`;
      return `<li class="seat${m.n === s.you ? " me" : ""}" style="--char-color:${ch ? ch.c : "#555"}">${m.n === s.host ? `<span class="host">HOST</span>` : ""}` +
        `<div class="art">${ch ? `<span class="portrait" style="${atlas(m.char)}"></span>` : `<span class="q">?</span>`}</div>` +
        `<div class="cap"><span class="who">${esc(m.name)}${m.n === s.you ? " (you)" : ""}</span><span class="muted small">${ch ? esc(ch.n) : "Random"}</span>${tag}</div></li>`;
    }).join("");
    const specs = s.members.filter((m) => m.role === "spectator");
    $("spectators").hidden = !specs.length;
    $("spectators").textContent = specs.length ? `Watching: ${specs.map((m) => m.name).join(", ")}` : "";
    // characters held by others
    const taken = new Set(s.members.filter((m) => m.n !== s.you && m.char >= 0).map((m) => m.char));
    for (const r of radios) { const t = taken.has(+r.value); r.closest(".char").classList.toggle("taken", t); r.disabled = t; }
    if (me && me.char !== myChar) { myChar = me.char; store.set("csp_char", String(myChar)); }
    checkChar(myChar);

    const open = s.state === "open", inMatch = s.state === "in_match";
    const seated = me?.role === "player";
    $("ready").hidden = !open || !seated;
    $("ready").setAttribute("aria-pressed", String(!!me?.ready));
    $("ready").textContent = me?.ready ? "Ready! (click to cancel)" : "Ready";
    $("start").hidden = !isHost || !open;
    $("public-wrap").hidden = !isHost; $("lobby-public").checked = s.public;
    $("seeking-wrap").hidden = !isHost; $("lobby-seeking").checked = s.seeking;
    const turns = s.turns || 10;
    $("turns-wrap").hidden = !isHost || !open || !s.turnChoices;
    for (const r of turnRadios) r.checked = +r.value === turns;
    $("turns-note").hidden = isHost || !open || !s.turnChoices;
    $("turns-note").textContent = `Match length: ${TURN_LABEL[turns] || `${turns} turns`}.`;
    $("end").hidden = !isHost || open;
    $("go").hidden = !(inMatch && s.go);
    if (s.go) $("go").href = withPartyQuery(s.go);

    clearInterval(countdown);
    if (s.state === "queued") {
      // place in line, and how long the party has waited (servers free up as matches end, about 10 to 20 minutes each)
      const since = Date.now() - (s.queuedMs || 0), msg = s.error || (s.queuePos ? `Every server is busy. You're number ${s.queuePos} in line…` : "Every server is busy. Waiting for one to free up…");
      const tick = () => { const t = Math.floor((Date.now() - since) / 1000); lobbyStatus(`${msg} Waiting ${Math.floor(t / 60)}:${String(t % 60).padStart(2, "0")}. Keep this tab open; we start as soon as a server frees up.`); };
      tick(); countdown = setInterval(tick, 1000);
    } else if (s.error) lobbyStatus(s.error, true);
    else if (open && s.startsIn > 0) {
      const at = Date.now() + s.startsIn;
      const tick = () => lobbyStatus(`${s.fill ? "Party is full enough. Bots fill the rest. Starting in" : "Everyone's ready. Starting in"} ${Math.max(0, Math.ceil((at - Date.now()) / 1000))}…`);
      tick(); countdown = setInterval(tick, 250);
    } else if (open) {
      const ready = players.filter((m) => m.ready && m.online).length, online = players.filter((m) => m.online).length;
      // PHA-4096: a 5th joiner gets no seat and no Ready button; say so instead of leaving them guessing
      const watch = me && !seated ? `All ${s.seats} seats are taken, so you're watching this one. ` : "";
      lobbyStatus(watch + (online < s.minHumans ? `Waiting for friends (${online}/${s.minHumans} to auto-start). ${isHost ? "Or start now with bots." : ""}`
        : `${ready}/${online} ready.`));
    } else if (s.state === "starting") lobbyStatus("Starting your party's server… (up to a minute or two)");
    else if (inMatch) {
      const p = s.progress;   // from the game server: turn and minigame
      lobbyStatus(sawStart ? "Server ready. Joining…" : `Match in progress${p?.turn ? `: turn ${p.turn} of ${p.of}` : ""}${p?.mg ? `, last minigame ${p.mg}` : ""}.`);
    }

    if (nameNote && Date.now() < nameNote.until && !s.error) { clearInterval(countdown); lobbyStatus(nameNote.msg, true); }

    // Started while we watched: go. Came back to a lobby mid-match: offer the button, don't bounce them.
    if (inMatch && prev && prev.state !== "in_match") sawStart = true;
    if (!inMatch) sawStart = false;
    if (inMatch && sawStart && s.go && !render.going) {
      render.going = true; lobbyStatus("Server ready. Joining…");
      setTimeout(() => { location.href = withPartyQuery(s.go); }, 1200);
    }
    partyWhere();
  }

  // ------------------------------------------------------------------ party (the Clubhouse crossover, PHA-4335)
  // The drop-in (party/phatt-party.js, window.PhattParty; contract: clubhouse-games/docs/CROSSOVER.md) draws the Party
  // pill, drawer and follow banner and moves people between the arcade's games. This block is what CS Party does with
  // the venue: arrival (join the group's lobby, or make one when I am the host and tell the group its code), where I
  // am (lobby code + lobby/playing), the name carried across games, and a leave guard. Both the arcade selector and
  // the drop-in are deferred scripts and this one is not, so they are wired after DOMContentLoaded (that is also why
  // the arcade guard lives here now). The ?party=CODE&m=TOKEN query is the party's: it survives our URL rewrites and
  // rides on the game-server hand-off so the pill knows the group there too.
  const PARTY_GAME = "csparty";
  function keepParty(path) {
    const u = new URL(path, location.href), cur = new URLSearchParams(location.search);
    for (const k of ["party", "m"]) if (cur.get(k)) u.searchParams.set(k, cur.get(k));
    return u.pathname + u.search;
  }
  function withPartyQuery(href) {
    const P = window.PhattParty;
    if (!P) return href; // m (who I am) carries even without a party: the arcade chat follows me into the match
    try { const u = new URL(href, location.href); if (P.code) u.searchParams.set("party", P.code); u.searchParams.set("m", P.member); return u.href; } catch { return href; }
  }
  let party = null, partyAccepted, partyJoined, partyWhereKey = "", partyMaking = false;
  const partyHostName = () => (party.members.find((m) => m.id === party.host) || {}).name || "The host";
  // report the lobby code and phase; a no-op when nothing changed (render and backHome call this every time)
  function partyWhere() {
    if (!party) return;
    const w = code ? { room: code, status: last && last.state === "in_match" ? "playing" : "lobby" } : { room: null, status: "lobby" };
    const k = `${w.room || ""}:${w.status}`;
    if (k === partyWhereKey) return;
    partyWhereKey = k; party.setWhere(w);
  }
  // act on a venue that is here: join its lobby, or (as host) make one and tell the party
  async function partyAct(venue) {
    if (!party) return;
    if (venue.room) {
      if (code === venue.room || partyJoined === venue.room) return;
      partyJoined = venue.room;
      if (code) { send({ t: "leave" }); backHome(""); }
      tryJoin(venue.room, "party");
      return;
    }
    if (party.isHost) {
      if (code) { partyWhereKey = ""; partyWhere(); return; }   // already in a lobby: it becomes the party's
      if (partyMaking) return;
      partyMaking = true; store.set("csp_name", myName()); homeStatus("Making a party for the group…");
      try {
        const ts = await humanToken();
        const r = await fetch("/api/lobbies", { method: "POST", headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ pid, name: myName(), char: myChar, public: false, title: `${myName()} & friends`, ts }) });
        const j = await r.json();
        if (!r.ok) throw new Error(j.error || `HTTP ${r.status}`);
        partyJoined = j.code; enter(j.code, "party");
        party.setWhere({ room: j.code, status: "lobby" }); partyWhereKey = `${j.code}:lobby`;
      } catch (e) { homeStatus(`Could not make a party for the group: ${e.message || e}`, true); }
      partyMaking = false;
      return;
    }
    homeStatus(`${partyHostName()} is setting up the party…`);
  }
  // a snapshot: the host's lobby code landed on a venue I accepted (arrived with it, or said yes to the banner)
  function partyWatch() {
    if (!party) return;
    const v = party.venue;
    if (!v || v.game !== PARTY_GAME || v.at !== partyAccepted) return;
    if (v.room && v.room !== partyJoined && v.room !== code) partyAct(v);
  }
  function partyInit() {
    const inLobby = () => (!$("lobby").hidden ? "You are in a party, and leaving drops your seat." : "");
    if (window.PhattArcade) PhattArcade.setGuard(inLobby);
    party = window.PhattParty || null;
    if (!party) return;
    party.setGuard(inLobby);
    party.on("party", partyWatch);
    party.on("follow", (v) => { partyAccepted = v.at; partyJoined = undefined; partyAct(v); });
    $("name").addEventListener("change", () => { if (party.code && myName() !== "Player") party.setProfile({ name: myName() }); });
    party.ready.then(() => {
      // the name travels with the party: a nameless browser takes the party's; a named one tells the party
      const carried = String(party.me.name || "").trim().slice(0, 20);
      if (!$("name").value.trim() && carried && carried.toLowerCase() !== "guest") { $("name").value = carried; store.set("csp_name", carried); }
      else if ($("name").value.trim() && party.code && (!party.me.name || party.me.name === "Guest")) party.setProfile({ name: myName() });
      partyWhereKey = ""; partyWhere();
      // arrival: the party is here -> its lobby, or make one (the ?code= deep link may already have joined it)
      const v = party.venue;
      if (party.code && v && v.game === PARTY_GAME) { partyAccepted = v.at; partyAct(v); }
    });
  }
  if (document.readyState === "loading") addEventListener("DOMContentLoaded", partyInit); else partyInit();

  // ------------------------------------------------------------------ boot
  const q = new URLSearchParams(location.search).get("code");
  if (q) { $("code").value = q.toUpperCase(); tryJoin(q, "link"); } else loadPublic();
  statusP = loadStatus();
})();
