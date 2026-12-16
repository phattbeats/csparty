# CS Party deploy runbook

## Where it runs now: vps1 (moved back from the RAID 2026-11-09, PHA-4090)

Everything below this section is the history of the RAID deploy. **The live copy is on vps1**
(`ssh -i /paperclip/.ssh/offbox_vps root@100.96.151.36`). Do not `docker run` or rebuild on the RAID: the RAID containers are
stopped (kept, out of Unraid autostart) and are **rollback only**. Overview, CPU budget and rollback: `/srv/games/README.md` on vps1.

| | |
|---|---|
| Compose | project `phatt`, `/srv/compose.yml`, section "CS Party": `cs-party-server`, `cs-party-relay`, `csparty-docker-proxy`, `cs-party-agent`. Images are pinned by tag (server `cs-party-server:0.5.40-vq`, relay and agent `cs-party-relay:0.4.41` since PHA-4091, 2026-11-13) |
| Public | `https://csparty.phatt.vip/?key=<PARTY_KEY>`: Cloudflare (proxied A `199.246.88.221`) → Caddy → relay `172.30.0.1:8095` (host network). nftables allows 8095 only from `172.16.0.0/12` (Caddy) |
| Secrets | `/srv/games/env/cs-party.env` (0600, `env_file`): `PARTY_KEY`, `RCON_PASSWORD`, `LOBBY_SECRET`. The "appdata `.env`" below means this file |
| Assets | `/srv/cs-party/gamedata.zip`, `/srv/cs-party/mappacks` (mounted read-only into the relay) |
| Lobby Worker | unchanged (Cloudflare Worker `csparty-lobby`); the agent on vps1 reports to it as relay `raid1` |

**`RELAY_ID` is still `raid1`.** The lobby Worker signs lobby keys for `raid1.pool`; renaming it would invalidate them. The
name is historical and does not mean the RAID.

**CPU budget (Linveo AUP: vps1 is suspended above 1.5 cores averaged over an hour).** The RAID ran 12 lobbies x 1.5 CPUs. On vps1 the agent runs
`MAX_LOBBIES=3` x `CPUS=0.35` per lobby, the server is capped at 0.50, the relay at 0.30, the agent at 0.10. Measured busiest hour on the RAID:
server 0.13 cores, one lobby 0.07. Do not raise `MAX_LOBBIES` or `CPUS` without re-doing the sum in `/srv/games/README.md`. If the
Grafana alert `vps1-cpu-1h-aup` fires (mail to Brandon above 1.1 cores), drain CS Party first.

**Drain, then deploy.** Never swap the server, relay or agent while a match is live:
1. Set `DRAIN=1` on `cs-party-agent` (compose `environment`, `docker compose up -d cs-party-agent`) or drain `raid1` in the Worker `/admin`.
2. Wait for "safe to deploy": relay peers 0, 0 running lobby containers, `/api/admin/live` 0 lobbies, 0 humans in `rcon status`.
3. Load the image (`docker save` on the build host | `docker load` on vps1), pin the new tag in `compose.yml` (server `image:` and the agent's `IMAGE:`
   so new lobby servers start from it; relay and agent share one image), back up `compose.yml` first, then
   `cd /srv && docker compose up -d cs-party-server cs-party-relay cs-party-agent`.
4. Remove `DRAIN=1`, recreate the agent, check `https://csparty.phatt.vip/healthz` and that `/api/capacity` lists `raid1` online with max 3.
Rollback is the previous tag in `compose.yml` and the same `up -d`. Log each deploy in `/root/vps1-changelog-pending.md`.

Caddy changes go through `/root/pha4090/caddy-apply.sh <Caddyfile> <tag>`; firewall changes through `systemctl reload nftables`, never raw `nft -f`.

### RAID copy: rollback only

To go back: drain, stop the vps1 CS Party services, start the stopped RAID containers (`cs-party-server`, `cs-party-relay`, plus
the agent), and point the Cloudflare `csparty` record back to `CNAME phatt.vip`. The RAID data in `appdata/cs-party` is frozen at the cutover
(`gamedata.zip` md5 identical to vps1's). Nothing below describes a deploy to run now; paths such as `appdata/cs-party` and `/mnt/user/appdata` are on the RAID.

---

# History: the RAID deploy (game-host, SWAG, Cloudflare)

Live at **https://csparty.example.com/?key=<PARTY_KEY>**. The key is in `/srv/cs-party/.env` on game-host (mode 600).

## Layout
- Source and builds (v0.4, commit f462f09): `/srv/cs-party/src/cs-party`, from the tarballs in Nextcloud `cloud/csparty/`.
- Secrets: `appdata/cs-party/.env` holds `PARTY_KEY` and `RCON_PASSWORD`.
- Build logs: `appdata/cs-party/logs/`.
- Game data: `appdata/cs-party/gamedata.zip`, packed from Nextcloud `cloud/csparty/Half-Life`.

## Ports
| Service | Port | Note |
|---|---|---|
| cs-party-server (HLDS, ReHLDS + AMXX + CS Party) | UDP 27016, host network | 27015 is taken by nvmp-coop |
| cs-party-relay (page, game data, /relay WebSocket) | TCP 8095, host network | 8080 is taken by sabnzbd and others |

## Steps taken
1. Extracted `cs-party-v0.4.tar.gz` and `cs-party-v0.4-builds.tar.gz` into `appdata/cs-party/src`.
2. Built the images. Unraid has no `docker compose`, so these are plain builds:
   - `docker build -t cs-party-server:0.4 -f deploy/Dockerfile.server deploy`
   - `docker build -t cs-party-relay:0.4 web`
3. Generated `.env` with random `PARTY_KEY` and `RCON_PASSWORD`.
4. Started the game server. Both containers are now (re)created by `appdata/cs-party/csparty-up.sh [all|server|relay]`, the compose replacement with our ports and healthchecks:
   `docker run -d --name cs-party-server --network host --restart unless-stopped -e MAP=de_dust2 -e PORT=27016 -e SV_LAN=1 -e RCON_PASSWORD=... cs-party-server:0.4`
   The healthcheck is the A2S_INFO probe from compose, on 27016.
5. Started the relay:
   `docker run -d --name cs-party-relay --network host --restart unless-stopped -e PORT=8095 -e GAME=127.0.0.1:27016 -e TRUST_PROXY=1 -e PARTY_KEY=... -v appdata/cs-party/gamedata.zip:/app/public/gamedata.zip:ro cs-party-relay:0.4`
6. Cloudflare: created a proxied CNAME `csparty` -> `example.com` in zone example.com (record id RECORD_ID), using the token in `swag/dns-conf/cloudflare.ini`.
7. SWAG proxy conf: added `swag/nginx/proxy-confs/csparty.subdomain.conf`, which proxies to `HOST_IP:8095` (host IP, because the relay is on host networking).
   - There is no `proxy_read_timeout`: proxy.conf already sets 240 s, and a duplicate stops SWAG from starting.
   - The relay heartbeats its sockets, which keeps them under Cloudflare's 100 s idle limit.
8. SWAG template:
   - Backed up `/boot/config/plugins/dockerMan/templates-user/my-swag.xml` to `my-swag.xml.pre-csparty-20261002`.
   - Appended `csparty` to SUBDOMAINS.
   - Ran `nginx -t` (ok), then `/usr/local/emhttp/plugins/dynamix.docker.manager/scripts/rebuild_container swag`.
   - The cert was re-issued with `csparty.example.com` in its SAN; it expires 2026-12-31.
9. Game data:
   - Alex copied his Half-Life install to Nextcloud `cloud/csparty/Half-Life`.
   - The packer needs the CS Party maps under `cstrike/`, so I staged the Half-Life files plus the server overlay's `cstrike` files (no `addons`/`dlls`).
   - Ran `web/pack_gamedata.py` in a `python:3.12-slim` container (Unraid has no python3). Result: 3,070 files, 44 MB zipped.
   - Moved the zip to `appdata/cs-party/gamedata.zip` and deleted the staging copy.
   - Mounted the zip into the relay.
10. Verified:
   - `/healthz` returns 200 through Cloudflare.
   - The page loads (200).
   - `gamedata.zip` without the key returns 403.
   - Nextcloud and Zelda were still 200 after the SWAG restart.
   - `gamedata.zip` with the key: 200, 46.6 MB, through Cloudflare.
   - `wss://csparty.example.com/relay?key=...` carried an A2S query to HLDS, which answered "CS Party / de_dust2". A wrong key gets 401.
   - Both containers report healthy.
   - Not tested by me: a full WASM client join in a real browser. That's the game-night check (#3865).
11. Invite link and RCON password: Nextcloud `cloud/csparty/INVITE-LINK.txt` (`.env` remains the source of truth).

## Operating it
- Start a match:
  - In game, `say /party`.
  - Or remotely: `RCON_PASSWORD=... python3 tools/rcon.py csp_start`, aimed at port 27016.
- Logs: `docker logs cs-party-server` and `docker logs cs-party-relay`.
- Update to a new build:
  1. Extract the new tarballs into `src`.
  2. Rebuild both images.
  3. Run `appdata/cs-party/csparty-up.sh`.
- New maps or models: re-pack `gamedata.zip` as in step 9, then run `csparty-up.sh relay`.
- Gotcha: inline `docker run --health-cmd` quoting broke the relay healthcheck (literal `\x27` reached node). The script quotes it correctly.
- Roll back SWAG: copy `my-swag.xml.pre-csparty-20261002` over `my-swag.xml`, delete `csparty.subdomain.conf`, and run `rebuild_container swag`. Then delete the Cloudflare record.

## Native CS 1.6 clients
`SV_LAN=1`, so only browser players (through the relay) and LAN clients can join. For internet native clients:
1. Set `SV_LAN=0`.
2. Forward UDP 27016 on the router.
3. Connect to `example.com:27016`. This has to be a DNS-only record, because Cloudflare's proxy doesn't carry UDP.


## v0.4.1 patch (2026-10-02): auto-start lobby and bigger spaces
Problem: the server booted into plain de_dust2 with bots. The party only began on `say /party`, which nobody was told about, so joiners landed in normal CS.
1. Fetched AMX Mod X 1.10 base (`amxxpc`) and the ReAPI includes into `appdata/cs-party/build-tools/`. Compile inside the server image because amxxpc is 32-bit: `docker run --rm -v $PWD:/s -w /s cs-party-server:0.4 ./amxxpc cs_party.sma -ocs_party.amxx`. The unmodified v0.4 source compiled first as a baseline.
2. Plugin changes in `plugin/cs_party.sma`; originals kept as `*.v0.4`:
   - New cvar `csp_autostart` (default 20). The first human to join opens a lobby: everyone is frozen, `bot_stop 1`, damage is off, and a "The board starts in N" countdown runs. After the countdown the match starts. `/party` and `csp_start` skip the countdown. Set it to 0 for the old behavior.
   - Space markers: ring radius 22/30 -> 46/60, beam width 6 -> 18, brightness 200 -> 255, a 96-unit light pillar on every space, and thicker path dots.
3. Image: `appdata/cs-party/patch/Dockerfile` (FROM cs-party-server:0.4, copies the new amxx) -> `cs-party-server:0.4.1`. `csparty-up.sh` now uses 0.4.1. Recreated with `csparty-up.sh server`.
4. Verified over RCON: `csp_start` ran the board (bots rolling, hitting crates), and `csp_stop` returned to idle. Not yet tested: the lobby countdown, which needs a human join.
5. Rollback: change `csparty-up.sh` back to `cs-party-server:0.4`, then run `csparty-up.sh server`.
6. RCON tool: `docker run --rm --network host -e RCON_PASSWORD -v <src>/tools:/t python:3.12-slim python3 /t/rcon.py --port 27016 <cmd>`. Replies show up in `docker logs cs-party-server`.


## Relay v0.4.1 (2026-10-02): CS Party Esc menu replaces the engine's
Problem: Esc opened Half-Life's own menu (Resume / Training / Save Load / HL Readme...). In the browser build the mouse can't use it: hover and clicks do nothing, and only real arrow keys move the highlight. Reproduced headlessly with Playwright (`mcr.microsoft.com/playwright:v1.55.0-noble`, already on the RAID) against the live server.
1. Fix, page only, with no engine rebuild (`web/public/boot.js` and `index.html`; originals kept as `*.v0.4`):
   - A capture-phase `keydown` listener on window takes Esc before the engine sees it and toggles a CS Party menu. The menu has: Back to the party, mouse sensitivity, volume, fullscreen, controls, and Leave.
   - Losing the mouse capture without the engine asking (Esc while captured, alt-tab) also opens the menu. Releases the engine makes itself (map changes, its console) go through a wrapped `Document.prototype.exitPointerLock` and are ignored.
   - While the menu is open, `mousedown`/`mouseup` are stopped at window capture. Reason: SDL queues a "capture the mouse" request on map changes and fires it on the next mouseup anywhere, which grabbed the mouse mid-menu during testing. Re-capture is also refused while the menu is open.
   - Keyboard: Up/Down, Tab, Enter. Controller: D-pad/stick, left/right on sliders, A to pick, B/Start to go back.
   - Settings are saved in localStorage (`csp_settings`) and applied as console cvars on join, but only the ones the player changed.
   - The help window that opens on join closes on click (attack), not Esc, so taking Esc away loses nothing.
2. Image: `appdata/cs-party/patch-relay/` (FROM cs-party-relay:0.4, copies the two files) -> `cs-party-relay:0.4.1`. `csparty-up.sh` now uses relay 0.4.1. Recreated with `csparty-up.sh relay`.
3. Verified headlessly on a test relay (port 8096, removed afterwards):
   - Esc opens the menu with focus on Back to the party, and the arrows move focus.
   - The sliders work and are saved (the engine gets `sensitivity 4` and `volume 0.25`).
   - Clicking Back to the party returns to the game, and the engine menu never appears.
   - Esc toggles the menu open and closed.
4. Also confirmed in the same test run: the auto-start lobby. The test player joined at 16:24:35, and the match started by itself at 16:24:55.
5. Rollback: change `csparty-up.sh` back to `cs-party-relay:0.4`, then run `csparty-up.sh relay`.


## Server v0.4.2 to v0.4.4 (2026-10-02): minigame weapons, board tiles, smooth camera, late joins
Source: `src/cs-party/plugin/cs_party.sma`. Earlier builds are kept as `*.v0.4.1`.

**Builds**
- Build `appdata/cs-party/patch/` (Dockerfile FROM cs-party-server:0.4, which copies the amxx and `models/csp_tile.mdl`). It's tagged `cs-party-server:0.4.4` and wired into `csparty-up.sh`.
- Rollback: change the tag in `csparty-up.sh` back to an earlier one (0.4.1, 0.4.2, 0.4.3), then run `csparty-up.sh server`.

**Changes**
1. **Minigame weapons.** Counter-Strike only gives the round's default weapons to players who died the previous round. Pawns standing on the board survive with an empty inventory, so they started minigames with nothing. The log proved it: `Loadout ... nothing`. Fix: `apply_loadout` now strips everyone and gives knife + the minigame's primary/secondary/grenade with full reserve ammo (`give_full`), then board gear on top. Each minigame logs `Loadout <name>: ...` 2 s in.
   - Verified with bots: Scoutzknivez gave all four scout + knife; Pistol Round gave T glock + C4, CT usp, plus board gear.
2. **Board hidden in minigames.** `board_show(false)` runs at minigame start. Tiles, props, traps and the hostage get EF_NODRAW. Path beams stop redrawing and fade within about 6 s (beam life is now tied to the redraw period). `enter_board` shows everything again.
3. **Board tiles.** A new model, `models/csp_tile.mdl`: a hex tile with one skin per space type (+$, -$, ?, C4, GO, SHOP, AWP, ARMOR, VIP, 1v1, DEAL).
   - Textures are flagged fullbright, so lighting can't wash them out the way additive beams did on the sand.
   - It replaces the hex rings, pillars and glow orbs; the dotted path beams remain.
   - Built with `tools/build_tiles.py` and Valve's studiomdl. Sources are in `assets/src_tile`, the contact sheet is `assets/tile_skins.png`, and the file was added to `gamedata.zip` (backup: `gamedata.zip.pre-tiles`) and `web/gamedata.manifest`.
   - studiomdl itself: `build-tools/studiomdl/build/sm/studiomdl`, built per `tools/dev/README-studiomdl.md` in image `csp-gcc32`; `csp-mdltools` adds python3-pil. The rebuilt dice came out the same size as the shipped `csp_dice.mdl` (191,064 bytes), so the compiler matches.
4. **Smooth camera and hops.** AMXX timers fire about every 0.1 s, so the 0.04 s camera and 0.03 s hop tasks really ran at about 10 Hz. Both now run from `FM_StartFrame` (about 60 Hz) with time-based smoothing (`ease()`); hops take 0.3 s. The server also sets `sv_maxupdaterate 60` so clients interpolate the camera entity.
5. **Late joiners take a bot's seat.** Someone joining mid-match used to spectate until the match ended. Now, at the next safe moment, they take a seat a bot is playing for itself, never one a bot is keeping for a human who dropped.
6. **Host contention.** The RAID ran at load average about 37 on 12 cores (browserless about 420% CPU, whisper about 220%), which starved the game server and the headless tests.
   - `cs-party-server` now runs with `--cpu-shares 4096` (set live, and saved in `csparty-up.sh`).
   - Under that load, headless test joins sometimes stall during connect. Two stalls happened right after server restarts.

**Still open**
- Black player models ("shadow people"): not reproduced.
- Ruled out: missing models (all 8 player .mdl files are 2.3 MB with embedded textures), plugin render settings (none touch players), and engine planar shadows (`r_shadows` defaults to 0).
- Two Towers DM minigame: #3897 (which map is still to be picked).


## Relay v0.4.3 (2026-10-02): art drop, new join screen
Source: Nextcloud `cloud/csparty/cs-party-design-v1.zip`, a GoldSrc party-menu design pack with a character portrait atlas, logos and HTML/CSS/JS. It's kept in `src/cs-party/web/design/csparty-design-v1/`.

1. **Join screen** (`web/public/index.html`, `boot.js`; previous versions are `*.pre-artdrop`):
   - The design's markup sits inside `#gate`, and the design CSS is scoped under `#gate`, so the in-game overlays, pause menu and toast keep their own styles.
   - The #3898 pick logic stays as it was: `_csp_char` setinfo, the saved pick, arrow and controller grid moves.
   - The page keeps the IDs boot.js depends on: `form`, `name`, `go`, `status`, `bar`, `touch`, and `char` radios with values 0-7 or -1.
   - The download status and progress bar sit under the Join button.
2. **Assets** in `web/public/art/`:
   - `logo.webp`: primary logo resized to 720x360.
   - `character-atlas.webp`: 4x2 portraits, 295 KB (the PNG was 1.8 MB).
   - `favicon.svg`.
   - Portrait order matches the plugin's SKIN order: Phoenix, Elite, Arctic, Guerilla, SEAL, GSG-9, SAS, GIGN.
3. **relay.js:** added the `.webp` and `.svg` MIME types (previously served as octet-stream).
4. **Landscape phones** (max-height 500px) get a compact masthead, so the roster is in the first screen.
5. **Image:** `appdata/cs-party/patch-relay2/` (FROM cs-party-relay:0.4.2) -> `cs-party-relay:0.4.3`, wired into `csparty-up.sh` (backup: `csparty-up.sh.pre-artdrop`).
6. **Verified headless** at 1440, 900, 390x844 and 844x390:
   - No horizontal overflow and all 8 tiles render.
   - Click GSG-9 shows die 0 2 2 5 5 7; the arrow keys move between characters and onto Random.
   - Join starts the download and saves `csp_char`.
   - No page errors.
   - Through Cloudflare, all assets return 200 with correct content types.
7. **Rollback:** set `cs-party-relay:0.4.2` in `csparty-up.sh`, then run `csparty-up.sh relay`.


## v0.5.0 (2026-10-02 evening): forks merged, Cloudflare cache fix, game-night requests
**Two forks.** #3867 built v0.5 (new boards, Climb and Maze minigames) and later the GN-1 spawn fix in its own workspace, `/paperclip/workspace/vision-quest/ISSUE`, branched from v0.4. It was never deployed. The live server (0.4.5) carried every fix since the morning but none of v0.5. GN-1 was marked "fixed" on #3865, but it was not live.

1. **Plugin merge:** `git merge-file` three-way merge, ours = live 0.4.5, base = v0.4, theirs = ISSUE `src/plugin/cs_party.sma` (the workspace copy, newer than the v0.5 tarball).
   - One conflict, `cmd_start` vs the board picker: kept both.
   - From v0.5: `safe_spot`/`spot_clear` (GN-1, used by `pawn_spot` and the arena spawns), `/board` + `csp_board`, and MG_CLIMB / MG_MAZE.
   - Previous build kept as `plugin/cs_party.sma.v0.4.5`.
2. **Game-night requests:**
   - The crosshair is hidden during board phases and the lobby (`crosshair_sync`, `m_iHideHUD` bit 64) and comes back in minigames.
   - Bigger text: the page starts the engine with `+hud_scale 900` (desktop) or `640` (touch). That's a virtual HUD width, so about 1.6x at 1440 px. `?hud=0` turns it off.
3. **Server 0.5.0** (`patch050/`, FROM cs-party-server:0.4): the v0.5 overlay's new files plus the merged amxx and `csp_tile.mdl`.
   - Boards: de_dust2, de_aztec, de_cbble, de_inferno. Minigame configs for climb and maze.
   - Maps csp_climb and csp_maze, plus .nav files for the new boards and maps, and the v0.5 motd.
4. **Game data:**
   - Repacked with the v0.5 `pack_gamedata.py` (map list + `de_cbble`) from a staging copy, `appdata/cs-party/stage`, made of the Nextcloud Half-Life folder + the v0.5 overlay + `csp_tile.mdl`.
   - Result: 3,095 files, 55.5 MB. Includes the new maps, sliced WADs, the dice and tile models, and the touch layout.
   - Previous files: `gamedata.zip.v04-tiles` and `gamedata.zip.pre-tiles`.
5. **Cloudflare was serving stale game data.**
   - The relay sent `.zip` as `public, max-age=604800`, so Cloudflare kept handing out the original 46.6 MB pack (ETag 2c723e8) after the tile update. Browsers never got `csp_tile.mdl`.
   - Fix (relay 0.4.5):
     - `gamedata.zip` is now `private, no-cache`; Cloudflare shows `cf-cache-status: BYPASS`.
     - The page requests `gamedata.zip?key=...&v=<GAMEDATA_V>` (`0.5.0`), which sidesteps the poisoned cache entry.
   - **Bump `GAMEDATA_V` in boot.js whenever gamedata.zip changes.**
6. **Images:** server `0.5.0`, relay `0.4.5`. The previous script is `csparty-up.sh.pre-v05`.
7. **Rollback:**
   - Set `cs-party-server:0.4.5` / `cs-party-relay:0.4.3` in `csparty-up.sh`.
   - Restore `gamedata.zip.v04-tiles` over `gamedata.zip`.
   - Run `csparty-up.sh all`.


## v0.5.1 (2026-10-02 night): Two Towers minigame (#3897)
1. **Map:** `twotowers` ("The Two Towers - Sniping Heaven" by Murray), downloaded from ds-servers.com. The readme has no license or redistribution terms (old freeware community map).
   - Shipped as `csp_towers.bsp`. The `csp_` prefix is what makes the plugin treat a map as an own-map minigame.
   - Edited the worldspawn of the BSP (new entity lump appended; no other lump moved):
     - `wad` cut from 22 WADs to `halflife.wad;cs_bdog.wad;cs_dust.wad`. HLDS failed with `TEX_InitFromWad: couldn't open as_tundra.wad`, and only 12 textures are used.
     - Sky `cl_dusk` (not stock) became Half-Life's `dusk`.
   - The original is kept next to it as `csp_towers.bsp.orig` in the work dir.
   - Its lighting is a dark orange dusk (sun `255 132 72 200`). That's the author's lighting, not missing textures.
2. **Plugin** (`plugin/cs_party.sma`; previous version kept as `cs_party.sma.v0.5.0`):
   - New minigame `MG_TOWERS` (index 12), "Two Towers": AWP + Deagle, every format, `mp_roundtime 2.0`, last side (or last player in FFA) standing. `MG_MAP` = `csp_towers`.
   - `mg_fight()` marks own-map minigames that are fights, not races. On the fight map, the wait phase holds players at the map's own spawns (no race line). It then runs the same `mg_rules()` + `mg_fight_start()` the board minigames use, which `flow_minigame_go` was split into.
   - Round end on an own map saves the result, and `task_race_over` changes back to the board. The board pays out through the existing resume path.
   - The arena placement on board nodes is skipped when there's no board (`g_nodeCount` 0).
   - Fix found in testing: `set_member_game(m_bGameStarted, true)` before the restart. On a freshly loaded map, the first kill fired `Game_Commencing`, which ended the round as a draw.
3. **Images:**
   - Server: `patch051/` (FROM cs-party-server:0.5.0, `ov/` = amxx + csp_towers bsp/txt/nav) -> `cs-party-server:0.5.1`.
   - Relay: `patch-relay4/` (FROM cs-party-relay:0.4.5; its boot.js has `GAMEDATA_V` "0.5.1") -> `cs-party-relay:0.4.6`.
   - `csparty-up.sh` backup: `csparty-up.sh.pre-towers`.
4. **Game data:**
   - `csp_towers.bsp/.txt` added to `stage/cstrike/maps`, and `csp_towers` added to `MAPS` in `web/pack_gamedata.py`. Repacked: 3,103 files, 54 MB.
   - The previous zip is `gamedata.zip.v050`.
   - Served through Cloudflare: 200, 56.8 MB, BYPASS.
5. **Verified:**
   - Headless harness, bots at `csp_speed 0.3` with `csp_force_mg 12`: 2v2 hand-off, all four players got awp/deagle/knife, elimination ended the round, back on de_dust2, +$2500 to the winners, and the board continued.
   - The live server, same check: 1v3 played to elimination, return, and payout.
   - Live with one headless browser player (`csp_test_remote 12`):
     - The player reconnected across the changelevel ("TowerTest is back."), got AWP + Deagle, fought, died to an AWP, and was back on the board rolling dice.
     - Screenshots: `/paperclip/workspace/vision-quest/ISSUE/test/shots/`.
6. **Dev commands:**
   - `csp_force_mg 12` forces Two Towers.
   - `csp_test_remote 12` jumps straight to it.
   - Note: `csp_force_mg` with no argument sets 0 (Plant the Bomb), so always pass `-1` to clear it.
7. **Rollback:**
   - Set `cs-party-server:0.5.0` / `cs-party-relay:0.4.5` in `csparty-up.sh`.
   - Restore `gamedata.zip.v050` over `gamedata.zip`.
   - Run `csparty-up.sh all`.


## v0.5.2 (2026-10-03): theme song (#3912)
1. **Audio:** Alex's `C-S-Party.wav` (Nextcloud cloud/csparty, 1:49) encoded to `public/audio/cs-party-theme.mp3` (160 kbps, 2.1 MB, 2.5 s fade at the end).
2. **Page** (`index.html`, `boot.js`):
   - The join screen plays the theme on loop at **10% by default**. A mute button and a volume slider sit in the title bar (where "PLAYER SETUP" was). The Esc menu has a matching **Music** slider. Both are saved in localStorage `csp_music`.
   - Browsers block sound before any interaction, so if the first `play()` is refused, the first click, key, touch or controller starts it.
   - Pressing Join fades the music out over 2.5 s. If the join fails, the music comes back on.
   - At game end, the page plays the song once from the start, at the saved volume, unless muted.
3. **Plugin:** `flow_finish` sends `echo CSP_THEME_PLAY` to every client right after the winner banner. `match_start` sends `echo CSP_THEME_STOP`, which fades out a theme still playing. The page watches the engine console (`Module.print`) for these lines. Native CS 1.6 clients only see the echo in their console and hear nothing.
4. **Relay:** `relay.js` serves `.mp3` as `audio/mpeg`.
5. **Images:**
   - Server: `patch052/` (FROM cs-party-server:0.5.1, `ov/` = the new amxx) -> `cs-party-server:0.5.2`.
   - Relay: `patch-relay5/` (FROM cs-party-relay:0.4.6; relay.js, index.html, boot.js, audio/) -> `cs-party-relay:0.4.7`.
   - Backup: `csparty-up.sh.pre-theme`. The game data is unchanged (`GAMEDATA_V` is still 0.5.1).
   - Source: `/paperclip/workspace/vision-quest/ISSUE/` (`live/` = web, `plugin/` = sma + amxx). The plugin source is the live 0.5.1 `ISSUE/plugin/cs_party.sma` plus 2 lines.
6. **Verified on live** (headless Chromium on the RAID):
   - Default autoplay policy: the page loads paused at 10% (slider 0.1, label 10%). A click starts playback. Mute pauses it, and unmute resumes it.
   - Autoplay allowed: playback starts on load. Join fades it out.
   - 1-turn bot match (`csp_turns 1`, `csp_speed 0.3`): CSP_THEME_STOP arrived at match start. At game end (00:40:27) the theme started, no loop, volume 0.1, and stopped by itself when the song ended about 1:50 later.
   - Screenshots at 390, 640 and 1280 px wide: the control fits in the title bar. After the test, the server was recreated to restore its cvars.
7. **Rollback:**
   - Set `cs-party-server:0.5.1` / `cs-party-relay:0.4.6` in `csparty-up.sh`, or restore `csparty-up.sh.pre-theme`.
   - Run `csparty-up.sh all`.


## Server v0.5.3 (2026-10-03): movement tutorials, auto-bhop, source back in sync
1. **The source tree had drifted from production.**
   - Server 0.5.2 (#3912, the theme song) was built from a scratch copy, so `src/cs-party/plugin/cs_party.sma` was still 0.5.1.
   - I diffed the decompressed strings of the 0.5.1 and 0.5.2 amxx. The only change was `client_cmd(0, "echo CSP_THEME_PLAY")` at the winner banner and `CSP_THEME_STOP` at match start, and I rebuilt that into the source.
   - Web: copied the live relay files (patch-relay5: boot.js, index.html, audio/, relay.js) into `src/cs-party/web`; the old copies are `*.pre-sync`.
   - **Rule: every deploy writes its sources back to `src/cs-party` first.**
2. **Tutorials.** `MG_TUT[]` holds a short how-to card for Surf, Bhop and Climb.
   - It's drawn on its own HUD channel (`g_hudTut`, left side) while players load, through the countdown, and for the first 12 s of the race.
3. **Auto-bhop.** `csp_autobhop 1` (default) sets `sv_autobunnyhopping 1` for the Bhop Course only. It resets to 0 wherever `sv_airaccelerate` goes back to 10.
4. **Image:** `patch053/` (FROM cs-party-server:0.5.2) -> `cs-party-server:0.5.3`. The previous script is `csparty-up.sh.pre-tutorials`; the previous source is `plugin/cs_party.sma.v0.5.1-src`.
5. **Verified with bots** (`csp_test_remote 9`):
   - `sv_autobunnyhopping` was 1 on csp_bhop and 0 after resuming on de_dust2.
   - The race finished and the match resumed.
   - Not verified: how the card looks in a browser (headless joins time out under the current host load).


## relay 0.4.9 (2026-10-03): theme waits 20 s on the join screen (#3912)
- `boot.js` only, built on the live 0.4.8 copy (`patch-relay6/`, FROM cs-party-relay:0.4.8). The music no longer starts on page load. After 20 s on the join screen (`MENU_DELAY`), the theme fades in over 3 s.
  - Moving the volume slider or pressing unmute starts it straight away.
  - Joining before the 20 s are up cancels it.
  - If the browser still blocks sound because nobody has interacted yet, the first interaction after the 20 s starts it.
- Verified on live (headless Chromium): the page stays paused at 3, 10 and 19 s, and starts playing at 21 s (volume 0.017, reaching 0.1 by 25 s). Mute then unmute at 2 s plays immediately. Join at 2 s keeps it silent at 23 s.
- Rollback: restore `csparty-up.sh.pre-menudelay` (relay 0.4.8), then run `csparty-up.sh relay`.


## relay 0.4.11 (2026-10-03): 1.5x text by default
- Alex tested `&font=1.5` and answered "bigger and clean, make it the default".
- `boot.js`: `FONT_SCALE = params.get("font") || "1.5"`, always passed as `+hud_fontscale`. Use `&font=1` for normal-size text. `hud_scale` (`&hud=`) stays opt-in because it renders white boxes.
- `index.html` now loads `boot.js?v=0.4.11`. boot.js is served with `max-age=14400`, so browsers would otherwise keep the old copy for up to 4 h. **Bump this `v=` on every boot.js change.**
- Written to `src/cs-party/web/public` first (backups `boot.js.pre-font15`, `index.html.pre-font15`), then `patch-relay11/` (FROM cs-party-relay:0.4.10) -> `cs-party-relay:0.4.11`.
- Deployed with the peers check as a hard condition in the same command (`peers=0`, both restarts).
- Verified through Cloudflare: the page references `boot.js?v=0.4.11`, which returns 200 with the new default. `/healthz` returns 200.
- Rollback: restore `csparty-up.sh.pre-font15` (relay 0.4.10), then run `csparty-up.sh relay` once peers is 0.


## server 0.5.9-vq (2026-10-03 13:44 UTC): returning players could not move (#3897)
- Bug: after a map change (Two Towers, races, back to the board), the returning human is seated from inside the team-panel VGUI hook. ReGameDLL's JoiningThink then sets `m_iJoiningState = PICKINGTEAM` / `m_iMenu = Menu_ChooseTeam` after the hook returns. The player stood alive and armed with maxspeed 1, which was Alex's "unable to move" on Two Towers. On the board, round respawns skipped them, so they sat dead in spectator. Races hid it because `race_unstick` resets maxspeed every 0.1 s.
- Fix: `seat_settle(id)` sets JOINED / Menu_OFF and resets maxspeed for any seated human on T/CT. It runs 0.2 s after `seat_join`/`reclaim_seat`, in `mg_fight_start`, and on every `task_seat_watch` tick (minigames included). It logs "X was still joining (state 4, menu 1): settled."
- Also: target menus (duel pick, fake call, swap, negotiator) now start the turn watchdog (`W_TARGET`). Before this, a human who ignored the duel pick stalled the party for good. The fallback is a duel against the richest opponent, a roll for item picks, and walking on for the negotiator. It compiles, but no test has hit the timeout yet.
- `csp_probe` now also prints team, joining state, menu, observer mode, deadflag and spawn count.
- Verified on an isolated RAID copy (server :27030 + relay :8096, same 0.5.8-vq image) with a GPU headless player (Quadro K2200, ANGLE gl-egl). Before the fix: `join=4 menu=1 maxspd=1`, position frozen. After: settled, then moving at velocity 208, position 595 -> 868 -> 971/-338, until a bot's AWP killed it.
- Source: `ISSUE/src/plugin/cs_party.sma` (backup `.pre-ISSUE-join`). Image `cs-party-server:0.5.9-vq` = FROM 0.5.8-vq + COPY cs_party.amxx. Deployed with the peers=0 and live-tag gate in the same command.
- Rollback: `docker rm -f cs-party-server && docker rename cs-party-server-058old cs-party-server && docker start cs-party-server` (0.5.8-vq, healthcheck intact).



## server 0.5.11-vq + relay 0.4.13 (2026-10-03 15:21 UTC): Two Towers "crash" and drops ending fights (#3929)
- **Alex's crash was the page unloading.** At 12:36:01 the client sent 'drop' and the relay saw `browser closed (1001)` in the same second. Only boot.js's `pagehide` handler sends 'drop', and 1001 means the page went away. A renderer crash closes with 1006 and sends no 'drop', and an engine Host_Error shows an alert and leaves the socket open. The most likely trigger is Ctrl+W: Ctrl is duck, W is forward, and Chrome closes the tab without asking the page.
- relay 0.4.13 (`patch-relay13/`, FROM 0.4.12, `boot.js?v=0.4.13`):
  - A `beforeunload` prompt while in a match, so Ctrl+W, Ctrl+R and mouse-back ask "Leave site?" first. The Leave and Rejoin buttons skip it.
  - `navigator.keyboard.lock()` in fullscreen, so Chrome/Edge hand Ctrl+W to the game.
- **Repro, isolated** (server :27030 + relay :8096 from the live images, GPU Playwright, `tools/dev/towers_e2e.js`): csp_towers 1 v 3 with the AWP, about 60 s of scope in and out, turning, firing and duck-walking. No page errors and no engine errors; a bot's AWP ended it. A reload with the guard showed the beforeunload dialog, and dismissing it kept the game in state 4. Playwright's `page.close` never shows the dialog, even on a bare page.
- **Fights ended when a human dropped.** On this sv_lan server, ReHLDS turns the Steam "deny" for a leaving human into dropping every bot ("Client dropped by server", `sv_steam3.cpp` OnGSClientDenyHelper). Both sides emptied, the round ended as a draw, and the plugin said "Nobody wins Two Towers!" and changed map. Our ReHLDS exposes API 3.10, too old for a `RH_SV_DropClient` hook (a plugin that registers it fails in plugin_init).
- server 0.5.11-vq (`patch0511/`, FROM 0.5.10-vq + amxx):
  - Anyone who drops out of a fight while alive gets a stand-in: a spare bot (bot_quota refills within a second) at the same spot, with the same health. The round end waits until the stand-in is in, and a "Game Commencing" draw is never a result.
  - `task_slay` no longer kills a bot that was seated as a stand-in after it spawned.
  - `refill_seats` keeps a bot seat's name ("Xavier takes over Rick's seat" no longer renames Rick).
  - `bot_join_after_player 0` is re-applied after game.cfg (which sets it to 1).
  - `rebind_seats` gives a seat to a bot already wearing that name first. That fixes "(1)Dan".
  - `Sides:` debug line; `csp_test_remote <mg> 1v3`.
- Teams in Alex's game were right: 3 CT vs Dean on T is a legal 1 v 3. The "suicide with world" lines are the plugin slaying spare bots.
- Verified on the isolated copy: phaTT dropped mid-fight and all 4 bots went with him. All 4 seats were back in the fight within 2 s, phaTT's stand-in killed a CT, the CTs won 90 s later, and the server returned to the board and paid the result.
- Deployed with the gate in one command: rcon status had 0 humans, peers was 0, and the live tags were 0.5.10-vq / 0.4.12. `csparty-up.sh` now carries the current tags, MAXPLAYERS=10 and the log limits (backup `csparty-up.sh.pre-ISSUE`). E2E logs are in `appdata/cs-party/logs/ISSUE-e2e/`.
- Rollback: `docker rm -f cs-party-server cs-party-relay && docker rename cs-party-server-0510old cs-party-server && docker rename cs-party-relay-0412old cs-party-relay && docker start cs-party-server cs-party-relay`.


## server 0.5.16-vq (2026-10-04 16:52 UTC): score table and tutorial no longer blink out (#3948, #3961)
- The client never restarts a HUD message that's already up (one buffer per channel, so cs16-client's de-dup always matches a re-send). With a 4 s hold, the table timed out 4 s after it first went up and stayed gone until the next 2.5 s refresh.
- Fix: the table and the minigame tutorial are held for 240 s (`HUD_HOLD`). The table is re-sent on text change, just after the hold runs out, and after each spawn (`ResetHUD`). Idle blanks the table. The tutorial is blanked when its window ends.
- `patch0516/` (FROM cs-party-server:0.5.15-vq + amxx) -> `cs-party-server:0.5.16-vq`. `csparty-up.sh` backup: `csparty-up.sh.pre-ISSUE`. Deployed with the gate in one command: 0 humans in rcon status, peers 0, live tag 0.5.15-vq.
- Live spot-check (GPU headless desktop player, 960x600): the table was in 120/120 board frames over 75 s and gone from all 11 frames after `csp_stop`. In the bhop race the table showed in every in-race frame, and the tutorial was up until 12.0 s race time and gone from 12.6 s on.
- Known: a ~0.5 s blink once every 4 minutes at the hold handoff (no free HUD channel to overlap it).
- Rollback: `docker rm -f cs-party-server && docker rename cs-party-server-0515old cs-party-server && docker start cs-party-server`, then restore `csparty-up.sh.pre-ISSUE`.

## server 0.5.16-vq-ISSUE + relay MAX_PER_IP=12 (2026-10-04 18:40 UTC): 7+ browser players kept across map changes (#3965)
- 8-client soak (`tools/dev/stability_e2e.js`: 4 seated + 4 spectators, 35 min, 4 map changes) on an isolated copy. Every browser player reaches HLDS from 127.0.0.1 (the relay). A map change reconnects them all at once, and ReHLDS refused the 6th+ still-connecting client from one IP (`Too many connect packets from 127.0.0.1 (6>5)`), dropping them to "Lost the party".
- Fix: `sv_rehlds_maxclients_from_single_ip 32` in server.cfg. Relay `MAX_PER_IP` 6 -> 12 (a party in one house shares one public IP).
- `patch0516-cfg/` (FROM cs-party-server:0.5.16-vq + server.cfg) -> `cs-party-server:0.5.16-vq-ISSUE`. `csparty-up.sh` backup: `csparty-up.sh.pre-ISSUE`. Gate: 0 humans, peers 0, live tags 0.5.16-vq / 0.4.18.
- Soak with the fix: 0 server crashes or restarts, 0 AMXX errors, ~120 MB, ~7% CPU; all 8 clients back after every map change.
- Rollback: containers `cs-party-server-0.5.16-vqold` and `cs-party-relay-0.4.18old`.

## server 0.5.17-vq (2026-10-04 20:43 UTC): pawn light is steady, no more "flashlights" (#3965)
- Reported live: flickering lighting, "everyone has flashlights on". The 0.5.15 pawn light was `EF_DIMLIGHT`. Xash3D gives your own player a real flashlight beam for it (`CL_UpdateFlashlight`) and everyone else a world light with radius `200 + rand(0..31)` re-rolled every frame.
- Stopgap 20:18 UTC: `csp_pawnlight 0` over rcon (no restart).
- Fix: `TE_ELIGHT` per seated pawn, 90 units toward the director camera, radius 200, grey 110, 0.6 s life, re-sent every 0.25 s, key `4095 - id`. It lights models only. Studio models are lit only on faces turned toward a light, and a key equal to an entity index makes the client snap the light onto that entity's origin, so a light keyed to the pawn did almost nothing (+2 vs +6).
- A/B on an isolated copy (own turn, still camera, light on/off/on): old +7 pawn brightness with added frame-to-frame change (1.9 -> 2.35); new +6, nothing added on the floor.
- `patch0517/` (FROM cs-party-server:0.5.16-vq-ISSUE + amxx) -> `cs-party-server:0.5.17-vq`. `csparty-up.sh` backup: `csparty-up.sh.pre-0517`. Gate: 0 humans, peers 0, live tag 0.5.16-vq-ISSUE. Verified: plugin running, `csp_pawnlight` 1, `sv_rehlds_maxclients_from_single_ip` 32, healthy.
- Rollback: `docker rm -f cs-party-server && docker rename cs-party-server-0.5.16-vq-ISSUEold cs-party-server && docker start cs-party-server`, then restore `csparty-up.sh.pre-0517` (or keep 0.5.17 and set `csp_pawnlight 0`).

## #3865: duck moved off Ctrl (relay 0.4.19)
- Browser client no longer binds Ctrl: boot.js writes `cstrike/csp_keys.cfg` (`unbind ctrl`, `bind c +duck`) and runs it with `+exec`, so Ctrl+W/Ctrl+R can't be hit mid-play. Duck is now C. Not verified in-engine; check `bind c` in the console if crouch fails.
- Deploy: `patch-relay19/` (FROM cs-party-relay:0.4.18, boot.js + index.html), `csparty-up.sh.pre-ISSUE`. Rollback container: `cs-party-relay-0.4.18-ISSUEold`.

## #3865: minigame how-to made visible (server 0.5.19-vq + relay 0.4.20)
- Plugin: how-to card now also for Maze, in yellow, shown from the minigame intro on the board (the changelevel wait is 6 s when a card exists), through the wait and countdown, and for 25 s of the race (was 12). Countdown ticks add a one-line tip under the banner (MG_TIP).
- Browser: the plugin echoes `CSP_HOWTO_<mg index>` before changelevel; boot.js shows the card over the loading screen (`#loading-howto`) until the client is in game again. Native clients can't show it (no HUD while loading).
- Deploy: `patch0519/`, `patch-relay20/`, watcher `deploy0519-when-empty.sh` (gate: 0 peers, 0 humans, 3 checks, rolls back on failure; status in `deploy0519.status`). Rollback containers: `cs-party-server-0.5.18-vqold`, `cs-party-relay-0.4.19-ISSUEold`; `csparty-up.sh.pre-0519`.

## #3864/#3970: hostage stop, dice, minigame variety, footsteps (server 0.5.18-vq)
- Plugin: everyone stops at the hostages, faster dice, minigame variety memory (g_mgPlayed/g_mgLast), footsteps for every turn.
- Live 2026-10-04 21:37Z via watcher `deploy0518-when-empty.sh` (gate: 0 peers, 0 humans, 3 checks; rolls back on failure). `patch0518/` = FROM 0.5.17-vq + cs_party.amxx. Rollback container `cs-party-server-0.5.17-vqold`; `csparty-up.sh.pre-0518`. Tag `v0.5.18-vq` is the exact live source (7d83323 + this change), not main.
- The first `patch0519/` build was compiled without this change and would have reverted it, so its watcher was stopped at 21:46Z. Rebuild 0.5.19 from main, which has both changes. Host-side compile: `docker run --rm -v <dir with scripting/ + cs_party.sma>:/s -w /s --entrypoint ./amxxpc cs-party-server:0.5.18-vq cs_party.sma` (scripting/ is in `build-tools/addons/amxmodx/`).

## #3865: Ctrl is duck again (relay 0.4.22)
- Alex wanted Ctrl to crouch by default, so `csp_keys.cfg` no longer unbinds Ctrl; it only adds `bind c +duck` as a spare. Ctrl+W still closes the tab in a normal window. `boot.js` now calls `navigator.keyboard.lock()` on `fullscreenchange` (Chrome/Edge capture Ctrl+W only while locked in fullscreen), and the existing `beforeunload` prompt is the fallback.
- Deploy: `patch-relay22/` (`FROM cs-party-relay:0.4.20`), watcher `deploy-relay22-when-empty.sh` (gate: 0 peers, 3 checks; status in `deploy-relay22.status`). Rollback container `cs-party-relay-0.4.20-ISSUEold`; `csparty-up.sh.pre-relay22`.
- Another run built `cs-party-relay:0.4.21` (GAMEDATA_V 0.5.20) plus `patch3924` on the host without deploying; whoever deploys that next must rebase its boot.js on this one (keep the fullscreenchange lock, `bind c +duck` only).

## #3924: map overlay shows every space's type and character portraits (server 0.5.20-vq + relay 0.4.23 + gamedata 0.5.20)
- Plugin: every space gets an icon in the board tile's colours and labels (`sprites/csp_space.spr`, frame = NT_*). The pieces are the character-select portraits (`sprites/csp_face.spr`, frame = SK_*, ringed in the character's colour). The score table tags rows with the character name. Built by `tools/build_mapicons.py <outdir> <bold.ttf>`.
- Spaces, pieces, turn ring and hostage icon sit on a plane halfway up to the overhead camera, each slid up its line of sight (`map_proj`), so roofs and wall tops can't hide them and their screen position and size don't change. The path's beams stay at the spaces: the client PVS-culls a beam box that touches no map leaf.
- Render mode `kRenderTransColor`: Xash's TransAlpha sprites write no depth, and beams are drawn after every entity, so the arrows ran over the pieces. Normal/TransAlpha/TransTexture alpha-tested sprites also get a "lightmap" sampled below them, which is black above the world.
- Map view entities sent: dust2 154, inferno 218, aztec 216, cbble 226 (cap 256).
- Isolated GPU test: `tools/dev/mapview_e2e.js` (server :27030, relay :8096, Playwright on the Quadro).
- Deploy: `patch3924/` (FROM 0.5.19-vq + amxx + the two sprites) and `patch-relay23/` (FROM 0.4.22: boot.js GAMEDATA_V 0.5.20, index.html boot.js?v=0.4.23). `gamedata.zip` = the previous one + the two sprites, rewritten in place (it's a single-file bind mount). Watcher `deploy0520-when-empty.sh`, live 2026-10-04 22:59Z. Rollback: containers `cs-party-server-0.5.19-vqold` and `cs-party-relay-0.4.22-ISSUEold`, `csparty-up.sh.pre-0520`, `gamedata.zip.pre-0520` (`cat` it over `gamedata.zip`).

## #3984: loading-screen tips and in-game HUD tips (server 0.5.23-vq + relay 0.4.25)
- One catalog: `web/public/tips.json` (gear, items, spaces, stars and hostages, bonus stars, team colours, character dice, controls per device, `/board`, `/help`). `tools/gen_tips.py` regenerates `plugin/cs_party_tips.inc` from it; run it after every edit, then recompile.
- Browser: boot.js fetches tips.json and rotates a tip every 7 s under the progress bar (`#boot-tip`), in the "Joining the party" card (`#ov-tip`, the card covers the loading screen on the first join) and on the map-change loading screen under the minigame how-to card (`#loading-tip`). Touch tips only on touch devices, keyboard tips only on desktop, controller tips only when a gamepad is connected.
- Plugin: tips share the tutorial HUD channel (CH_TUT), bottom centre, only while no how-to card is up (`tips_tick(hud_tutorial())`). Shown for 14 s with the long hold and blanked with " " (no blink, see the HUD re-send notes). Rate limit per player: 45 s between ambient tips while waiting, 8 s for moment tips (your turn opens, landing on an item/shop/armory/camper/duel/VIP/negotiator/site space). The first turn of a match always says "pick Buy gear". Text wraps at 30 (PC) / 36 (phone) characters, so tips stay under 100 characters.
- Test: `tools/dev/tips_e2e.js` (full board on the isolated stack, desktop and `PHONE=1`) and `tools/dev/tips_join.js` (boot and join cards only). 0.5.22-vq on the host is #3980's surf-map image, built before this and never live; whoever deploys it must rebuild FROM 0.5.23-vq.
- Deploy: `patch0523/` (FROM 0.5.21-vq + cs_party.amxx), `patch-relay25/` (FROM 0.4.24: boot.js, index.html, tips.json), `deploy0523.sh` (gate: 0 peers, 0 humans, live tags). Rollback: containers `cs-party-server-0.5.21-vq-ISSUEold`, `cs-party-relay-0.4.24-ISSUEold`, `csparty-up.sh.pre-0523`.
## #3980: surf map pack (server 0.5.24-vq + mappacks)
- Six generated surf courses (`maps/pool/csp_surf_{dust,aztec,snow,night,storm,space}`) join the Surf Race pool (`csp_test_remote pools` shows 7 surf maps). No plugin change: 0.5.24-vq = 0.5.23-vq + `maps/`, the six WAD slices, `gfx/env` skies and the zone .ini files (`patch0524/`, `FROM cs-party-server:0.5.23-vq` + `COPY hlds/ /hlds/`).
- Browser packs (`csp_surf_*.zip`, 0.15-0.96 MB each) copied into `appdata/cs-party/mappacks/`; the relay serves them from the existing read-only mount, no relay change.
- Verified on the isolated stack (server :27070 from the same image, relay :8098): every course raced to the finish in a browser client on desktop and phone (`tools/dev/surf_e2e.js`, screenshots on #3980), pools list complete, no `left out` lines.
- Gate: 0 humans on live, peers 0, live tag 0.5.23-vq. Rollback: container `cs-party-server-0.5.23-vqold`, `csparty-up.sh.pre-0524`.

## #3982: Maze Run map pack (server 0.5.25-vq + mappacks)
- Seven generated mazes (`maps/pool/csp_maze_{brick8,conc10,hedge,metal14,rust16,dark10,dark14}`) join the Maze Run pool (`csp_test_remote pools` shows 8 maze maps). No plugin change: 0.5.25-vq = 0.5.24-vq + `maps/` (.bsp + one-area .nav stubs), the seven WAD slices, `gfx/env` skies and the zone .ini files (`patch0525-ISSUE/`, `FROM cs-party-server:0.5.24-vq` + `COPY cstrike/ /hlds/cstrike/` + `COPY ini/ .../minigames/`). The .ini `bottime 50 100` lines wait for the #3987 plugin (ignored until then).
- Browser packs (`csp_maze_*.zip`, 0.4-1.0 MB each) copied into `appdata/cs-party/mappacks/`; served from the existing read-only mount, no relay change.
- Verified on the isolated stack (server :27082, relay :8122): every maze raced to the finish in a browser client on desktop and phone (`tools/dev/maze_e2e.js` + `tools/dev/csp_mazewalk.sma`, screenshots on #3982), pools list complete on a throwaway container from the image, no `left out` lines.
- Patch dirs and tags collide between runs (the surf pack took `patch0524/` and `0.5.24-vq` minutes after this pack had built them): suffix them with the issue and re-check `docker images` + the live tag right before deploying.
- Gate: 0 humans on live, peers 0, live tag 0.5.24-vq (`deploy0525-ISSUE.sh`, rolls back if unhealthy). Rollback: container `cs-party-server-0.5.24-vq-ISSUEold`, `csparty-up.sh.pre-0525-ISSUE`.

## #3981: Climb map pack + race time keys (server 0.5.26-vq + mappacks)
- Ten beginner kreedz maps (kreedz.com "Easy", credited in `maps/CREDITS.md`) join the Climb pool: `kz_xj_mountez`, `cobkz_minecraft`, `kz_ea_oldgraveyard`, `kzbg_ytt_pyramid`, `skitz_bean_valley`, `kz_darkmine`, `kz_kzse_towerblock`, `kz_j2s_summercliff_ez`, `kz_cliffez`, `kz_xj_ezbrickjump` (`csp_test_remote pools` shows 12 climb maps with `kz_triangles` and `csp_climb`). Built by `tools/climb_pack.py` (.bsp, WAD slices, models/sprites, nav stubs); zone .ini files from `maps/pool/`.
- Plugin: #3987's `time` / `bottime` zone keys (branch `ISSUE-race-time`, merged here). Climb maps race for 180 s and bots finish late (e.g. `bottime 240 330`), so a human can win. The maze pack's `bottime 50 100` lines start working too. This also ships #3988.
- 0.5.26-vq = 0.5.25-vq + `patch0526/hlds/` (maps, WADs, models, sprites, the inis and cs_party.amxx). Browser packs (1.2-3.5 MB each) copied into `appdata/cs-party/mappacks/`. No relay change.
- Verified on the isolated stack (server :27060, relay :8100 on relay 0.4.25): every map raced to the real stop button in a browser client on desktop and phone (`tools/dev/climb_e2e.js` + test-only `tools/dev/csp_kztest.sma`; screenshots on #3981), no `left out` lines; with `PRESS_DELAY=75`, no bot finished in the first 75 s on the new plugin.
- Gate: 0 humans on live, peers 0, live tag 0.5.25-vq (image 7a9d6485486e) (`deploy0526-ISSUE.sh`, rolls back if unhealthy). Rollback: container `cs-party-server-0.5.25-vq-ISSUEold`, `csparty-up.sh.pre-0526-ISSUE`.

## #3989: lobby Phase 1 (relay 0.4.26, 2026-10-05 02:3x UTC; Worker pending)

- `lobby/`: Cloudflare Worker `csparty-lobby` (lobby + directory Durable Objects, lobby page). See `lobby/README.md`.
- Relay 0.4.26 (`patch-relay26`, FROM 0.4.25 + relay.js/boot.js/index.html): accepts the Worker's per-lobby keys when
  `LOBBY_SECRET` (in appdata `.env`, generated on the host) and `RELAY_ID=raid1` are set; `/healthz` adds `downloads` and
  `idleSecs`. The static `PARTY_KEY` link works as before. Game page: `?lobby=` joins once on arrival and shows a link back.
- Deployed behind the gate (rcon 0 humans, peers 0, live tag 0.4.25). Rollback: `cs-party-relay-0.4.25old` (stopped) and
  `csparty-up.sh.pre-ISSUE`.
- Worker deploy needs a Cloudflare token with Workers Scripts + Durable Objects edit (agents hold DNS-only):
  `cd lobby && npm i && npx wrangler secret put LOBBY_SECRET` (value from appdata `.env`) `&& npm run deploy`.
  `POOL` in `wrangler.toml` points at https://csparty.example.com.

## #3985: case opening replaces the dice roll (server 0.5.29-vq + relay 0.4.29 + gamedata 0.5.28, 2026-10-09 ~02:05 UTC)
- "Open a case" on the turn menu (no jumping) runs a CS:GO-style reel: 20 named skin cards plus the gold "Rare Special
  Item" card that turns into the knife on landing, a smoked case window with a gold marker, rarity glow, 2-3 stacked
  reels for Knife Out / Bhop Script. Odds are still each character's die (top face = knife). Model + art:
  `tools/build_case.py` (studiomdl; see the docstring), sounds: `tools/build_case_sounds.py`.
- Phone score table is compact and dim (header, money and stars per seat, gear line only when set); the table and
  any tip stay hidden from the case opening until the result banner.
- 0.5.28-vq = 0.5.27-vq + `patch0528-ISSUE/hlds/` (cs_party.amxx, models/csp_case.mdl, sound/csp/*.wav, motd.txt);
  0.5.29-vq = 0.5.28-vq + the tip fix (`patch0529-ISSUE/`). Relay 0.4.29 = 0.4.28 + boot.js (`GAMEDATA_V` 0.5.28)
  and index.html (`boot.js?v=0.4.29`) (`patch-relay0429-ISSUE/`). gamedata.zip = the live zip + csp_case.mdl and the
  five sounds (`gamedata.zip.0528`, written with `cat >`; backup `gamedata.zip.pre-0528`).
- Verified on the local harness (desktop + phone, headless swiftshader) and on live with a GPU phone client
  (`appdata/cs-party/spot3985/spot.js`: skips the first-visit primer, opens one case, screenshots).
- Gate each time: rcon 0 humans, peers 0, expected live tags. Rollback: containers `cs-party-server-0.5.27-vqold`,
  `cs-party-server-0.5.28-vqold`, `cs-party-relay-0.4.28old`; `csparty-up.sh.pre-0528-ISSUE`, `.pre-0529-ISSUE`.

## #4121: touch menu buttons (server 0.5.30-vq + relay 0.4.30, 2026-10-11 ~00:11 UTC)
Server 0.5.30-vq = 0.5.29-vq + plugin change (CSP_NAV echoes + `csp_nav` command for touch players). Relay 0.4.30 = 0.4.29 +
index.html/boot.js (option pad; `boot.js?v=0.4.30`), which also ships PHA-4120's layout/text changes. Patch dir
`patch0530-pha4121/`; rollback containers `cs-party-server-0.5.29-vqold`, `cs-party-relay-0.4.29old`, `csparty-up.sh.pre-0530-pha4121`.
E2E: `tools/dev/touchmenu_e2e.js` (isolated stack; `DESKTOP=1` for the keyboard regression).

## #4154: lobby Phase 2, a game server per lobby (server 0.5.33-vq + relay 0.4.34 + pool-agent, 2026-10-11 ~04:19 UTC)

- **New container `cs-party-agent`** (`csparty-up.sh agent`): the relay image running `node pool-agent.js`. It holds the
  Docker socket and listens on 127.0.0.1:8097 only. It connects out to the lobby Worker (`LOBBY_WS` in `.env`) and starts
  one `csp-lobby-<CODE>` container per lobby party from `$SERVER_IMAGE`. Each gets a UDP port from 27100 on 127.0.0.1,
  a read-only root, caps dropped, 1.5 CPUs / 1 GB, and network `csp-lobbies` (no inter-container traffic).
  `MAX_LOBBIES=12`. `curl -s 127.0.0.1:8097/status` shows what runs, per-lobby CPU, upload, and the plugin's recent
  `[CSPEV]` events.
- **Relay 0.4.34** (`patch-relay34-pha4154`, FROM 0.4.33 + relay.js, pool-agent.js, boot.js, index.html): with
  `POOL_AGENT` it routes lobby keys signed for `raid1.pool` to that lobby's container (4004 once it is gone). Voice rooms
  are per lobby. `/healthz` adds `game` (this relay's own server only; the Worker's static pool reads it), `lobbyServers`,
  and byte counters. `peers` still counts everyone: the deploy gate covers lobby players too.
- **Server 0.5.33-vq** (`patch0533-pha4154`, FROM 0.5.32-vq + amxx): seats owned by `setinfo _csp_pid` (the game page's
  `?pid=`), `csp_seat_grace` 90 s (was a fixed 60), `[CSPEV]` event lines on the console, `csp_one_match` (lobby servers
  only, set by the agent over rcon), and match state moved to `data/csp_state/`. The friends' server behaves as before
  (no pid there: seats by name).
- **Deploy gate now:** a relay restart drops lobby players as well (they are in `peers`), and a server restart doesn't
  touch them. Restarting the agent is safe at any time: containers keep running and the relay keeps its last routes.
  Before a relay deploy, drain `raid1` in `/admin` (or run the agent with `DRAIN=1`) and wait for "safe to deploy".
  Lobby containers pick up a new `$SERVER_IMAGE` only for lobbies started after `csparty-up.sh agent`.
- **Rollback:** containers `cs-party-server-0.5.32-vq-pha4154old` and `cs-party-relay-0.4.33-pha4154old` (stopped),
  `csparty-up.sh.pre-4154`, `.env.pre-4154`. `docker rm -f cs-party-agent`, remove `POOL_AGENT` from the relay, and the
  lobby Worker falls back to the static pool on its own.
- **Worker** version 0537af88 (main + this branch), deployed without the Analytics Engine binding until #4157.
- Tests: `lobby/test/pool_test.mjs` 43/43 (fake agent), `lobby_test` 40/40, `admin_test` 60/60, and on the isolated RAID
  stack `tools/dev/pool_e2e.js` 20/20 with two GPU browsers (same-name seats, drop/rejoin in reverse order, back to the
  lobby after the match, rematch onto a fresh server, host end). Costs and the ceiling: `docs/lobby-design.md` section 13.

## #3985 follow-up: the rolled number on the case reveal (server 0.5.34-vq + gamedata 0.5.34, 2026-10-11 ~13:19 UTC)
- A gold coin with the number lands on the winning card's corner (csp_case.mdl bodies 8-17 = 0-9, built by
  `tools/build_case.py`), and each pull line under the reel leads with it (`+6  Butterfly Knife | Doppler`).
- 0.5.34-vq = 0.5.33-vq + `patch0534-pha3985/` (cs_party.amxx, models/csp_case.mdl). gamedata.zip = the live zip with the
  new csp_case.mdl (+28 KB). The agent was recreated too, so new lobbies start from 0.5.34-vq. Relay unchanged (0.4.34).
- Script `deploy0534-pha3985.sh` gates on peers 0, 0 humans, 0 running lobbies and live 0.5.33-vq.
- Rollback: container `cs-party-server-0.5.33-vq-pha3985old`, `csparty-up.sh.pre-0534-pha3985`, `gamedata.zip.pre-0534`
  (`cat gamedata.zip.pre-0534 > gamedata.zip`), then `./csparty-up.sh agent`.
- The playwright image used by `spot3985/` was pruned on the host; the live check ran through browserless instead. Browserless
  hangs network requests made from blob workers, so the check routes boot.js to a copy that inlines fflate (test only).

## Minigame intro cards + results block (server 0.5.35-vq + relay 0.4.35, 2026-10-11 ~21:50 UTC)
- Every minigame intro shows one template (Goal / Controls / Scoring) and every result shows the winner plus your placement
  and money change. Phones get HTML cards from the page (`CSP_CARD_<mg>_<fmt>`, `CSP_RES|...` echo cues); other clients get HUD text.
- 0.5.35-vq = 0.5.34-vq + `patch0535-pha4095/` (cs_party.amxx). Relay 0.4.35 = 0.4.34 + `patch-relay35-pha4095/`
  (boot.js, index.html). Plugin and relay ship together: the plugin hides the HUD how-to on phones and relies on the page card.
  The agent was recreated so new lobbies start from 0.5.35-vq.
- Gate checked in the same command: peers 0, 0 humans in rcon status, 0 running lobbies, live 0.5.34-vq / 0.4.34.
- Rollback: containers `cs-party-{server,relay,agent}-pha4095old`, `csparty-up.sh.pre-0535-pha4095`, then `./csparty-up.sh all`.
- Pre-deploy check on the isolated test stack (:27084 / :8184) with a phone and a desktop GPU client: Nades Only intro card
  and results card on the phone, HUD how-to and `WINNER +$1500 (you have $2300)` line on the desktop.

## Caching (PHA-4234)
- `web/hash_assets.js` runs in the relay Dockerfile and renames `xash.wasm`, `xash.js`, `fflate.js`, `boot.js`, every `*.so` and `*.pk3` to `<name>.<sha256[:10]>.<ext>`. It writes `assets.json` and inlines the same map into `index.html` as `window.__ASSETS`; `boot.js` resolves every engine file through it (`ASSET()`), including the unzip worker's `fflate.js`. Dev trees stay unhashed.
- The relay sends `public, max-age=31536000, immutable` for hashed names, `no-cache` + ETag for everything else (HTML, manifest, `assets.json`, art, audio), and `private, no-cache` + ETag for `gamedata.zip` and `mappacks/` (key-gated, never on a shared cache). ETag matching is weak-tolerant: Cloudflare rewrites a compressed response's ETag to `W/"..."`, and a strict compare used to re-download every compressed file on every revisit.
- `gamedata.zip` keeps its name: the page stores it in Cache Storage keyed by ETag (one HEAD per visit also checks the party key) and asks the browser for persistent storage so it is not evicted.
- No service worker: immutable HTTP caching plus Cache Storage covers repeat visits, and a worker would add an update path to get wrong.
- After deploy check: `curl -sI https://csparty.example.com/xash.<hash>.wasm` shows the immutable header (Cloudflare's Browser Cache TTL only raises shorter lifetimes, it does not cut a year).

## #3865 game night 10/18 feedback (server 0.5.36-vq + relay 0.4.37 + agent, 2026-10-19 ~05:40 UTC)
- **More shooting.** Eight new gun minigames: Deathmatch and Gun Game (75 s, respawn 1.5 s on a board space ~700
  units from the nearest enemy; DM gives a new gun per life, Gun Game a rung per kill and a knife kill wins), Rifle
  Round, Shotgun Showdown, SMG Spray, AWP Only, Dual Elites, Machine Guns. Pistol, Deagle and Scoutzknivez play in
  every format now. `csp_force_mg` indexes: 13 DM, 14 Rifles, 15 Shotguns, 16 SMG, 17 Gun Game, 18 AWP, 19 Elites, 20 M249.
- **No repeats.** `pick_minigame` plays each minigame once per party; the least-played one comes back only when every
  one that fits the format has played. Weights: gun rounds 6, own-map fights 4, races 2, knife/nades/hide and seek 1.
  Simulated over 4000 parties: repeats 8.0 -> 0.3 per party, knife+nades+HNS 30% -> 11%, gun rounds 57% -> 75%.
  The 10/18 match had Knife x3, Hide and Seek x3, Pistol x3, Nades x2 in 16.
- **Board camera** (tunnels, under/over things). Placements are traced from the pawn's head (not the look point down
  the path), held 0.8 s, with a low fifth placement for tunnels, a spring arm (in at once, out slowly) and eased
  height. The wall clamp hard-snaps only when the camera is inside solid or sky; just hidden, it pulls in over ~0.1 s.
  A shot more than 700 units away is a cut. Bot A/B on dust2 (`csp_camlog 1`, ~5 min of board each): worst one-frame
  move p90/p99 362/1747 -> 38/108 units, turn p99 179 -> 93 degrees, seconds with a >60-unit jump 18% -> 8%.
- Relay 0.4.37 = 0.4.36 + boot.js (phone cards for the new minigames), swapped into the already-hashed public dir by
  `web/swap_boot.js` (re-running hash_assets.js on a hashed dir throws). It includes PHA-4234 (c8af7e5), which was live
  as 0.4.36 but not on main.
- `deploy0536-pha3865.sh` gates on peers 0, 0 humans, 0 lobbies, live 0.5.35-vq / 0.4.36. The `cs-party-server:0.5.35-vq`
  tag had gone missing from the host (image 368e280ee108 was only tagged `test4095c`, so `csparty-up.sh` and new lobbies
  would have failed); re-tagged before the deploy.
- Rollback: containers `cs-party-{server,relay,agent}-pha3865old` (stopped), `csparty-up.sh.pre-pha3865`, then
  `./csparty-up.sh all`.

## #4365 board stingers (server 0.5.37-vq, 2026-10-19 ~05:58 UTC)
- **Less dead air on the board.** Every buy, item use and most board moments now play a short stock CS/HL sound to
  everyone (`sfx()`; the shared camera means a sound on the pawn can be out of earshot). `csp_sfx 0` mutes them.
  - Gear buys: the weapon's own bolt/slide/pump (`GEAR_SND`); kevlar/helmet `items/tr_kevlar`, nades `weapons/pinpull`,
    kit `items/gunpickup2`. Black Market buys and Armory grabs: `items/gunpickup2`; sold for cash: `items/9mmclip2`.
  - Item use (`ITEM_SND`): Knife Out knife deploy, Bhop jump, Rigged Crate C4 click, Fake Call "Enemy spotted" radio,
    Smoke pop, C4 plant, Rotate whoosh (knife slash), Intel night-vision on.
  - `?` spaces: Deagle deploy / knife deploy / cash, flashbang, round bonus ammo pickup, team kill `friend_died`, bhop
    jump, admin slap whoosh, hostages moved (a random `hostage/hos1-5`), weapon drop.
  - Camper verdict a beat after the AWP shot (headshot, weapon drop, ricochet, smoke block); C4 fizzling in smoke;
    duel called (M3 pump); VIP reel result and Negotiator star (bell); Negotiator cash; turn start (`events/tutor_msg`).
  - Menus, to the player only: cursor move / pick / "Can't buy that" (`common/wpn_moveselect|select|denyselect`).
    The old buyer-only `gunpickup1` on gear buys is gone (the buy sound now goes to everyone).
- All of them are precached (~45 more sounds), so a browser client without one downloads it on join. Test server
  `cs-party-test4365` (port 27046): boots with no precache overflow, 10 min of an all-bot match at `csp_speed 0.25`
  (35 buys, Fake Call, Rigged Crate, C4, Negotiator, several minigames) with 0 run time errors. Not heard in a browser yet.
- `deploy0537-pha4365.sh` gates on peers 0, 0 humans, 0 lobbies, live 0.5.36-vq; swaps server + agent (relay untouched).
  Its agent line prints only `IMAGE=` (the 0536 script's `grep "agent\|^IMAGE="` also printed `LOBBY_SECRET`).
- Rollback: containers `cs-party-{server,agent}-pha4365old` (stopped), `csparty-up.sh.pre-pha4365`, then
  `./csparty-up.sh server && ./csparty-up.sh agent`, or keep 0.5.37 and set `csp_sfx 0`.

## #4367 asset polish (server 0.5.38-vq + gamedata + hedge mappack + lobby, 2026-10-23 ~14:55 UTC)
- Contact sheet of every custom asset shot in engine (GPU Playwright on the Quadro, test stack server :27067 / relay :8167),
  10 weakest ranked and fixed, before/after re-shot on the same stack. Sheets are on the issue.
- **Lobby** (`lobby/wrangler.toml`): `[build] command = "npm run art"`. The live lobby was deployed with a bare
  `wrangler deploy`, so `public/art/` (gitignored) never shipped: logo, portraits and favicon all 404. Any deploy now copies them.
- **Map overlay** (`tools/build_mapicons.py`, `csp_space.spr` 11 -> 13 frames): frame 11 a gold-star hostage marker and
  frame 12 a whose-turn ring tinted per character replace CS's `ihostage.spr` / `iplayer.spr` (a red "C" and an "H").
  SHOP/ARMOR draw as BUY/KEV on the map (four letters shrank to unreadable). The builder had a latent `+ (255)` tuple bug and
  could not run; fixed. `csp_face.spr` rebuilds byte-identical.
- **Board tiles** (`tools/build_tiles.py`): drawn at 4x and scaled down (no more jagged rim/labels), labels outlined.
- **HUD** (plugin): a legend row ("* stars  W minigames won") over the seat rows; a bonus-star tie of three or more reads
  "4 tied at 800" instead of listing every player across two lines.
- **Race maps** (`tools/gen_minigame_maps.py`): bhop/climb platform tops and the surf start/mid ledges are `CSTRIKE_ME4METL`
  (hazard stripes stay on the sides and finish pads); `csp_maze_hedge` walls at texture scale 0.5 (the 192x128 shrub was a
  smear; hedge pack 0.93 -> 1.0 MB, lightmaps scale with it). `Brush`/`box` take a texture `scale`. `csp_maze` rebuilds
  byte-identical with the same SDHLT, so the toolchain matches.
- Deploy needs: server image with `cs_party.amxx`, `models/csp_tile.mdl`, `sprites/csp_space.spr`, `maps/csp_{bhop,climb,surf}.{bsp,nav}`
  and the hedge server files; `gamedata.zip` with the same five files replaced; `mappacks/csp_maze_hedge.zip`; lobby `npm run deploy`.
  The new `csp_space.spr` must ship with the plugin (frames 11/12). Gate as usual (peers 0, 0 humans, 0 lobbies).
- Deployed after Brandon's OK: `deploy0538-pha4367.sh` (gates: peers 0, 0 humans, 0 lobbies, live 0.5.37-vq, live
  gamedata.zip md5 unchanged) swapped server + agent to 0.5.38-vq, rewrote `gamedata.zip` in place from `gamedata.zip.0538`
  and replaced `mappacks/csp_maze_hedge.zip`. Relay container untouched. Rollback: containers `cs-party-{server,agent}-pha4367old`
  (stopped), `csparty-up.sh.pre-pha4367`, `gamedata.zip.pre-0538` (`cat` it back over gamedata.zip), `csp_maze_hedge.zip.pre-0538`.
- **Lobby Worker account:** the live lobby (`csparty-lobby.brandon-444.workers.dev`) is on the Brandon@phatt.tech account
  (`CLOUDFLARE_PHATT_TECH`, account d444596c...). `CLOUDFLARE_TOKEN_WORKERS` is the PHATT MEDIA CLUB account, which holds a
  dormant copy (`csparty-lobby.phatt-media-club.workers.dev`, last real deploy 10-12): a deploy with that token lands there.
  Set `CLOUDFLARE_ACCOUNT_ID=d444596cbb456a629e7d40071e47eb23` explicitly. That account has no Analytics Engine, so
  `wrangler deploy` fails on the `EVENTS` binding; the live Worker runs without it (`env.EVENTS?.` is guarded). Deploy with a
  copy of wrangler.toml minus the `[[analytics_engine_datasets]]` block (`-c`). Live version 91d4f72d; rollback `b1451599`.

## #4335 Arcade dock on the lobby and game pages (relay 0.4.39 + lobby Worker, 2026-10-23 ~17:35 UTC)
- The PHATT Arcade dock (party + chat, hub `https://clubhouse.phatt.vip`, `wss://clubhouse.phatt.vip/party`) on both pages:
  `party/phatt-party.js` plus its script tag, `lobby.js?v=6` (arrival protocol), and `boot.js` (party pill, mid-match guard).
- **Lobby Worker** (main 7af4f48): deployed as in #4367 (`CLOUDFLARE_PHATT_TECH`, account d444596c..., `-c` copy of
  wrangler.toml minus `[[analytics_engine_datasets]]`). Version `20c386ab`; rollback `npx wrangler rollback 91d4f72d-2bcb-42a6-9b92-897f2865edde`.
- **Relay 0.4.39** (`patch-relay39-pha4335/`, FROM 0.4.38 = 0.4.37 + PHA-4382's pool-agent.js): copies `party/phatt-party.js`,
  swaps boot.js (`swap_boot.js`), and `party_tag.mjs` puts the script tag before the engine scripts in the hashed index.html.
  `deploy0439-pha4335.sh` gates on peers 0, 0 lobbies, live relay 0.4.37, and swaps only the relay (server and agent untouched).
- Rollback: `docker rm -f cs-party-relay && docker rename cs-party-relay-pha4335old cs-party-relay && docker start cs-party-relay`,
  then restore `csparty-up.sh.pre-pha4335` (RELAY_IMAGE 0.4.38).
- The public lobby list is the Worker's (`https://csparty-lobby.brandon-444.workers.dev/api/public`); the relay at
  csparty.phatt.vip has no `/api/*` and its page ignores `?code=`.

## PHA-3990: lobby pool-agent revived on live (agent/relay 0.4.40, 2026-11-07)
- **Found:** the live pool-agent had been refused with 401 by the lobby Worker since 2026-10-23 (Worker `LOBBY_SECRET` no longer
  matched the RAID `.env`), so `/api/capacity` showed `hosts: []` and every lobby fell back to the static pool. Also missing: the
  `cs-party-server:0.5.38-vq` tag (live server ran it as `test4367`) and the `csp-lobbies` network (agent only made it at boot).
- **Fixed on live:** `LOBBY_SECRET` re-put on the Worker (Brandon@phatt.tech account), image re-tagged, agent restarted.
- **0.4.40** (`patch-relay40-pha3990/`, FROM 0.4.39 + `web/pool-agent.js` 0.1.2): `ensureNetwork()` before every lobby start. The
  repo's `pool-agent.js` had been behind live (PHA-4382's docker-proxy `DOCKER_HOST` support was never committed); this commit syncs it.
  `deploy0440-pha3990.sh` gates on peers 0, 0 running lobbies, live relay 0.4.39; swaps relay + agent (server untouched). Rollback:
  containers `cs-party-relay-pha3990old` / `cs-party-agent-pha3990old`, `csparty-up.sh.pre-pha3990`.
- **Worker account:** `CLOUDFLARE_PHATT_TECH` (+ `CLOUDFLARE_ACCOUNT_ID=d444596cbb456a629e7d40071e47eb23`) is the account that owns
  `csparty-lobby`. `CLOUDFLARE_TOKEN_WORKERS` / `_PHATT_VIP` are PHATT MEDIA CLUB, which holds a stray undeployed `csparty-lobby` (PHA-4367).
- **ADMIN_TOKEN** set on the live Worker; the value is in the RAID `appdata/cs-party/.env` (mode 600). `/api/admin/*` is 401 without it.
- **Alert gap:** nothing fires when `/api/capacity` shows `hosts: []`; add a check.
- **pool_live.js on the RAID:** the playwright image was pruned (re-pulled `mcr.microsoft.com/playwright:v1.55.0-noble`); `--device /dev/dri`
  + `--use-angle=gl-egl` crashes the browser at newPage, so use SwiftShader (`--use-angle=swiftshader --enable-unsafe-swiftshader`).

## PHA-3991: lobby Worker on the free plan, Analytics Engine dropped (2026-11-08 ~05:05 UTC)
- main 7d4816f: no `EVENTS` binding in `lobby/wrangler.toml`, so a plain `npm run deploy` works on the free account; the `-c` copy
  from #4367/#4335 is no longer needed. Events live in the Directory DO's SQLite rollups; the AE SQL panel on `/admin` stays hidden.
- Deployed with `CLOUDFLARE_API_TOKEN=$CLOUDFLARE_PHATT_TECH CLOUDFLARE_ACCOUNT_ID=d444596cbb456a629e7d40071e47eb23 npm run deploy`,
  gate checked in the same command: peers 0, 0 running lobbies, 0 humans (rcon), `/api/public` empty. Only `/admin/index.html` and
  `/admin/admin.js` changed. Version `ccc8d4a3-ee3d-4baf-8c15-bd370f79c09e`; rollback `npx wrangler rollback bdd72d88-94ac-4575-8fc3-b106b702bcef`.
- Admin screenshots: `appdata/cs-party/shots-3991/shot.js` in the RAID playwright image (SwiftShader), node_modules from
  `test4367/work`, token read from the mounted `.env`; `/api/admin/action` is blocked in the script so it never changes anything.

## PHA-3992: lobby public hardening (Phase 4, 2026-11-08 ~06:04 UTC)
- main fbfca35. Per-IP limits (30 code lookups / 20 lobby joins a minute, `[[ratelimits]]` `LOOKUP_LIMIT` / `JOIN_LIMIT`: accepted on
  the free plan), the name / party-name filter (`obscenity`), queue wait timer + "N parties waiting" on the home screen, abuse-panel
  labels, privacy note. Turnstile code is in but **off** until `TURNSTILE_SITEKEY` (var) and `TURNSTILE_SECRET` (secret) are set.
- Gate in the same command: relay peers 0, 0 lobby servers and 0 queued, `/api/public` empty; just before, rcon status showed 4 bots and
  0 humans and `/api/admin/live` 0 lobbies. Deployed with `CLOUDFLARE_API_TOKEN=$CLOUDFLARE_PHATT_TECH CLOUDFLARE_ACCOUNT_ID=d444596c... npx wrangler deploy`.
  Version `6f4d388d-7753-4d5c-a8cd-80e0b529b8f9`; rollback `npx wrangler rollback ccc8d4a3-ee3d-4baf-8c15-bd370f79c09e`.
- Live check: obscene party name dropped, "b1tch" became "Player" with the page told why; lookups got 429 after the binding caught up
  (eventually consistent: about 50 got through across two runs, then 109 of the next 120 were refused). Abuse panel showed all three.
- Turnstile widget: the agents' Cloudflare tokens only read Turnstile. Once a widget exists for
  `csparty-lobby.brandon-444.workers.dev`: put its site key in `wrangler.toml` `[vars]` `TURNSTILE_SITEKEY`,
  `npx wrangler secret put TURNSTILE_SECRET`, deploy through the same gate.
- Browser pass on the RAID (playwright image, `appdata/cs-party/test3992/`): `lobby/test/harden_shots.cjs` against `wrangler dev`
  with the Turnstile test keys.

## Podium ending (server 0.5.39-vq, 2026-11-08 ~15:46 UTC)
- main 01b3534 (#5). The winner banner now cuts to a 1-2-3 podium on the board map with the pawns dancing to the theme;
  on "...in the hole!" (70.09 s into `cs-party-theme.mp3`) 1st place gets a Deagle with 3 rounds. Plugin only: no client
  files, gamedata.zip and the relay unchanged. Cvars `csp_podium 1` (0 = the old results shot), `csp_podium_laststand 0`.
- Theme measured with librosa / demucs / faster-whisper: 177.75 BPM, first beat 0.218 s, bars from 0.893 s, drops 36.0 s
  and 80.55 s, "Fire" 67.9-69.0 s, "hole!" 69.98-70.5 s, outro vocal 99.7-102.5 s, song 109.2 s. The podium scene runs
  POD_SONG + 2 s = ~111 s of real time, whatever `csp_speed` says.
- `patch0539-pha5011/` (FROM 0.5.38-vq + cs_party.amxx, md5 d54b275f, source md5 0601f544 = main) -> `cs-party-server:0.5.39-vq`.
  `deploy0539-pha5011.sh` gated in the same run on relay peers 0, 0 humans in rcon status, 0 running lobbies, live 0.5.38-vq;
  swapped server + agent (new lobby servers start from 0.5.39-vq), relay untouched.
- Verified on an isolated stack (server 27051, relay 8151, GPU browser player): a real 1-turn match reached the podium (bot
  winner held the Deagle, 0 shots); human winner 3 shots / 3 kills from the client; last stand; all four boards place a
  podium; a lobby-spec container (read-only root, tmpfs, caps dropped, `csp_one_match 1`) ran it too. Not run: a native
  Steam client. Test files: `appdata/cs-party/test5011/`.
- Rollback: `docker rm -f cs-party-server cs-party-agent; for c in server agent; do docker rename cs-party-$c-pha5011old cs-party-$c; docker start cs-party-$c; done`,
  then `cp csparty-up.sh.pre-pha5011 csparty-up.sh`. Without a redeploy: `rc.sh "csp_podium 0"` (until the next restart).

## PHA-4091: PHATT ID results (server 0.5.40-vq, relay/agent 0.4.41, 2026-11-13)

- `cs-party-server:0.5.40-vq` = 0.5.39-vq + `cs_party.amxx` from main (per-seat `seat_result` CSPEV lines). `cs-party-relay:0.4.41` = 0.4.40 + main
  `web/pool-agent.js` (forwards `seat_result` to the lobby; never into analytics). `relay.js` unchanged. Build context `/srv/cs-party/build/pha4091/`.
- Lobby is the `csparty-lobby` Worker at `https://party.phatt.vip/` (same-site with the hub). Members' results go signed (`CSPARTY_RESULT_KEY`) to
  `POST https://clubhouse.phatt.vip/api/results/csparty`; guests' results are dropped in the lobby.
- Rollback: `/srv/compose.yml.bak-pha4091-0540` + `docker compose up -d`.
- Live check 2026-11-13: member + guest in one match (lobby VZFDH), `csp_finish 0`; lobby `/healthz` `sent:1 dropped:0`; the member's `/u/<name>`
  showed 1 played, 1 win; the guest produced nothing.

## PHA-5163: PHATT ID hats (server 0.5.42-vq, agent 0.4.44, lobby Worker, 2026-11-14)

- A member's equipped trinket floats over their pawn: `TE_PLAYERATTACHMENT` with a 48-unit sprite (`sprites/csp/hat_*.spr`,
  `tools/build_hats.py` from the arcade's trinket icons), the way CS shows its radio icon. Guests and bots wear nothing.
- Flow: lobby Worker, on the agent's `started` -> `{t: "looks", code, members: [{pid, aid}]}` (member seats only) -> agent
  `web/looks.js` asks the arcade (`POST https://arcade.phatt.vip/api/render`, signed as the **csparty** surface) -> rcon
  `csp_look <pid> hat <sprite>`, re-sent until the plugin answers (a fresh lobby server drops some rcon right after ready).
  The plugin re-sends hats every 30 s, so a client still loading when a hat went out gets it.
- New key: the `csparty` entry of the arcade's `SURFACE_SECRETS` (`/srv/arcade/arcade.env`) and the same value in
  `/srv/games/env/cs-party-agent.env` (agent only; `ARCADE_URL`, `ARCADE_KID=k1`, `ARCADE_SECRET`). The game server
  containers never see it. The Worker has no arcade key (its results still go through the hub).
- Images: `cs-party-server:0.5.42-vq` = 0.5.40-vq + amxx + `sprites/csp/` (build `/srv/cs-party/build/pha5163/`);
  `cs-party-relay:0.4.44` = 0.4.41 + `pool-agent.js` + `looks.js`, **agent only** (the relay container stays 0.4.41).
  Lobby Worker (PHATT MEDIA CLUB account, `CLOUDFLARE_TOKEN_WORKERS`) version `5a161ea9`.
- `gamedata.zip` unchanged on purpose: the sprites (4 x 3 KB) download over the game channel; rewriting the zip would
  make every returning browser fetch 55 MB again. `web/gamedata.manifest` lists them for the next full repack.
- Live check (2026-11-14 ~22:19 UTC, lobby P9ZHB): member `pha4091-livetest` (hat equipped) + guest; agent log
  `looks: 1 of 1 confirmed (hat)`; the guest's screen shows the Benny hat over the member's pawn and none over its own.
- Rollback: `/srv/compose.yml.bak-pha5163-20261114T213933Z` (all PHA-5163 tags) + `docker compose up -d --no-deps
  cs-party-server cs-party-agent`; Worker `npx wrangler rollback 7f8abe33-4ff4-4f35-9d99-0c90d64fdb55` (token above).
  Stale looks are harmless: without the Worker message nothing is sent.

## PHA-4096: map legend + map view stops flashing (server 0.5.43-vq, relay 0.4.45, 2026-12-13)

- `cs-party-server:0.5.43-vq` = 0.5.42-vq + `cs_party.amxx` (branch `pha-4096-legend`) + `sprites/csp/map_backdrop.spr`
  (`tools/build_backdrop.py`). The plugin echoes `CSP_MAPVIEW_0/1` for the page's legend, lays a dark backdrop under the
  board while the map is up and no longer pulses the whose-turn ring. The agent's `IMAGE` is 0.5.43-vq too, so lobby
  servers get it. Build context `/srv/cs-party/build/pha4096/`.
- Why the map flashed: the overhead camera is outside the world, so the screen past the board's edges sees no surface and
  nothing was drawn there. The engine doesn't clear between frames (`gl_clear 0`), so those pixels kept old frames of the
  street view; on phones (`r_scene_scale` renders into a buffer nobody clears) and in browsers that rotate buffers they
  flickered. `+gl_clear 1` on the page does not reach the phone path; the backdrop covers every client. Drawn solid
  (`kRenderNormal`) the phone renderer skipped it for a frame every ~10 s, so it is `kRenderTransColor` like the spaces.
- `cs-party-relay:0.4.45` = 0.4.41 + the legend only: `boot.3e459deb20.js` (the live `boot.2a4843ef89.js` + one line),
  `index.html` (legend CSS and `#maplegend`, script tag and `__ASSETS` renamed) and `assets.json`. Main's undeployed web
  copy changes stay out. The agent stays 0.4.44.
- The sprite downloads over the game channel (95 bytes compressed); `gamedata.zip` unchanged, `web/gamedata.manifest`
  lists it for the next repack.
- Verified: isolated RAID stack (GPU browser), phone profile 30 s / 836 frames and desktop 15 s / 333 frames with no
  frame-to-frame change, legend 2/2 at 1280x720 and 780x360; live, a GPU browser on csparty.phatt.vip downloaded the
  sprite, saw the backdrop and the legend show and hide, 61 frames steady over 10 s (bot match started and stopped over
  rcon, `csp_turn_timeout` restored to 45).
- Lobby Worker: deployed from main later the same day (next section).
- Rollback: `/srv/compose.yml.bak-pha4096-20261213T065635Z` + `docker compose up -d --no-deps cs-party-server cs-party-relay cs-party-agent`.

## PHA-4096: lobby Worker from main (5th-joiner line + PHA-5028 dailies code, 2026-12-13 ~12:10 UTC)

- Brandon picked "deploy main as is". Worker `csparty-lobby` on the **PHATT MEDIA CLUB** account (`CLOUDFLARE_TOKEN_WORKERS`,
  `CLOUDFLARE_ACCOUNT_ID=01f8165b676b58b89e999907457e310e`; it serves `party.phatt.vip`). The Brandon@phatt.tech copy is stale.
  Deployed from a clean worktree of main 9a4d516 with plain `npx wrangler deploy`, gate in the same command: relay peers 0,
  0 lobby servers and 0 queued (`/api/capacity`), `/api/public` empty. Only `lobby.js` changed among the static files.
  Version `589f4882-9c3a-404d-91dd-9e554a58eac8`; rollback `npx wrangler rollback 29ef3f26-153e-40c3-a182-a5f7787925ea` (same token).
- Changes: a 5th joiner reads "All 4 seats are taken, so you're watching this one." (`lobby/public/lobby.js`); `src/arcade.js`
  carries PHA-5028's `daily_complete` lines (`finish_match`, `win_minigame`). **The dailies are dormant on live**: they go out only
  with the arcade service on (`ARCADE_URL` var + `ARCADE_KID` / `ARCADE_SECRET` secrets), and this Worker has only the hub
  (`PHATT_HUB` + `CSPARTY_RESULT_KEY`). `/healthz` `arcade.on` is true from the hub alone.
- E2E before deploy (`wrangler dev`): `lobby_test` all pass; `member_test` 16/16 incl. both dailies reaching a fake arcade (the
  test needed `--local-upstream`, see its header, and the `name` claim of phatt-id-verify); `spectator_e2e.cjs` 10/10 (five
  browsers, the 5th told why, gets a seat when one frees). After deploy: `spectator_e2e.cjs` against `https://party.phatt.vip`
  10/10, run in `mcr.microsoft.com/playwright:v1.57.0-noble` on the RAID (`--network host`, `npm i playwright-core@1.57.0`);
  the RAID browserless (`:3000`, 5 sessions) was full with other agents' sessions.
- First visit on live makes a silent PHATT ID round trip (hub and back) that reloads the page; anything typed in the first
  second or two is lost. The e2e waits it out.


## PHA-4096: CS Party daily XP on (lobby Worker, 2026-12-13 ~12:28 UTC)

- Brandon: "Test it full E2e, then we can get it live." Worker `csparty-lobby` (PHATT MEDIA CLUB, `CLOUDFLARE_TOKEN_WORKERS`) now has
  `ARCADE_URL=https://arcade.phatt.vip` (wrangler.toml var) and the secrets `ARCADE_KID=k1` / `ARCADE_SECRET` (piped from
  `/srv/games/env/cs-party-agent.env`, never printed; its hash matches the `csparty.k1` entry of the arcade's `SURFACE_SECRETS`).
  Members' seats now go to the hub first and then to the arcade: `match_end`, `turn_timeout`, `daily_complete` (`finish_match` 150,
  `win_minigame` 100).
- The 2026-11-18 "dailies deployed" note in the arcade repo (docs/ARCADE-SYSTEMS.md) went to the stale Brandon@phatt.tech copy, which
  doesn't serve party.phatt.vip. Before today the live arcade had **0** csparty events and 0 csparty ledger rows.
- Double counting, checked: match XP is only the hub's Clubhouse `result` (the lobby sends `match_end`, never `result`); the hub skips
  CS Party dailies (`server/progress.js` `dailies`), so only the lobby sends them; daily ids are per member and UTC day, and the arcade's
  ledger ref is per member-local day, so a second match the same day pays nothing; the agent tails game logs from "now" after a restart,
  so a seat_result is never re-sent.
- E2E before going live: `lobby/test/arcade_e2e.mjs` (header has the commands), `wrangler dev` against the **live arcade image** with its
  own empty Postgres on the RAID, hub stand-in forwarding as the hub does: 25/25. Two members and a guest, two matches. A finishes and wins
  3 minigames (dailies 150 + 100, four achievements); B times out 6 of 10 turns (no daily, Slow Poke); the guest leaves no trace. Exactly
  one Clubhouse result per member per match, no csparty `result`. Replaying match 1's 11 lines verbatim: 11 duplicates and XP unchanged.
  A same-day second match pays A no daily, only the hub's match XP. The test stack was removed afterwards.
- Deployed from main 051ece2 with the gate in the same script (relay peers 0, 0 lobby servers, capacity running 0 / queued 0, /api/public
  empty). Version `dc32ed43-2977-4cf5-84f6-ddc62afff14e`. Live checks: `wrangler versions view` lists the three bindings; a signed probe
  with the same key from the agent container got `200 rejected unknown_member` (signature, kid, surface and type accepted; nothing stored).
  Live member proof (13:15 UTC, lobby JDDVD): new Authentik user `pha4096-livetest` (external, `phatt-member`, deactivated and password
  made unusable afterwards) signed in through the hub, hosted a party, a guest joined, both readied and loaded in (SwiftShader browsers
  on the RAID; the GPU flags there render no frames in the playwright image). Ended over rcon on the lobby server (`csp_finish 1`).
  Arcade ledger for the member: csparty `daily:…:finish_match:2026-12-13` 150 and `winner_winner` 50; the hub's one Clubhouse `result`
  230. csparty events: `match_end` + `daily_complete` only (no `win_minigame`, 0 minigame wins). The guest left nothing. Lobby `/healthz`
  `sent 2, dropped 0, unlocked 1`.
- Rollback: `npx wrangler rollback 589f4882-9c3a-404d-91dd-9e554a58eac8` (dailies dormant again), or `npx wrangler secret delete ARCADE_SECRET`.

## PHA-5930: match length pick + quick play skips away hosts (agent 0.1.3 + lobby Worker, 2026-12-16 ~10:05 UTC)

- Why: a 15-turn match ran 1928 s (32 min); the one real group that week closed their tabs at 23-28 min. House: default 10 turns,
  host can pick Standard 15; quick play must not send a newcomer to a lobby whose host is away (only the host can start).
- Lobby Worker (`CLOUDFLARE_TOKEN_WORKERS`, account 01f8165b...): versions `b9c26dd0`, then `00d69094` (`lobby.js?v=9`, `lobby.css?v=4`:
  the first deploy served the old `?v=8` script from the edge for a while, so the picker stayed hidden). Rollback `npx wrangler rollback dc32ed43-2977-4cf5-84f6-ddc62afff14e`.
- vps1: `cs-party-agent` image `cs-party-relay:0.4.44-pha5930` (FROM 0.4.44 + `web/pool-agent.js` 0.1.3, `/srv/cs-party/build/pha5930/`).
  Relay and server untouched. Gate: relay peers 0, lobbyServers 0. Undo: `/srv/compose.yml.bak-pha5930-20261216T100355Z` + `up -d --no-deps cs-party-agent`.
- The static `POOL` server (`raid1` fallback, used only when no agent has room) still plays the plugin default `csp_turns 15`.
- Verified: `lobby_test` all pass (new: away host skipped, host back taken again), `pool_test` 47/47 (new: default 10 reaches the agent,
  7 ignored, a switch to 15 reaches the agent). Live, desktop through browserless: Short -> agent log `[W5NBZ] csp_turns 10: set`,
  Standard -> `[DFUAF] csp_turns 15: set`, no page errors.
