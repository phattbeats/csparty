/*
 * CS Party - Mario Party structure, Counter-Strike 1.6 everything.
 *
 * Runs on ReHLDS + ReGameDLL_CS + Metamod-R + AMX Mod X 1.10 + ReAPI.
 * Vanilla CS 1.6 clients; nothing to install client-side.
 *
 * Board: configs/cs_party/boards/<map>.ini, generated from the zBot nav mesh
 *        by tools/board_compiler.py.
 * Game rules lean on ReGameDLL wherever it already has a cvar:
 *   mp_round_infinite (board phase), mp_freeforall (FFA minigames),
 *   mp_*_default_weapons_* (loadouts), bot_stop (freeze zBots on the board).
 * CS's own money HUD shows board money; TAB scoreboard frags show stars.
 *
 * Console:
 *   csp_start          start a match with whoever is in the server (bots fill)
 *   csp_stop           abort
 *   csp_state          dump state to console
 * Players: /party (start), /buy menu opens on your turn automatically.
 */
#include <amxmodx>
#include <amxmisc>
#include <engine>
#include <fakemeta>
#include <hamsandwich>
#include <reapi>
#include <json>
#include "cs_party_tips.inc"   // generated from web/public/tips.json by tools/gen_tips.py
#include "cs_party_hats.inc"   // PHATT ID hats over members' pawns (PHA-5163)

#define PLUGIN  "CS Party"
#define VERSION "0.2.0"
#define AUTHOR  "PHATT Tech"

#define MAX_NODES   96
#define SEATS       4
#define INV_MAX     3
#define MONEY_CAP   16000

#define TASK_FLOW   41000
#define TASK_CAM    42000
#define TASK_RINGS  43000
#define TASK_HUD    44000
#define TASK_NADE   45000
#define TASK_DICE   46000
#define TASK_RACE   47000
#define TASK_LOBBY  48000
#define TASK_SEATWATCH 50000
#define TASK_VOICE  51000
#define TASK_SFX    54000      // a board stinger held back a beat (sfx with a delay)
#define TASK_HNSB   52000      // Hide and Seek boundary check (repeating)
#define TASK_HNSF   52001      // Hide and Seek fence redraw (repeating)

// ---------------------------------------------------------------- data --
enum { NT_BLUE = 0, NT_RED, NT_EVENT, NT_SITE, NT_START, NT_SHOP, NT_CAMPER, NT_ARMORY, NT_VIP, NT_DUEL, NT_NEGOT };
#define SPR_HOSTAGE 11   // csp_space.spr: after the NT_* frames, the hostage star (11) and the whose-turn ring (12)
enum { ST_IDLE = 0, ST_BOARD, ST_MG_INTRO, ST_MINIGAME, ST_MG_RESULT, ST_END, ST_REMOTE_WAIT, ST_REMOTE_RACE, ST_RESUME };
enum { SIDE_NONE = -1, SIDE_CT = 0, SIDE_T = 1 };
enum { FMT_FFA = 1, FMT_2V2 = 2, FMT_1V3 = 4, FMT_DUEL = 8 };
enum { CONT_NEXT_SEAT = 0, CONT_NEXT_TURN };

// Board items (Mario Party style). You get these from Black Markets, the Armory, and ? events,
// then use them at the start of your turn before opening your case.
enum { IT_KNIFE = 0, IT_BHOP, IT_RIGGED, IT_FAKE, IT_SMOKE, IT_C4, IT_ROTATE, IT_INTEL, IT_COUNT };
new const ITEM_NAME[IT_COUNT][]  = { "Knife Out", "Bhop Script", "Rigged Crate", "Fake Call", "Smoke", "C4", "Rotate", "Hostage Intel" };
new const ITEM_PRICE[IT_COUNT]   = { 500, 1200, 900, 300, 400, 800, 1000, 4000 };
// Menu hints, kept short: the browser client cuts menu lines at about a third of the screen (~24 characters
// at the default 1.5x text), so a hint only shows when the whole line fits (menu_hint).
new const ITEM_TIP[IT_COUNT][]   = { "2 cases", "3 cases", "pick a roll", "rival -3", "dodge traps", "trap a space", "swap places", "to hostages" };
#define MENU_FIT 22   // ~24 visible characters, minus the nav cursor's "* "
#define WRAP_PC     30   // HUD: centred text between the menus and the table (~10 px a character at 960x600)
#define WRAP_TOUCH  36   // HUD: centred text on phones, between the chat and the right-hand buttons
#define WRAP_TABLE  26   // HUD: table lines at x 0.70 (longer ones get pushed left over the banners)
// One fixed HUD channel per kind of text, so a new banner replaces the last banner and nothing else. (With sync
// objects, adding banners as a third kind made them take each other's channels: the table blinked out.)
#define CH_TABLE  1
#define CH_BANNER 2
#define CH_SUB    3      // sublines, the VIP reel, the race clock, the lobby countdown, phones' centre messages
#define CH_TUT    4
// The client never restarts a HUD message that's still up: every message on a channel lives in one buffer, so
// its "already on screen" check always matches and a re-send only rewrites the text in place. So the table and
// the tutorial get a long hold, changes show at once, and the table is re-sent just after its hold runs out.
// (With a 4 s hold and a 2.5 s refresh, the table timed out 4 s after it first went up and stayed gone until
// the next refresh: about 1 s in every 5, #3948.) Leaving the screen means blanking the text.
#define HUD_HOLD  240.0
new const SHOP_T[]  = { IT_KNIFE, IT_BHOP, IT_FAKE, IT_C4, IT_ROTATE, IT_RIGGED };
new const SHOP_CT[] = { IT_KNIFE, IT_RIGGED, IT_SMOKE, IT_FAKE, IT_ROTATE, IT_INTEL };
new const ARMORY_DROP[] = { IT_KNIFE, IT_KNIFE, IT_KNIFE, IT_FAKE, IT_FAKE, IT_SMOKE, IT_SMOKE, IT_C4, IT_C4, IT_RIGGED, IT_BHOP, IT_ROTATE };

// CS gear (the real 1.6 buy menu, real 1.6 prices, paid with board money). It goes into the
// gear minigames. Survive the round and you keep it; die and it's gone. You can loot the dead.
#define GEAR_N 22
new const GEAR_ENT[GEAR_N][] = { "weapon_glock18", "weapon_usp", "weapon_p228", "weapon_deagle", "weapon_fiveseven", "weapon_elite",
	"weapon_m3", "weapon_xm1014", "weapon_tmp", "weapon_mac10", "weapon_mp5navy", "weapon_ump45", "weapon_p90",
	"weapon_galil", "weapon_famas", "weapon_ak47", "weapon_m4a1", "weapon_sg552", "weapon_aug", "weapon_scout", "weapon_awp", "weapon_m249" };
new const GEAR_NAME[GEAR_N][] = { "Glock-18", "USP", "P228", "Desert Eagle", "Five-SeveN", "Dual Elites", "M3", "XM1014", "TMP", "MAC-10",
	"MP5", "UMP45", "P90", "Galil", "FAMAS", "AK-47", "M4A1", "SG 552", "AUG", "Scout", "AWP", "M249" };
new const GEAR_PRICE[GEAR_N] = { 400, 500, 600, 650, 750, 800, 1700, 3000, 1250, 1400, 1500, 1700, 2350, 2000, 2250, 2500, 3100, 3500, 3500, 2750, 4750, 5750 };
// buy menu categories, as in 1.6: 1 pistols, 2 shotguns, 3 SMGs, 4 rifles, 5 machine gun, 8 equipment
new const GEAR_CAT[GEAR_N] = { 1, 1, 1, 1, 1, 1, 2, 2, 3, 3, 3, 3, 3, 4, 4, 4, 4, 4, 4, 4, 4, 5 };
#define GEAR_SECONDARY_MAX 5      // indices 0..5 are pistols
enum { EQ_KEVLAR = 0, EQ_HELMET, EQ_FLASH, EQ_HE, EQ_SMOKE, EQ_KIT, EQ_COUNT };
new const EQ_NAME[EQ_COUNT][] = { "Kevlar", "Kevlar + Helmet", "Flashbang", "HE Grenade", "Smoke Grenade", "Defuse Kit" };
new const EQ_PRICE[EQ_COUNT] = { 650, 1000, 200, 300, 300, 200 };

enum { SK_PHOENIX = 0, SK_ELITE, SK_ARCTIC, SK_GUERILLA, SK_SEAL, SK_GSG9, SK_SAS, SK_GIGN, SK_COUNT };
new const SKIN_NAME[SK_COUNT][]  = { "Phoenix Connexion", "Elite Crew", "Arctic Avengers", "Guerilla Warfare", "SEAL Team 6", "GSG-9", "SAS", "GIGN" };
new const SKIN_MODEL[SK_COUNT][] = { "terror", "leet", "arctic", "guerilla", "urban", "gsg9", "sas", "gign" };
enum { VO_BLUE, VO_RED, VO_GOOD, VO_BAD, VO_WON, VO_LOST }
new const VO_LINES[][][] = {
	{ "radio/letsgo.wav", "radio/locknload.wav", "radio/moveout.wav", "radio/roger.wav", "radio/bot/alright_lets_do_this.wav", "radio/bot/ok_cmdr_lets_go.wav", "radio/bot/sounds_like_a_plan.wav", "radio/bot/on_my_way.wav", "radio/bot/yesss.wav", "radio/bot/oh_yea.wav", "radio/bot/im_coming.wav", "radio/bot/whoo.wav" },
	{ "radio/bot/uh_oh.wav", "radio/bot/oh_no.wav", "radio/bot/aww_man.wav", "radio/bot/yikes.wav", "radio/bot/ouch.wav", "radio/bot/thats_not_good.wav", "radio/bot/aw_hell.wav", "radio/ct_imhit.wav", "radio/negative.wav", "radio/fallback.wav", "radio/bot/oh_man.wav", "radio/bot/noo.wav" },
	{ "radio/bot/whoo.wav", "radio/bot/whoo2.wav", "radio/bot/yesss.wav", "radio/bot/yesss2.wav", "radio/bot/oh_yea.wav", "radio/bot/yea_baby.wav", "radio/bot/nice.wav", "radio/bot/great.wav", "radio/bot/whos_the_man.wav", "radio/bot/good_one.wav", "radio/enemydown.wav", "radio/bot/thats_the_way_this_is_done.wav" },
	{ "radio/bot/oh_no.wav", "radio/bot/aww_man.wav", "radio/bot/ouch.wav", "radio/bot/ow.wav", "radio/bot/yikes.wav", "radio/bot/uh_oh.wav", "radio/bot/thats_not_good.wav", "radio/bot/im_in_trouble.wav", "radio/bot/what_have_you_done.wav", "radio/bot/ow_its_me.wav", "radio/getout.wav", "radio/bot/noo.wav" },
	{ "radio/bot/whoo.wav", "radio/bot/yesss.wav", "radio/bot/whos_the_man.wav", "radio/bot/we_owned_them.wav", "radio/bot/and_thats_how_its_done.wav", "radio/bot/owned.wav", "radio/bot/yea_baby.wav", "radio/enemydown.wav", "radio/bot/ruined_his_day.wav", "radio/bot/made_him_cry.wav", "radio/ctwin.wav", "radio/terwin.wav" },
	{ "radio/bot/aww_man.wav", "radio/bot/oh_no_sad.wav", "radio/bot/aw_hell.wav", "radio/bot/noo.wav", "radio/bot/that_was_a_close_one.wav", "radio/bot/oh_man.wav", "radio/bot/thats_not_good.wav", "radio/bot/i_got_nothing.wav", "radio/negative.wav", "radio/bot/uh_oh.wav", "radio/bot/ow.wav", "radio/bot/no.wav" }
};
// Board stingers (PHA-4365): buying, items, ? spaces and the rest each make a sound, so the board isn't dead air.
// Stock CS / HL files, all precached so a browser client missing one fetches it on join. csp_sfx 0 mutes them.
new const GEAR_SND[GEAR_N][] = { "weapons/slideback1.wav", "weapons/usp_slideback.wav", "weapons/p228_slidepull.wav", "weapons/de_deploy.wav",
	"weapons/fiveseven_slidepull.wav", "weapons/elite_deploy.wav", "weapons/m3_pump.wav", "weapons/m3_pump.wav", "weapons/clipin1.wav",
	"weapons/mac10_boltpull.wav", "weapons/mp5_slideback.wav", "weapons/ump45_boltslap.wav", "weapons/p90_boltpull.wav", "weapons/galil_boltpull.wav",
	"weapons/famas_forearm.wav", "weapons/ak47_boltpull.wav", "weapons/m4a1_deploy.wav", "weapons/sg552_boltpull.wav", "weapons/aug_boltpull.wav",
	"weapons/scout_bolt.wav", "weapons/awp_deploy.wav", "weapons/m249_chain.wav" };
new const EQ_SND[EQ_COUNT][] = { "items/tr_kevlar.wav", "items/tr_kevlar.wav", "weapons/pinpull.wav", "weapons/pinpull.wav", "weapons/pinpull.wav", "items/gunpickup2.wav" };
// on use: Knife Out, Bhop Script, Rigged Crate, Fake Call, Smoke, C4, Rotate, Intel
new const ITEM_SND[IT_COUNT][] = { "weapons/knife_deploy1.wav", "player/pl_jump1.wav", "weapons/c4_click.wav", "radio/ct_enemys.wav",
	"weapons/sg_explode.wav", "weapons/c4_plant.wav", "weapons/knife_slash1.wav", "items/nvg_on.wav" };
#define SFX_GET     "items/gunpickup2.wav"      // a Black Market buy, an Armory grab
#define SFX_CASH    "items/9mmclip2.wav"        // money changes hands
#define SFX_BONUS   "items/ammopickup2.wav"
#define SFX_DROP    "items/weapondrop1.wav"
#define SFX_SWAP    "weapons/knife_slash1.wav"  // a whoosh: two pawns trade places
#define SFX_FLASH   "weapons/flashbang-1.wav"
#define SFX_TK      "events/friend_died.wav"
#define SFX_HEADSHOT "player/headshot1.wav"
#define SFX_RIC     "weapons/ric_metal-1.wav"
#define SFX_BLOCK   "weapons/ric_conc-1.wav"
#define SFX_FIZZLE  "weapons/c4_disarmed.wav"
#define SFX_TURN    "events/tutor_msg.wav"
#define SFX_DUEL    "weapons/m3_pump.wav"
#define SFX_DING    "buttons/bell1.wav"
#define SFX_UI_MOVE "common/wpn_moveselect.wav"
#define SFX_UI_PICK "common/wpn_select.wav"
#define SFX_UI_DENY "common/wpn_denyselect.wav"
new const SFX_MISC[][] = { SFX_GET, SFX_CASH, SFX_BONUS, SFX_DROP, SFX_FLASH, SFX_TK, SFX_HEADSHOT, SFX_RIC, SFX_BLOCK, SFX_FIZZLE,
	SFX_TURN, SFX_DING, SFX_UI_MOVE, SFX_UI_PICK, SFX_UI_DENY, "hostage/hos1.wav", "hostage/hos2.wav", "hostage/hos3.wav", "hostage/hos4.wav", "hostage/hos5.wav" };
new const SKIN_DICE[SK_COUNT][6] = { {1,2,3,4,5,6}, {0,0,3,5,6,7}, {2,2,3,3,5,6}, {1,1,1,6,6,6},
                                     {3,3,3,4,4,4}, {0,2,2,5,5,7}, {1,3,3,3,5,6}, {2,2,2,2,6,7} };

enum { MG_PLANT = 0, MG_PISTOL, MG_FULLBUY, MG_DEAGLE, MG_KNIFE, MG_SCOUTZ, MG_NADES, MG_HNS, MG_SURF, MG_BHOP, MG_CLIMB, MG_MAZE, MG_TOWERS, MG_DM, MG_RIFLES, MG_SHOTGUNS, MG_SMG, MG_GUNGAME, MG_AWP, MG_ELITES, MG_M249, MG_COUNT };
new const MG_NAME[MG_COUNT][] = { "Plant the Bomb", "Pistol Round", "Full Buy", "Deagle Only", "Knife Fight", "Scoutzknivez", "Nades Only", "Hide and Seek", "Surf Race", "Bhop Course", "Climb", "Maze Run", "Two Towers", "Deathmatch", "Rifle Round", "Shotgun Showdown", "SMG Spray", "Gun Game", "AWP Only", "Dual Elites", "Machine Guns" };
new const MG_DESC[MG_COUNT][] = {
	"T side plants. CT side stops them. Bring your gear.",
	"Your pistol, armor and nades only. Standard round rules.",
	"Everything you bought. Last side standing.",
	"Deagles only. Last one standing.",
	"35 HP. Knives only.",
	"Scouts and knives, low gravity.",
	"Unlimited HE grenades. Nothing else.",
	"CT seeks with a knife after 15 seconds in the dark. T hides. Stay inside the red fence. Any hider alive at the buzzer wins.",
	"First to the end of the surf course. Fall and you go back to the stage start.",
	"First across the bhop course. Lava sends you back to the last checkpoint.",
	"First to the top. Jumps, a ladder, beams. Fall in the pit and you go back to the last checkpoint.",
	"First out of the maze wins. The walls are too tall to jump.",
	"AWPs and Deagles on Two Towers. Last side standing.",
	"75 seconds, instant respawns, a new gun every life. Most kills wins.",
	"AKs, M4s and armor. Last side standing.",
	"Pump and auto shotguns, armor. Last side standing.",
	"P90s, MP5s and armor. Last side standing.",
	"Every kill moves you to the next gun. First to a knife kill wins; else the furthest along at 75 s.",
	"AWPs only. Last side standing.",
	"Dual Elites only. Last side standing.",
	"M249s and armor. Last side standing." };
// How-to card for minigames that need a CS movement trick. Shown while everyone loads in, through the
// countdown and the first seconds of the race. Short on purpose; "" = no card.
new const MG_TUT[MG_COUNT][] = {
	"PLANT THE BOMB^nGoal: T plants and defends the bomb, CT defuses or kills.^nControls: fire to shoot, USE (hold) to plant or defuse.^nScoring: winning side takes the win bonus, losers a loss bonus.",
	"PISTOL ROUND^nGoal: last side standing, pistols only.^nControls: fire to shoot, crouch behind cover.^nScoring: winning side takes the win bonus, losers a loss bonus.",
	"FULL BUY^nGoal: last side standing with everything you bought.^nControls: fire to shoot, grenade key to throw.^nScoring: winners take the win bonus, losers a loss bonus.",
	"DEAGLE ONLY^nGoal: last one standing, Deagles only.^nControls: fire to shoot. Stop moving for the first shot.^nScoring: winner takes the win bonus, others a loss bonus.",
	"KNIFE FIGHT^nGoal: last one standing, 35 HP, knives only.^nControls: fire = slash, second fire = stab. Strafe and jump.^nScoring: winner takes the win bonus, others a loss bonus.",
	"SCOUTZKNIVEZ^nGoal: last one standing, scouts and knives, low gravity.^nControls: JUMP for big hops, fire to shoot.^nScoring: winner takes the win bonus, others a loss bonus.",
	"NADES ONLY^nGoal: last side standing, unlimited HE grenades.^nControls: fire throws a grenade. Aim high for range.^nScoring: winners take the win bonus, losers a loss bonus.",
	"HIDE AND SEEK^nGoal: T hides in the dark, CT seeks after 15 s. Stay in the fence.^nControls: move, look, fire (CT knife). Hiders crouch still.^nScoring: a hider alive at the buzzer wins the win bonus.",
	"SURF RACE^nGoal: first to the end of the course.^nControls: land on the ramp side, hold A or D (stick left/right) toward it. Never W.^nScoring: first finisher takes the win bonus. A fall restarts the stage.",
	"BHOP COURSE^nGoal: first across the course.^nControls: hold JUMP, steer with A / D and the mouse. No W in the air.^nScoring: first finisher takes the win bonus. Lava = last checkpoint.",
	"CLIMB^nGoal: first to the top.^nControls: ladders: look up and hold W. Ledges: JUMP then hold DUCK.^nScoring: first to the top takes the win bonus. A fall = last checkpoint.",
	"MAZE RUN^nGoal: first one out of the maze.^nControls: move and look. The walls are too tall to jump.^nScoring: first out takes the win bonus. Dead ends are common.",
	"TWO TOWERS^nGoal: last side standing, AWPs and Deagles.^nControls: fire to shoot, scope with the second fire.^nScoring: winning side takes the win bonus, losers a loss bonus.",
	"DEATHMATCH^nGoal: most kills in 75 seconds. You respawn with a new gun.^nControls: fire to shoot. Keep moving, spawns are random.^nScoring: most kills (side total in teams) takes the win bonus.",
	"RIFLE ROUND^nGoal: last side standing with AKs and M4s.^nControls: fire to shoot. Tap fire at range, crouch to steady.^nScoring: winning side takes the win bonus, losers a loss bonus.",
	"SHOTGUN SHOWDOWN^nGoal: last side standing with shotguns.^nControls: fire to shoot. Get close, every pellet counts.^nScoring: winning side takes the win bonus, losers a loss bonus.",
	"SMG SPRAY^nGoal: last side standing with P90s and MP5s.^nControls: fire to shoot. Spray and strafe.^nScoring: winning side takes the win bonus, losers a loss bonus.",
	"GUN GAME^nGoal: each kill gives you the next gun. A kill with the last one, the knife, wins.^nControls: fire to shoot. You respawn after a death.^nScoring: knife kill, or furthest along at 75 s, takes the win bonus.",
	"AWP ONLY^nGoal: last side standing with AWPs.^nControls: fire to shoot, scope with the second fire.^nScoring: winning side takes the win bonus, losers a loss bonus.",
	"DUAL ELITES^nGoal: last side standing with Dual Elites.^nControls: fire to shoot. Tap fast, 30 rounds a mag.^nScoring: winning side takes the win bonus, losers a loss bonus.",
	"MACHINE GUNS^nGoal: last side standing with M249s.^nControls: fire to shoot. Crouch to steady the spray.^nScoring: winning side takes the win bonus, losers a loss bonus." };
// one line for the countdown, under the banner
new const MG_TIP[MG_COUNT][] = { "", "", "", "", "", "", "", "", "Hold A or D toward the ramp. Never press W.", "Hold JUMP. Steer in the air with A / D.", "Ladders: look up, hold W. Ledges: JUMP then DUCK.", "Find the way out. The walls are too tall to jump.", "", "Most kills wins. You respawn with a new gun.", "", "", "", "Each kill = next gun. Knife kill wins.", "", "", "" };
#define FMT_ALL (FMT_FFA|FMT_2V2|FMT_1V3|FMT_DUEL)
new const MG_FORMATS[MG_COUNT] = { FMT_2V2|FMT_1V3, FMT_ALL, FMT_ALL, FMT_ALL, FMT_ALL, FMT_ALL, FMT_FFA|FMT_2V2, FMT_2V2|FMT_1V3, FMT_FFA|FMT_2V2|FMT_DUEL, FMT_FFA|FMT_DUEL, FMT_FFA|FMT_2V2|FMT_DUEL, FMT_ALL, FMT_ALL,
	FMT_ALL, FMT_ALL, FMT_ALL, FMT_ALL, FMT_ALL, FMT_ALL, FMT_ALL, FMT_ALL };
// 0 = fixed loadout (gear untouched), 1 = all your gear, 2 = pistol, armor and nades only
new const MG_GEAR[MG_COUNT] = { 1, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
// minigames played on their own maps (changelevel and back). A race draws its map from a pool (scan_pools);
// this is the map it falls back to when its pool is empty.
new const MG_MAP[MG_COUNT][] = { "", "", "", "", "", "", "", "", "csp_surf", "csp_bhop", "csp_climb", "csp_maze", "csp_towers", "", "", "", "", "", "", "", "" };
// race map pools: every configs/cs_party/minigames/<map>.ini with its .bsp on the server, sorted into a race by
// the .ini's "pool <surf|bhop|climb|maze|none>" line, else by the map's name (surf_, bhop_, kz_/climb_, maze_)
#define POOL_MAX 64
new g_poolMap[POOL_MAX][32], g_poolMg[POOL_MAX], g_poolN;
new Float:g_mgDmg[SEATS];   // damage each seat dealt to opponents this fight (timeout tiebreak)
// Deathmatch: respawn DM_RESPAWN s after a death on a board space away from the living, a new gun each life,
// DM_LEN s of fighting, most kills wins (side totals in 2v2 / 1v3)
#define DM_LEN 75.0
#define DM_RESPAWN 1.5
#define DM_GAP 700.0
#define TASK_DM 53000      // + player id: respawn; TASK_DM + 99: end, TASK_DM + 98: kill table
new const DM_GUNS[][] = { "ak47", "m4a1", "famas", "galil", "aug", "sg552", "mp5navy", "p90", "ump45", "m3", "xm1014", "scout" };
// Gun Game: one rung per kill (g_dmKills is the rung), the knife last; a knife kill wins on the spot
new const GG_GUNS[][] = { "mp5navy", "p90", "m3", "famas", "ak47", "m4a1", "awp", "deagle", "knife" };
new g_dmKills[SEATS], bool:g_dmLive, Float:g_dmStart;
bool:mg_respawns(m) { return m == MG_DM || m == MG_GUNGAME; }
new g_raceMap[32];      // the map this match's map minigame plays on: drawn at its intro, or csp_test_remote's pick
new g_mapsUsed[600];    // race maps played this match, "|map|" each: none repeats until its pool runs out
// zBots can't surf, bhop, climb or solve a maze: on race maps they "finish" at a random time in this window (seconds)
new const Float:MG_BOT_TIME[MG_COUNT][2] = { {0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0},
	{40.0, 75.0}, {35.0, 65.0}, {40.0, 70.0}, {30.0, 60.0}, {0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0} };
// own-map minigames that are a fight (board elimination rules) instead of a race
bool:mg_fight(m) { return m == MG_TOWERS; }

// board
new Float:g_nodePos[MAX_NODES][3], g_nodeType[MAX_NODES], g_nodeLetter[MAX_NODES], g_nodeArea[MAX_NODES][24];
new g_nodeNext[MAX_NODES][2], g_nodeNextN[MAX_NODES], g_nodeCount, g_startNode, g_nodeShopSide[MAX_NODES], g_propEnt[MAX_NODES];
new g_dist[MAX_NODES][MAX_NODES];
new g_candidates[MAX_NODES], g_candCount;

// seats
new g_seatPlayer[SEATS], g_seatName[SEATS][32], bool:g_seatBot[SEATS], g_seatSkin[SEATS];
new g_seatOwner[SEATS][32];
new g_seatPid[SEATS][24];   // lobby player id (setinfo _csp_pid) of the human who owns the seat; "" = own it by name
#define NAV_MAX 10
new g_navMenu[33], g_navPos[33], g_navN[33], g_navOld[33], Float:g_navNext[33];   // cursor menus; g_navMenu = handle + 1
new g_navSeq[33], g_navSeqCtr, g_navPosSent[33];   // touch mirror: a fresh number per menu shown, so a late tap can't land on the next menu
new g_navName[33][NAV_MAX][96], bool:g_navThawed[33], bool:g_navRedraw[33], g_navHandler[33][32], bool:g_navPicking;
enum { W_NONE = 0, W_TURN, W_BRANCH, W_HOSTAGE, W_SHOP, W_NEGOT, W_TARGET };
new g_waitKind[SEATS], g_waitLast[SEATS], Float:g_waitAt[SEATS];   // what the board waits for a human to decide, since when
new bool:g_wdCancel;                       // menu_cancel() from the timer or an abort: handlers must not advance the flow
new Float:g_navMove[33];                    // forwardmove from the last usercmd: sticks and the touch stick set this, not IN_FORWARD
new bool:g_lateSpec[33];                    // joined mid-match and was parked in spectator
new c_turntime, c_hudscale;
new bool:g_xhHidden[33];
new g_boardMap[32];   // the map the board lives on (restored from saved state on race maps)   // name key of the human who owns the seat ("" = a bot seat). Survives bots standing in.
new g_money[SEATS], g_stars[SEATS], g_items[SEATS][INV_MAX], g_itemN[SEATS], g_streak[SEATS], g_mgWins[SEATS], g_reds[SEATS], g_maxMoney[SEATS];
// award stats
new g_spent[SEATS], g_moved[SEATS], g_c4Take[SEATS];
// bonus stars: categories drawn at match start and shown all game
enum { AW_FRAGGER = 0, AW_MAXMONEY, AW_ECO, AW_SPENDER, AW_RUSHER, AW_BOMBSQUAD, AW_COUNT };
new const AW_NAME[AW_COUNT][] = { "Top Fragger", "Max Money", "Eco Round", "Big Spender", "Rusher", "Bomb Squad" };
new const AW_WHY[AW_COUNT][]  = { "most minigame wins", "highest balance held", "most red spaces", "most money spent", "most spaces moved", "most C4 payouts collected" };
new g_awardCat[3], g_awardN;
new g_seatAwards[SEATS], g_seatTmo[SEATS];   // per seat this match: bonus awards won, turn timeouts (seat_result)
new g_pos[SEATS], g_lastColor[SEATS], g_flashed[SEATS], bool:g_smoke[SEATS], g_extraCrates[SEATS], g_rigged[SEATS];
new g_gPrim[SEATS], g_gSec[SEATS], g_gArmor[SEATS], g_gFlash[SEATS], g_gHE[SEATS], g_gSmoke[SEATS], bool:g_gKit[SEATS];
new g_mgSide[SEATS], bool:g_mgIn[SEATS];
new bool:g_finished[SEATS], Float:g_finishTime[SEATS], Float:g_botFinish[SEATS], Float:g_raceStart, g_finishN, g_countdown, Float:g_waitStart;

// match
new g_state = ST_IDLE, g_turn, g_maxTurns, g_cur, g_hostage, g_traps[MAX_NODES];
new g_stepsLeft, g_moveDepth, g_cont, g_mg, g_mgFmt, g_mgWager, g_duelA;
new bool:g_mgDone, g_mgWinners[SEATS], g_mgWinnerN;

// entities / misc
new c_autostart, bool:g_lobby, g_lobbyLeft, c_autobhop, g_awardLines[192];
new c_pawnlight;
new g_tileEnt[MAX_NODES], bool:g_boardHidden, Float:g_ringsAt, Float:g_introEnd;
new g_mgPrim[16], g_mgSec[16], g_mgGren[16];
#define HOP_TIME 0.3
new Float:g_hopFrom[3], Float:g_hopTo[3], g_hopNode, Float:g_hopStart, bool:g_hopActive;
// Hide and Seek arenas (board .ini [hns]): one is picked per round, everyone spawns in it and may not leave
#define MAX_AR    12
#define MAX_BOX   24
#define MAX_SP    48
#define MAX_FENCE 64
#define HNS_HIDE  15.0     // seconds the seeker is blind and frozen
new g_arN, g_arName[MAX_AR][32], g_boxN, Float:g_box[MAX_BOX][6], g_boxAr[MAX_BOX];
new g_spN[MAX_AR], Float:g_sp[MAX_AR][MAX_SP][3];
new g_hnsAr = -1, g_hnsPrev = -1, g_hnsForce = -1, bool:g_hnsSpUsed[MAX_SP], bool:g_hnsSpChecked;
new g_hnsSeatSp[SEATS], Float:g_hnsLast[SEATS][3], Float:g_hnsWarn[SEATS], Float:g_hnsLog[SEATS], g_hnsPushes;
new g_fenceN, Float:g_fence[MAX_FENCE][5];   // x1 y1 x2 y2 z
new g_cam, g_hostageEnt, g_trapEnt[MAX_NODES], g_beamSpr;
// map overlay (toggle_map_view): its entities, the per-space draw height and the planned overhead shot
new g_mapEnt[MAX_NODES * 8], g_mapEntN, bool:g_mapEntFlag[2048], bool:g_mapHide[2048], g_mapMark[SEATS + 2], g_mapSpace[MAX_NODES], Float:g_nodeDrawZ[MAX_NODES];
new Float:g_mapCam[3], Float:g_mapLook[3], Float:g_mapH, Float:g_mapPlane, g_mapBack;
new Float:g_camPos[3], Float:g_camAng[3];
new g_msgScoreInfo;
#define DICE_HALF   18.0
#define DICE_LIFT   82.0      // crate center above player origin; standing hull top is +36, a jump reaches ~+81
#define REEL_SLOTS 9
#define REEL_SP    38.0
#define REEL_LEN   40
#define REEL_WIN   30
#define REEL_TIME  1.9     // seconds for the first reel; menu pick to result is 0.2 + 1.9 + 0.9 = 3.0 s, inside the old jump roll (bots 2.4-3.1 s, humans 2-4 s)
#define REEL_STAG  0.3
#define REEL_WINDOW (3 * REEL_SLOTS)   // after the cards: per reel a smoked backing strip, the gold centre marker, the winner's glow and the rolled number
new g_diceEnt[3 * REEL_SLOTS + 12], g_diceN, g_diceVal[3], g_reelR[3][REEL_LEN], g_reelV[3][REEL_LEN], g_reelIdx[3], bool:g_reelDone[3], bool:g_diceOpen, bool:g_reelAnchor, Float:g_reelStart, Float:g_reelC[3][3], Float:g_reelS[2], Float:g_reelT[3];


// podium (the ending, see pod_start)
// The theme (web/public/audio/cs-party-theme.mp3, 109.2 s) measured with librosa: one beat grid fits the whole
// song within 40 ms, 177.75 BPM, first beat at 0.218 s. The drops land on beats 106 and 238 (36.0 s, 80.55 s),
// both on the bar's first beat, so bars start at 0.893 s. "Fire in the hole!" is sung before the second drop, not
// on it (demucs vocal stem + whisper): "Fire" at 68.77 s, "hole!" at 70.09 s on beat 207, with the song's biggest
// bass hit before that drop. The Deagle shows up on "hole!".
#define POD_BEAT   0.33755   // s per beat (177.75 BPM)
#define POD_ONE    0.893     // s into the song: the first bar's downbeat
#define POD_FITH   70.09     // s into the song: "...in the hole!"
#define POD_SONG   109.2     // s: the outro ("C-S-Party!") ends
#define POD_STAND  2.0       // s of knife last stand (csp_podium_laststand)
#define TASK_POD   56000
#define POD_W      76.0      // block width across the frame (a board tile's flat-to-flat width), also the spacing
#define POD_DUCK   18.0      // a crouched model's origin sits this much lower than a standing one
new const Float:POD_H[SEATS] = { 48.0, 32.0, 16.0, 0.0 };   // block height by place (4th stands on the floor)
new const Float:POD_LAT[SEATS] = { 0.0, -1.0, 1.0, 2.0 };    // across the frame as the camera sees it, in blocks: 2nd 1st 3rd 4th
new const POD_COL[3][3] = { {255, 190, 30}, {190, 200, 215}, {150, 70, 25} };
new c_podium, c_laststand;
new bool:g_pod, bool:g_podArmed, bool:g_podStand, Float:g_podT0, g_podSeat[SEATS], g_podPlaceOf[SEATS], g_podEnt[32], g_podEntN;
new Float:g_podSpot[SEATS][3], Float:g_podYaw, Float:g_podCam[3], Float:g_podLook[3], g_podDeagle, g_podKills, g_podFwd, g_podSndFwd;
new bool:g_ownView[33];
new g_podSeqUp[2], g_podSeqDown, g_podGaitIdle, g_podGaitDuck, g_podGaitJump;

// cvars
new c_grace, c_onematch, bool:g_matchOver, g_matchBegan, g_mgBegan;
new c_camlog, c_autojoin, c_turns, c_start, c_hostage, c_blue, c_red, c_mgwin, c_lbase, c_lstep, c_lcap, c_trap, c_ot, c_awards, c_speed, c_debug, c_buyany, c_voice, c_sfx;
new g_targetPurpose, g_shopSide;

// ------------------------------------------------------------- plugin --
public plugin_precache()
{
	precache_model("models/rpgrocket.mdl");
	precache_model("models/hostage.mdl");
	precache_model("models/w_c4.mdl");
	precache_model("models/csp_case.mdl");
	precache_sound("csp/case_open.wav"); precache_sound("csp/case_tick.wav"); precache_sound("csp/case_land.wav"); precache_sound("csp/case_rare.wav"); precache_sound("csp/knife_sting.wav");
	new const PROPS[][] = { "models/w_ak47.mdl", "models/w_m4a1.mdl", "models/w_awp.mdl", "models/w_kevlar.mdl", "models/w_deagle.mdl", "models/w_backpack.mdl", "models/player/vip/vip.mdl" };
	for (new i = 0; i < sizeof PROPS; i++) precache_model(PROPS[i]);
	precache_sound("items/gunpickup1.wav"); precache_sound("weapons/awp1.wav"); precache_sound("buttons/blip1.wav");
	precache_sound("weapons/c4_beep1.wav");
	precache_sound("items/gunpickup2.wav");
	for (new i = 1; i <= 4; i++) { new f[40]; formatex(f, charsmax(f), "player/pl_step%d.wav", i); precache_sound(f); }
	precache_sound("events/task_complete.wav");
	for (new k = 0; k < sizeof VO_LINES; k++) for (new i = 0; i < sizeof VO_LINES[]; i++) precache_sound(VO_LINES[k][i]);
	for (new i = 0; i < GEAR_N; i++) precache_sound(GEAR_SND[i]);
	for (new i = 0; i < EQ_COUNT; i++) precache_sound(EQ_SND[i]);
	for (new i = 0; i < IT_COUNT; i++) precache_sound(ITEM_SND[i]);
	for (new i = 0; i < sizeof SFX_MISC; i++) precache_sound(SFX_MISC[i]);
	g_beamSpr = precache_model("sprites/laserbeam.spr");
	precache_model("sprites/csp_space.spr"); precache_model("sprites/csp_face.spr");   // tools/build_mapicons.py: a frame per space type / character
	precache_model("sprites/csp/map_backdrop.spr");   // tools/build_backdrop.py: under the board in the map view
	precache_model("models/csp_tile.mdl");
	hats_precache();
}

public plugin_init()
{
	register_plugin(PLUGIN, VERSION, AUTHOR);
	RegisterHookChain(RG_CBasePlayer_PreThink, "hc_nav_prethink", false);   // cursor menus (controllers, phones)
	register_forward(FM_StartFrame, "fw_startframe");                        // camera + pawn hops, every server frame
	register_forward(FM_CmdStart, "fw_nav_cmdstart");                      // analog forward/back for the cursor
	register_forward(FM_CheckVisibility, "fw_checkvis");                   // map overlay: keep the camera and pieces sent
	RegisterHam(Ham_Use, "func_button", "ham_button_use");                 // kreedz race maps: the stop-timer button finishes

	c_turns   = register_cvar("csp_turns", "15");
	c_start   = register_cvar("csp_startmoney", "800");
	c_hostage = register_cvar("csp_hostage_cost", "5000");
	c_blue    = register_cvar("csp_blue", "500");
	c_red     = register_cvar("csp_red", "750");
	c_mgwin   = register_cvar("csp_mg_win", "1500");
	c_lbase   = register_cvar("csp_loss_base", "200");
	c_lstep   = register_cvar("csp_loss_step", "200");
	c_lcap    = register_cvar("csp_loss_cap", "800");
	c_trap    = register_cvar("csp_trap", "1500");
	c_ot      = register_cvar("csp_overtime", "3");
	c_awards  = register_cvar("csp_awards", "1");     // 0 off, 1 two announced bonus stars (default), 2 classic hidden three, 3 two announced cash prizes
	c_speed   = register_cvar("csp_speed", "1.0");    // delay multiplier; 0.2 for fast bot tests
	c_debug   = register_cvar("csp_debug", "1");
	c_buyany  = register_cvar("csp_buy_anywhere", "0");
	c_voice   = register_cvar("csp_voice", "50");     // % chance a character barks a voice line on spaces, events and minigame results
	c_sfx     = register_cvar("csp_sfx", "1");        // board stingers: buys, items, ? spaces, menu clicks (0 off)
	register_cvar("csp_rings", "1");
	c_hudscale = register_cvar("csp_hud_scale", "0");   // client hud_scale pushed to humans (0 = leave alone; 2 turned text into white boxes in the browser)
	c_turntime = register_cvar("csp_turn_timeout", "45");   // s a human can sit on a board decision before the bot logic decides (0 = wait forever)                        // board space markers (TE_BEAMPOINTS); 0 for testing
	c_autobhop = register_cvar("csp_autobhop", "1");   // Bhop Course: hold jump to hop (ReGameDLL sv_autobunnyhopping)
	c_camlog = register_cvar("csp_camlog", "0");   // dev: once a second, the camera's worst one-frame jump and turn (cam_log)
	c_pawnlight = register_cvar("csp_pawnlight", "1");   // board pawns carry a steady entity light (see pawn_lights)
	c_autostart = register_cvar("csp_autostart", "20");   // s of frozen lobby after the first human joins, then the match starts by itself (0 = wait for /party)
	c_grace = register_cvar("csp_seat_grace", "90");   // s a dropped human's seat waits for them (same _csp_pid, or same name) before a bot takes it over
	c_onematch = register_cvar("csp_one_match", "0");   // 1 on lobby servers (pool-agent): one match, then everyone goes back to the lobby page
	c_podium = register_cvar("csp_podium", "1");   // the ending: podium, dance, the winner's Deagle (0 = plain results)
	c_laststand = register_cvar("csp_podium_laststand", "0");   // 1: when the Deagle shows up, 2nd-4th get knives and a 2 s last stand
	c_autojoin = register_cvar("csp_autojoin", "1");   // put new humans on a team without the team/class menus   // 1 = old every-turn buy menu as well as the buy zones

	register_srvcmd("csp_start", "cmd_start");
	register_srvcmd("csp_stop", "cmd_stop");
	register_srvcmd("csp_state", "cmd_state");
	register_srvcmd("csp_spec", "cmd_spec");
	register_srvcmd("csp_probe", "cmd_probe");
	register_srvcmd("csp_hns_arena", "cmd_hns_arena");
	register_srvcmd("csp_hns_probe", "cmd_hns_probe");
	register_srvcmd("csp_hns_corners", "cmd_hns_corners");
	register_srvcmd("csp_hns_fenceview", "cmd_hns_fenceview");
	register_srvcmd("csp_hudprobe", "cmd_hudprobe");   // dev: HUD-hide bits, suit and observer state per player
	register_srvcmd("csp_nocam", "cmd_nocam");
	register_srvcmd("csp_mapview", "cmd_mapview");   // dev: toggle the map overlay without a turn menu; "csp_mapview v" lists what's sent
	register_srvcmd("csp_force_mg", "cmd_force_mg");
	register_srvcmd("csp_botname", "cmd_botname");
	register_srvcmd("csp_stuff", "cmd_stuff");       // dev: csp_stuff <player> <command...> runs a command on that client   // dev: csp_botname <name> renames a bot (name-collision tests)
	register_srvcmd("csp_test_remote", "cmd_test_remote");
	register_srvcmd("csp_give", "cmd_give");   // dev: csp_give <seat> <item index> puts an item in that seat's inventory (0 Knife Out, 1 Bhop Script)
	register_srvcmd("csp_finish", "cmd_finish");   // dev: csp_finish [seat] ends the match now (the podium); with a seat, that seat wins
	register_srvcmd("csp_podium_aim", "cmd_pod_aim");   // dev: csp_podium_aim <place 2-4> points the armed winner's view at that pawn (scripted shooting tests)
	register_srvcmd("csp_board", "cmd_board_srv");          // csp_board <map>: switch to another board (between matches)   // dev: csp_force_mg <minigame index> for the next pick (-1 clears)   // dev: drop the director camera to compare   // dev: movement state of the active player     // dev: move every human to spectator (camera client, streams)
	register_clcmd("csp_nav", "cmd_nav");   // phones: the page's menu buttons (pick <seq> <item>, up, down, ok, back <seq>)
	register_clcmd("say /party", "cmd_start_client");
	register_clcmd("say /help", "cmd_help");
	register_clcmd("say /menu", "cmd_menu");
	register_clcmd("say /board", "cmd_board");   // pick the board map before a match     // reopen your turn menu if you closed it
	register_clcmd("say_team /help", "cmd_help");

	RegisterHookChain(RG_RoundEnd, "hc_round_end", false);
	RegisterHookChain(RG_CBasePlayer_Spawn, "hc_spawn_post", true);
	RegisterHookChain(RG_CBasePlayer_Killed, "hc_killed_post", true);
	hats_init();
	RegisterHookChain(RG_CBasePlayer_TakeDamage, "hc_takedmg_post", true);
	RegisterHookChain(RG_CBasePlayer_TakeDamage, "hc_takedmg_pre", false);   // podium: the winner's Deagle kills in one
	RegisterHookChain(RG_CSGameRules_FPlayerCanTakeDamage, "hc_can_take_damage", false);
	RegisterHookChain(RG_ThrowHeGrenade, "hc_throw_he_post", true);
	RegisterHookChain(RG_CBasePlayer_ResetMaxSpeed, "hc_reset_maxspeed_post", true);
	RegisterHookChain(RG_ShowVGUIMenu, "hc_show_vgui_menu", false);

	g_msgScoreInfo = get_user_msgid("ScoreInfo");
	register_message(get_user_msgid("TextMsg"), "msg_textmsg");
	register_event("ResetHUD", "ev_resethud", "b");   // each spawn wipes the client's HUD messages
	new const HUDTEXT_MSGS[][] = { "HudText", "HudTextPro", "HudTextArgs" };   // hints arrive as HudTextArgs
	for (new i = 0, m; i < sizeof HUDTEXT_MSGS; i++) if ((m = get_user_msgid(HUDTEXT_MSGS[i]))) register_message(m, "msg_hudtext");

	load_board();
	spawn_board_entities();
	set_task(1.0, "task_rings", TASK_RINGS, _, _, "b");
	set_task(0.5, "task_hud", TASK_HUD, _, _, "b");
	set_task(2.0, "task_seat_watch", TASK_SEATWATCH, _, _, "b");
}

public plugin_end()
{
	if (g_state != ST_IDLE) restore_cvars();
}

Float:spd(Float:t) { return t * floatmax(0.05, get_pcvar_float(c_speed)); }

dbg(const fmt[], any:...)
{
	new msg[256]; vformat(msg, charsmax(msg), fmt, 2);
	if (get_pcvar_num(c_debug)) server_print("[CSP] %s", msg);
	log_amx("%s", msg);
}

announce(const fmt[], any:...)
{
	new msg[192]; vformat(msg, charsmax(msg), fmt, 2);
	client_print_color(0, print_team_default, "^4[Party]^1 %s", msg);
	dbg("%s", msg);
}

// --------------------------------------------------------------- board --
load_board()
{
	new map[32], path[160], cfg[96];
	get_mapname(map, charsmax(map));
	get_configsdir(cfg, charsmax(cfg));
	formatex(path, charsmax(path), "%s/cs_party/boards/%s.ini", cfg, map);
	g_nodeCount = 0; g_arN = 0; g_boxN = 0; g_hnsSpChecked = false;
	arrayset(g_spN, 0, sizeof g_spN);
	new f = fopen(path, "rt");
	if (!f) { log_amx("No board for %s (%s). Generate one with board_compiler.py.", map, path); return; }

	new line[192], bool:inNodes = false;
	new sid[8], stype[16], sx[16], sy[16], sz[16], snext[24], sarea[32];
	while (!feof(f))
	{
		fgets(f, line, charsmax(line)); trim(line);
		if (!line[0] || line[0] == ';') continue;
		if (line[0] == '[') { inNodes = bool:equal(line, "[nodes]"); continue; }
		if (!inNodes)
		{
			if (equal(line, "start=", 6)) g_startNode = str_to_num(line[6]);
			else if (equal(line, "hns_arena ", 10) || equal(line, "hns_spawn ", 10)) load_hns_line(line);
			continue;
		}
		parse(line, sid, charsmax(sid), stype, charsmax(stype), sx, charsmax(sx), sy, charsmax(sy), sz, charsmax(sz), snext, charsmax(snext), sarea, charsmax(sarea));
		new id = str_to_num(sid);
		if (id < 0 || id >= MAX_NODES) continue;
		g_nodePos[id][0] = str_to_float(sx); g_nodePos[id][1] = str_to_float(sy); g_nodePos[id][2] = str_to_float(sz);
		g_nodeLetter[id] = 0;
		g_nodeShopSide[id] = SIDE_NONE;
		if (equal(stype, "start")) g_nodeType[id] = NT_START;
		else if (equal(stype, "shop", 4)) { g_nodeType[id] = NT_SHOP; g_nodeShopSide[id] = (stype[5] == 'T') ? SIDE_T : SIDE_CT; }
		else if (equal(stype, "camper")) g_nodeType[id] = NT_CAMPER;
		else if (equal(stype, "armory")) g_nodeType[id] = NT_ARMORY;
		else if (equal(stype, "vip")) g_nodeType[id] = NT_VIP;
		else if (equal(stype, "duel")) g_nodeType[id] = NT_DUEL;
		else if (equal(stype, "negotiator")) g_nodeType[id] = NT_NEGOT;
		else if (equal(stype, "red")) g_nodeType[id] = NT_RED;
		else if (equal(stype, "event")) g_nodeType[id] = NT_EVENT;
		else if (equal(stype, "site", 4)) { g_nodeType[id] = NT_SITE; g_nodeLetter[id] = stype[5]; }
		else g_nodeType[id] = NT_BLUE;
		if (g_nodeType[id] == NT_START) g_startNode = id;
		copy(g_nodeArea[id], charsmax(g_nodeArea[]), sarea);
		new a[8], b[8];
		g_nodeNextN[id] = 1;
		if (contain(snext, ",") != -1) { strtok(snext, a, charsmax(a), b, charsmax(b), ','); g_nodeNext[id][0] = str_to_num(a); g_nodeNext[id][1] = str_to_num(b); g_nodeNextN[id] = 2; }
		else g_nodeNext[id][0] = str_to_num(snext);
		if (id + 1 > g_nodeCount) g_nodeCount = id + 1;
	}
	fclose(f);

	// all-pairs forward distance (BFS)
	new q[MAX_NODES];
	for (new s = 0; s < g_nodeCount; s++)
	{
		for (new i = 0; i < g_nodeCount; i++) g_dist[s][i] = 999;
		g_dist[s][s] = 0;
		new qh = 0, qt = 0; q[qt++] = s;
		while (qh < qt)
		{
			new u = q[qh++];
			for (new k = 0; k < g_nodeNextN[u]; k++)
			{
				new v = g_nodeNext[u][k];
				if (g_dist[s][v] == 999) { g_dist[s][v] = g_dist[s][u] + 1; q[qt++] = v; }
			}
		}
	}
	g_candCount = 0;
	for (new i = 0; i < g_nodeCount; i++)
		if (g_nodeType[i] == NT_BLUE && g_dist[g_startNode][i] >= 4 && g_nodeNextN[i] == 1)
			g_candidates[g_candCount++] = i;
	dbg("Board %s loaded: %d spaces, %d hostage spots.", map, g_nodeCount, g_candCount);
}

hns_arena_index(const name[], bool:create)
{
	for (new a = 0; a < g_arN; a++) if (equal(g_arName[a], name)) return a;
	if (!create || g_arN >= MAX_AR) return -1;
	copy(g_arName[g_arN], charsmax(g_arName[]), name);
	return g_arN++;
}

// hns_arena "name" x1 y1 z1 x2 y2 z2   |   hns_spawn "name" x y z
load_hns_line(const line[])
{
	new kind[12], name[32], v[6][16];
	parse(line, kind, charsmax(kind), name, charsmax(name), v[0], 15, v[1], 15, v[2], 15, v[3], 15, v[4], 15, v[5], 15);
	new bool:isBox = kind[4] == 'a';
	new a = hns_arena_index(name, isBox);
	if (a < 0) return;
	if (isBox)
	{
		if (g_boxN >= MAX_BOX) return;
		for (new k = 0; k < 6; k++) g_box[g_boxN][k] = str_to_float(v[k]);
		for (new k = 0; k < 3; k++) if (g_box[g_boxN][k] > g_box[g_boxN][k + 3]) { new Float:t = g_box[g_boxN][k]; g_box[g_boxN][k] = g_box[g_boxN][k + 3]; g_box[g_boxN][k + 3] = t; }
		g_boxAr[g_boxN++] = a;
	}
	else if (g_spN[a] < MAX_SP)
	{
		for (new k = 0; k < 3; k++) g_sp[a][g_spN[a]][k] = str_to_float(v[k]);
		g_spN[a]++;
	}
}

spawn_board_entities()
{
	g_cam = create_entity("info_target");
	if (g_cam)
	{
		entity_set_string(g_cam, EV_SZ_classname, "csp_camera");
		entity_set_model(g_cam, "models/rpgrocket.mdl");
		entity_set_size(g_cam, Float:{0.0,0.0,0.0}, Float:{0.0,0.0,0.0});
		entity_set_int(g_cam, EV_INT_movetype, MOVETYPE_NOCLIP);
		entity_set_int(g_cam, EV_INT_solid, SOLID_NOT);
		entity_set_int(g_cam, EV_INT_rendermode, kRenderTransColor);
		entity_set_float(g_cam, EV_FL_renderamt, 0.0);
	}
	g_hostageEnt = create_entity("info_target");
	if (g_hostageEnt)
	{
		entity_set_string(g_hostageEnt, EV_SZ_classname, "csp_hostage");
		entity_set_model(g_hostageEnt, "models/hostage.mdl");
		entity_set_int(g_hostageEnt, EV_INT_solid, SOLID_NOT);
		entity_set_int(g_hostageEnt, EV_INT_movetype, MOVETYPE_NONE);
		entity_set_int(g_hostageEnt, EV_INT_effects, EF_NODRAW);
		entity_set_int(g_hostageEnt, EV_INT_sequence, 0);
		entity_set_float(g_hostageEnt, EV_FL_framerate, 1.0);
		entity_set_float(g_hostageEnt, EV_FL_animtime, get_gametime());
		entity_set_int(g_hostageEnt, EV_INT_renderfx, kRenderFxGlowShell);
		entity_set_vector(g_hostageEnt, EV_VEC_rendercolor, Float:{255.0, 210.0, 90.0});
		entity_set_float(g_hostageEnt, EV_FL_renderamt, 8.0);
	}
	for (new i = 0; i < MAX_NODES; i++) g_trapEnt[i] = 0;
	for (new i = 0; i < g_nodeCount; i++)
	{
		new mdl[48], Float:lift = 30.0, bool:spin = true;
		switch (g_nodeType[i])
		{
			case NT_SHOP:   copy(mdl, charsmax(mdl), g_nodeShopSide[i] == SIDE_T ? "models/w_ak47.mdl" : "models/w_m4a1.mdl");
			case NT_CAMPER: { copy(mdl, charsmax(mdl), "models/w_awp.mdl"); lift = 4.0; spin = false; }
			case NT_ARMORY: copy(mdl, charsmax(mdl), "models/w_kevlar.mdl");
			case NT_DUEL:   copy(mdl, charsmax(mdl), "models/w_deagle.mdl");
			case NT_NEGOT:  copy(mdl, charsmax(mdl), "models/w_backpack.mdl");
			case NT_VIP:    { copy(mdl, charsmax(mdl), "models/player/vip/vip.mdl"); lift = 36.0; spin = false; }
			default: continue;
		}
		new e = create_entity("info_target");
		if (!e) continue;
		entity_set_string(e, EV_SZ_classname, "csp_prop");
		entity_set_model(e, mdl);
		entity_set_int(e, EV_INT_solid, SOLID_NOT);
		entity_set_int(e, EV_INT_movetype, MOVETYPE_NOCLIP);
		new Float:o[3]; o = g_nodePos[i]; o[2] += lift;
		// park props a little off the space so pawns don't stand inside them
		new m = g_nodeNext[i][0], Float:d[3]; xs_vec_sub_simple(g_nodePos[m], g_nodePos[i], d);
		new Float:l = vector_length(d); if (l > 1.0) { o[0] -= d[1] / l * 34.0; o[1] += d[0] / l * 34.0; }
		entity_set_origin(e, o);
		if (spin) entity_set_vector(e, EV_VEC_avelocity, Float:{0.0, 60.0, 0.0});
		if (g_nodeType[i] == NT_VIP) { entity_set_float(e, EV_FL_framerate, 1.0); entity_set_float(e, EV_FL_animtime, get_gametime()); }
		entity_set_int(e, EV_INT_renderfx, kRenderFxGlowShell);
		new Float:col[3]; col[0] = 255.0; col[1] = 255.0; col[2] = 255.0;
		if (g_nodeType[i] == NT_SHOP) { col[0] = 127.0; col[1] = 211.0; col[2] = 107.0; }
		if (g_nodeType[i] == NT_CAMPER) { col[0] = 200.0; col[1] = 30.0; col[2] = 20.0; }
		entity_set_vector(e, EV_VEC_rendercolor, col);
		entity_set_float(e, EV_FL_renderamt, 4.0);
		g_propEnt[i] = e;
	}
	// a solid hex tile on the floor of every space: one skin per space type (models/csp_tile.mdl, NT_* order),
	// fullbright so map lighting can't wash it out, label turned to read along the path
	for (new i = 0; i < g_nodeCount; i++)
	{
		g_tileEnt[i] = 0;
		new e = create_entity("info_target");
		if (!e) continue;
		entity_set_string(e, EV_SZ_classname, "csp_tile");
		entity_set_model(e, "models/csp_tile.mdl");
		entity_set_int(e, EV_INT_solid, SOLID_NOT);
		entity_set_int(e, EV_INT_movetype, MOVETYPE_NONE);
		new Float:o[3]; o = g_nodePos[i]; o[2] += 0.5;
		entity_set_origin(e, o);
		new m = g_nodeNext[i][0], Float:d[3], Float:ang[3]; xs_vec_sub_simple(g_nodePos[m], g_nodePos[i], d); d[2] = 0.0;
		if (vector_length(d) > 1.0) { vector_to_angle(d, ang); ang[0] = 0.0; ang[2] = 0.0; entity_set_vector(e, EV_VEC_angles, ang); }
		entity_set_int(e, EV_INT_skin, g_nodeType[i]);
		g_tileEnt[i] = e;
	}
	for (new k = 0; k < sizeof g_diceEnt; k++)
	{
		new e = create_entity("info_target");
		if (!e) continue;
		entity_set_string(e, EV_SZ_classname, "csp_case");
		entity_set_model(e, "models/csp_case.mdl");
		entity_set_size(e, Float:{-18.0, -18.0, -18.0}, Float:{18.0, 18.0, 18.0});
		entity_set_int(e, EV_INT_solid, SOLID_NOT);
		entity_set_int(e, EV_INT_movetype, MOVETYPE_NOCLIP);
		entity_set_int(e, EV_INT_rendermode, kRenderTransTexture);
		entity_set_int(e, EV_INT_effects, EF_NODRAW);
		if (k >= REEL_WINDOW) switch ((k - REEL_WINDOW) % 4)   // csp_case.mdl bodies: 1 strip, 2 marker, 3-7 glow by rarity, 8-17 the number 0-9
		{
			case 0: { entity_set_int(e, EV_INT_body, 1); entity_set_float(e, EV_FL_renderamt, 225.0); }
			case 1: { entity_set_int(e, EV_INT_body, 2); entity_set_int(e, EV_INT_rendermode, kRenderNormal); }
			case 2: { entity_set_int(e, EV_INT_body, 3); entity_set_int(e, EV_INT_rendermode, kRenderTransAdd); }
			case 3: { entity_set_int(e, EV_INT_body, 8); entity_set_int(e, EV_INT_rendermode, kRenderNormal); }
		}
		g_diceEnt[k] = e;
	}
	map_overlay_spawn();
}

// colored hexagon on the floor of every space, redrawn before it fades
public task_rings()
{
	new Float:now = get_gametime();
	// (this task ticks once a second: half a second of slack keeps the sweeps ring_every() apart, not a tick later)
	if (g_nodeCount == 0 || g_boardHidden || !get_cvar_num("csp_rings") || (now - g_ringsAt) < ring_every() - 0.5 && g_ringsAt > 0.0) return;
	g_ringsAt = now;
	// one space per 0.1 s (AMXX's real timer resolution; "0.03 apart" bunched ~45 beams into each frame).
	// A client that renders slowly gets few server packets, and a burst like that overflows its 4 KB datagram.
	for (new i = 0; i < g_nodeCount; i++) set_task(0.1 * float(i + 1), "task_ring_one", TASK_RINGS + 1 + i);
}

public task_ring_one(taskid)
{
	new n = taskid - TASK_RINGS - 1;
	if (n < 0 || n >= g_nodeCount || g_boardHidden) return;
	// Beams can't be taken back once sent, so they must not outlive the board. During a minigame intro a dash
	// only lives until the fight starts; on the board, one redraw period and a second.
	new Float:life = ring_every() + 1.0;
	if (g_state == ST_MG_INTRO) { life = floatmin(life, g_introEnd - get_gametime()); if (life < 0.2) return; }
	new Float:a[3], Float:c[3];   // the tiles mark the spaces; beams only draw the path between them
	// dotted link toward the next space(s)
	for (new k = 0; k < g_nodeNextN[n]; k++)
	{
		new m = g_nodeNext[n][k];
		new Float:d[3]; xs_vec_sub_simple(g_nodePos[m], g_nodePos[n], d);
		new Float:len = vector_length(d);
		if (len < 1.0) continue;
		for (new j = 1; j < 4; j++)
		{
			new Float:f0 = (float(j) / 4.0) - (6.0 / len), Float:f1 = (float(j) / 4.0) + (6.0 / len);
			a[0] = g_nodePos[n][0] + d[0] * f0; a[1] = g_nodePos[n][1] + d[1] * f0; a[2] = g_nodePos[n][2] + d[2] * f0 + 1.0;
			c[0] = g_nodePos[n][0] + d[0] * f1; c[1] = g_nodePos[n][1] + d[1] * f1; c[2] = g_nodePos[n][2] + d[2] * f1 + 1.0;
			beam(a, c, 185, 159, 108, 6, life);
		}
	}
}

// redraw period: every space gets one 0.1 s slot, plus slack, in whole seconds (task_rings ticks once a second).
// Kept short so the last dashes are gone soon after the board is hidden for a minigame (they used to live 8 s).
Float:ring_every() { new Float:t = float(floatround(0.1 * float(g_nodeCount) + 0.5, floatround_ceil)); return t < 3.0 ? 3.0 : t; }

xs_vec_sub_simple(const Float:a[3], const Float:b[3], Float:out[3]) { out[0] = a[0] - b[0]; out[1] = a[1] - b[1]; out[2] = a[2] - b[2]; }
xs_vec_add_simple(const Float:a[3], const Float:b[3], Float:out[3]) { out[0] = a[0] + b[0]; out[1] = a[1] + b[1]; out[2] = a[2] + b[2]; }

beam(const Float:a[3], const Float:b[3], r, g, bl, width, Float:life)
{
	message_begin(MSG_BROADCAST, SVC_TEMPENTITY);
	write_byte(TE_BEAMPOINTS);
	engfunc(EngFunc_WriteCoord, a[0]); engfunc(EngFunc_WriteCoord, a[1]); engfunc(EngFunc_WriteCoord, a[2]);
	engfunc(EngFunc_WriteCoord, b[0]); engfunc(EngFunc_WriteCoord, b[1]); engfunc(EngFunc_WriteCoord, b[2]);
	write_short(g_beamSpr); write_byte(0); write_byte(0);
	write_byte(clamp(floatround(life * 10.0), 1, 255));   // tenths of a second
	write_byte(width); write_byte(0);
	write_byte(r); write_byte(g); write_byte(bl);
	write_byte(255); write_byte(0);
	message_end();
}

// ------------------------------------------------------------- seating --
public cmd_menu(id) { new s = seat_of(id); if (s >= 0 && s == g_cur && g_state == ST_BOARD && !g_diceOpen) show_turn_menu(s); return PLUGIN_HANDLED; }
public cmd_help(id) { show_motd(id, "motd.txt", "CS Party"); return PLUGIN_HANDLED; }
public cmd_start_client(id) { if (g_state == ST_IDLE) { lobby_close(); match_start(); } return PLUGIN_HANDLED; }
public cmd_start() { lobby_close(); match_start(); return PLUGIN_HANDLED; }

// ---------------------------------------------------------------- board picker --
// Every map with a board .ini (and the .bsp to go with it) can host a match. Between matches anyone
// can switch: say /board, or csp_board <map> from the server.
list_boards(names[][32], max)
{
	new cfg[96], dir[128], file[64], n = 0;
	get_configsdir(cfg, charsmax(cfg));
	formatex(dir, charsmax(dir), "%s/cs_party/boards", cfg);
	new h = open_dir(dir, file, charsmax(file));
	if (!h) return 0;
	do {
		new len = strlen(file);
		if (len < 5 || !equali(file[len - 4], ".ini") || n >= max) continue;
		file[len - 4] = 0;
		new bsp[80]; formatex(bsp, charsmax(bsp), "maps/%s.bsp", file);
		if (!file_exists(bsp)) continue;
		new at = n++;                                        // keep the list sorted
		while (at > 0 && strcmp(names[at - 1], file) > 0) { copy(names[at], 31, names[at - 1]); at--; }
		copy(names[at], 31, file);
	} while (next_file(h, file, charsmax(file)));
	close_dir(h);
	return n;
}

bool:switch_board(const map[])
{
	if (g_state != ST_IDLE) return false;
	new cur[32]; get_mapname(cur, charsmax(cur));
	if (equali(cur, map)) return true;
	new names[NAV_MAX - 1][32], n = list_boards(names, sizeof names), ok = false;
	for (new i = 0; i < n; i++) if (equali(names[i], map)) ok = true;
	if (!ok) return false;
	announce("Next board: %s. Changing map...", map);
	new arg[32]; copy(arg, charsmax(arg), map);
	set_task(3.0, "task_changelevel_board", TASK_FLOW, arg, sizeof arg);
	return true;
}
public task_changelevel_board(const map[]) { server_cmd("changelevel %s", map); }

public cmd_board_srv()
{
	new map[32]; read_argv(1, map, charsmax(map));
	if (!switch_board(map)) server_print("[CSP] can't switch to %s (match running, or no board/bsp for it)", map);
	return PLUGIN_HANDLED;
}

public cmd_board(id)
{
	if (g_state != ST_IDLE) { client_print(id, print_chat, "[CS Party] The board can only change between matches."); return PLUGIN_HANDLED; }
	new names[NAV_MAX - 1][32], n = list_boards(names, sizeof names), cur[32], line[64];
	get_mapname(cur, charsmax(cur));
	new m = menu_create("\yPick a board", "mh_board");
	for (new i = 0; i < n; i++)
	{
		formatex(line, charsmax(line), equali(names[i], cur) ? "%s \d(this one)" : "%s", names[i]);
		menu_additem(m, line, names[i]);
	}
	menu_additem(m, "Done", "0");
	menu_setprop(m, MPROP_EXIT, MEXIT_NEVER);
	nav_show(id, m, "mh_board");
	return PLUGIN_HANDLED;
}

public mh_board(id, m, item)
{
	if (item < 0 && (g_navRedraw[id] || g_navPicking)) return PLUGIN_HANDLED;
	new info[32], acc, name[2], cb;
	if (item >= 0) menu_item_getinfo(m, item, acc, info, charsmax(info), name, charsmax(name), cb);
	menu_destroy(m);
	if (item >= 0 && !equal(info, "0")) switch_board(info);
	return PLUGIN_HANDLED;
}
public cmd_stop() { match_abort(); return PLUGIN_HANDLED; }

public cmd_hudprobe()
{
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id)) continue;
		new nm[32]; get_user_name(id, nm, charsmax(nm));
		server_print("[CSP] hud %s: state %d alive %d hide %d clienthide %d suit %d iuser1 %d", nm, g_state, is_user_alive(id),
			get_member(id, m_iHideHUD), get_member(id, m_iClientHideHUD), (get_entvar(id, var_weapons) & (1 << 31)) ? 1 : 0,
			get_entvar(id, var_iuser1));
	}
	return PLUGIN_HANDLED;
}

public cmd_probe()
{
	server_print("[CSP] probe state=%d freeze=%d", g_state, get_member_game(m_bFreezePeriod));
	for (new s = 0; s < SEATS; s++)
	{
		new id = g_seatPlayer[s];
		if (!is_user_connected(id)) { server_print("[CSP] probe seat%d %s: not connected", s, g_seatName[s]); continue; }
		new Float:o[3]; entity_get_vector(id, EV_VEC_origin, o);
		new Float:v[3]; entity_get_vector(id, EV_VEC_velocity, v);
		server_print("[CSP] probe seat%d %s: id=%d team=%d join=%d menu=%d obs=%d dead=%d spawns=%d", s, g_seatName[s], id, get_member(id, m_iTeam), get_member(id, m_iJoiningState), get_member(id, m_iMenu), entity_get_int(id, EV_INT_iuser1), entity_get_int(id, EV_INT_deadflag), get_member(id, m_iNumSpawns));
		server_print("[CSP] probe seat%d %s: alive=%d solid=%d onground=%d frozen=%d maxspd=%.0f vel=%.0f %.0f clear=%d pos=%.0f %.0f %.0f", s, g_seatName[s], is_user_alive(id),
			entity_get_int(id, EV_INT_solid), (entity_get_int(id, EV_INT_flags) & FL_ONGROUND) != 0, (entity_get_int(id, EV_INT_flags) & FL_FROZEN) != 0,
			get_entvar(id, var_maxspeed), v[0], v[1], spot_clear(o), o[0], o[1], o[2]);
	}
	return PLUGIN_HANDLED;
}

new g_forceMg = -1;
new g_mgPlayed[MG_COUNT], g_mgLast = -1;   // pick_minigame's variety memory, kept across map changes
public cmd_force_mg() { new a[8]; read_argv(1, a, charsmax(a)); g_forceMg = str_to_num(a); server_print("[CSP] next minigame forced to %d", g_forceMg); return PLUGIN_HANDLED; }

public cmd_give() { new a[8], s, it; read_argv(1, a, charsmax(a)); s = str_to_num(a); read_argv(2, a, charsmax(a)); it = str_to_num(a); if (s < 0 || s >= SEATS || it < 0 || it >= IT_COUNT) return PLUGIN_HANDLED; server_print("[CSP] seat %d gets %s: %s", s, ITEM_NAME[it], give_item(s, it) ? "ok" : "inventory full"); return PLUGIN_HANDLED; }

public cmd_finish()
{
	if (g_state != ST_BOARD || g_diceOpen) { server_print("[CSP] csp_finish: only on the board between rolls"); return PLUGIN_HANDLED; }
	if (read_argc() > 1) { new a[8]; read_argv(1, a, charsmax(a)); new s = str_to_num(a); if (s >= 0 && s < SEATS) g_stars[s] += 100; }
	remove_task(TASK_FLOW); g_hopActive = false;
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || is_user_bot(id)) continue;
		if (g_navMenu[id]) { g_wdCancel = true; menu_cancel(id); g_wdCancel = false; }
		nav_end(id); show_menu(id, 0, " ", 0);
	}
	flow_finish();
	return PLUGIN_HANDLED;
}
public cmd_pod_aim()
{
	new a[8]; read_argv(1, a, charsmax(a));
	new k = str_to_num(a) - 1, w = g_seatPlayer[g_podSeat[0]];
	if (!g_podArmed || k < 1 || k >= SEATS || !is_user_alive(w)) { server_print("[CSP] csp_podium_aim: no armed winner, or no such place"); return PLUGIN_HANDLED; }
	new t = g_seatPlayer[g_podSeat[k]];
	if (!is_user_alive(t)) { server_print("[CSP] csp_podium_aim: place %d is down", k + 1); return PLUGIN_HANDLED; }
	new Float:eye[3], Float:ofs[3], Float:to[3], Float:d[3], Float:ang[3];
	entity_get_vector(w, EV_VEC_origin, eye); entity_get_vector(w, EV_VEC_view_ofs, ofs); xs_vec_add_simple(eye, ofs, eye);
	entity_get_vector(t, EV_VEC_origin, to); to[2] += 8.0;   // chest
	xs_vec_sub_simple(to, eye, d); vector_to_angle(d, ang);
	if (ang[0] > 180.0) ang[0] -= 360.0;
	ang[0] = -ang[0];   // view pitch: down is positive
	entity_set_vector(w, EV_VEC_v_angle, ang); entity_set_vector(w, EV_VEC_angles, ang);   // svc_setangle sends pev->angles
	entity_set_int(w, EV_INT_fixangle, 1);
	server_print("[CSP] winner aims at place %d (pitch %.1f yaw %.1f)", k + 1, ang[0], ang[1]);
	return PLUGIN_HANDLED;
}
public cmd_nocam() { remove_task(TASK_CAM); release_cameras(); server_print("[CSP] camera released"); return PLUGIN_HANDLED; }

// dev: skip the board and go straight to a minigame map. csp_test_remote <mg index> [1v3|ffa] [map]
// 1v3 puts seat 0 alone on T against the other three. [map] plays that map instead of a pool draw, to check
// one pool map on its own (any map with a zone .ini and a .bsp the server can load). "csp_test_remote pools" lists them.
public cmd_test_remote()
{
	new a[8]; read_argv(1, a, charsmax(a));
	if (equal(a, "pools")) { list_pools(); return PLUGIN_HANDLED; }
	new mg = str_to_num(a);
	if (mg < 0 || mg >= MG_COUNT || !MG_MAP[mg][0]) { server_print("[CSP] not a map minigame"); return PLUGIN_HANDLED; }
	new map[32], why[64]; read_argv(3, map, charsmax(map));
	if (map[0] && !race_map_ok(map, why, charsmax(why))) { server_print("[CSP] can't play %s: %s", map, why); return PLUGIN_HANDLED; }
	if (map[0] && !race_map_nav(map)) server_print("[CSP] warning: %s has no .nav, so no bots will join it", map);
	if (g_state == ST_IDLE) { match_start(); remove_task(TASK_FLOW); }
	if (g_state == ST_IDLE) return PLUGIN_HANDLED;
	new f[8]; read_argv(2, f, charsmax(f)); new bool:solo = bool:equal(f, "1v3");
	g_mg = mg; g_mgFmt = solo ? FMT_1V3 : FMT_FFA; g_cont = CONT_NEXT_TURN;
	if (map[0]) set_race_map(map); else choose_race_map(mg);
	for (new s = 0; s < SEATS; s++) { g_mgIn[s] = true; g_mgSide[s] = (solo && s == 0) ? SIDE_T : SIDE_CT; }
	go_remote();
	return PLUGIN_HANDLED;
}

public cmd_spec()
{
	for (new id = 1; id <= MaxClients; id++)
		if (is_user_connected(id) && !is_user_bot(id)) client_cmd(id, "jointeam 6");
	return PLUGIN_HANDLED;
}

public cmd_stuff()
{
	new who[32], line[128]; read_argv(1, who, charsmax(who)); read_args(line, charsmax(line));
	new id = find_player("bl", who); if (!id) { server_print("[CSP] no player %s", who); return PLUGIN_HANDLED; }
	replace(line, charsmax(line), who, ""); trim(line); remove_quotes(line);
	client_cmd(id, "%s", line); server_print("[CSP] stuffed %s: %s", who, line);
	return PLUGIN_HANDLED;
}

public cmd_botname()
{
	new nm[32]; read_argv(1, nm, charsmax(nm));
	for (new id = 1; id <= MaxClients; id++) if (is_user_connected(id) && is_user_bot(id) && seat_of(id) < 0) { set_user_info(id, "name", nm); return PLUGIN_HANDLED; }
	for (new id = 1; id <= MaxClients; id++) if (is_user_connected(id) && is_user_bot(id)) { set_user_info(id, "name", nm); break; }
	return PLUGIN_HANDLED;
}

public cmd_state()
{
	server_print("[CSP] state=%d turn=%d/%d cur=%d hostage=%d", g_state, g_turn, g_maxTurns, g_cur, g_hostage);
	for (new s = 0; s < SEATS; s++)
	{
		new who[32] = "-", ppid[24] = "-"; if (g_seatPlayer[s] && is_user_connected(g_seatPlayer[s])) { get_user_name(g_seatPlayer[s], who, charsmax(who)); pid_of(g_seatPlayer[s], ppid, charsmax(ppid)); }
		server_print("[CSP]  seat%d %s (%s) owner=%s pid=%s player=%s%s ppid=%s pos=%d $%d *%d W%d items=%d streak=%d", s, g_seatName[s], SKIN_NAME[g_seatSkin[s]],
			g_seatOwner[s][0] ? g_seatOwner[s] : "-", g_seatPid[s][0] ? g_seatPid[s] : "-", who, (g_seatPlayer[s] && is_user_connected(g_seatPlayer[s]) && is_user_bot(g_seatPlayer[s])) ? "[bot]" : "",
			ppid[0] ? ppid : "-", g_pos[s], g_money[s], g_stars[s], g_mgWins[s], g_itemN[s], g_streak[s]);
	}
	return PLUGIN_HANDLED;
}

// [CSPEV] <name> <json>: match events for the pool-agent (web/pool-agent.js), which tails this server's console
// (docker logs) and ships them to the lobby Worker. No names or ids in them, characters only, except seat_result
// (lobby pid, for PHATT ID results; the agent keeps it out of analytics). Frees o.
csp_event(const name[], JSON:o)
{
	new buf[400]; json_serial_to_string(o, buf, charsmax(buf)); json_free(o);
	server_print("[CSPEV] %s %s", name, buf);
}
// humans on the server now, not counting `leaving` (client_disconnected runs while they still count as connected)
humans_event(leaving)
{
	new n = 0; for (new p = 1; p <= MaxClients; p++) if (p != leaving && is_user_connected(p) && !is_user_bot(p)) n++;
	new JSON:o = json_init_object(); jnum(o, "n", n); csp_event("humans", o);
}
public task_back_to_lobby(taskid) { new id = taskid - TASK_RACE - 340; if (is_user_connected(id)) client_cmd(id, "echo CSP_BACK_TO_LOBBY"); }

match_start()
{
	if (g_nodeCount == 0) { server_print("[CSP] No board for this map."); return; }
	if (g_state != ST_IDLE) { server_print("[CSP] Match already running."); return; }
	new players[32], n; get_players(players, n, "h");     // humans first, then bots
	new seat = 0;
	for (new pass = 0; pass < 2 && seat < SEATS; pass++)
	{
		for (new i = 0; i < n && seat < SEATS; i++)
		{
			new id = players[i];
			if (!is_user_connected(id)) continue;
			if ((pass == 0) == bool:is_user_bot(id))   // pass 0 humans, pass 1 bots
				continue;
			new TeamName:tm = get_member(id, m_iTeam);
			if (tm != TEAM_TERRORIST && tm != TEAM_CT) continue;   // spectators watch, they don't get a seat
			g_seatPlayer[seat] = id; g_seatBot[seat] = bool:is_user_bot(id);
			get_user_name(id, g_seatName[seat], charsmax(g_seatName[]));
			if (is_user_bot(id)) { g_seatOwner[seat][0] = 0; g_seatPid[seat][0] = 0; }
			else { seat_own(seat, id); copy(g_seatName[seat], charsmax(g_seatName[]), g_seatOwner[seat]); }
			seat++;
		}
	}
	if (seat < SEATS) { server_print("[CSP] Need %d players (bots count). Have %d. Try bot_quota 4.", SEATS, seat); return; }

	// Characters: a human's pick from the join screen (setinfo _csp_char 0-7) is honoured first come, first
	// served in seat order; everyone else, and anyone whose pick was taken, draws from what's left.
	new skins[SK_COUNT]; for (new i = 0; i < SK_COUNT; i++) skins[i] = i;
	for (new i = SK_COUNT - 1; i > 0; i--) { new j = random(i + 1), t = skins[i]; skins[i] = skins[j]; skins[j] = t; }
	new bool:taken[SK_COUNT], want[SEATS];
	for (new s = 0; s < SEATS; s++)
	{
		want[s] = g_seatBot[s] ? -1 : char_pick(g_seatPlayer[s]);
		if (want[s] >= 0 && taken[want[s]]) { client_print(g_seatPlayer[s], print_chat, "[CS Party] %s was already picked. You got a random character.", SKIN_NAME[want[s]]); want[s] = -1; }
		if (want[s] >= 0) taken[want[s]] = true;
	}
	for (new s = 0, k = 0; s < SEATS; s++)
	{
		if (want[s] < 0) { while (taken[skins[k]]) k++; want[s] = skins[k]; taken[want[s]] = true; }
	}
	for (new s = 0; s < SEATS; s++)
	{
		g_seatSkin[s] = want[s];
		g_money[s] = get_pcvar_num(c_start); g_maxMoney[s] = g_money[s]; g_spent[s] = 0; g_moved[s] = 0; g_c4Take[s] = 0;
		g_stars[s] = 0; g_itemN[s] = 0; g_streak[s] = 0; g_mgWins[s] = 0; g_reds[s] = 0; g_seatAwards[s] = 0; g_seatTmo[s] = 0;
		g_pos[s] = g_startNode; g_lastColor[s] = SIDE_NONE; g_flashed[s] = 0; g_smoke[s] = false; g_extraCrates[s] = 0; g_rigged[s] = 0;
		g_gPrim[s] = -1; g_gSec[s] = -1; g_gArmor[s] = 0; g_gFlash[s] = 0; g_gHE[s] = 0; g_gSmoke[s] = 0; g_gKit[s] = false;
	}
	for (new i = 0; i < MAX_NODES; i++) g_traps[i] = -1;
	for (new m = 0; m < MG_COUNT; m++) g_mgPlayed[m] = 0;
	g_mgLast = -1; g_mapsUsed[0] = 0;
	g_turn = 1; g_maxTurns = get_pcvar_num(c_turns); g_cur = 0;
	for (new k = 0; k < SEATS; k++) { g_waitKind[k] = W_NONE; g_waitLast[k] = W_NONE; }
	move_hostage();
	save_cvars();
	apply_match_cvars();
	announce("Match start. %d turns. Hostages are in %s.", g_maxTurns, g_nodeArea[g_hostage]);
	client_cmd(0, "echo CSP_THEME_STOP");
	draw_awards();
	for (new s = 0; s < SEATS; s++) announce("%s plays %s.", g_seatName[s], SKIN_NAME[g_seatSkin[s]]);
	enter_board();
	set_task(spd(4.0), "flow_begin_seat", TASK_FLOW);
	g_matchBegan = get_systime();
	new JSON:o = json_init_object(), JSON:ch = json_init_array(), humans = 0;
	for (new s = 0; s < SEATS; s++) { json_array_append_string(ch, SKIN_NAME[g_seatSkin[s]]); if (!g_seatBot[s]) humans++; }
	json_object_set_string(o, "board", g_boardMap); jnum(o, "humans", humans); jnum(o, "bots", SEATS - humans); jnum(o, "turns", g_maxTurns);
	json_object_set_value(o, "chars", ch); json_free(ch);
	csp_event("match_started", o);
}

apply_match_cvars()
{
	set_cvar_num("mp_autoteambalance", 0); set_cvar_num("mp_limitteams", 0);   // or zBot kicks seated bots to "balance" our sides
	set_cvar_num("mp_autokick", 0);                                          // watching the board is "idle" to CS
	set_cvar_num("mp_freezetime", 0); set_cvar_num("mp_freezetime_jump", 1);  // crates need jumps; minigames get an intro card instead
	set_cvar_num("bot_join_after_player", 0);
	set_cvar_num("mp_timelimit", 0); set_cvar_num("mp_maxrounds", 0);         // game.cfg's 20-minute rotation would eat the board mid-party
	set_cvar_num("mp_winlimit", 0);
	set_cvar_num("sv_maxupdaterate", 60); set_cvar_num("sv_minupdaterate", 30);   // the director camera is an entity: smooth needs updates
}

match_abort()
{
	if (g_state == ST_IDLE) return;
	if (g_state != ST_END) { new JSON:o = json_init_object(); jnum(o, "turn", g_turn); jnum(o, "secs", g_matchBegan ? get_systime() - g_matchBegan : -1); csp_event("match_aborted", o); }
	remove_task(TASK_FLOW); remove_task(TASK_CAM); remove_task(TASK_DICE); for (new k = 1; k <= 3; k++) remove_task(TASK_DICE + k); remove_task(TASK_RACE); g_hopActive = false;
	remove_task(TASK_RACE + 1); remove_task(TASK_RACE + 2);   // a running race and its changelevel
	for (new k = 0; k < SEATS; k++) { g_waitKind[k] = W_NONE; g_waitLast[k] = W_NONE; }
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || is_user_bot(id)) continue;
		if (g_navMenu[id]) { g_wdCancel = true; menu_cancel(id); g_wdCancel = false; }
		nav_end(id); show_menu(id, 0, " ", 0);
		if (g_lateSpec[id]) set_task(2.0, "task_autojoin", TASK_RACE + 100 + id);   // the match they waited out is over
	}
	delete_state();
	for (new k = 0; k < sizeof g_diceEnt; k++) if (is_valid_ent(g_diceEnt[k])) entity_set_int(g_diceEnt[k], EV_INT_effects, EF_NODRAW);
	g_diceOpen = false;
	g_state = ST_IDLE;
	pod_clear();
	board_music(false);
	restore_cvars();
	clear_traps();
	entity_set_int(g_hostageEnt, EV_INT_effects, EF_NODRAW);
	for (new s = 0; s < SEATS; s++) if (is_user_connected(g_seatPlayer[s])) { attach_view(g_seatPlayer[s], g_seatPlayer[s]); unfreeze(g_seatPlayer[s]); }
	set_cvar_num("sv_airaccelerate", 10); set_cvar_num("sv_autobunnyhopping", 0);   // stopped mid-race: no surf air control on the board
	announce("Match stopped.");
	// stopped on a race map: there's no board here, so the next /party would fail. Go back to the board.
	if (g_nodeCount == 0) { set_task(3.0, "task_abort_home", TASK_FLOW); return; }
	// Back to the frozen lobby, not plain CS: only autojoin opened it, and the seated humans are on teams already,
	// so after a match they stood around unfrozen with the bots hunting them until someone said /party.
	if (get_pcvar_num(c_autostart) > 0)
		for (new id = 1; id <= MaxClients; id++)
		{
			if (!is_user_connected(id) || is_user_bot(id)) continue;
			new TeamName:tm = get_member(id, m_iTeam);
			if (tm == TEAM_TERRORIST || tm == TEAM_CT) { lobby_open(); break; }
		}
}
public task_abort_home()
{
	new home[32] = "de_dust2";
	if (g_boardMap[0] && !equal(g_boardMap, "csp_", 4)) copy(home, charsmax(home), g_boardMap);
	announce("Back to %s.", home);
	server_cmd("changelevel %s", home);
}

// Board music: the browser page loops the board tracks on CSP_MUSIC_BOARD and fades them out on CSP_MUSIC_OFF
// (minigames, the results, a stopped match). Anyone joining while the board is up gets the cue again; that
// includes everyone reconnecting across the changelevel back from an own-map minigame.
new bool:g_boardMusic;
board_music(bool:on)
{
	g_boardMusic = on;
	if (on) client_cmd(0, "echo CSP_MUSIC_BOARD");
	else client_cmd(0, "echo CSP_MUSIC_OFF");
}
public task_music_cue(taskid)
{
	new id = taskid - TASK_RACE - 220;
	if (g_boardMusic && is_user_connected(id)) client_cmd(id, "echo CSP_MUSIC_BOARD");
}

new Float:g_seatLeftAt[SEATS], bool:g_seatAway[SEATS];
// new humans skip the team and class menus: a party server just seats you
public client_putinserver(id)
{
	tip_reset(id);
	hats_catch_up(id);
	g_xhHidden[id] = false;
	if (is_user_bot(id)) return;
	set_task(0.5, "task_name_fix", id + TASK_RACE + 140);
	set_task(2.0, "task_hudscale", id);
	set_task(4.0, "task_music_cue", id + TASK_RACE + 220);
	humans_event(0);
	if (g_matchOver) set_task(2.0, "task_back_to_lobby", id + TASK_RACE + 340);
	if (!get_pcvar_num(c_autojoin)) return;
	set_task(3.0, "task_autojoin", id + TASK_RACE + 100);
}

// zBot's name list has real names in it. If a bot already wears yours when you join, the engine makes you
// "(1)Alex". Humans win: the bot gets renamed and you get your name back (and your seat, by name).
public task_name_fix(taskid)
{
	new id = taskid - TASK_RACE - 140;
	if (!is_user_connected(id)) return;
	new nm[32], key[32]; get_user_name(id, nm, charsmax(nm)); name_key(nm, key, charsmax(key));
	if (equal(nm, key) || !key[0]) return;
	for (new p = 1; p <= MaxClients; p++)
	{
		if (p == id || !is_user_connected(p)) continue;
		new pn[32]; get_user_name(p, pn, charsmax(pn));
		if (!equal(pn, key)) continue;
		if (!is_user_bot(p)) return;                       // another human really is called that
		new alt[32]; formatex(alt, charsmax(alt), "%.27s II", key);
		set_user_info(p, "name", alt);
		new s = seat_of(p); if (s >= 0 && !g_seatOwner[s][0]) copy(g_seatName[s], charsmax(g_seatName[]), alt);
	}
	set_user_info(id, "name", key);
	dbg("%s had their name taken by a bot; renamed back.", key);
}

// A human who (re)joins mid-match, after a map change, an alt-tab or a dropped connection, must get a seat
// whether or not the engine ever shows the team panel (browser clients often don't). Without one the spawn
// hook slays them and they sit in a spectator view that can't see their own pawn.
bool:seat_returning(id)
{
	if (g_state == ST_IDLE || is_user_bot(id) || !is_user_connected(id) || seat_of(id) >= 0) return false;
	for (new k = 0; k < SEATS; k++) if (seat_owner_back(k) == id)
	{
		new cur = g_seatPlayer[k];
		if (!cur || !is_user_connected(cur)) reclaim_seat(k, id);
		else
		{
			// a stand-in has it: be on a team so reclaim_ready can swap them in. Once is enough; task_seat_watch
			// lands here every 2 s, and a fresh jointeam each time could kill and respawn them.
			new TeamName:tm = get_member(id, m_iTeam);
			if (tm != TEAM_TERRORIST && tm != TEAM_CT) seat_join(id, k);
		}
		return true;
	}
	return false;
}

public task_seat_watch()
{
	if (g_state != ST_IDLE) for (new id = 1; id <= MaxClients; id++) seat_settle(id);
	if (g_state == ST_IDLE || g_state == ST_MINIGAME || g_state == ST_MG_INTRO || g_state == ST_MG_RESULT) return;
	static Float:lastFix[33];
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || is_user_bot(id)) continue;
		new s = seat_of(id);
		if (s < 0)
		{
			if (seat_returning(id)) { dbg("%n was unseated: gave their seat back.", id); continue; }
			new TeamName:tm = get_member(id, m_iTeam);
			if (!g_lateSpec[id] && tm != TEAM_SPECTATOR && !task_exists(TASK_RACE + 180 + id)) set_task(0.3, "task_late_spectate", TASK_RACE + 180 + id);
			else if (g_lateSpec[id]) reclaim_ready();
			continue;
		}
		new TeamName:tm = get_member(id, m_iTeam);
		if (tm != TEAM_TERRORIST && tm != TEAM_CT) { dbg("%n has a seat but no team: joining.", id); seat_join(id, s); continue; }
		if (!is_user_alive(id) && (g_state == ST_BOARD || g_state == ST_RESUME || g_state == ST_REMOTE_WAIT) && get_gametime() - lastFix[id] > 3.0)
		{
			lastFix[id] = get_gametime();
			dbg("%n (seat %d) is dead outside a fight: respawning.", id, s);
			rg_round_respawn(id);
		}
	}
}

public task_autojoin(taskid)
{
	new id = taskid - TASK_RACE - 100;
	if (!is_user_connected(id)) return;
	if (seat_returning(id)) return;
	new TeamName:tm = get_member(id, m_iTeam);
	if (tm == TEAM_TERRORIST || tm == TEAM_CT) return;
	if (tm == TEAM_SPECTATOR && !(g_lateSpec[id] && g_state == ST_IDLE)) return;   // real spectators stay put
	g_lateSpec[id] = false;
	new t = 0, ct = 0;
	for (new p = 1; p <= MaxClients; p++)
	{
		if (!is_user_connected(p) || p == id) continue;
		new TeamName:pt = get_member(p, m_iTeam);
		if (pt == TEAM_TERRORIST) t++; else if (pt == TEAM_CT) ct++;
	}
	rg_join_team(id, t <= ct ? TEAM_TERRORIST : TEAM_CT);
	if (get_member(id, m_iMenu) == Menu_ChooseAppearance) rg_internal_cmd(id, "joinclass", "5");
	log_amx("%n auto-joins %s", id, t <= ct ? "TERRORIST" : "CT");   // rg_join_team doesn't write the usual "joined team" line
	set_member(id, m_iMenu, 0);
	show_menu(id, 0, " ", 0);
	if (g_state == ST_IDLE && get_pcvar_num(c_autostart) > 0) lobby_open();
	else center_print(id,"You're in. Say /party to start, or wait for the host.");
}

// a party server never plays plain CS: the first human opens a frozen lobby that counts down into the match
lobby_open()
{
	if (g_lobby || g_matchOver) return;   // csp_one_match: the lobby page runs the rematch, not this server
	g_lobby = true; g_lobbyLeft = get_pcvar_num(c_autostart);
	set_cvar_num("bot_stop", 1);
	set_task(1.0, "task_lobby", TASK_LOBBY, _, _, "b");
	task_lobby();
}
lobby_close()
{
	if (!g_lobby) return;
	g_lobby = false; remove_task(TASK_LOBBY);
	set_cvar_num("bot_stop", 0);
	for (new id = 1; id <= MaxClients; id++) if (is_user_alive(id)) unfreeze(id);
}
public task_lobby()
{
	if (g_state != ST_IDLE) { g_lobby = false; remove_task(TASK_LOBBY); return; }
	for (new id = 1; id <= MaxClients; id++) if (is_user_alive(id)) freeze(id);
	if (g_lobbyLeft > 0)
	{
		// Out of the help box (MOTD, y 0.17-0.83, open during the lobby): top left on PCs, right of the radar and
		// clear of the spectator header's scores; bottom left on phones (buttons along the top). On the subline
		// channel: a stray channel (-1) could knock out the table or a banner.
		for (new id = 1; id <= MaxClients; id++)
		{
			if (!is_user_connected(id) || is_user_bot(id)) continue;
			if (is_touch(id)) { set_hudmessage(255, 211, 107, 0.02, 0.89, 0, 0.0, 1.1, 0.0, 0.0, CH_SUB); show_hudmessage(id, "CS PARTY  starts in %d", g_lobbyLeft); }
			else { set_hudmessage(255, 211, 107, 0.15, 0.04, 0, 0.0, 1.1, 0.0, 0.0, CH_SUB); show_hudmessage(id, "CS PARTY^nThe board starts in %d", g_lobbyLeft); }
		}
		g_lobbyLeft--;
		return;
	}
	lobby_close();
	match_start();
	if (g_state == ST_IDLE) lobby_open();   // not enough seats yet: keep everyone frozen and try again
}

public task_hudscale(id)
{
	new v = get_pcvar_num(c_hudscale);
	if (v > 0 && is_user_connected(id)) client_cmd(id, "hud_scale %d", v);
}

// Crosshair is only shown to whoever is acting; everyone else watches the board without it
update_crosshair()
{
	static msg; if (!msg) msg = get_user_msgid("HideWeapon");
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || is_user_bot(id)) continue;
		new bool:hide = (g_state == ST_BOARD && seat_of(id) != g_cur);
		if (hide == g_xhHidden[id] && !hide) continue;
		g_xhHidden[id] = hide;
		message_begin(MSG_ONE, msg, _, id); write_byte(hide ? (1 << 6) : 0); message_end();
	}
}

// Anyone who drops out of a fight while alive leaves their side a player short: a spare bot takes their place,
// where they stood, with their health. When a human leaves this LAN server, Steam answers with a "deny" that
// ReHLDS (API 3.10, too old to hook SV_DropClient) turns into dropping every bot too ("Client dropped by server").
// Mid-fight that emptied both sides: nobody won and the map changed back. bot_quota refills within a second.
new bool:g_standin[SEATS], g_standinTries[SEATS], Float:g_dropAt[SEATS][3], Float:g_dropAng[SEATS][3], Float:g_dropHp[SEATS];

public client_disconnected(id)
{
	hat_hide(id);
	if (!is_user_bot(id)) humans_event(id);
	g_xhHidden[id] = false;
	g_navMenu[id] = 0; g_navThawed[id] = false; g_navMove[id] = 0.0; g_lateSpec[id] = false;
	for (new s = 0; s < SEATS; s++)
	{
		if (g_seatPlayer[s] != id) continue;
		g_seatPlayer[s] = 0;
		g_seatLeftAt[s] = get_gametime();
		if (!g_seatBot[s]) dbg("%s dropped; holding seat %d for them.", g_seatName[s], s);
		if (g_state == ST_MINIGAME && !g_mgDone && g_mgIn[s] && is_user_alive(id))
		{
			entity_get_vector(id, EV_VEC_origin, g_dropAt[s]); entity_get_vector(id, EV_VEC_v_angle, g_dropAng[s]);
			g_dropHp[s] = Float:get_entvar(id, var_health);
			g_standin[s] = true; g_standinTries[s] = 0;
			set_task(0.5, "task_fight_standin", TASK_RACE + 320 + s, _, _, "b");
		}
	}
}

public task_fight_standin(taskid)
{
	new s = taskid - TASK_RACE - 320;
	new id = g_seatPlayer[s];
	if (id && is_user_connected(id) && !is_user_bot(id)) id = -1;   // its human is back: they sit this fight out
	if (g_state != ST_MINIGAME || g_mgDone || id < 0 || ++g_standinTries[s] > 20)
	{
		g_standin[s] = false; remove_task(taskid);
		if (g_state == ST_MINIGAME && !g_mgDone) rg_check_win_conditions();   // a round end held for the stand-in can happen now
		return;
	}
	// refill_seats may have seated a fresh bot already; it doesn't put it in the fight
	if (!id || !is_user_connected(id))
	{
		id = 0;
		for (new k = 1; k <= MaxClients && !id; k++)
		{
			if (!is_user_connected(k) || !is_user_bot(k) || seat_of(k) >= 0) continue;
			new TeamName:tm = get_member(k, m_iTeam);
			if (tm == TEAM_TERRORIST || tm == TEAM_CT) id = k;
		}
		if (!id) return;
		g_seatPlayer[s] = id;
	}
	new nm[32]; stand_in_name(s, nm, charsmax(nm));
	set_user_info(id, "name", nm);
	rg_set_user_team(id, fight_team(s), MODEL_UNASSIGNED, true, false);
	g_standin[s] = false; remove_task(taskid);
	rg_round_respawn(id);   // the spawn hook hands out the minigame's model and loadout
	// a side that emptied for a moment makes CS wait for players again; the next kill would then "commence" the game as a draw
	set_member_game(m_bNeededPlayers, false); set_member_game(m_bGameStarted, true);
	if (is_user_alive(id))
	{
		entity_set_origin(id, g_dropAt[s]);
		entity_set_vector(id, EV_VEC_angles, g_dropAng[s]); entity_set_vector(id, EV_VEC_v_angle, g_dropAng[s]); entity_set_int(id, EV_INT_fixangle, 1);
		set_entvar(id, var_health, g_dropHp[s]);
	}
	if (!g_seatBot[s]) announce("%s fights on for %s.", nm, g_seatName[s]);
	else dbg("%s is back in the fight (seat %d).", nm, s);
}

// a human seat is held for csp_seat_grace seconds (90) before a bot can take it over
bool:seat_held(s) { return !g_seatBot[s] && g_seatLeftAt[s] > 0.0 && get_gametime() - g_seatLeftAt[s] < get_pcvar_float(c_grace); }

// Who makes this seat's board decisions. g_seatBot says whose seat it is (a held human seat stays false while a
// stand-in plays it); a stand-in bot, or nobody at all, can't answer a menu, so the bot logic decides. Without
// this every decision of a stand-in sat out the whole turn timer.
bool:seat_is_bot(s)
{
	new id = g_seatPlayer[s];
	return g_seatBot[s] || !id || !is_user_connected(id) || bool:is_user_bot(id);
}

// The CS team a seat fights on. Sides for 2v2 / 1v3. FFA and duels alternate by fighter, not by seat number:
// seats 0 and 2 in a duel both landed on CT, the two sitting out were slain on T, and CS ended the "duel" on the
// spot as a CT win. (FFA split only so the map's spawns don't run out.)
TeamName:fight_team(s)
{
	if (g_mgFmt != FMT_FFA && g_mgFmt != FMT_DUEL) return g_mgSide[s] == SIDE_CT ? TEAM_CT : TEAM_TERRORIST;
	if (!g_mgIn[s]) return (s % 2) ? TEAM_TERRORIST : TEAM_CT;
	new nth = 0; for (new k = 0; k < s; k++) if (g_mgIn[k]) nth++;
	return (nth % 2) ? TEAM_TERRORIST : TEAM_CT;
}

// The team a seat belongs on right now: by character on the board, by side in a fight, by seat on a race map
TeamName:seat_team(s)
{
	if (g_state == ST_BOARD || g_state == ST_END || g_state == ST_MG_RESULT) return (g_seatSkin[s] >= SK_SEAL) ? TEAM_CT : TEAM_TERRORIST;   // results: the board is next
	if (g_state == ST_MINIGAME || g_state == ST_MG_INTRO) return fight_team(s);
	return (s % 2) ? TEAM_TERRORIST : TEAM_CT;
}

// a seated player coming back from a map change never sees the team/class panels: they're seated already
public hc_show_vgui_menu(const id, VGUIMenu:menuType, const bitsSlots, szOldMenu[])
{
	if (menuType != VGUI_Menu_Team && menuType != VGUI_Menu_Class_T && menuType != VGUI_Menu_Class_CT) return HC_CONTINUE;
	if (get_pcvar_num(c_debug) > 1) dbg("vgui menu %d for %n (state %d, seat %d)", menuType, id, g_state, seat_of(id));
	// With auto-join on, nobody ever sees the team/class panels. Besides being pointless here, on the
	// browser client they're dialogs in the menu DLL that keep the keyboard after the server has already
	// placed the player, so the turn menu's number keys go nowhere.
	if (get_pcvar_num(c_autojoin) && !is_user_bot(id) && g_state == ST_IDLE)
	{
		if (menuType == VGUI_Menu_Team && !task_exists(TASK_RACE + 100 + id)) set_task(0.5, "task_autojoin", TASK_RACE + 100 + id);
		return HC_SUPERCEDE;   // class panels: whoever joined them follows up with joinclass
	}
	if (g_state == ST_IDLE) return HC_CONTINUE;
	new s = seat_of(id);
	if (s < 0) for (new k = 0; k < SEATS; k++) if (seat_owner_back(k) == id)
	{
		new cur = g_seatPlayer[k];
		if (!cur || !is_user_connected(cur)) reclaim_seat(k, id);   // nobody in it: take it back now
		else seat_join(id, k);                                        // a stand-in bot has it: reclaim_ready swaps at a safe moment
		return HC_SUPERCEDE;
	}
	if (s < 0)
	{
		if (!get_pcvar_num(c_autojoin) || is_user_bot(id)) return HC_CONTINUE;
		// Joined mid-match with no seat to come back to: watch the board. (The team panel would only let
		// them pick a side to stand around on, and the browser client draws it clipped.)
		if (menuType == VGUI_Menu_Team) set_task(0.3, "task_late_spectate", TASK_RACE + 180 + id);
		return HC_SUPERCEDE;
	}
	set_task(0.1, "task_seat_join", TASK_RACE + 60 + s);
	return HC_SUPERCEDE;
}
public task_late_spectate(taskid)
{
	new id = taskid - TASK_RACE - 180;
	if (!is_user_connected(id) || seat_of(id) >= 0) return;
	rg_join_team(id, TEAM_SPECTATOR);
	g_lateSpec[id] = true;
	set_member(id, m_iMenu, 0); show_menu(id, 0, " ", 0);
	center_print(id,"A match is on. You'll take over a bot's seat in a moment.");
	reclaim_ready();
}

// A late joiner takes a seat a bot is playing for itself (never one it keeps warm for a human who dropped).
bool:take_bot_seat(id)
{
	for (new s = 0; s < SEATS; s++)
	{
		if (!g_seatBot[s] || g_seatOwner[s][0]) continue;
		if (g_state == ST_BOARD && s == g_cur) continue;   // not in the middle of that bot's turn
		new nm[32]; get_user_name(id, nm, charsmax(nm));
		announce("%s takes over %s's seat.", nm, g_seatName[s]);
		seat_own(s, id);
		g_lateSpec[id] = false;
		reclaim_seat(s, id, false);
		return true;
	}
	return false;
}
public task_seat_join(taskid) { new s = taskid - TASK_RACE - 60; if (s >= 0 && s < SEATS && is_user_connected(g_seatPlayer[s])) seat_join(g_seatPlayer[s], s); }

// put a returning player straight onto a team with their character, no menus
seat_join(id, s)
{
	rg_join_team(id, seat_team(s));   // the side they play on now (a minigame side, not just the seat number)
	// only from the class menu: anywhere else CS answers "This command is not available to you at this point"
	// (a second seat_join for the same player, e.g. task_seat_join after the team-panel hook, printed it over the results)
	if (get_member(id, m_iMenu) == Menu_ChooseAppearance) rg_internal_cmd(id, "joinclass", "5");
	set_member(id, m_iMenu, 0);
	show_menu(id, 0, " ", 0);
	if (!is_user_alive(id) && (g_state == ST_REMOTE_WAIT || g_state == ST_REMOTE_RACE)) rg_round_respawn(id);
	set_task(0.2, "task_seat_settle", TASK_RACE + 260 + id);
}

// Returning players are seated from inside the team panel hook, and CS goes back to "picking a team" once
// that hook returns. The player then stands on their side with maxspeed 1 (can't walk) and round respawns
// skip them (stuck dead on the board). Anyone with a seat and a side has finished joining: say so.
public task_seat_settle(taskid) { seat_settle(taskid - TASK_RACE - 260); }
seat_settle(id)
{
	if (!is_user_connected(id) || is_user_bot(id) || seat_of(id) < 0) return;
	new TeamName:tm = get_member(id, m_iTeam);
	if (tm != TEAM_TERRORIST && tm != TEAM_CT) return;
	if (get_member(id, m_iJoiningState) == JOINED && get_member(id, m_iMenu) != Menu_ChooseTeam) return;
	dbg("%n was still joining (state %d, menu %d): settled.", id, get_member(id, m_iJoiningState), get_member(id, m_iMenu));
	set_member(id, m_iJoiningState, JOINED); set_member(id, m_iMenu, Menu_OFF);
	// Skipping the menus skips GetIntoGame, which is what clears m_bJustConnected. While that's set, every
	// spawn skips PlayerSpawn's equip, and that's where the HEV suit bit comes from: no suit, and the client
	// draws no health, armor, money, timer, radar or ammo (the crosshair stays) until they rejoin.
	set_member(id, m_bJustConnected, false);
	if (is_user_alive(id)) set_entvar(id, var_weapons, get_entvar(id, var_weapons) | (1 << 31));   // WEAPON_SUIT
	if (is_user_alive(id) && !g_navThawed[id]) rg_reset_maxspeed(id);
}

// The human who owns this seat, if they're back: by lobby player id when the seat has one (two lobby members can
// both be called "Player", and a name alone would hand one of them the other's seat), else by name.
seat_owner_back(s)
{
	if (!g_seatOwner[s][0] && !g_seatPid[s][0]) return 0;
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || is_user_bot(id) || seat_of(id) >= 0) continue;
		if (g_seatPid[s][0]) { new pid[24]; pid_of(id, pid, charsmax(pid)); if (equal(pid, g_seatPid[s])) return id; continue; }
		new key[32]; player_key(id, key, charsmax(key));
		if (equal(key, g_seatOwner[s])) return id;
	}
	return 0;
}

// The lobby page's player id for this browser (boot.js: setinfo _csp_pid), letters, digits, - and _ only; "" if none.
// Keys starting with _ stay on the server: other clients never see them.
pid_of(id, out[], len)
{
	new v[32], n = 0; get_user_info(id, "_csp_pid", v, charsmax(v));
	for (new i = 0; v[i] && n < len; i++) if (isalnum(v[i]) || v[i] == '-' || v[i] == '_') out[n++] = v[i];
	out[n] = 0;
	if (n < 6) out[0] = 0;
}
seat_own(s, id) { player_key(id, g_seatOwner[s], charsmax(g_seatOwner[])); pid_of(id, g_seatPid[s], charsmax(g_seatPid[])); }

// Names, as seats see them. The engine renames a second "Alex" to "(1)Alex", and bots standing in
// for someone are "Alex (bot)"; both are still Alex's seat.
name_key(const name[], out[], len)
{
	new i = 0;
	if (name[0] == '(')
	{
		new j = 1; while (name[j] >= '0' && name[j] <= '9') j++;
		if (j > 1 && name[j] == ')') i = j + 1;
	}
	copy(out, len, name[i]);
	new n = strlen(out);
	if (n > 6 && equal(out[n - 6], " (bot)")) out[n - 6] = 0;
	trim(out);
}
player_key(id, out[], len) { new nm[32]; get_user_name(id, nm, charsmax(nm)); name_key(nm, out, len); }

// A spare bot (no seat) that came back from a map change wearing a seated bot's name shows up as "(1)Doug".
// Give it a name of its own: "Doug II", or "Doug III" if that's taken too.
spare_names()
{
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || !is_user_bot(id) || seat_of(id) >= 0) continue;
		new nm[32], key[32]; get_user_name(id, nm, charsmax(nm)); name_key(nm, key, charsmax(key));
		if (nm[0] != '(' || equal(nm, key) || !key[0]) continue;
		// ReGameDLL holds a dead player's new name until respawn (spare bots are always dead in a match):
		// asking again every 0.5 s only spammed name changes to every client
		if (get_member(id, m_bHasChangedName)) continue;
		new alt[32]; formatex(alt, charsmax(alt), "%.24s II", key);
		if (name_taken(alt)) formatex(alt, charsmax(alt), "%.24s III", key);
		if (!name_taken(alt)) set_user_info(id, "name", alt);
	}
}
bool:name_taken(const nm[])
{
	for (new p = 1; p <= MaxClients; p++) { if (!is_user_connected(p)) continue; new pn[32]; get_user_name(p, pn, charsmax(pn)); if (equal(pn, nm)) return true; }
	return false;
}

// a bot keeping someone's seat warm wears their name with a tag, so the owner can always come back as themselves
stand_in_name(s, out[], len)
{
	if (g_seatOwner[s][0]) formatex(out, len, "%.24s (bot)", g_seatOwner[s]);
	else copy(out, len, g_seatName[s]);
}

// The owner of seat s is connected again: give them the seat back, whoever is keeping it.
reclaim_seat(s, id, bool:back = true)
{
	new old = g_seatPlayer[s], Float:leftAt = g_seatLeftAt[s];
	if (g_seatPid[s][0]) player_key(id, g_seatOwner[s], charsmax(g_seatOwner[]));   // back under their id, maybe renamed in the lobby
	g_seatPlayer[s] = id; g_seatBot[s] = false; g_seatLeftAt[s] = 0.0;
	copy(g_seatName[s], charsmax(g_seatName[]), g_seatOwner[s]);
	if (old && old != id && is_user_connected(old) && is_user_bot(old)) set_user_info(old, "name", "Stand-in");
	if (back)
	{
		announce("%s is back.", g_seatName[s]);
		new JSON:o = json_init_object(); json_object_set_string(o, "outcome", "reattached"); jnum(o, "seat", s);
		jnum(o, "gap_s", leftAt > 0.0 ? floatround(get_gametime() - leftAt) : -1); csp_event("reconnect", o);
	}
	set_task(0.2, "task_seat_settle", TASK_RACE + 260 + id);
	new TeamName:tm = get_member(id, m_iTeam);
	new TeamName:want = seat_team(s);
	if (tm != TEAM_TERRORIST && tm != TEAM_CT) seat_join(id, s);
	if (TeamName:get_member(id, m_iTeam) != want) rg_set_user_team(id, want, MODEL_UNASSIGNED, true, false);
	if (g_state == ST_BOARD)
	{
		if (!is_user_alive(id)) rg_round_respawn(id);
		if (is_user_alive(id)) { rg_remove_all_items(id); rg_set_user_model(id, SKIN_MODEL[g_seatSkin[s]]); place_pawn(s); freeze(id); }
		if (old && is_user_alive(old) && is_user_bot(old)) user_silentkill(old);   // the stand-in leaves the board
		sync_money(s); sync_score(s);
	}
	else if (g_state == ST_REMOTE_RACE && g_mgIn[s])
	{
		// late to the race: start from the line, the clock doesn't wait
		if (!is_user_alive(id)) rg_round_respawn(id);
		race_place(s); unfreeze(id);
		if (old && is_user_alive(old) && is_user_bot(old)) user_silentkill(old);
		center_print(id,"You're in the race. The clock is already running. GO!");
	}
}

// Returning owners take their seats back at safe moments: on the board between turns, and on race maps.
// Mid-round (board-map minigames) and mid-turn they wait.
reclaim_ready()
{
	if (g_state != ST_BOARD && g_state != ST_END && g_state != ST_REMOTE_WAIT && g_state != ST_REMOTE_RACE && g_state != ST_RESUME) return;
	for (new s = 0; s < SEATS; s++)
	{
		if (!g_seatOwner[s][0]) continue;
		new cur = g_seatPlayer[s];
		if (cur && is_user_connected(cur) && !is_user_bot(cur)) continue;    // a human has it
		if (g_state == ST_BOARD && s == g_cur) continue;                     // not in the middle of their stand-in's turn
		new back = seat_owner_back(s);
		if (back) reclaim_seat(s, back);
	}
	for (new id = 1; id <= MaxClients; id++)
		if (g_lateSpec[id] && is_user_connected(id) && !is_user_bot(id) && seat_of(id) < 0) take_bot_seat(id);
}

seat_of(id) { for (new s = 0; s < SEATS; s++) if (g_seatPlayer[s] == id) return s; return -1; }

// a seat whose player left keeps its money, stars and items; the next unseated player on a team takes it over
refill_seats()
{
	for (new s = 0; s < SEATS; s++)
	{
		if (g_seatPlayer[s] && is_user_connected(g_seatPlayer[s])) continue;
		new back = seat_owner_back(s);
		if (back) { reclaim_seat(s, back); continue; }
		if (seat_held(s)) continue;
		if (!g_seatBot[s])
		{
			g_seatBot[s] = true; dbg("%s didn't come back; seat %d goes to a bot.", g_seatName[s], s);
			new JSON:o = json_init_object(); json_object_set_string(o, "outcome", "expired"); jnum(o, "seat", s);
			jnum(o, "gap_s", g_seatLeftAt[s] > 0.0 ? floatround(get_gametime() - g_seatLeftAt[s]) : -1); csp_event("reconnect", o);
		}
		for (new id = 1; id <= MaxClients; id++)
		{
			if (!is_user_connected(id) || seat_of(id) >= 0) continue;
			new TeamName:tm = get_member(id, m_iTeam);
			if (tm != TEAM_TERRORIST && tm != TEAM_CT) continue;
			g_seatPlayer[s] = id; g_seatBot[s] = bool:is_user_bot(id);
			// a bot keeps the seat's name, like after a map change (bots get dropped and re-added mid-map too)
			new nm[32];
			if (is_user_bot(id)) { stand_in_name(s, nm, charsmax(nm)); set_user_info(id, "name", nm); }
			else get_user_name(id, nm, charsmax(nm));
			if (!equal(nm, g_seatName[s])) announce("%s takes over %s's seat.", nm, g_seatName[s]);
			copy(g_seatName[s], charsmax(g_seatName[]), nm);
			if (!is_user_bot(id)) seat_own(s, id);   // a human taking over owns it now
			if (g_state == ST_BOARD && is_user_alive(id)) { rg_remove_all_items(id); rg_set_user_model(id, SKIN_MODEL[g_seatSkin[s]]); place_pawn(s); freeze(id); sync_money(s); sync_score(s); }
			break;
		}
	}
}

// ------------------------------------------------------------- cvars --
new g_saved[12][16], bool:g_cvarsSaved;
new const SAVE_CVARS[12][] = { "mp_round_infinite", "mp_freeforall", "bot_stop", "mp_buytime", "mp_roundtime",
	"mp_t_default_weapons_secondary", "mp_ct_default_weapons_secondary", "mp_t_default_weapons_primary",
	"mp_ct_default_weapons_primary", "mp_t_default_grenades", "sv_gravity", "mp_give_player_c4" };

save_cvars() { for (new i = 0; i < sizeof SAVE_CVARS; i++) get_cvar_string(SAVE_CVARS[i], g_saved[i], charsmax(g_saved[])); g_cvarsSaved = true; }
// Only with real saved values: after a map change the plugin is fresh, and restoring blanks set sv_gravity 0
// (zero-gravity races from the second remote minigame on, and after the match). load_state brings them back.
restore_cvars()
{
	if (!g_cvarsSaved) return;
	for (new i = 0; i < sizeof SAVE_CVARS; i++) set_cvar_string(SAVE_CVARS[i], g_saved[i]);
	set_cvar_string("mp_ct_default_grenades", "");
}

// ---------------------------------------------------------- board phase --
enter_board()
{
	g_state = ST_BOARD;
	set_cvar_string("mp_round_infinite", "1");
	set_cvar_string("mp_freeforall", "0");
	set_cvar_string("bot_stop", "1");
	set_cvar_string("mp_buytime", "0");
	set_cvar_string("mp_give_player_c4", "0");
	set_cvar_string("sv_gravity", "800");
	for (new s = 0; s < SEATS; s++)
	{
		new id = g_seatPlayer[s];
		if (!is_user_connected(id)) continue;
		new TeamName:team = (g_seatSkin[s] >= SK_SEAL) ? TEAM_CT : TEAM_TERRORIST;
		rg_set_user_team(id, team, MODEL_UNASSIGNED, true, false);
	}
	rg_restart_round();                       // spawn hook puts everyone on their space
	board_show(true);
	board_music(true);
	refresh_traps();
	remove_task(TASK_CAM);
	set_task(1.0, "task_cam", TASK_CAM, _, _, "b");   // "camera on" flag; fw_startframe does the moving
}

public hc_spawn_post(id)
{
	if (!is_user_alive(id)) return;
	hat_show(id);
	new s = seat_of(id);
	if (g_state == ST_END && g_pod)
	{
		if (s < 0) { user_silentkill(id); return; }
		pod_place(g_podPlaceOf[s]);
		sync_money(s); sync_score(s);
	}
	else if (g_state == ST_BOARD || g_state == ST_END)
	{
		if (s < 0) { user_silentkill(id); return; }
		rg_remove_all_items(id);
		rg_set_user_model(id, SKIN_MODEL[g_seatSkin[s]]);
		place_pawn(s);
		freeze(id);
		sync_money(s); sync_score(s);
	}
	else if (g_state == ST_REMOTE_WAIT || g_state == ST_REMOTE_RACE)
	{
		if (s < 0 || !g_mgIn[s]) { set_task(0.1, "task_slay", id); return; }
		rg_set_user_model(id, SKIN_MODEL[g_seatSkin[s]]);
		rg_remove_all_items(id); rg_give_item(id, "weapon_knife");
		if (!mg_fight(g_mg)) race_place(s);
		if (g_state == ST_REMOTE_WAIT) freeze(id); else unfreeze(id);
		sync_money(s); sync_score(s);
	}
	else if (g_state == ST_MINIGAME || g_state == ST_MG_INTRO)
	{
		if (s < 0 || !g_mgIn[s]) { set_task(0.1, "task_slay", id); return; }
		rg_set_user_model(id, SKIN_MODEL[g_seatSkin[s]]);
		unfreeze(id);
		apply_loadout(s);
		sync_money(s); sync_score(s);
	}
}

// (a bot that spawned unseated may have been seated since, as a stand-in in a fight: it stays)
public task_slay(id) { new s = seat_of(id); if (is_user_alive(id) && (s < 0 || !g_mgIn[s])) user_silentkill(id); }

freeze(id)
{
	entity_set_int(id, EV_INT_flags, entity_get_int(id, EV_INT_flags) | FL_FROZEN);
	entity_set_vector(id, EV_VEC_velocity, Float:{0.0, 0.0, 0.0});
}
unfreeze(id)
{
	if (!is_user_connected(id)) return;
	entity_set_int(id, EV_INT_flags, entity_get_int(id, EV_INT_flags) & ~FL_FROZEN);
}

place_pawn(s)
{
	new id = g_seatPlayer[s];
	if (!is_user_alive(id)) return;
	static const Float:OFF[SEATS][2] = { {-14.0, -14.0}, {14.0, -14.0}, {-14.0, 14.0}, {14.0, 14.0} };
	new Float:o[3];
	safe_spot(o, g_nodePos[g_pos[s]], OFF[s]);
	// pawns share a space on a 28-unit grid but player hulls are 32 wide; overlapping players are "stuck"
	// and the movement code won't even let them jump, so pawns don't collide on the board
	entity_set_int(id, EV_INT_solid, SOLID_NOT);
	entity_set_origin(id, o);
	entity_set_vector(id, EV_VEC_velocity, Float:{0.0, 0.0, 0.0});
	// face the next space
	new n = g_nodeNext[g_pos[s]][0], Float:d[3], Float:ang[3];
	xs_vec_sub_simple(g_nodePos[n], g_nodePos[g_pos[s]], d); vector_to_angle(d, ang); ang[0] = 0.0;
	entity_set_vector(id, EV_VEC_angles, ang); entity_set_vector(id, EV_VEC_v_angle, ang);
	entity_set_int(id, EV_INT_fixangle, 1);
}

public hc_can_take_damage(const victim, const attacker)
{
	// podium: only the winner's Deagle, and in the last stand the knives coming for the winner
	if (g_state == ST_END && g_pod && g_podArmed && victim != attacker && is_user_connected(attacker) && seat_of(victim) >= 0 && seat_of(attacker) >= 0)
	{
		new w = g_seatPlayer[g_podSeat[0]];
		if (attacker == w || (g_podStand && victim == w)) { SetHookChainReturn(ATYPE_INTEGER, true); return HC_SUPERCEDE; }
	}
	if (g_lobby || g_state == ST_BOARD || g_state == ST_MG_INTRO || g_state == ST_MG_RESULT || g_state == ST_END || g_state == ST_REMOTE_WAIT || g_state == ST_REMOTE_RACE || g_state == ST_RESUME)
		{ SetHookChainReturn(ATYPE_INTEGER, false); return HC_SUPERCEDE; }
	if (g_state == ST_MINIGAME && g_mg == MG_HNS && is_user_connected(attacker))
	{
		new a = seat_of(attacker);
		if (a >= 0 && (g_mgSide[a] == SIDE_T || (entity_get_int(attacker, EV_INT_flags) & FL_FROZEN))) { SetHookChainReturn(ATYPE_INTEGER, false); return HC_SUPERCEDE; }   // hiders can't hurt; a seeker can't knife until released
	}
	return HC_CONTINUE;
}

// camera: hovers behind and above whoever's turn it is; every human watches it on the board
// ------------------------------------------------------------- camera director --
// One broadcast camera everybody watches during the board phase, like a TV director
// following whoever's turn it is. Shots: intro (front-on at the character), follow (behind,
// looking down the path), dice (low angle up at the crate), land, hostage cutaway, wide.
enum { CAM_FOLLOW = 0, CAM_INTRO, CAM_DICE, CAM_LAND, CAM_HOSTAGE, CAM_WIDE, CAM_MAP, CAM_PODIUM };
// cam_log (dev): this frame was a cut (left out), how far the wall clamp moved the camera, how far its trace origin moved
new bool:g_camCut, Float:g_camClampD, Float:g_camFromD, Float:g_camFrom[3];
new g_camMode, Float:g_camUntil, bool:g_camSnap, Float:g_camLook[3], Float:g_camFwd[3];
// steadiness in tight spots: the placement in use (kept for a while), how far out along it the camera sits
// (pulls in at once, eases back out), and the pawn's height eased so hops over crates don't bob the shot
new g_camPick = -1, Float:g_camPickAt, Float:g_camArm = 1.0, Float:g_camBaseZ;

cam_shot(mode, Float:hold = 0.0)
{
	// into or out of the map view: cut, don't fly through the walls and the sky
	if ((g_camMode == CAM_MAP) != (mode == CAM_MAP)) { g_camSnap = true; map_overlay_show(mode == CAM_MAP); client_cmd(0, "echo CSP_MAPVIEW_%d", mode == CAM_MAP ? 1 : 0); }   // the browser page shows the space legend (boot.js)
	if (mode != g_camMode) g_camPick = -1;
	g_camMode = mode;
	g_camUntil = hold > 0.0 ? get_gametime() + hold : 0.0;
}

pawn_origin(s, Float:o[3])
{
	new id = g_seatPlayer[s];
	if (is_user_alive(id)) entity_get_vector(id, EV_VEC_origin, o);
	else { o = g_nodePos[g_pos[s]]; o[2] += 37.0; }
}

// Camera and pawn hops run every server frame (capped near 60 Hz). AMXX timers only fire about every
// 0.1 s, so the old 0.04 s camera task and 0.03 s hop task really moved 10 times a second: visibly steppy.
public fw_startframe()
{
	static Float:last;
	new Float:now = get_gametime(), Float:dt = now - last;
	if (dt < 0.0 || dt > 1.0) { last = now; return FMRES_IGNORED; }   // map change resets the clock
	if (dt < 0.016) return FMRES_IGNORED;
	last = now;
	if (g_hopActive) hop_step();
	if (g_pod) pod_step();
	if (task_exists(TASK_CAM)) cam_step(dt);
	static Float:lightAt;
	if (now - lightAt > 0.25 || now < lightAt) { lightAt = now; pawn_lights(); }
	return FMRES_IGNORED;
}

// A model takes only the light of the floor under it (Xash3D has no ambient minimum), so pawns in dust2's
// tunnels and in shade were black shapes even after the browser's lightgamma lift. Each pawn gets an entity
// light (TE_ELIGHT: lights models only, steady) 90 units toward the director camera, so the side everyone is
// looking at is the lit side. A model is lit only on faces turned toward a light, so a light at its own origin
// does next to nothing; that's why the key is 4095 - id and not the player's index (a key equal to an entity's
// index makes the client move the light onto that entity every frame). A re-send with the same key replaces it.
// EF_DIMLIGHT did this before (0.5.15) and looked like everyone had flashlights on: the client gives your own
// player a real flashlight beam and everyone else a world light whose radius is re-rolled every frame, so it
// flickered (#3965). Board states only (in a fight it would give away hiding players). Sent every 0.25 s
// with a 0.6 s life, so a lost packet doesn't blink it.
pawn_lights()
{
	new bool:on = get_pcvar_num(c_pawnlight) > 0 && (g_state == ST_BOARD || g_state == ST_MG_RESULT || g_state == ST_END || g_state == ST_RESUME);
	if (!on) return;
	new Float:o[3], Float:d[3], bool:cam = bool:is_valid_ent(g_cam);
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || !is_user_alive(id) || seat_of(id) < 0) continue;
		entity_get_vector(id, EV_VEC_origin, o);
		if (cam) xs_vec_sub_simple(g_camPos, o, d); else { d[0] = 0.0; d[1] = 0.0; d[2] = 1.0; }
		new Float:l = vector_length(d); if (l < 1.0) { d[0] = 0.0; d[1] = 0.0; d[2] = 1.0; l = 1.0; }
		for (new k = 0; k < 3; k++) o[k] += d[k] / l * 90.0;
		message_begin(MSG_BROADCAST, SVC_TEMPENTITY);
		write_byte(TE_ELIGHT);
		write_short(4095 - id);
		write_coord_f(o[0]); write_coord_f(o[1]); write_coord_f(o[2]);
		write_coord(200);                          // radius: full strength inside, falling off as r²/d² beyond
		write_byte(110); write_byte(110); write_byte(110);
		write_byte(6);                             // life, 0.1 s units
		write_coord(0);                            // decay
		message_end();
	}
}

public task_cam() {}

// smoothing factor tuned per 0.04 s step, rescaled to the real frame time
Float:ease(Float:per40ms, Float:dt) { return 1.0 - floatpower(1.0 - per40ms, dt / 0.04); }

cam_step(Float:dt)
{
	if (!is_valid_ent(g_cam)) return;
	if (g_camUntil > 0.0 && get_gametime() > g_camUntil) { cam_shot(CAM_FOLLOW); }

	new s = g_cur, Float:P[3], Float:F[3], Float:R[3], Float:want[3], Float:look[3];
	pawn_origin(s, P);
	// path direction: current space toward the next one, smoothed so turns don't whip the camera
	new n = g_pos[s], m = g_nodeNext[n][0], Float:d[3];
	xs_vec_sub_simple(g_nodePos[m], g_nodePos[n], d); d[2] = 0.0;
	new Float:l = vector_length(d); if (l < 1.0) { d[0] = 1.0; d[1] = 0.0; l = 1.0; }
	for (new k = 0; k < 2; k++) g_camFwd[k] += (d[k] / l - g_camFwd[k]) * (g_camSnap ? 1.0 : ease(0.08, dt));
	g_camFwd[2] = 0.0;
	l = vector_length(g_camFwd); if (l < 0.01) { g_camFwd[0] = 1.0; l = 1.0; }
	F[0] = g_camFwd[0] / l; F[1] = g_camFwd[1] / l; F[2] = 0.0;
	R[0] = F[1]; R[1] = -F[0]; R[2] = 0.0;
	if ((g_camMode == CAM_INTRO || g_camMode == CAM_DICE) && is_user_alive(g_seatPlayer[s]))
	{
		new Float:ang[3]; entity_get_vector(g_seatPlayer[s], EV_VEC_angles, ang);
		F[0] = floatcos(ang[1], degrees); F[1] = floatsin(ang[1], degrees); F[2] = 0.0;
		R[0] = F[1]; R[1] = -F[0];
	}

	// each shot has a few candidate placements (forward, right, up); the director takes the first with a clear
	// view. The last one is low and close, for tunnels and under ceilings, where the high ones all hit the roof.
	static const Float:SHOTS[6][5][3] = {
		{ {-230.0,   0.0, 150.0}, {-170.0,  90.0, 190.0}, {-170.0, -90.0, 190.0}, { -90.0,   0.0, 260.0}, {-150.0,   0.0,  40.0} },   // follow
		{ {  95.0,  35.0,  16.0}, {  95.0, -35.0,  16.0}, {  70.0,  60.0,  40.0}, {  60.0, -60.0,  60.0}, {  80.0,   0.0,  10.0} },   // intro
		{ { 175.0,  60.0,  10.0}, { 175.0, -60.0,  10.0}, { 140.0, 100.0,  30.0}, { 110.0,-100.0,  50.0}, { 120.0,   0.0,  10.0} },   // dice
		{ {-120.0,  65.0, 115.0}, {-120.0, -65.0, 115.0}, { -60.0,   0.0, 170.0}, {  80.0,  80.0, 120.0}, {-110.0,   0.0,  40.0} },   // land
		{ {-170.0,  90.0, 120.0}, {-170.0, -90.0, 120.0}, { 170.0,  90.0, 120.0}, {   0.0,   0.0, 220.0}, {-130.0,   0.0,  40.0} },   // hostage
		{ {-300.0,   0.0, 240.0}, {-220.0, 170.0, 200.0}, {-220.0,-170.0, 200.0}, {-140.0,   0.0, 300.0}, {-200.0,   0.0,  60.0} } }; // wide
	static const Float:LOOK[6][3] = { {140.0, 0.0, -10.0}, {0.0, 0.0, 20.0}, {0.0, 0.0, 62.0}, {20.0, 0.0, -20.0}, {0.0, 0.0, 0.0}, {0.0, 0.0, 0.0} };
	new Float:base[3]; base = P;
	new bool:onPawn = g_camMode == CAM_FOLLOW || g_camMode == CAM_INTRO || g_camMode == CAM_DICE || g_camMode == CAM_LAND;
	if (g_camSnap || g_camBaseZ == 0.0) g_camBaseZ = P[2];
	else g_camBaseZ += (P[2] - g_camBaseZ) * ease(0.10, dt);
	if (onPawn) base[2] = g_camBaseZ;
	if (g_camMode == CAM_HOSTAGE) { base = g_nodePos[g_hostage]; base[2] += 40.0; }
	else if (g_camMode == CAM_WIDE) cam_group_base(s, P, base);
	new bool:mapView = (g_camMode == CAM_MAP || g_camMode == CAM_PODIUM);   // fixed shots: no placements, no wall clamp
	new Float:from[3];
	if (g_camMode == CAM_PODIUM) { want = g_podCam; look = g_podLook; }
	else if (mapView) { want = g_mapCam; look = g_mapLook; map_marks_step(); }
	else
	{
	offset(base, F, R, LOOK[g_camMode][0], LOOK[g_camMode][1], LOOK[g_camMode][2], look);
	// Every placement is traced from here, so it has to be open air: from inside solid a trace reports "blocked
	// at 0" and the camera was left right there, inside the wall. On the pawn shots it's the pawn's head, not the
	// look point: that sits 140 units down the path, which past a tunnel bend or a ceiling is the far side of a
	// wall, and the camera then went there. The look point is kept on the pawn's side of walls too.
	if (onPawn) { from = P; from[2] += 28.0; if (!cam_open(from)) from = P; new Float:lk[3]; lk = look; cam_reach(from, lk, look); }
	else { from = look; from[2] += 20.0; if (!cam_open(from)) from = look; if (!cam_open(from)) from = P; }
	new Float:fr[5], Float:cand[5][3], Float:endp[3], pick = -1, now = 0;
	for (new c = 0; c < 5; c++) { offset(base, F, R, SHOTS[g_camMode][c][0], SHOTS[g_camMode][c][1], SHOTS[g_camMode][c][2], cand[c]); fr[c] = cam_reach(from, cand[c], endp); }
	new firstClear = -1, bestC = 0;
	for (new c = 0; c < 5; c++) { if (firstClear < 0 && fr[c] >= 0.95) firstClear = c; if (fr[c] > fr[bestC]) bestC = c; }
	new choice = firstClear >= 0 ? firstClear : bestC;
	// Don't hop between placements every frame (in a tunnel the "best" one changed constantly and the camera
	// whipped between them): keep the current one for at least 0.8 s unless it's badly blocked (under 0.5).
	new Float:t = get_gametime();
	if (g_camSnap || g_camPick < 0 || g_camPick > 4) now = 1;
	else if (choice != g_camPick && (fr[g_camPick] < 0.5 || t - g_camPickAt > 0.8) && fr[choice] > fr[g_camPick] + 0.05) now = 1;
	if (now) { if (choice != g_camPick) g_camPickAt = t; g_camPick = choice; }
	pick = g_camPick;
	// spring arm: a wall coming in pulls the camera in at once, open space lets it back out slowly
	if (g_camSnap) g_camArm = fr[pick];
	else if (now) g_camArm = floatmin(g_camArm, fr[pick]);
	if (fr[pick] < g_camArm) g_camArm = fr[pick];
	else g_camArm += (fr[pick] - g_camArm) * ease(0.05, dt);
	for (new k = 0; k < 3; k++) want[k] = from[k] + (cand[pick][k] - from[k]) * g_camArm;
	}

	// a shot that far away is a cut, not a flight: the eased path went through buildings and the clamp below
	// then dragged the camera along walls (the hostage cutaway, the wide shot)
	if (!mapView && get_distance_f(g_camPos, want) > 700.0) g_camSnap = true;
	new Float:a = g_camSnap ? 1.0 : ease(0.16, dt), Float:b = g_camSnap ? 1.0 : ease(0.22, dt);
	for (new k = 0; k < 3; k++) { g_camPos[k] += (want[k] - g_camPos[k]) * a; g_camLook[k] += (look[k] - g_camLook[k]) * b; }
	g_camCut = g_camSnap;
	g_camSnap = false;
	// The eased path between two clear spots can cut through a wall or out of the map, and from inside solid
	// or the void the engine draws nothing: the browser shows black there. Keep the camera on the pawn's side.
	// The eased path between two clear spots can cut through a wall or out of the map. Inside solid or the sky
	// the engine draws nothing (black in the browser), so that is fixed in the same frame. Merely hidden behind
	// something or grazing a wall (a pillar, a door frame, a tunnel bend) the camera pulls in over about a tenth
	// of a second: done in one frame, that was most of the "camera goes crazy" jumps, hundreds of units at a time.
	g_camClampD = 0.0;
	if (!mapView)
	{
		new Float:to[3], Float:c[3]; to = g_camPos;
		cam_reach(from, to, c);
		g_camClampD = get_distance_f(to, c);
		if (g_camClampD > 1.0)
		{
			if (!cam_open(to)) g_camPos = c;
			else { new Float:k = ease(0.35, dt); for (new i = 0; i < 3; i++) g_camPos[i] = to[i] + (c[i] - to[i]) * k; }
		}
	}
	g_camFromD = get_distance_f(g_camFrom, from); g_camFrom = from;

	new Float:dir[3], Float:ang[3];
	xs_vec_sub_simple(g_camLook, g_camPos, dir);
	vector_to_angle(dir, ang);
	ang[0] = -ang[0];                         // view-angle convention (pitch down is positive), as the engine module does
	g_camAng = ang;
	entity_set_origin(g_cam, g_camPos);
	entity_set_vector(g_cam, EV_VEC_angles, ang);
	entity_set_vector(g_cam, EV_VEC_v_angle, ang);
	cam_log();

	static Float:viewAt;
	if (get_gametime() - viewAt > 0.5 || get_gametime() < viewAt)
	{
		viewAt = get_gametime();
		// seated players watch the director camera; spectators' clients run their own chase cam,
		// so point that at whoever's turn it is
		new target = g_seatPlayer[g_cur];
		for (new id = 1; id <= MaxClients; id++)
		{
			if (!is_user_connected(id) || is_user_bot(id) || g_ownView[id]) continue;
			if (is_user_alive(id) || g_pod) attach_view(id, g_cam);   // shot on the podium: still watching it
			else if (target && is_user_alive(target))
			{
				set_member(id, m_hObserverTarget, target);
				set_entvar(id, var_iuser1, OBS_CHASE_FREE);
				set_entvar(id, var_iuser2, target);
			}
		}
	}
	if (is_valid_ent(g_hostageEnt))
	{
		new Float:ha[3]; entity_get_vector(g_hostageEnt, EV_VEC_angles, ha);
		ha[1] = floatmod(ha[1] + 50.0 * dt, 360.0); entity_set_vector(g_hostageEnt, EV_VEC_angles, ha);
	}
}

// dev (csp_camlog 1): once a second, the camera's biggest move and turn in a single frame, its total path and its
// distance from the pawn. A shot that "goes crazy" shows up as big one-frame steps and turns.
cam_log()
{
	static Float:prev[3], Float:prevYaw, Float:maxStep, Float:maxTurn, Float:sum, Float:at, frames;
	if (!get_pcvar_num(c_camlog)) return;
	new Float:st = get_distance_f(prev, g_camPos), Float:tu = floatabs(floatmod(g_camAng[1] - prevYaw + 540.0, 360.0) - 180.0);
	prev = g_camPos; prevYaw = g_camAng[1];
	if (st > 60.0 && !g_camCut && st < 2000.0) server_print("[CSP] camjump %.0f mode %d clamp %.0f from %.0f", st, g_camMode, g_camClampD, g_camFromD);
	if (st < 2000.0 && !g_camCut) { maxStep = floatmax(maxStep, st); maxTurn = floatmax(maxTurn, tu); sum += st; frames++; }
	new Float:now = get_gametime();
	if (now - at < 1.0 && now >= at) return;
	new Float:P[3]; pawn_origin(g_cur, P);
	server_print("[CSP] camlog mode %d seat %d step %.0f turn %.0f path %.0f dist %.0f frames %d", g_camMode, g_cur, maxStep, maxTurn, sum, get_distance_f(P, g_camPos), frames);
	at = now; maxStep = 0.0; maxTurn = 0.0; sum = 0.0; frames = 0;
}

bool:cam_open(const Float:p[3]) { new c = engfunc(EngFunc_PointContents, p); return c != CONTENTS_SOLID && c != CONTENTS_SKY; }

// How far the camera gets from `from` toward `to` and still sees the world. A point trace stops at walls but
// not at sky brushes (only the outside of the map stops it), and from up in the sky or outside the map the
// browser draws black slabs and cut-away streets. So it's a box trace (16 units of room around the camera, and
// the clip hulls do stop at the sky; a bare line let it graze along walls that then filled half the frame), the
// way is also walked for sky/solid, and a blocked camera stays 10 units short. Returns the fraction it got.
Float:cam_reach(const Float:from[3], const Float:to[3], Float:out[3])
{
	new Float:d[3]; xs_vec_sub_simple(to, from, d);
	new Float:full = vector_length(d);
	if (full < 1.0) { out = from; return 1.0; }
	new tr = create_tr2();
	engfunc(EngFunc_TraceHull, from, to, IGNORE_MONSTERS, HULL_HEAD, 0, tr);
	new Float:frac; get_tr2(tr, TR_flFraction, frac);
	if (get_tr2(tr, TR_StartSolid) || get_tr2(tr, TR_AllSolid))   // no room for the box where it starts: a line, then
	{
		engfunc(EngFunc_TraceLine, from, to, IGNORE_MONSTERS, 0, tr);
		get_tr2(tr, TR_flFraction, frac);
	}
	free_tr2(tr);
	new Float:len = full * frac, bool:blocked = frac < 1.0, Float:p[3];
	for (new Float:t = 16.0; ; t += 16.0)
	{
		if (t > len) t = len;
		for (new k = 0; k < 3; k++) p[k] = from[k] + d[k] * t / full;
		if (!cam_open(p)) { len = floatmax(t - 16.0, 0.0); blocked = true; break; }
		if (t >= len) break;
	}
	if (!blocked) { out = to; return 1.0; }
	len = floatmax(len - 10.0, 0.0);
	for (new k = 0; k < 3; k++) out[k] = from[k] + d[k] * len / full;
	return len / full;
}

// Wide shot centre: the turn player plus whoever stands in plain view of them. The old centre (the average of
// all four pawns) was usually inside a building or under the street between them, which put the camera there.
cam_group_base(s, const Float:P[3], Float:base[3])
{
	new Float:sum[3], n = 0;
	for (new k = 0; k < SEATS; k++)
	{
		new Float:o[3]; pawn_origin(k, o);
		if (k != s)
		{
			if (get_distance_f(o, P) > 600.0) continue;
			new tr = create_tr2();
			engfunc(EngFunc_TraceLine, P, o, IGNORE_MONSTERS, 0, tr);
			new Float:frac; get_tr2(tr, TR_flFraction, frac);
			free_tr2(tr);
			if (frac < 1.0) continue;
		}
		for (new j = 0; j < 3; j++) sum[j] += o[j];
		n++;
	}
	for (new j = 0; j < 3; j++) base[j] = sum[j] / float(n);
	new Float:e[3];
	if (!cam_open(base) || cam_reach(P, base, e) < 1.0) base = P;
}

// ------------------------------------------------------------- map overlay --
// Overhead "whole board" view. The camera goes straight above the board, outside the map: the BSP has no
// faces on its outer side, so from up there you look down into every street like a cut-away model. Nothing
// here uses temp-entity beams: the ground path dashes already fill the client's beam pool, and anything
// over the limit just doesn't draw. The path, the arrows and the pieces are real entities instead, shown
// only while the map view is up.
// Each piece is its character's portrait (csp_face.spr frame = SK_*) in the character-select colour, which also
// rings whose turn it is; the score table tags each row with the character while the map is up.
stock const CHAR_COL[SK_COUNT][3] = { {230, 96, 63}, {227, 181, 43}, {167, 213, 228}, {155, 173, 84}, {107, 159, 212}, {181, 185, 193}, {185, 138, 217}, {226, 226, 212} };
stock const CHAR_SHORT[SK_COUNT][] = { "Phoenix", "Elite", "Arctic", "Guerilla", "SEAL", "GSG-9", "SAS", "GIGN" };

// The camera entity leaves the world in this view, so it touches no BSP leaf and the engine's PVS check
// would stop sending it: clients kept its last in-world position (a tilted, too-close view). Same for the
// overlay pieces drawn over roofs. While the map is up, these and every player are always sent.
// From up there the whole map is in view, and the engine sends at most 256 entities a frame, in index order:
// on de_inferno and de_aztec that cut off the overlay (spawned last). So the map view drops what reads as
// clutter from above: the tiles and props on the spaces, and the map's decoration (func_illusionary vines
// and awnings, light glows and foliage sprites).
public fw_checkvis(ent, pset)
{
	if (g_camMode != CAM_MAP || ent < 1 || ent >= sizeof g_mapEntFlag) return FMRES_IGNORED;
	if (ent <= MaxClients || ent == g_cam || g_mapEntFlag[ent]) { forward_return(FMV_CELL, 1); return FMRES_SUPERCEDE; }
	if (g_mapHide[ent]) { forward_return(FMV_CELL, 0); return FMRES_SUPERCEDE; }
	return FMRES_IGNORED;
}

map_hide(e) { if (e > 0 && e < sizeof g_mapHide) g_mapHide[e] = true; }

// Height to draw things at a space so the view from above sees them: just over the space in the open,
// just over the roof when it's in a tunnel or indoors (climbs through up to 3 floors).
Float:map_draw_z(n)
{
	new Float:p[3]; p = g_nodePos[n]; p[2] += 24.0;
	for (new pass = 0; pass < 4; pass++)
	{
		new Float:e[3]; e = p; e[2] += 4096.0;
		new tr = create_tr2();
		engfunc(EngFunc_TraceLine, p, e, IGNORE_MONSTERS, 0, tr);
		new Float:frac, Float:hit[3]; get_tr2(tr, TR_flFraction, frac); get_tr2(tr, TR_vecEndPos, hit);
		free_tr2(tr);
		if (frac >= 1.0) break;
		new Float:q[3]; q = hit; q[2] += 2.0;
		if (engfunc(EngFunc_PointContents, q) != CONTENTS_SOLID) break;   // open sky above: seen from up there
		new bool:out = false;
		for (new k = 0; k < 128; k++)                                      // through the roof (8 units a step)
		{
			q[2] += 8.0;
			new c = engfunc(EngFunc_PointContents, q);
			if (c == CONTENTS_SKY) { out = true; break; }                  // roof meets the sky: no top face, the room shows through
			if (c != CONTENTS_SOLID) break;
		}
		if (out || q[2] - hit[2] > 1020.0) break;
		p = q; p[2] += 16.0;
	}
	return p[2];
}

beam_ent(const Float:a[3], const Float:b[3], r, g, bl, Float:width, Float:bright)
{
	new e = create_entity("beam");
	if (!e) return 0;
	// what CBeam::BeamInit + PointsInit do: a custom entity the client draws as a beam between origin and angles
	entity_set_string(e, EV_SZ_classname, "csp_mapbeam");
	entity_set_int(e, EV_INT_flags, entity_get_int(e, EV_INT_flags) | FL_CUSTOMENTITY);
	entity_set_string(e, EV_SZ_model, "sprites/laserbeam.spr");
	entity_set_int(e, EV_INT_modelindex, g_beamSpr);
	entity_set_int(e, EV_INT_solid, SOLID_NOT);
	entity_set_int(e, EV_INT_movetype, MOVETYPE_NONE);
	entity_set_int(e, EV_INT_rendermode, 0);                  // BEAM_POINTS, no flags
	entity_set_float(e, EV_FL_scale, width);                  // width in 0.1 units, max 255
	entity_set_int(e, EV_INT_body, 0);                        // no noise
	entity_set_int(e, EV_INT_skin, 0); entity_set_int(e, EV_INT_sequence, 0);
	new Float:col[3]; col[0] = float(r); col[1] = float(g); col[2] = float(bl);
	entity_set_vector(e, EV_VEC_rendercolor, col);
	entity_set_float(e, EV_FL_renderamt, bright);
	entity_set_float(e, EV_FL_frame, 0.0); entity_set_float(e, EV_FL_animtime, 0.0);
	entity_set_vector(e, EV_VEC_angles, b);
	new Float:mn[3], Float:mx[3];
	for (new k = 0; k < 3; k++) { mn[k] = floatmin(a[k], b[k]) - a[k]; mx[k] = floatmax(a[k], b[k]) - a[k]; }
	entity_set_size(e, mn, mx);
	entity_set_origin(e, a);
	entity_set_int(e, EV_INT_effects, EF_NODRAW);
	return e;
}

mark_ent(const spr[], r, g, bl)
{
	new e = create_entity("info_target");
	if (!e) return 0;
	entity_set_string(e, EV_SZ_classname, "csp_mapmark");
	entity_set_model(e, spr);
	entity_set_int(e, EV_INT_solid, SOLID_NOT);
	entity_set_int(e, EV_INT_movetype, MOVETYPE_NOCLIP);
	entity_set_int(e, EV_INT_rendermode, kRenderTransAlpha);   // solid colour: additive glows washed out to white on the sand
	entity_set_float(e, EV_FL_renderamt, 255.0);
	new Float:col[3]; col[0] = float(r); col[1] = float(g); col[2] = float(bl);
	entity_set_vector(e, EV_VEC_rendercolor, col);
	entity_set_int(e, EV_INT_effects, EF_NODRAW);
	return e;
}

map_flag(e) { if (e > 0 && e < sizeof g_mapEntFlag) { g_mapEntFlag[e] = true; g_mapEnt[g_mapEntN++] = e; } }

// Built once per board: a lit path along every link, arrowheads (two strokes each), an icon on every space
// showing its type, a portrait per seat, a ring for whose turn it is and the hostage icon. All hidden until the map view is switched on.
map_overlay_spawn()
{
	g_mapEntN = 0;
	arrayset(g_mapEntFlag, false, sizeof g_mapEntFlag);
	arrayset(g_mapHide, false, sizeof g_mapHide);
	for (new n = 0; n < g_nodeCount; n++) { map_hide(g_tileEnt[n]); map_hide(g_propEnt[n]); }
	static const CLUTTER[][] = { "func_illusionary", "env_sprite", "env_glow", "cycler_sprite" };
	for (new c = 0; c < sizeof CLUTTER; c++)
		for (new e = -1; (e = find_ent_by_class(e, CLUTTER[c])); ) map_hide(e);
	if (!g_nodeCount) return;
	for (new n = 0; n < g_nodeCount; n++) g_nodeDrawZ[n] = map_draw_z(n);
	map_view_plan();   // spaces and pieces sit on a plane over the whole map (map_proj), so they need the overhead camera
	// PHA-4096: a dark sheet under the whole board. From up there the screen past the map's edges sees no surface, so
	// nothing was drawn there and it kept old frames (the street view), flickering between them where the browser
	// rotates buffers. The farthest thing in view, so everything else draws over it. Placed in map_overlay_show.
	// kRenderTransColor at full alpha, like the spaces: drawn solid (kRenderNormal), the phone renderer (r_scene_scale)
	// skipped it for a frame every ~10 s and the sky flashed through.
	g_mapBack = mark_ent("sprites/csp/map_backdrop.spr", 255, 255, 255); map_flag(g_mapBack);
	if (g_mapBack) entity_set_int(g_mapBack, EV_INT_rendermode, kRenderTransColor);
	for (new n = 0; n < g_nodeCount; n++)
	for (new k = 0; k < g_nodeNextN[n]; k++)
	{
		new m = g_nodeNext[n][k], Float:a[3], Float:b[3], Float:d[3];
		// the path stays down at the spaces: the client culls a beam that touches no leaf of the map
		a = g_nodePos[n]; a[2] = g_nodeDrawZ[n];
		b = g_nodePos[m]; b[2] = g_nodeDrawZ[m];
		xs_vec_sub_simple(b, a, d);
		new Float:len = floatsqroot(d[0] * d[0] + d[1] * d[1]);
		if (len < 1.0 || g_mapEntN + 3 > sizeof g_mapEnt) continue;
		// the line stops short of the spaces so it doesn't run over the pieces standing on them
		new Float:p0[3], Float:p1[3];
		for (new j = 0; j < 3; j++) { p0[j] = a[j] + d[j] * 0.14; p1[j] = a[j] + d[j] * 0.86; }
		map_flag(beam_ent(p0, p1, 255, 236, 190, 200.0, 170.0));
		// arrowhead just past the middle of the link, pointing at the next space: on every other link and every
		// fork (an arrow per link put the view near the engine's 256-entities-per-packet cap)
		if (n % 2 && g_nodeNextN[n] < 2) continue;
		new Float:ux = d[0] / len, Float:uy = d[1] / len, Float:ah = floatmin(len * 0.22, 110.0);
		new Float:tip[3], Float:w1[3], Float:w2[3];
		for (new j = 0; j < 3; j++) tip[j] = a[j] + d[j] * 0.6;
		tip[2] += 4.0;
		w1[0] = tip[0] - ux * ah - uy * ah * 0.6; w1[1] = tip[1] - uy * ah + ux * ah * 0.6; w1[2] = tip[2];
		w2[0] = tip[0] - ux * ah + uy * ah * 0.6; w2[1] = tip[1] - uy * ah - ux * ah * 0.6; w2[2] = tip[2];
		map_flag(beam_ent(w1, tip, 255, 255, 255, 255.0, 255.0));
		map_flag(beam_ent(w2, tip, 255, 255, 255, 255.0, 255.0));
	}
	// every space, in the board tile's colours and labels (the tiles themselves are hidden: under roofs, too small).
	// Spaces and portraits are kRenderTransColor sprites. That's the one mode where Xash both writes depth, so the
	// path's beams (drawn after everything else) stay under them, and skips the "lightmap" it samples from the
	// floor below an alpha-tested sprite. Up on the overlay plane there is no floor and the sample came back
	// black; TransAlpha writes no depth, so the arrows ran over the pieces.
	for (new n = 0; n < g_nodeCount; n++)
	{
		new e = mark_ent("sprites/csp_space.spr", 255, 255, 255);
		g_mapSpace[n] = e;
		if (!e) continue;
		entity_set_int(e, EV_INT_rendermode, kRenderTransColor);
		entity_set_float(e, EV_FL_frame, float(g_nodeType[n]));
		new Float:o[3]; o = g_nodePos[n];
		new Float:f = map_proj(o, g_mapPlane + 6.0);
		entity_set_origin(e, o);
		entity_set_float(e, EV_FL_scale, g_mapH * 0.05 * f / 128.0);   // a bit smaller than a portrait (csp_space.spr is 128 px)
		map_flag(e);
	}
	for (new s = 0; s < SEATS; s++)
	{
		g_mapMark[s] = mark_ent("sprites/csp_face.spr", 255, 255, 255); map_flag(g_mapMark[s]);
		if (g_mapMark[s]) entity_set_int(g_mapMark[s], EV_INT_rendermode, kRenderTransColor);
	}
	// csp_space.spr frame 11: the hostages (a gold star), frame 12: whose turn (a ring, tinted per character).
	// CS's ihostage/iplayer icons read as a red "C" and an "H" over a space.
	for (new k = 0; k < 2; k++)
	{
		new e = mark_ent("sprites/csp_space.spr", 255, 255, 255); g_mapMark[SEATS + k] = e; map_flag(e);
		if (e) { entity_set_int(e, EV_INT_rendermode, kRenderTransColor); entity_set_float(e, EV_FL_frame, float(SPR_HOSTAGE + k)); }
	}
}

map_overlay_show(bool:on)
{
	for (new i = 0; i < g_mapEntN; i++)
		if (is_valid_ent(g_mapEnt[i])) entity_set_int(g_mapEnt[i], EV_INT_effects, on ? 0 : EF_NODRAW);
	if (on) { map_backdrop_place(); map_marks_step(); }
}

// Under the lowest space (deeper than the floors you can see from above), centred on the camera, about 5x the camera's
// height across: a screen wider than 16:9, a wider fov or the corners all still land on it. A sprite's scale goes over
// the network as 8.8 fixed point (max 256); 128 px x 255 covers a camera up to ~6500 units above it.
map_backdrop_place()
{
	if (!is_valid_ent(g_mapBack)) return;
	new Float:o[3]; o[0] = g_mapCam[0]; o[1] = g_mapCam[1]; o[2] = g_mapCam[2] - g_mapH - 768.0;
	entity_set_origin(g_mapBack, o);
	entity_set_float(g_mapBack, EV_FL_scale, floatmin(255.0, (g_mapH + 768.0) * 5.0 / 128.0));
}

// Fit the whole board on screen, straight down. Assumes the narrowest view a client might have (fov 90 on a
// 16:9 screen that keeps the horizontal fov: tan 1.0 across, 0.5625 up/down) and turns the board so its
// long side runs across the screen.
map_view_plan()
{
	new Float:lo[3], Float:hi[3];
	lo[0] = lo[1] = lo[2] = 99999.0; hi[0] = hi[1] = hi[2] = -99999.0;
	for (new n = 0; n < g_nodeCount; n++)
		for (new k = 0; k < 3; k++) { new Float:v = (k == 2) ? g_nodeDrawZ[n] : g_nodePos[n][k]; if (v < lo[k]) lo[k] = v; if (v > hi[k]) hi[k] = v; }
	new Float:hx = (hi[0] - lo[0]) / 2.0 + 150.0, Float:hy = (hi[1] - lo[1]) / 2.0 + 150.0;
	// across = x (north up) or across = y; take whichever needs less height
	new Float:hA = floatmax(hx / 1.0, hy / 0.5625), Float:hB = floatmax(hy / 1.0, hx / 0.5625);
	new bool:xAcross = hA <= hB;
	new Float:h = floatmin(hA, hB);
	new Float:cx = (lo[0] + hi[0]) / 2.0, Float:cy = (lo[1] + hi[1]) / 2.0;
	g_mapCam[0] = cx; g_mapCam[1] = cy; g_mapCam[2] = lo[2] + h;
	// a nudge toward "screen up" sets the yaw: +y up (x across) or +x up (y across)
	g_mapLook[0] = cx + (xAcross ? 0.0 : 2.0); g_mapLook[1] = cy + (xAcross ? 2.0 : 0.0); g_mapLook[2] = lo[2];
	g_mapH = h;
	// the overlay's plane: halfway up to the camera, over every roof and wall top on the board
	new Float:top = lo[2];
	for (new n = 0; n < g_nodeCount; n++) top = floatmax(top, g_nodeDrawZ[n]);
	g_mapPlane = floatmax(lo[2] + h * 0.5, top + 400.0);
	// the far corners must be inside the clients' draw distance
	new Float:far = floatmax(floatsqroot(h * h + hx * hx + hy * hy) + 600.0, h + 768.0 + 256.0);   // and the backdrop (map_backdrop_place)
	if (get_cvar_float("sv_zmax") < far) set_cvar_float("sv_zmax", float(floatround(far / 1024.0, floatround_ceil) * 1024));
}

// Slide a point up its line of sight to the overhead camera until it is at height z: it still shows over the
// same spot on screen, but now above every roof and wall top. Returns the factor that keeps a size on screen.
Float:map_proj(Float:o[3], Float:z)
{
	new Float:dz = g_mapCam[2] - o[2];
	if (dz < 1.0) return 1.0;
	new Float:f = floatclamp((z - o[2]) / dz, 0.0, 0.9);
	for (new k = 0; k < 3; k++) o[k] += (g_mapCam[k] - o[k]) * f;
	return 1.0 - f;
}

// every frame while the map is up: the character's portrait rides on each piece (on the overlay plane, so roofs
// and walls never cover it), a ring in the character's colour marks whose turn it is, and the hostage icon sits on their space
map_marks_step()
{
	new Float:dia = g_mapH * 0.075;      // portrait diameter: about 1/15 of the screen height (csp_face.spr is 128 px)
	new Float:sdia = g_mapH * 0.05;      // space icons (sized in map_overlay_spawn)
	new Float:ring[3];
	for (new s = 0; s < SEATS; s++)
	{
		new e = g_mapMark[s]; if (!is_valid_ent(e)) continue;
		new Float:o[3]; pawn_origin(s, o);
		o[2] = g_nodePos[g_pos[s]][2];
		// pieces sharing a space: spread the portraits so each one shows
		new same = 0, before = 0;
		for (new q = 0; q < SEATS; q++) if (g_pos[q] == g_pos[s]) { same++; if (q < s) before++; }
		if (same > 1) { new Float:t = float(before) * 360.0 / float(same) + 45.0; o[0] += floatcos(t, degrees) * dia * 0.75; o[1] += floatsin(t, degrees) * dia * 0.75; }
		if (s == g_cur) ring = o;
		new Float:fk = map_proj(o, g_mapPlane + 16.0);
		entity_set_origin(e, o);
		entity_set_float(e, EV_FL_scale, dia * fk / 128.0);
		entity_set_float(e, EV_FL_frame, float(g_seatSkin[s]));
	}
	new r = g_mapMark[SEATS + 1];
	if (is_valid_ent(r))
	{
		new Float:fk = map_proj(ring, g_mapPlane + 20.0);
		entity_set_origin(r, ring);
		entity_set_float(r, EV_FL_scale, dia * 1.45 * fk / 128.0);   // a ring around the portrait
		new Float:col[3]; for (new k = 0; k < 3; k++) col[k] = float(CHAR_COL[g_seatSkin[g_cur]][k]);
		entity_set_vector(r, EV_VEC_rendercolor, col);
		// steady (PHA-4096): it pulsed (kRenderFxPulseFastWide) for as long as the map was up; the colour already says whose turn
	}
	new h = g_mapMark[SEATS];
	if (is_valid_ent(h))
	{
		new Float:o[3]; o = g_nodePos[g_hostage];
		new Float:fk = map_proj(o, g_mapPlane + 10.0);
		entity_set_origin(h, o);
		entity_set_float(h, EV_FL_scale, sdia * 1.5 * fk / 128.0);
	}
}

toggle_map_view()
{
	if (g_camMode == CAM_MAP) { cam_shot(CAM_FOLLOW); return; }
	map_view_plan();
	cam_shot(CAM_MAP);
}

// dev: csp_mapview toggles the map overlay without a turn menu (headless screenshots)
public cmd_mapview()
{
	if (g_state == ST_BOARD) toggle_map_view();
	// what a client in the map view gets sent: every drawable entity (the engine caps a packet at 256)
	new sent = 0, n = global_get(glb_maxEntities);
	for (new e = 1; e < n; e++)
		if (is_valid_ent(e) && entity_get_int(e, EV_INT_modelindex) && !(entity_get_int(e, EV_INT_effects) & EF_NODRAW) && !(g_camMode == CAM_MAP && e < sizeof g_mapHide && g_mapHide[e])) sent++;
	new arg[8]; read_argv(1, arg, charsmax(arg));
	if (arg[0] == 'v')
		for (new e = 1; e < n; e++)
			if (is_valid_ent(e) && entity_get_int(e, EV_INT_modelindex) && !(entity_get_int(e, EV_INT_effects) & EF_NODRAW))
			{ new cn[32], md[48]; entity_get_string(e, EV_SZ_classname, cn, charsmax(cn)); entity_get_string(e, EV_SZ_model, md, charsmax(md)); server_print("ENT %d %s %s", e, cn, md); }
	server_print("[CSP] map view %s (h %.0f, %d overlay entities, %d drawable entities sent, %d edicts)", g_camMode == CAM_MAP ? "on" : "off", g_mapH, g_mapEntN, sent, entity_count());
	return PLUGIN_HANDLED;
}

offset(const Float:P[3], const Float:F[3], const Float:R[3], Float:f, Float:r, Float:u, Float:out[3])
{
	for (new k = 0; k < 3; k++) out[k] = P[k] + F[k] * f + R[k] * r;
	out[2] += u;
}

// fade every human's screen. dir: 0 = fade in from black, 1 = fade out and stay black
fade(dir, Float:secs)
{
	static msg; if (!msg) msg = get_user_msgid("ScreenFade");
	new dur = floatround(secs * 4096.0);
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || is_user_bot(id)) continue;
		message_begin(MSG_ONE, msg, _, id);
		write_short(dur); write_short(dir ? 4096 : 0); write_short(dir ? (0x0001 | 0x0004) : 0x0000);
		write_byte(0); write_byte(0); write_byte(0); write_byte(255);
		message_end();
	}
}

Float:floatmod(Float:a, Float:m) { while (a >= m) a -= m; while (a < 0.0) a += m; return a; }

release_cameras()
{
	for (new id = 1; id <= MaxClients; id++)
		if (is_user_connected(id) && !is_user_bot(id)) attach_view(id, id);
}

// ----------------------------------------------------------------- HUD --
// No crosshair while the board plays: everyone watches the director camera, so it's just a dot in the
// middle of someone else's turn. Minigames and races get it back. m_iHideHUD is resent by the game on change.
#define HIDEHUD_CROSSHAIR (1<<6)
crosshair_sync()
{
	new bool:hide = (g_state == ST_BOARD || g_state == ST_END || g_state == ST_MG_INTRO || g_state == ST_MG_RESULT || g_lobby);
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || is_user_bot(id)) continue;
		new f = get_member(id, m_iHideHUD), want = (hide && !g_ownView[id]) ? (f | HIDEHUD_CROSSHAIR) : (f & ~HIDEHUD_CROSSHAIR);
		if (want != f) set_member(id, m_iHideHUD, want);
	}
}

new g_tblHash[33], Float:g_tblAt[33], Float:g_tblUp[33];   // the table as this player last got it; g_tblUp: when it went up (0: not up)

public ev_resethud(id) { g_tblUp[id] = 0.0; tip_hud_wiped(id); }

// true when this player's table text differs from what they last got, it's due for a refresh (a lost packet),
// or it isn't up (just joined or spawned, or the hold ran out). "" blanks it while it may still be up.
bool:hud_changed(id, const text[], extra = 0)   // extra: anything else that moves it (spectating)
{
	new h = strlen(text) + extra * 7919;
	for (new i = 0; text[i]; i++) h = h * 31 + text[i];
	new Float:now = get_gametime();
	if (now < g_tblAt[id]) g_tblUp[id] = g_tblAt[id] = 0.0;   // new map
	if (g_tblUp[id] > 0.0 && now - g_tblUp[id] > HUD_HOLD + 0.3) g_tblUp[id] = 0.0;   // (tick after it timed out)
	if (!text[0] && g_tblUp[id] == 0.0) return false;
	if (text[0] && g_tblUp[id] == 0.0) g_tblUp[id] = now;
	else if (h == g_tblHash[id] && now - g_tblAt[id] < 2.5) return false;
	g_tblHash[id] = h; g_tblAt[id] = now;
	return true;
}

table_off()
{
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || is_user_bot(id) || !hud_changed(id, "")) continue;
		set_hudmessage(242, 163, 58, 0.70, 0.12, 0, 0.0, HUD_HOLD, 0.0, 0.0, CH_TABLE);
		show_hudmessage(id, " ");
	}
}

// minigame tutorial, top left: while everyone waits, from the intro on the board, while everyone waits, and the first 25 s of the race
bool:hud_tutorial()
{
	static Float:tutAt, offLeft;
	new Float:now = get_gametime(), Float:t = (g_state == ST_REMOTE_RACE) ? now - g_raceStart : 0.0;
	new bool:on = MG_TUT[g_mg][0] && (g_state == ST_REMOTE_WAIT || (g_state == ST_REMOTE_RACE && t < 25.0) || g_state == ST_MG_INTRO);
	if (!on && !offLeft) return false;
	if (now - tutAt < 2.5 && now >= tutAt && on == (offLeft == 3)) return true;
	tutAt = now;
	offLeft = on ? 3 : offLeft - 1;   // blank it three times over (lost packets): it's held for minutes
	set_hudmessage(255, 232, 90, 0.04, g_state == ST_MG_INTRO ? 0.56 : 0.30, 0, 0.0, HUD_HOLD, 0.0, 0.0, CH_TUT);   // below the intro banner and sides line
	for (new id = 1; id <= MaxClients; id++)
		if (is_user_connected(id) && !is_user_bot(id) && !is_touch(id)) show_hudmessage(id, "%s", on ? MG_TUT[g_mg] : " ");   // phones get the page's card (CSP_CARD)
	return true;
}

// ---------------------------------------------------------------- tips --
// Tips come from web/public/tips.json (the page's loading screen reads the same file). In game they go to the
// tutorial's HUD channel (CH_TUT), bottom centre, only while no minigame how-to card is using it. Held for
// minutes and blanked with " " after TIP_SHOW seconds (see HUD_HOLD), so a tip never blinks. Rate limits:
// an ambient tip at most every TIP_GAP seconds per player, a tip tied to the moment (your turn, landing on a
// space) at most every TIP_GAP_CTX.
#define TIP_SHOW     14.0
#define TIP_GAP      45.0
#define TIP_GAP_CTX  8.0
new bool:g_tutBusy;
new bool:g_tipUp[33], Float:g_tipAt[33], Float:g_tipOff[33], bool:g_tipSeen[33][TIP_N], g_tipTurns[33];

tip_reset(id) { g_tipUp[id] = false; g_tipAt[id] = 0.0; g_tipTurns[id] = 0; for (new i = 0; i < TIP_N; i++) g_tipSeen[id][i] = false; }

tip_hud_wiped(id) { g_tipUp[id] = false; }   // a spawn clears the client's HUD list

tip_blank(id)
{
	g_tipUp[id] = false;
	if (!is_user_connected(id)) return;
	set_hudmessage(255, 232, 90, -1.0, 0.8, 0, 0.0, HUD_HOLD, 0.0, 0.0, CH_TUT);
	show_hudmessage(id, " ");
}

// picks an unseen tip for this moment: on = space just landed on (1-8, see tools/gen_tips.py), when = 1 turn, 2 wait
tip_pick(id, on, when)
{
	new pool[TIP_N], n = 0, bool:touch = is_touch(id);
	for (new pass = 0; pass < 2 && !n; pass++)
	{
		for (new i = 0; i < TIP_N; i++)
		{
			if (on ? TIP_ON[i] != on : (TIP_ON[i] || !(TIP_WHEN[i] & when))) continue;
			if (TIP_DEV[i] == 1 && touch) continue;
			if (TIP_DEV[i] == 2 && !touch) continue;
			if (TIP_DEV[i] == 3) continue;   // controllers can't be told from the server
			if (pass == 0 && g_tipSeen[id][i]) continue;
			pool[n++] = i;
		}
		if (!n) for (new i = 0; i < TIP_N; i++) g_tipSeen[id][i] = false;   // all seen: start over
	}
	return n ? pool[random(n)] : -1;
}

tip_show(id, i)
{
	if (i < 0 || !is_user_connected(id) || is_user_bot(id) || hud_spec(id)) return;
	new w[200], msg[220]; formatex(msg, charsmax(msg), "TIP: %s", TIP_TEXT[i]);
	wrap_text(msg, w, charsmax(w), is_touch(id) ? WRAP_TOUCH : WRAP_PC);
	set_hudmessage(255, 232, 90, -1.0, is_touch(id) ? 0.84 : 0.8, 0, 0.0, HUD_HOLD, 0.0, 0.0, CH_TUT);
	show_hudmessage(id, "%s", w);
	new Float:now = get_gametime();
	g_tipUp[id] = true; g_tipAt[id] = now; g_tipOff[id] = now + TIP_SHOW; g_tipSeen[id][i] = true;
}

// a tip tied to a moment: your turn starts (when 1) or you landed on a space (on)
tip_moment(id, on, when)
{
	if (g_tutBusy || !is_user_connected(id) || is_user_bot(id) || get_gametime() - g_tipAt[id] < TIP_GAP_CTX) return;
	new i = -1;
	if (when == 1 && !on && g_tipTurns[id]++ == 0) i = TIP_FIRST_TURN;   // the first turn of a match always says you can buy gear
	if (i < 0) i = tip_pick(id, on, when);
	tip_show(id, i);
}

tip_on_land(s, node)
{
	new on = 0;
	switch (g_nodeType[node])
	{
		case NT_EVENT: on = 1;
		case NT_SHOP: on = 2;
		case NT_ARMORY: on = 3;
		case NT_CAMPER: on = 4;
		case NT_DUEL: on = 5;
		case NT_VIP: on = 6;
		case NT_NEGOT: on = 7;
		case NT_SITE: on = 8;
	}
	if (on && !seat_is_bot(s)) tip_moment(g_seatPlayer[s], on, 0);
}

// every tick: take tips down when their time is up or the board is over, and offer one to anyone waiting
tips_tick(bool:tutBusy)
{
	g_tutBusy = tutBusy;
	new Float:now = get_gametime();
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || is_user_bot(id)) continue;
		if (g_tipUp[id])
		{
			if (tutBusy) g_tipUp[id] = false;   // the how-to card took the channel
			else if (now >= g_tipOff[id] || g_state != ST_BOARD || g_diceOpen) tip_blank(id);   // a case opening owns the bottom of a phone screen
			continue;
		}
		if (tutBusy || g_state != ST_BOARD || now - g_tipAt[id] < TIP_GAP) continue;
		new s = seat_of(id);
		if (s < 0 || s == g_cur || g_diceOpen) continue;   // your own turn gets its tip when the menu opens
		tip_show(id, tip_pick(id, 0, 2));
	}
}

public task_hud()
{
	crosshair_sync();
	tips_tick(hud_tutorial());
	if (g_state == ST_IDLE) { table_off(); return; }
	update_crosshair();
	if (g_state == ST_BOARD || g_state == ST_END || g_state == ST_MINIGAME || g_state == ST_MG_INTRO) refill_seats();
	spare_names();
	reclaim_ready();
	turn_watchdog();
	if (g_diceOpen) { table_off(); return; }
	if (g_state == ST_REMOTE_WAIT || g_state == ST_REMOTE_RACE || g_state == ST_RESUME) { hud_race(); return; }

	// Shared part: header, bonus-star leaders, one short row per seat. Gear and items used to ride on these
	// rows; with full loadouts the lines ran off the right edge and past the HUD message size limit.
	new buf[448], len;
	new hl[96], hw[100]; formatex(hl, charsmax(hl), "Hostages: %s  ($%d)", g_nodeArea[g_hostage], get_pcvar_num(c_hostage));
	wrap_text(hl, hw, charsmax(hw), WRAP_TABLE);   // "Hostages: CT Spawn  ($5000)" ran off the right edge
	len = formatex(buf, charsmax(buf), "CS PARTY  turn %d/%d%s^n%s^n^n", g_turn, g_maxTurns, overtime() ? "^nOVERTIME" : "", hw);   // on its own line: 30 characters ran off the right edge
	new mode = get_pcvar_num(c_awards);
	if (mode == 1 || mode == 3)
	{
		for (new k = 0; k < g_awardN; k++)
		{
			new who[48], al[96]; award_leader(g_awardCat[k], who, charsmax(who));
			formatex(al, charsmax(al), "%s %s: %s", mode == 3 ? "$" : "*", AW_NAME[g_awardCat[k]], who);
			len += wrap_text(al, buf[len], charsmax(buf) - len, WRAP_TABLE);   // a four-way tie ran off the edge
			len += formatex(buf[len], charsmax(buf) - len, "^n");
		}
		if (g_awardN) len += formatex(buf[len], charsmax(buf) - len, "^n");
	}
	// what "*" and "W" mean: the rows alone read as "*0 W0" to a first-time player
	len += formatex(buf[len], charsmax(buf) - len, "  * stars   W minigames won^n");
	// map view: each row says which portrait on the map is that player
	new bool:mapTags = (g_camMode == CAM_MAP && g_state == ST_BOARD);
	for (new s = 0; s < SEATS; s++)
		len += formatex(buf[len], charsmax(buf) - len, "%s%-14.14s $%5d  *%d  W%d%s%s^n", (s == g_cur && g_state == ST_BOARD) ? "+ " : "  ", g_seatName[s], g_money[s], g_stars[s], g_mgWins[s], mapTags ? "  " : "", mapTags ? CHAR_SHORT[g_seatSkin[s]] : "");

	// Compact, quiet version for touch screens: it sits over the middle of a small screen, so one short header,
	// one short row per seat (money and stars; minigame wins are on the desktop table and the end screen)
	new small[320], sl;
	sl = formatex(small, charsmax(small), "Turn %d/%d%s - hostages: %s^n", g_turn, g_maxTurns, overtime() ? " OT" : "", g_nodeArea[g_hostage]);
	for (new s = 0; s < SEATS; s++)
		sl += formatex(small[sl], charsmax(small) - sl, "%s%-10.10s $%d *%d%s%s^n", (s == g_cur && g_state == ST_BOARD) ? "+ " : "  ", g_seatName[s], g_money[s], g_stars[s], mapTags ? " " : "", mapTags ? CHAR_SHORT[g_seatSkin[s]] : "");

	// Personal part: your own gear and items, under the table.
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || is_user_bot(id)) continue;
		new bool:touch = is_touch(id), bool:spec = hud_spec(id);
		// top right on PCs (menus own the left side); top centre on phones (buttons own the right side).
		// Dead or spectating, the spectator bar covers the top fifth of the screen: start under it, and leave
		// out the gear block (nothing to use it on) so the table still ends above the bottom bar.
		// held for minutes, re-sent when the text changes (see HUD_HOLD)
		// phones: a dimmer tan (HUD text draws additively, so darker also reads as see-through) and a little higher
		if (touch) set_hudmessage(176, 150, 108, 0.37, spec ? 0.22 : 0.12, 0, 0.0, HUD_HOLD, 0.0, 0.0, CH_TABLE);
		else set_hudmessage(242, 163, 58, 0.70, spec ? 0.22 : 0.12, 0, 0.0, HUD_HOLD, 0.0, 0.0, CH_TABLE);
		new mine = seat_of(id), mineTxt[200] = "";
		if (mine >= 0 && !spec)
		{
			// "Knife Out x3", not the same name three times; wrapped so no line runs off the right edge
			// (the engine then shifts the whole line left, over the banners and "Press DUCK...")
			new gs[64], it[96], il = 0; gear_summary(mine, gs, charsmax(gs));
			for (new k = 0; k < g_itemN[mine]; k++)
			{
				new n = 0, bool:seen = false;
				for (new j = 0; j < g_itemN[mine]; j++) if (g_items[mine][j] == g_items[mine][k]) { if (j < k) seen = true; n++; }
				if (seen) continue;
				il += formatex(it[il], charsmax(it) - il, "%s%s", il ? ", " : "", ITEM_NAME[g_items[mine][k]]);
				if (n > 1) il += formatex(it[il], charsmax(it) - il, " x%d", n);
			}
			new raw[200];
			if (!touch) formatex(raw, charsmax(raw), "Gear: %s^nItems: %s", gs[0] ? gs : "none", il ? it : "none");
			else if (gs[0] || il) formatex(raw, charsmax(raw), "%s%s%s", gs, gs[0] && il ? " | " : "", it);   // phones: only when there's something, on one line
			if (raw[0]) { mineTxt[0] = '^n'; wrap_text(raw, mineTxt[1], charsmax(mineTxt) - 1, touch ? 40 : WRAP_TABLE); }
		}
		// (no "touch ? small : buf": Pawn's ?: between arrays of different sizes isn't safe)
		new out[640];
		if (touch) formatex(out, charsmax(out), "%s%s", small, mineTxt);
		else formatex(out, charsmax(out), "%s%s", buf, mineTxt);
		if (hud_changed(id, out, _:spec)) show_hudmessage(id, "%s", out);
	}
}

// ---------------------------------------------------------------- turn timer --
// A player who wanders off (or whose browser died) mid-decision used to stall the whole party. After
// csp_turn_timeout seconds (8 if they're gone) the bot logic makes that one decision; the seat stays theirs.
wait_for(s, kind) { g_waitKind[s] = kind; g_waitLast[s] = kind; g_waitAt[s] = get_gametime(); }

turn_watchdog()
{
	if (g_state != ST_BOARD) return;
	new s = g_cur, kind = g_waitKind[s];
	if (!kind) return;
	new id = g_seatPlayer[s], bool:gone = !is_user_connected(id) || bool:is_user_bot(id);   // a stand-in bot never answers
	new Float:limit = gone ? 8.0 : get_pcvar_float(c_turntime);
	if (limit <= 0.0 || get_gametime() - g_waitAt[s] < limit) return;
	g_waitKind[s] = W_NONE; g_waitLast[s] = W_NONE;
	remove_task(TASK_FLOW);
	if (!gone)
	{
		g_seatTmo[s]++;
		g_wdCancel = true; menu_cancel(id); g_wdCancel = false;
		nav_end(id); show_menu(id, 0, " ", 0);
		center_print(id,"Too slow! The bot decided for you this time.");
	}
	announce("%s %s; the bot logic decides.", g_seatName[s], gone ? "dropped" : "is taking a while");
	switch (kind)
	{
		case W_TURN: set_task(spd(0.2), "flow_roll", TASK_FLOW);
		case W_BRANCH:
		{
			new cur = g_pos[s], a = g_nodeNext[cur][0], b = g_nodeNext[cur][1];
			step_to(s, g_dist[b][g_hostage] < g_dist[a][g_hostage] ? b : a);
		}
		case W_HOSTAGE:
		{
			new bool:pay = g_money[s] >= get_pcvar_num(c_hostage);
			if (pay) rescue(s);
			set_task(spd(pay ? 2.6 : 0.4), "flow_step", TASK_FLOW);
		}
		case W_TARGET: switch (g_targetPurpose)
		{
			case 1: { new o = -1; for (new k = 0; k < SEATS; k++) if (k != s && (o < 0 || g_money[k] > g_money[o])) o = k; begin_duel(s, o); }
			case 0, 4: set_task(spd(0.2), "flow_roll", TASK_FLOW);   // item picks come from the turn menu: roll
			default: set_task(spd(0.3), "flow_step", TASK_FLOW);
		}
		default: set_task(spd(0.3), "flow_step", TASK_FLOW);   // shop, negotiator: walk on by
	}
}

// browser clients on phones say so in their userinfo (web/public/boot.js)
// character picked on the join screen (or "setinfo _csp_char N" in a console), -1 for random
char_pick(id) { new v[4]; get_user_info(id, "_csp_char", v, charsmax(v)); if (!v[0] || !isdigit(v[0])) return -1; new n = str_to_num(v); return (n >= 0 && n < SK_COUNT) ? n : -1; }
bool:is_touch(id) { new v[4]; get_user_info(id, "_csp_touch", v, charsmax(v)); return v[0] == '1'; }

// race maps: who's racing, who's still loading, finish times
hud_race()
{
	new buf[384], len;
	new Float:t = (g_state == ST_REMOTE_RACE) ? get_gametime() - g_raceStart : 0.0;
	new sub[48]; formatex(sub, charsmax(sub), "First wins $%d", get_pcvar_num(c_mgwin));
	len = formatex(buf, charsmax(buf), "CS PARTY  %s^n%s^n^n", MG_NAME[g_mg],
		g_state == ST_REMOTE_WAIT ? "Waiting for everyone..." : (g_state == ST_RESUME ? "Back to the board..." : sub));
	for (new s = 0; s < SEATS; s++)
	{
		new id = g_seatPlayer[s], st[24];
		if (!g_mgIn[s] && g_state != ST_REMOTE_WAIT) copy(st, charsmax(st), "watching");
		else if (g_finished[s]) formatex(st, charsmax(st), "%.1f s", g_finishTime[s]);
		// mid-race, an empty seat is someone who dropped (race_rebind seats a stand-in within a second)
		else if (!id || !is_user_connected(id)) copy(st, charsmax(st), g_state == ST_REMOTE_RACE ? "dropped" : "loading...");
		else if (g_state == ST_REMOTE_RACE) formatex(st, charsmax(st), "racing %.0f s", t);
		else copy(st, charsmax(st), "ready");
		len += formatex(buf[len], charsmax(buf) - len, "  %-14.14s %s^n", g_seatName[s], st);
	}
	// per player: desktop top right, phones right of centre (the tutorial has the left, buttons the far right);
	// under the spectator bar when watching
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || is_user_bot(id)) continue;
		new bool:spec = hud_spec(id);
		new bool:t = is_touch(id);   // phones get the same quiet tan as the board table
		set_hudmessage(t ? 176 : 242, t ? 150 : 163, t ? 108 : 58, t ? 0.50 : 0.70, spec ? 0.22 : (t ? 0.15 : 0.12), 0, 0.0, HUD_HOLD, 0.0, 0.0, CH_TABLE);
		if (hud_changed(id, buf, _:spec)) show_hudmessage(id, "%s", buf);
	}
}

// ---------------------------------------------------------------- HUD layout --
// Measured on the browser client (hud_fontscale 1.5) at 960x600 and on a phone at 863x360 landscape:
// desktop: AMXX menus own x < 0.33, the table owns x > 0.70 (y 0.12-0.80), engine centre prints sit at y ~0.27,
// spectators get black bars over y < 0.20 and y > 0.80 and "Press DUCK for Spectator Menu" at y ~0.72.
// phone: the table is top centre (x 0.37, y 0.15-0.58), menus at the left, touch buttons along the top and
// down the right; the free space is the lower middle. Banners and sublines are wrapped to fit those columns.
// (line widths: WRAP_* at the top of the file)
bool:hud_spec(id) { return !is_user_alive(id); }   // dead or watching: the spectator bars are up
Float:hud_banner_y(id) { return is_touch(id) ? (hud_spec(id) ? 0.50 : 0.62) : 0.33; }
Float:hud_sub_y(id) { return is_touch(id) ? (hud_spec(id) ? 0.60 : 0.74) : 0.44; }

// breaks lines at spaces so none runs past width characters (existing ^n breaks are kept)
wrap_text(const src[], out[], len, width)
{
	new o = 0, col = 0, sp = -1;
	for (new i = 0; src[i] && o < len; i++)
	{
		new c = src[i];
		out[o++] = c;
		if (c == '^n') { col = 0; sp = -1; continue; }
		col++;
		if (c == ' ') sp = o - 1;
		if (col > width && sp >= 0) { out[sp] = '^n'; col = o - sp - 1; sp = -1; }
	}
	out[o] = 0;
	return o;
}

// a HUD message to every human, placed and wrapped for their screen
hud_all(ch, r, g, b, bool:isBanner, Float:hold, Float:fin, Float:fout, const msg[])
{
	new w[256];
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || is_user_bot(id)) continue;
		new bool:touch = is_touch(id);
		wrap_text(msg, w, charsmax(w), touch ? WRAP_TOUCH : WRAP_PC);
		set_hudmessage(r, g, b, -1.0, isBanner ? hud_banner_y(id) : hud_sub_y(id), 0, 0.0, hold, fin, fout, ch);
		show_hudmessage(id, "%s", w);
	}
}

banner(const fmt[], any:...)
{
	new msg[192]; vformat(msg, charsmax(msg), fmt, 2);
	// its own HUD channel, not DHUD: a banner fired while the last one is still up (countdowns, awards then
	// the winner) replaces it instead of printing on top of it
	hud_all(CH_BANNER, 242, 163, 58, true, spd(3.0), 0.1, 0.3, msg);
	dbg("== %s", msg);
}

subline(const fmt[], any:...)
{
	new msg[192]; vformat(msg, charsmax(msg), fmt, 2);
	hud_all(CH_SUB, 221, 215, 196, false, spd(3.0), 0.1, 0.3, msg);
}

// Personal centre message. Phones get it in the subline spot: the engine's centre print lands at y ~0.27,
// in the middle of their table.
center_print(id, const fmt[], any:...)
{
	if (!is_user_connected(id) || is_user_bot(id)) return;
	new msg[192]; vformat(msg, charsmax(msg), fmt, 3);
	if (!is_touch(id)) { client_print(id, print_center, "%s", msg); return; }
	new w[256]; wrap_text(msg, w, charsmax(w), WRAP_TOUCH);
	set_hudmessage(255, 255, 255, -1.0, hud_sub_y(id), 0, 0.0, 3.0, 0.1, 0.3, CH_SUB);
	show_hudmessage(id, "%s", w);
}

// Game texts that only get in the way at a party. Round-end "Terrorists Win!" lands on the banner that
// already says who won, and "#Command_Not_Available" came from a joinclass sent outside the class menu.
public msg_textmsg(msgid, dest, id)
{
	if (g_state == ST_IDLE || get_msg_args() < 2) return PLUGIN_CONTINUE;
	new t[32]; get_msg_arg_string(2, t, charsmax(t));
	if (equal(t, "#Terrorists_Win") || equal(t, "#CTs_Win") || equal(t, "#Round_Draw") || equal(t, "#Game_Commencing")
		|| equal(t, "#Command_Not_Available") || equal(t, "#Cstrike_Tutor_", 15)) return PLUGIN_HANDLED;   // tutor texts (time-out on csp_towers) arrive untranslated
	return PLUGIN_CONTINUE;
}

// "Press DUCK for Spectator Menu" (a hint to anyone who is still an observer, e.g. in the lobby) showed through the
// help box. DUCK still opens the menu.
public msg_hudtext(msgid, dest, id)
{
	if (get_msg_args() < 1) return PLUGIN_CONTINUE;
	new t[16]; get_msg_arg_string(1, t, charsmax(t));
	return equal(t, "#Spec_Duck") ? PLUGIN_HANDLED : PLUGIN_CONTINUE;
}

sync_money(s)
{
	new id = g_seatPlayer[s];
	if (is_user_connected(id)) rg_add_account(id, g_money[s], AS_SET, false);
}

sync_score(s)
{
	new id = g_seatPlayer[s];
	if (!is_user_connected(id)) return;
	entity_set_float(id, EV_FL_frags, float(g_stars[s]));
	message_begin(MSG_ALL, g_msgScoreInfo);
	write_byte(id); write_short(g_stars[s]); write_short(g_mgWins[s]); write_short(0); write_short(get_member(id, m_iTeam));
	message_end();
}

// --------------------------------------------------------------- money --
gain(s, amt)
{
	if (amt <= 0) return 0;
	new add = min(max(0, MONEY_CAP - g_money[s]), amt);
	g_money[s] += add;
	if (g_money[s] > g_maxMoney[s]) g_maxMoney[s] = g_money[s];
	if (add < amt) announce("%s is at max money. $%d lost.", g_seatName[s], amt - add);
	sync_money(s);
	return add;
}
lose(s, amt) { new t = min(g_money[s], max(0, amt)); g_money[s] -= t; sync_money(s); return t; }
bool:overtime() { return g_turn > g_maxTurns - get_pcvar_num(c_ot); }
bool:has_item(s, it) { for (new k = 0; k < g_itemN[s]; k++) if (g_items[s][k] == it) return true; return false; }
bool:take_item(s, it)
{
	for (new k = 0; k < g_itemN[s]; k++) if (g_items[s][k] == it)
	{
		for (new j = k; j < g_itemN[s] - 1; j++) g_items[s][j] = g_items[s][j + 1];
		g_itemN[s]--; return true;
	}
	return false;
}

leader(except)
{
	new best = -1;
	for (new s = 0; s < SEATS; s++)
	{
		if (s == except) continue;
		if (best < 0 || g_stars[s] > g_stars[best] || (g_stars[s] == g_stars[best] && g_money[s] > g_money[best])) best = s;
	}
	return best;
}

bool:can_plant(node) { return (g_nodeType[node] == NT_BLUE || g_nodeType[node] == NT_RED || g_nodeType[node] == NT_EVENT) && g_traps[node] < 0 && node != g_hostage && node != g_startNode; }

move_hostage()
{
	new tries = 0, n;
	do { n = g_candidates[random(g_candCount)]; tries++; }
	while (tries < 50 && (n == g_hostage || node_occupied(n)));
	g_hostage = n;
	update_hostage_ent();
}
bool:node_occupied(n) { for (new s = 0; s < SEATS; s++) if (g_pos[s] == n) return true; return false; }

// Minigames are fought on the board map: hide every board piece so the arena reads as a plain map.
board_show(bool:show)
{
	g_boardHidden = !show;
	if (!show) for (new i = 0; i < g_nodeCount; i++) remove_task(TASK_RINGS + 1 + i);   // a sweep still going would keep drawing the path
	for (new i = 0; i < g_nodeCount; i++)
	{
		if (g_propEnt[i] && is_valid_ent(g_propEnt[i])) entity_set_int(g_propEnt[i], EV_INT_effects, show ? 0 : EF_NODRAW);
		if (g_tileEnt[i] && is_valid_ent(g_tileEnt[i])) entity_set_int(g_tileEnt[i], EV_INT_effects, show ? 0 : EF_NODRAW);
		if (g_trapEnt[i] && is_valid_ent(g_trapEnt[i])) entity_set_int(g_trapEnt[i], EV_INT_effects, show ? 0 : EF_NODRAW);
	}
	update_hostage_ent();
	if (show) g_ringsAt = 0.0;   // redraw the rings now instead of waiting out the period
}

update_hostage_ent()
{
	if (!is_valid_ent(g_hostageEnt)) return;
	if (g_state == ST_IDLE || g_boardHidden) { entity_set_int(g_hostageEnt, EV_INT_effects, EF_NODRAW); return; }
	new Float:o[3]; o = g_nodePos[g_hostage]; o[2] += 36.0;
	entity_set_origin(g_hostageEnt, o);
	entity_set_int(g_hostageEnt, EV_INT_effects, 0);
}

refresh_traps()
{
	for (new i = 0; i < g_nodeCount; i++)
	{
		if (g_traps[i] >= 0 && !g_trapEnt[i])
		{
			new e = create_entity("info_target");
			if (!e) continue;
			entity_set_string(e, EV_SZ_classname, "csp_trap");
			entity_set_model(e, "models/w_c4.mdl");
			entity_set_int(e, EV_INT_solid, SOLID_NOT);
			new Float:o[3]; o = g_nodePos[i]; o[2] += 2.0;
			entity_set_origin(e, o);
			if (g_boardHidden) entity_set_int(e, EV_INT_effects, EF_NODRAW);
			g_trapEnt[i] = e;
		}
		else if (g_traps[i] < 0 && g_trapEnt[i])
		{
			if (is_valid_ent(g_trapEnt[i])) remove_entity(g_trapEnt[i]);
			g_trapEnt[i] = 0;
		}
	}
}
clear_traps() { for (new i = 0; i < MAX_NODES; i++) g_traps[i] = -1; refresh_traps(); }

// ---------------------------------------------------------------- turns --
public flow_begin_seat()
{
	if (g_state != ST_BOARD) return;
	fade(1, 0.25);
	set_task(0.3, "flow_turn_cut", TASK_FLOW);
}

public flow_turn_cut()
{
	new s = g_cur;
	g_smoke[s] = false;
	g_camSnap = true;
	cam_shot(CAM_INTRO);
	fade(0, 0.4);
	banner("%s's turn", g_seatName[s]);
	sfx(SFX_TURN);
	// short: centred, a longer line runs into the score table on the right
	subline("$%d  |  hostages %d away", g_money[s], g_dist[g_pos[s]][g_hostage]);
	set_task(spd(1.8), "flow_turn_ready", TASK_FLOW);
}

public flow_turn_ready()
{
	new s = g_cur;
	cam_shot(CAM_FOLLOW);
	if (seat_is_bot(s)) set_task(spd(0.9), "flow_bot_buy", TASK_FLOW);
	else set_task(spd(0.5), "flow_human_buy", TASK_FLOW);   // turn menu: use items / jump
}

public flow_bot_buy() { new s = g_cur; ai_buy_gear(s); if (get_pcvar_num(c_buyany)) ai_shop(s, SIDE_NONE); ai_use_items(s); set_task(spd(0.8), "flow_roll", TASK_FLOW); }
public flow_human_buy() { show_turn_menu(g_cur); }

// ------------------------------------------------------------ case opening --
// Open a case, CS:GO style: a reel of rarity cards slides past a fixed centre and slows to a stop on the
// winner. Each character's die faces map to rarities by rank (their top value is the gold knife), so the odds
// are the old dice odds. Knife Out / Bhop Script open 2 / 3 reels stacked, stopping a beat apart. The
// entities are models every client already has (csp_case.mdl), so spectators and the broadcast camera see it.

new const RAR_NAME[5][] = { "Mil-Spec", "Restricted", "Classified", "Covert", "Knife" };
new const RAR_RGB[5][3] = { {75, 105, 255}, {136, 71, 255}, {211, 44, 230}, {235, 75, 75}, {255, 215, 0} };
// what came out of the case, named on the reveal (one picked per reel)
new const RAR_SKIN[5][4][] = {
	{ "P250 | Sand Dune", "MP7 | Army Recon", "Nova | Polar Mesh", "Glock-18 | Groundwater" },
	{ "M4A1 | Basilisk", "USP-S | Guardian", "Desert Eagle | Cobalt", "MAC-10 | Heat" },
	{ "AK-47 | Redline", "AWP | Hyper Beast", "M4A4 | Desolate Space", "Glock-18 | Water Elemental" },
	{ "AWP | Dragon Lore", "AK-47 | Fire Serpent", "M4A4 | Howl", "Desert Eagle | Blaze" },
	{ "Karambit | Fade", "Butterfly Knife | Doppler", "M9 Bayonet | Crimson Web", "Bayonet | Tiger Tooth" }
};
new const RAR_HIDDEN[] = "* Rare Special Item *";   // a knife's name (and number) until it turns over
new g_reelSkin[3], g_reelNm[3][48];

// 4 (gold) is the character's top value; the rest spread up from 0 (blue) by rank among the die's distinct
// values, so a die's low face always reads as a low pull (SEAL's 3 is Mil-Spec, not Covert)
rarity_of(sk, val)
{
	new below = 0, n = 0;
	for (new f = 0; f < 6; f++)
	{
		new v = SKIN_DICE[sk][f], bool:dup = false;
		for (new g = 0; g < f; g++) if (SKIN_DICE[sk][g] == v) dup = true;
		if (dup) continue;
		n++;
		if (v < val) below++;
	}
	if (below >= n - 1) return 4;
	return min(below * 4 / (n - 1), 3);
}

// the cards that fly past: weighted like a real case (mostly blue, gold about 1 in 50). Display only
reel_filler()
{
	new p = random(100);
	return p < 58 ? 0 : (p < 82 ? 1 : (p < 93 ? 2 : (p < 98 ? 3 : 4)));
}

Float:reel_time(r) { return REEL_TIME + float(r) * REEL_STAG; }

// csp_case.mdl card skins: 1-16 the named skins (rarity * 4 + RAR_SKIN index), 17 the gold "Rare Special Item" card a
// knife hides behind until it lands, 18-21 the knives themselves
card_skin(rar, v, bool:shown) { return rar < 4 ? 1 + rar * 4 + v : (shown ? 18 + v : 17); }
win_ent(r, part) { return g_diceEnt[REEL_WINDOW + r * 4 + part]; }   // 0 strip, 1 marker, 2 glow, 3 number

// Case text sits clear of the reel: the title above it, the pulls below the lowest reel (the reel itself hangs
// a little under the middle of the frame, see reel_anchor)
case_text(ch, r, g, b, bool:below, Float:hold, const msg[])
{
	new w[256];
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || is_user_bot(id)) continue;
		new bool:touch = is_touch(id);
		wrap_text(msg, w, charsmax(w), touch ? WRAP_TOUCH : WRAP_PC);
		new Float:y = below ? (touch ? 0.78 : 0.75) - (g_diceN > 1 ? 0.05 : 0.0) : (touch ? 0.22 : 0.26) - 0.045 * float(g_diceN - 1);
		set_hudmessage(r, g, b, -1.0, y, 0, 0.0, hold, 0.05, 0.3, ch);
		show_hudmessage(id, "%s", w);
	}
}

public flow_roll()
{
	new s = g_cur, id = g_seatPlayer[s], sk = g_seatSkin[s];
	g_waitKind[s] = W_NONE;
	g_diceN = 1 + g_extraCrates[s];
	g_extraCrates[s] = 0;
	new bool:alive = bool:is_user_alive(id);
	new Float:po[3], Float:F[2];
	if (alive)
	{
		new Float:ang[3]; entity_get_vector(id, EV_VEC_origin, po); entity_get_vector(id, EV_VEC_angles, ang);
		F[0] = floatcos(ang[1], degrees); F[1] = floatsin(ang[1], degrees);
	}
	else
	{
		po = g_nodePos[g_pos[s]]; po[2] += 37.0;
		new Float:l = floatsqroot(g_camFwd[0] * g_camFwd[0] + g_camFwd[1] * g_camFwd[1]);
		if (l < 0.01) { F[0] = 1.0; F[1] = 0.0; } else { F[0] = g_camFwd[0] / l; F[1] = g_camFwd[1] / l; }
	}
	g_reelS[0] = -F[1]; g_reelS[1] = F[0];                   // screen-right for the dice camera shot, which sits out front looking back
	g_reelT[0] = F[0]; g_reelT[1] = F[1]; g_reelT[2] = 0.0;  // toward that camera (reel_anchor squares both up once the camera is placed)
	new Float:face[3], Float:fwd[3]; fwd[0] = F[0]; fwd[1] = F[1]; vector_to_angle(fwd, face); face[0] = 0.0; face[2] = 0.0;
	if (alive) { if (g_navThawed[id]) nav_end(id); freeze(id); }
	for (new r = 0; r < 3; r++)
	{
		g_reelDone[r] = true; g_reelIdx[r] = -999;
		if (r < g_diceN)
		{
			g_reelDone[r] = false;
			g_reelC[r] = po; g_reelC[r][2] = po[2] + DICE_LIFT + (float(g_diceN - 1) / 2.0 - float(r)) * 44.0;
			for (new i = 0; i < REEL_LEN; i++) { g_reelR[r][i] = reel_filler(); g_reelV[r][i] = random(4); }
			g_diceVal[r] = SKIN_DICE[sk][random(6)];
			if (r == 0 && g_rigged[s] > 0) { g_diceVal[r] = g_rigged[s]; g_rigged[s] = 0; }
			g_reelR[r][REEL_WIN] = rarity_of(sk, g_diceVal[r]);
			g_reelSkin[r] = random(4);
			for (new q = 0; q < r; q++) if (g_reelR[q][REEL_WIN] == g_reelR[r][REEL_WIN] && g_reelSkin[q] == g_reelSkin[r]) { g_reelSkin[r] = (g_reelSkin[r] + 1) % 4; q = -1; }
			// the near miss: often a knife sits right after the winner and creeps up as the reel stops. Display only, odds unchanged
			if (g_reelR[r][REEL_WIN] < 4 && random(100) < 40) g_reelR[r][REEL_WIN + 1] = 4;
			g_reelV[r][REEL_WIN] = g_reelSkin[r];   // the card that lands is the item named on the reveal
		}
		for (new p = 0; p < 4; p++) if (is_valid_ent(win_ent(r, p))) entity_set_int(win_ent(r, p), EV_INT_effects, EF_NODRAW);   // up once the camera has cut
		for (new k = 0; k < REEL_SLOTS; k++)
		{
			new e = g_diceEnt[r * REEL_SLOTS + k];
			if (!is_valid_ent(e)) continue;
			entity_set_vector(e, EV_VEC_velocity, Float:{ 0.0, 0.0, 0.0 });
			entity_set_vector(e, EV_VEC_angles, face);
			entity_set_int(e, EV_INT_skin, 0);
			entity_set_float(e, EV_FL_renderamt, 0.0);
			entity_set_int(e, EV_INT_effects, r < g_diceN ? 0 : EF_NODRAW);
			if (r < g_diceN) entity_set_origin(e, g_reelC[r]);
		}
	}
	g_diceOpen = true; g_reelAnchor = false;
	g_camSnap = true; cam_shot(CAM_DICE);   // cut, don't ease: the eased path flew the camera through the cards
	table_off();                            // the table sits over the reel on phones; task_hud brings it back after the reveal
	for (new id = 1; id <= MaxClients; id++) if (g_tipUp[id]) tip_blank(id);   // on phones a tip sat right where the pull's name lands
	g_reelStart = get_gametime();
	client_cmd(0, "play ^"csp/case_open.wav^"");
	new t[96]; if (g_diceN > 1) formatex(t, charsmax(t), "%s opens %d cases", g_seatName[s], g_diceN); else formatex(t, charsmax(t), "%s opens a case", g_seatName[s]);
	case_text(CH_BANNER, 235, 232, 222, false, spd(2.6), t);
	for (new r = 0; r < 3; r++) g_reelNm[r][0] = 0;
	remove_task(TASK_DICE);
	set_task(0.04, "task_reel", TASK_DICE, _, _, "b");
}

public task_reel()
{
	if (!g_reelAnchor) { g_reelAnchor = true; reel_anchor(); }
	new Float:el = get_gametime() - g_reelStart, bool:lead = true, bool:all = true;
	for (new r = 0; r < g_diceN; r++)
	{
		if (g_reelDone[r]) continue;
		new Float:T = reel_time(r), Float:u = floatmin(el / T, 1.0), Float:inv = 1.0 - u;
		// quartic ease-out: fast spin, then a long crawl over the last few cards, where the near miss plays out
		new Float:x = float(REEL_WIN) * REEL_SP * (1.0 - inv * inv * inv * inv);
		new Float:xv = float(REEL_WIN) * REEL_SP * 4.0 * inv * inv * inv / T;
		new ic = floatround(x / REEL_SP);
		if (ic != g_reelIdx[r])
		{
			g_reelIdx[r] = ic;
			if (ic >= 0 && ic < REEL_LEN) reel_tick(r, ic, u, lead);
		}
		lead = false;
		reel_place(r, x, u >= 1.0 ? 0.0 : xv, ic);
		if (u >= 1.0) { g_reelDone[r] = true; reel_land(r); } else all = false;
	}
	if (all)
	{
		remove_task(TASK_DICE);   // g_diceOpen stays up until flow_dice_done: on phones the table came back over the reveal
		set_task(spd(0.9), "flow_dice_done", TASK_FLOW);
	}
}

// Hang the reels in front of the lens once the camera has cut to the case shot. Placed off the pawn, a cramped
// space (dust2's tunnels) left the camera too close, and the reel sat above the frame and then filled it.
// They face the lens square on, pitch included (a low camera looking up turned them into trapezoids), and
// 2 or 3 reels stack tight along the camera's own up axis (the strips overlap a little), still in front of the pawn.
reel_anchor()
{
	new Float:v[3]; xs_vec_sub_simple(g_camLook, g_camPos, v);
	new Float:dist = vector_length(v), Float:hl = floatsqroot(v[0] * v[0] + v[1] * v[1]);
	if (dist < 1.0 || hl < 0.01) return;   // no camera yet: keep the spot flow_roll picked
	new Float:D = dist >= 150.0 ? 150.0 : floatmax(dist * 0.9, 80.0), Float:f[3], Float:u[3];
	for (new k = 0; k < 3; k++) { f[k] = v[k] / dist; g_reelT[k] = -f[k]; }
	g_reelS[0] = v[1] / hl; g_reelS[1] = -v[0] / hl;
	u[0] = g_reelS[1] * f[2]; u[1] = -g_reelS[0] * f[2]; u[2] = g_reelS[0] * f[1] - g_reelS[1] * f[0];   // up = right x forward
	new Float:face[3]; vector_to_angle(g_reelT, face); face[2] = 0.0;
	new Float:sc = floatmax(D / 150.0, 0.88);   // squeezed into a tight spot: tighten the stack with the shorter throw (cards are 27 tall)
	for (new r = 0; r < g_diceN; r++)
	{
		new Float:off = ((float(g_diceN - 1) / 2.0 - float(r)) * 31.0 - (g_diceN == 1 ? 26.0 : (g_diceN == 2 ? 10.0 : 0.0))) * sc;   // a little low: the title sits above, the pull's name below
		for (new k = 0; k < 3; k++) g_reelC[r][k] = g_camPos[k] + f[k] * D + u[k] * off;
		for (new k = 0; k < REEL_SLOTS; k++) { new e = g_diceEnt[r * REEL_SLOTS + k]; if (is_valid_ent(e)) entity_set_vector(e, EV_VEC_angles, face); }
		// the case window: smoked strip just behind the cards, the gold marker just in front
		for (new p = 0; p < 2; p++)
		{
			new e = win_ent(r, p); if (!is_valid_ent(e)) continue;
			new Float:o[3], Float:d = p == 0 ? -2.0 : 2.5;
			for (new k = 0; k < 3; k++) o[k] = g_reelC[r][k] + g_reelT[k] * d;
			entity_set_origin(e, o); entity_set_vector(e, EV_VEC_angles, face); entity_set_int(e, EV_INT_effects, 0);
		}
		for (new p = 2; p < 4; p++) if (is_valid_ent(win_ent(r, p))) entity_set_vector(win_ent(r, p), EV_VEC_angles, face);
	}
}

reel_place(r, Float:x, Float:xv, ic)
{
	for (new k = -(REEL_SLOTS / 2); k <= REEL_SLOTS / 2; k++)
	{
		new i = ic + k, slot = ((i % REEL_SLOTS) + REEL_SLOTS) % REEL_SLOTS, e = g_diceEnt[r * REEL_SLOTS + slot];
		if (!is_valid_ent(e)) continue;
		new Float:off = float(i) * REEL_SP - x, Float:o[3], Float:v[3];
		o[0] = g_reelC[r][0] + g_reelS[0] * off; o[1] = g_reelC[r][1] + g_reelS[1] * off; o[2] = g_reelC[r][2];
		v[0] = -g_reelS[0] * xv; v[1] = -g_reelS[1] * xv; v[2] = 0.0;
		entity_set_origin(e, o);
		entity_set_vector(e, EV_VEC_velocity, v);
		new Float:a = floatabs(off), Float:amt = a < 96.0 ? 255.0 : (a > 134.0 ? 0.0 : 255.0 * (134.0 - a) / 38.0);   // gone by the strip's ends (276 wide)
		entity_set_int(e, EV_INT_rendermode, amt >= 255.0 ? kRenderNormal : kRenderTransTexture);   // solid cards, see-through only as they leave the window
		entity_set_float(e, EV_FL_renderamt, amt);
		entity_set_int(e, EV_INT_skin, (i >= 0 && i < REEL_LEN) ? card_skin(g_reelR[r][i], g_reelV[r][i], false) : 1);
	}
}

reel_light(r, rar, rad, life)
{
	new Float:o[3]; o = g_reelC[r];
	for (new k = 0; k < 3; k++) o[k] += g_reelT[k] * 40.0;   // toward the camera
	message_begin(MSG_BROADCAST, SVC_TEMPENTITY);
	write_byte(TE_ELIGHT);
	write_short(4070 - r);
	write_coord_f(o[0]); write_coord_f(o[1]); write_coord_f(o[2]);
	write_coord(rad);
	write_byte(RAR_RGB[rar][0]); write_byte(RAR_RGB[rar][1]); write_byte(RAR_RGB[rar][2]);
	write_byte(life);
	write_coord(0);
	message_end();
}

reel_tick(r, ic, Float:u, bool:lead)
{
	reel_light(r, g_reelR[r][ic], 170, 2);
	if (lead) emit_sound(g_diceEnt[r * REEL_SLOTS], CHAN_ITEM, "csp/case_tick.wav", 0.6, ATTN_NONE, 0, 125 - floatround(u * 35.0));
}

reel_flash(rar, alpha, Float:secs)
{
	static msg; if (!msg) msg = get_user_msgid("ScreenFade");
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || is_user_bot(id)) continue;
		message_begin(MSG_ONE, msg, _, id);
		write_short(floatround(secs * 4096.0)); write_short(0); write_short(0x0000);
		write_byte(RAR_RGB[rar][0]); write_byte(RAR_RGB[rar][1]); write_byte(RAR_RGB[rar][2]); write_byte(alpha);
		message_end();
	}
}

reel_land(r)
{
	new rar = g_reelR[r][REEL_WIN], e = g_diceEnt[r * REEL_SLOTS + REEL_WIN % REEL_SLOTS];
	for (new k = 0; k < REEL_SLOTS; k++)
	{
		new o = g_diceEnt[r * REEL_SLOTS + k];
		if (!is_valid_ent(o)) continue;
		entity_set_vector(o, EV_VEC_velocity, Float:{ 0.0, 0.0, 0.0 });
		if (o != e) { entity_set_int(o, EV_INT_rendermode, kRenderTransTexture); entity_set_float(o, EV_FL_renderamt, floatmin(entity_get_float(o, EV_FL_renderamt), 100.0)); }   // losers sink into the strip, still readable
	}
	new Float:c[3]; c = g_reelC[r];
	if (is_valid_ent(e))   // the winner lifts out of the strip toward the lens and its rarity glow comes up behind it
	{
		new Float:p[3]; for (new k = 0; k < 3; k++) p[k] = c[k] + g_reelT[k] * 24.0;
		entity_set_origin(e, p); entity_set_int(e, EV_INT_rendermode, kRenderNormal); entity_set_float(e, EV_FL_renderamt, 255.0);
	}
	new gl = win_ent(r, 2);
	if (is_valid_ent(gl))
	{
		new Float:p[3]; for (new k = 0; k < 3; k++) p[k] = c[k] + g_reelT[k];   // over the strip and the dimmed losers, under the lifted winner
		entity_set_origin(gl, p); entity_set_int(gl, EV_INT_body, 3 + rar); entity_set_float(gl, EV_FL_renderamt, rar >= 4 ? 255.0 : 190.0 + 15.0 * float(rar));
		entity_set_int(gl, EV_INT_effects, 0);
	}
	reel_light(r, rar, 100 + 70 * rar, 10 + 4 * rar);
	new sparks = rar >= 4 ? 4 : (rar >= 1 ? 1 : 0);
	for (new k = 0; k < sparks; k++)
	{
		message_begin(MSG_BROADCAST, SVC_TEMPENTITY);
		write_byte(TE_SPARKS);
		engfunc(EngFunc_WriteCoord, c[0] + random_float(-14.0, 14.0)); engfunc(EngFunc_WriteCoord, c[1] + random_float(-14.0, 14.0)); engfunc(EngFunc_WriteCoord, c[2] + random_float(-14.0, 14.0));
		message_end();
	}
	if (rar >= 4)
	{
		client_cmd(0, "play ^"csp/knife_sting.wav^"");
		reel_flash(rar, 90, 0.35);   // a hit, not a wash: the reveal has to stay readable
		reel_shake(12.0, 1.0);
		reel_burst(c, rar, 150, 8);   // a gold kick on the street, gone before the result banner
		set_task(0.22, "task_knife_pulse", TASK_DICE + 1 + r);   // the gold card turns into the knife, and only then shows its number
	}
	else if (rar >= 2)
	{
		client_cmd(0, "play ^"csp/case_rare.wav^"");
		reel_flash(rar, rar >= 3 ? 60 : 40, 0.3);
		if (rar >= 3) { reel_shake(4.0, 0.5); reel_burst(c, rar, 110, 5); }
	}
	else client_cmd(0, "play ^"csp/case_land.wav^"");
	if (rar < 4) reel_number(r);
	reel_name(r, rar, rar >= 4 ? RAR_HIDDEN : RAR_SKIN[rar][g_reelSkin[r]]);
	dbg("%s case %d: %d (%s, %s)", g_seatName[g_cur], r + 1, g_diceVal[r], RAR_NAME[rar], RAR_SKIN[rar][g_reelSkin[r]]);
}

// the rolled number on a gold coin over the winning card's corner, just in front of the lifted card
reel_number(r)
{
	new e = win_ent(r, 3);
	if (!is_valid_ent(e)) return;
	new Float:p[3]; for (new k = 0; k < 3; k++) p[k] = g_reelC[r][k] + g_reelT[k] * 26.0;
	entity_set_origin(e, p);
	entity_set_int(e, EV_INT_body, 8 + clamp(g_diceVal[r], 0, 9));
	entity_set_int(e, EV_INT_effects, 0);
}

// the pulls so far, one line per case, under the reels, each led by the number it rolled ("+6  Butterfly Knife | Doppler"
// fits the 30-character wrap; a knife's number waits for it to turn over); tinted by the latest (lifted toward white:
// Mil-Spec blue was unreadable on dark maps)
reel_name(r, rar, const nm[])
{
	copy(g_reelNm[r], charsmax(g_reelNm[]), nm);
	new msg[192]; msg[0] = 0;
	for (new k = 0; k < g_diceN; k++)
	{
		if (!g_reelDone[k] || !g_reelNm[k][0]) continue;
		new n[8]; n[0] = 0; if (!equal(g_reelNm[k], RAR_HIDDEN)) formatex(n, charsmax(n), "+%d  ", g_diceVal[k]);
		format(msg, charsmax(msg), "%s%s%s%s", msg, msg[0] ? "^n" : "", n, g_reelNm[k]);   // short: a wrapped knife name ran off the bottom
	}
	new tc[3]; for (new k = 0; k < 3; k++) tc[k] = RAR_RGB[rar][k] + (255 - RAR_RGB[rar][k]) * 2 / 5;
	case_text(CH_SUB, tc[0], tc[1], tc[2], true, spd(2.0), msg);
}

// second gold hit after a knife: the gold card turns into the knife, the flash comes back and the sparks fly again
public task_knife_pulse(t)
{
	new r = t - TASK_DICE - 1;
	if (r < 0 || r > 2) return;
	new e = g_diceEnt[r * REEL_SLOTS + REEL_WIN % REEL_SLOTS];
	if (is_valid_ent(e)) entity_set_int(e, EV_INT_skin, card_skin(4, g_reelSkin[r], true));
	reel_number(r);
	reel_name(r, 4, RAR_SKIN[4][g_reelSkin[r]]);
	reel_flash(4, 70, 0.3);
	new Float:c[3]; c = g_reelC[r];
	for (new k = 0; k < 6; k++)
	{
		message_begin(MSG_BROADCAST, SVC_TEMPENTITY);
		write_byte(TE_SPARKS);
		engfunc(EngFunc_WriteCoord, c[0] + random_float(-24.0, 24.0)); engfunc(EngFunc_WriteCoord, c[1] + random_float(-24.0, 24.0)); engfunc(EngFunc_WriteCoord, c[2] + random_float(-20.0, 20.0));
		message_end();
	}
}

reel_shake(Float:amp, Float:secs)
{
	static msg; if (!msg) msg = get_user_msgid("ScreenShake");
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || is_user_bot(id)) continue;
		message_begin(MSG_ONE, msg, _, id);
		write_short(floatround(amp * 4096.0)); write_short(floatround(secs * 4096.0)); write_short(floatround(20.0 * 256.0));
		message_end();
	}
}

// a world light in the rarity colour that floods the street around the case
reel_burst(const Float:c[3], rar, rad, life)
{
	message_begin(MSG_BROADCAST, SVC_TEMPENTITY);
	write_byte(TE_DLIGHT);
	engfunc(EngFunc_WriteCoord, c[0]); engfunc(EngFunc_WriteCoord, c[1]); engfunc(EngFunc_WriteCoord, c[2]);
	write_byte(rad / 10);
	write_byte(RAR_RGB[rar][0]); write_byte(RAR_RGB[rar][1]); write_byte(RAR_RGB[rar][2]);
	write_byte(life); write_byte(rad / 25);   // radius, life and decay are all in tens
	message_end();
}

public flow_dice_done()
{
	new s = g_cur, id = g_seatPlayer[s];
	remove_task(TASK_DICE);
	g_diceOpen = false;
	for (new k = 0; k < sizeof g_diceEnt; k++) if (is_valid_ent(g_diceEnt[k])) entity_set_int(g_diceEnt[k], EV_INT_effects, EF_NODRAW);
	if (is_user_alive(id)) { place_pawn(s); freeze(id); }
	new r = 0, best = 0; for (new k = 0; k < g_diceN; k++) { r += g_diceVal[k]; best = max(best, g_reelR[k][REEL_WIN]); }
	new fl = g_flashed[s];
	if (fl) { r = max(0, r - fl); g_flashed[s] = 0; }
	new msg[128];
	if (g_diceN > 1 || fl) formatex(msg, charsmax(msg), "%s rolls %d%s%s%s", g_seatName[s], r, g_diceN > 1 ? (g_diceN == 3 ? " (bhop script)" : " (knife out)") : "", best >= 4 ? " KNIFE!" : "", fl ? " (faked out -3)" : "");
	else if (best >= 4) formatex(msg, charsmax(msg), "%s pulls a KNIFE! Rolls %d", g_seatName[s], r);
	else formatex(msg, charsmax(msg), "%s opens a %s. Rolls %d", g_seatName[s], RAR_NAME[best], r);
	hud_all(CH_BANNER, RAR_RGB[best][0], RAR_RGB[best][1], RAR_RGB[best][2], true, spd(3.0), 0.1, 0.3, msg);
	dbg("== %s", msg);
	g_stepsLeft = r; g_moveDepth = 0;
	cam_shot(CAM_FOLLOW);
	set_task(spd(1.2), "flow_step", TASK_FLOW);
}

public hc_reset_maxspeed_post(const id)
{
	// a maxspeed of 1 also kills jumping (found the hard way), so the crate phase pins position instead.
	// The winner holding the Deagle on the podium is meant to stay put.
	if (g_podArmed && id == g_seatPlayer[g_podSeat[0]]) set_entvar(id, var_maxspeed, 1.0);
}

public flow_step()
{
	new s = g_cur;
	g_waitKind[s] = W_NONE;
	if (g_stepsLeft <= 0) { land(s); return; }
	new cur = g_pos[s];
	if (g_nodeNextN[cur] > 1)
	{
		if (seat_is_bot(s))
		{
			new a = g_nodeNext[cur][0], b = g_nodeNext[cur][1];
			step_to(s, g_dist[b][g_hostage] < g_dist[a][g_hostage] ? b : a);
		}
		else { wait_for(s, W_BRANCH); show_branch_menu(s); }
		return;
	}
	step_to(s, g_nodeNext[cur][0]);
}

// pawns hop from space to space instead of teleporting

pawn_spot(s, node, Float:o[3])
{
	static const Float:OFF[SEATS][2] = { {-14.0, -14.0}, {14.0, -14.0}, {-14.0, 14.0}, {14.0, 14.0} };
	o[0] = g_nodePos[node][0] + OFF[s][0]; o[1] = g_nodePos[node][1] + OFF[s][1]; o[2] = g_nodePos[node][2] + 37.0;
}

step_sfx(s)
{
	// a plain "play" for everyone: emitted from the pawn, the engine only sends it to players whose own body is
	// within earshot (PAS), so a turn on the far side of the board was silent, and a seat with no player
	// (g_seatPlayer 0) played it at the world origin
	#pragma unused s
	client_cmd(0, "play ^"player/pl_step%d.wav^"", random_num(1, 4));
}

step_to(s, node)
{
	pawn_spot(s, g_pos[s], g_hopFrom);
	pawn_spot(s, node, g_hopTo);
	g_hopNode = node;
	new id = g_seatPlayer[s];
	if (is_user_alive(id))
	{
		new Float:d[3], Float:ang[3]; xs_vec_sub_simple(g_hopTo, g_hopFrom, d); vector_to_angle(d, ang); ang[0] = 0.0;
		entity_set_vector(id, EV_VEC_angles, ang); entity_set_vector(id, EV_VEC_v_angle, ang); entity_set_int(id, EV_INT_fixangle, 1);
	}
	g_hopStart = get_gametime(); g_hopActive = true;   // fw_startframe moves the pawn
	step_sfx(s);
}

hop_step()
{
	if (g_state != ST_BOARD) { g_hopActive = false; return; }
	new s = g_cur, id = g_seatPlayer[s];
	new Float:t = (get_gametime() - g_hopStart) / HOP_TIME;
	if (t > 1.0) t = 1.0;
	if (is_user_alive(id))
	{
		new Float:o[3];
		for (new k = 0; k < 3; k++) o[k] = g_hopFrom[k] + (g_hopTo[k] - g_hopFrom[k]) * t;
		o[2] += 22.0 * floatsin(t * 3.14159, radian);
		entity_set_origin(id, o);
		entity_set_vector(id, EV_VEC_velocity, Float:{0.0, 0.0, 0.0});
	}
	if (t < 1.0) return;
	g_hopActive = false;
	step_arrive(s, g_hopNode);
}

step_arrive(s, node)
{
	g_pos[s] = node; g_stepsLeft--; g_moved[s]++;
	place_pawn(s);
	step_sfx(s);
	new Float:pause = spd(0.12);
	if (node == g_hostage)
	{
		// everyone stops at the hostages (Mario Party's star); without the money the only answer is to walk on
		new cost = get_pcvar_num(c_hostage);
		banner("Hostages!");
		if (!seat_is_bot(s)) { cam_shot(CAM_LAND); wait_for(s, W_HOSTAGE); show_hostage_menu(s); return; }
		if (g_money[s] >= cost) { rescue(s); pause = spd(2.6); }
		else { subline("%s reaches the hostages but can't pay $%d.", g_seatName[s], cost); pause = spd(1.6); }
	}
	// pass-through spaces: buy zones and the negotiator stop you whether you land or not
	if (g_nodeType[node] == NT_SHOP)
	{
		g_shopSide = g_nodeShopSide[node];
		banner("%s Black Market", g_shopSide == SIDE_T ? "T" : "CT");
		tip_on_land(s, node);
		if (seat_is_bot(s)) { ai_shop(s, g_shopSide); pause += spd(1.4); }
		else { cam_shot(CAM_LAND); wait_for(s, W_SHOP); show_shop_menu(s); return; }
	}
	else if (g_nodeType[node] == NT_NEGOT)
	{
		banner("The Negotiator");
		tip_on_land(s, node);
		if (seat_is_bot(s)) { ai_negotiate(s); pause += spd(1.6); }
		else { wait_for(s, W_NEGOT); show_negotiator_menu(s); return; }
	}
	set_task(pause, "flow_step", TASK_FLOW);
}

public task_hostage_cutaway() { cam_shot(CAM_HOSTAGE, spd(1.6) + 0.4); subline("The hostages moved to %s.", g_nodeArea[g_hostage]); }

rescue(s)
{
	new cost = get_pcvar_num(c_hostage);
	g_money[s] -= cost; g_stars[s]++; sync_money(s); sync_score(s);
	client_cmd(0, "play ^"radio/rescued.wav^"");
	banner("%s rescues the hostages!", g_seatName[s]);
	move_hostage();
	set_task(spd(1.0), "task_hostage_cutaway", TASK_CAM + 1);
	announce("%s pays $%d for a star. Hostages moved to %s.", g_seatName[s], cost, g_nodeArea[g_hostage]);
}

land(s)
{
	cam_shot(CAM_LAND);
	new n = g_pos[s], mult = overtime() ? 2 : 1;
	tip_on_land(s, n);
	new owner = g_traps[n];
	if (owner >= 0 && owner != s)
	{
		g_traps[n] = -1; refresh_traps();
		if (g_gKit[s]) { g_gKit[s] = false; new g = gain(s, 500); announce("%s defuses %s's C4. +$%d", g_seatName[s], g_seatName[owner], g); client_cmd(0, "play ^"radio/bombdef.wav^""); voice(s, VO_GOOD); }
		else if (g_smoke[s]) { announce("%s walks through %s's C4 in smoke. It fizzles.", g_seatName[s], g_seatName[owner]); sfx(SFX_FIZZLE); }
		else { new t = lose(s, get_pcvar_num(c_trap)); gain(owner, t); g_c4Take[owner] += t; announce("C4! %s pays %s $%d.", g_seatName[s], g_seatName[owner], t); explosion_fx(n); voice(s, VO_BAD); }
	}
	switch (g_nodeType[n])
	{
		case NT_BLUE, NT_START, NT_SHOP, NT_NEGOT: { g_lastColor[s] = SIDE_CT; new g = gain(s, get_pcvar_num(c_blue) * mult); subline("CT space: +$%d", g); client_cmd(0, "play ^"items/9mmclip1.wav^""); voice(s, VO_BLUE); }
		case NT_RED:
		{
			g_lastColor[s] = SIDE_T; g_reds[s]++;
			new t = lose(s, get_pcvar_num(c_red) * mult); subline("T space: -$%d", t);
			client_cmd(0, "play ^"player/bhit_kevlar-1.wav^""); voice(s, VO_RED);
		}
		case NT_SITE:
		{
			g_lastColor[s] = SIDE_NONE;
			new g = gain(s, 300), c = n, tgt = -1;
			for (new k = 0; k < 12; k++) { c = g_nodeNext[c][0]; if (k >= 3 && can_plant(c) && !node_occupied(c)) { tgt = c; break; } }
			if (tgt >= 0) { g_traps[tgt] = s; refresh_traps(); }
			subline("Bomb planted on %c. +$%d%s", g_nodeLetter[n], g, tgt >= 0 ? ", C4 set down the road." : "");
			client_cmd(0, "play ^"radio/bombpl.wav^"");
		}
		case NT_EVENT: { g_lastColor[s] = SIDE_NONE; if (do_event(s)) return; }
		case NT_CAMPER: { g_lastColor[s] = SIDE_T; camper(s); }
		case NT_ARMORY: { g_lastColor[s] = SIDE_CT; armory(s); }
		case NT_DUEL:
		{
			g_lastColor[s] = SIDE_NONE;
			banner("Duel space!");
			if (seat_is_bot(s)) { new o = -1; for (new k = 0; k < SEATS; k++) if (k != s && (o < 0 || g_money[k] > g_money[o])) o = k; begin_duel(s, o); }
			else show_target_menu(s, 1);
			return;
		}
		case NT_VIP: { g_lastColor[s] = SIDE_NONE; vip_escort(s); return; }
	}
	sync_score(s);
	set_task(spd(2.2), "flow_end_seat", TASK_FLOW);
}

// ---------------------------------------------------------- voice lines --
// Mario Party style barks: csp_voice % chance the seat's character says something, played
// from their pawn so it sounds like them. Stock radio clips, so nothing new to download.

voice(s, kind, Float:delay = 0.7)
{
	if (s < 0 || s >= SEATS || random(100) >= get_pcvar_num(c_voice)) return;
	new pick = random(sizeof VO_LINES[]);
	if (kind == VO_WON && pick >= 10) pick = (g_seatSkin[s] >= SK_SEAL) ? 10 : 11;   // "Counter-Terrorists win" only from CTs
	new data[2]; data[0] = s; data[1] = kind * 16 + pick;
	set_task(spd(delay), "task_voice", TASK_VOICE + s, data, sizeof data);
}

public task_voice(data[])
{
	new s = data[0], kind = data[1] / 16, pick = data[1] % 16;
	new e = g_seatPlayer[s];
	if (e && is_user_connected(e) && is_user_alive(e)) emit_sound(e, CHAN_VOICE, VO_LINES[kind][pick], 1.0, ATTN_NONE, 0, PITCH_NORM + random_num(-6, 6));
	else client_cmd(0, "play ^"%s^"", VO_LINES[kind][pick]);
}

// ------------------------------------------------------------- stingers --
// A board stinger to everyone (the camera is shared, so a sound on the pawn can be out of earshot).
// delay: hold it back a beat, e.g. the camper's verdict after the AWP shot.
sfx(const snd[], Float:delay = 0.0)
{
	if (!get_pcvar_num(c_sfx)) return;
	if (delay <= 0.0) client_cmd(0, "play ^"%s^"", snd);
	else set_task(spd(delay), "task_sfx", TASK_SFX, snd, strlen(snd) + 1);
}
public task_sfx(const snd[]) { client_cmd(0, "play ^"%s^"", snd); }

// menu clicks, to the one player in the menu
ui_sfx(id, const snd[]) { if (get_pcvar_num(c_sfx) && is_user_connected(id) && !is_user_bot(id)) client_cmd(id, "play ^"%s^"", snd); }

// one winner and one loser speak up after a minigame, not the whole lobby
mg_voices()
{
	new los[SEATS], n = 0;
	for (new s = 0; s < SEATS; s++) { new bool:w = false; for (new k = 0; k < g_mgWinnerN; k++) if (g_mgWinners[k] == s) w = true; if (!w) los[n++] = s; }
	if (g_mgWinnerN) voice(g_mgWinners[random(g_mgWinnerN)], VO_WON, 0.8);
	if (n) voice(los[random(n)], VO_LOST, 2.2);
}

explosion_fx(n)
{
	message_begin(MSG_BROADCAST, SVC_TEMPENTITY);
	write_byte(TE_EXPLOSION);
	engfunc(EngFunc_WriteCoord, g_nodePos[n][0]); engfunc(EngFunc_WriteCoord, g_nodePos[n][1]); engfunc(EngFunc_WriteCoord, g_nodePos[n][2] + 30.0);
	write_short(g_beamSpr); write_byte(20); write_byte(15); write_byte(0);
	message_end();
}

// returns true if it took over the flow (bhop / duel)
bool:do_event(s)
{
	static const EV[] = { 0, 1, 2, 3, 4, 5, 6, 8, 8 };
	new e = EV[random(sizeof EV)];
	if (e == 4 && g_moveDepth > 0) e = 2;
	if (e == 1 || e == 3) voice(s, VO_BAD); else if (e != 5 && e != 6) voice(s, VO_GOOD);
	switch (e)
	{
		case 0:
		{
			if (g_gSec[s] < 3) { g_gSec[s] = 3; subline("? Found a dropped Desert Eagle. It's yours for the next round."); sfx(GEAR_SND[3]); }
			else if (give_item(s, IT_KNIFE)) { subline("? Found a Knife Out lying around."); sfx(ITEM_SND[IT_KNIFE]); }
			else { new g = gain(s, 650); subline("? Found a Deagle, sold it. +$%d", g); sfx(SFX_CASH); }
		}
		case 1: { g_flashed[s] += 3; subline("? Flashed by your own team. Next roll -3."); sfx(SFX_FLASH); }
		case 2: { for (new o = 0; o < SEATS; o++) gain(o, 300); subline("? Round bonus. Everyone +$300."); sfx(SFX_BONUS); }
		case 3: { new t = lose(s, 1000); subline("? Team kill. -$%d", t); sfx(SFX_TK); }
		case 4: { subline("? Bhop chain. Three more spaces."); sfx(ITEM_SND[IT_BHOP]); g_stepsLeft = 3; g_moveDepth++; set_task(spd(1.2), "flow_step", TASK_FLOW); return true; }
		case 5:
		{
			new o; do o = random(SEATS); while (o == s);
			new t = g_pos[s]; g_pos[s] = g_pos[o]; g_pos[o] = t; place_pawn(s); place_pawn(o);
			subline("? Admin slap. %s and %s swap places.", g_seatName[s], g_seatName[o]);
			sfx(SFX_SWAP);
		}
		case 6: { move_hostage(); subline("? The hostages moved to %s.", g_nodeArea[g_hostage]); sfx(SFX_MISC[sizeof SFX_MISC - 1 - random(5)]); }   // one of hostage/hos1-5
		case 8:
		{
			new rich = -1;
			for (new o = 0; o < SEATS; o++) if (o != s && !g_smoke[o] && (rich < 0 || g_money[o] > g_money[rich])) rich = o;
			if (rich >= 0) { new t = lose(rich, 600); gain(s, t); subline("? %s drops %s a weapon. $%d changes hands.", g_seatName[rich], g_seatName[s], t); sfx(SFX_DROP); }
		}
	}
	return false;
}

public flow_end_seat()
{
	if (g_state != ST_BOARD) return;
	if (g_cur < SEATS - 1) { g_cur++; flow_begin_seat(); return; }
	g_cur = 0;
	start_round_minigame();
}

// ----------------------------------------------------------------- items --

bool:in_stock(side, it)
{
	if (side == SIDE_NONE) return true;
	if (side == SIDE_T) { for (new i = 0; i < sizeof SHOP_T; i++) if (SHOP_T[i] == it) return true; }
	else { for (new i = 0; i < sizeof SHOP_CT; i++) if (SHOP_CT[i] == it) return true; }
	return false;
}

bool:can_buy_item(s, it) { return g_money[s] >= ITEM_PRICE[it] && g_itemN[s] < INV_MAX; }

bool:buy_item(s, it)
{
	if (!can_buy_item(s, it)) return false;
	g_money[s] -= ITEM_PRICE[it]; g_spent[s] += ITEM_PRICE[it]; sync_money(s);
	g_items[s][g_itemN[s]++] = it;
	announce("%s buys %s.", g_seatName[s], ITEM_NAME[it]);
	sfx(SFX_GET);
	return true;
}

bool:give_item(s, it)
{
	if (g_itemN[s] >= INV_MAX) return false;
	g_items[s][g_itemN[s]++] = it; return true;
}

bool:can_use(s, it)
{
	if (!has_item(s, it)) return false;
	if (it == IT_C4 && !can_plant(g_pos[s])) return false;
	if (it == IT_SMOKE && g_smoke[s]) return false;
	if ((it == IT_KNIFE || it == IT_BHOP) && g_extraCrates[s] > 0) return false;
	if (it == IT_RIGGED && g_rigged[s] > 0) return false;
	return true;
}

// target: seat for Fake Call / Rotate; value for Rigged Crate
bool:use_item(s, it, target)
{
	if (!can_use(s, it)) return false;
	if ((it == IT_FAKE || it == IT_ROTATE) && (target < 0 || target == s)) return false;
	if (it == IT_RIGGED && (target < 1 || target > 9)) return false;
	take_item(s, it);
	sfx(ITEM_SND[it]);
	switch (it)
	{
		case IT_KNIFE:  { g_extraCrates[s] = 1; announce("%s pulls the knife. Two cases this roll.", g_seatName[s]); }
		case IT_BHOP:   { g_extraCrates[s] = 2; announce("%s runs a bhop script. Three cases!", g_seatName[s]); }
		case IT_RIGGED: { g_rigged[s] = target; announce("%s rigs the case.", g_seatName[s]); }
		case IT_FAKE:   { g_flashed[target] += 3; announce("%s fakes a call. %s's next roll is -3.", g_seatName[s], g_seatName[target]); }
		case IT_SMOKE:  { g_smoke[s] = true; announce("%s pops smoke.", g_seatName[s]); }
		case IT_C4:     { g_traps[g_pos[s]] = s; refresh_traps(); announce("%s plants C4 in %s.", g_seatName[s], g_nodeArea[g_pos[s]]); }
		case IT_ROTATE:
		{
			new t = g_pos[s]; g_pos[s] = g_pos[target]; g_pos[target] = t; place_pawn(s); place_pawn(target);
			g_camSnap = true; announce("%s rotates. %s and %s swap places.", g_seatName[s], g_seatName[s], g_seatName[target]);
		}
		case IT_INTEL:
		{
			g_pos[s] = g_hostage; place_pawn(s); g_camSnap = true;
			announce("%s has intel. Straight to the hostages!", g_seatName[s]);
			if (g_money[s] >= get_pcvar_num(c_hostage)) rescue(s);
			else subline("...but can't pay $%d.", get_pcvar_num(c_hostage));
		}
	}
	return true;
}

// ------------------------------------------------------------------ gear --
gear_summary(s, out[], len)
{
	new n = 0; out[0] = 0;
	if (g_gPrim[s] >= 0) n += formatex(out[n], len - n, "%s ", GEAR_NAME[g_gPrim[s]]);
	if (g_gSec[s] >= 0) n += formatex(out[n], len - n, "%s ", GEAR_NAME[g_gSec[s]]);
	if (g_gArmor[s]) n += formatex(out[n], len - n, "%s ", g_gArmor[s] == 2 ? "K+H" : "K");
	if (g_gHE[s] || g_gFlash[s] || g_gSmoke[s]) n += formatex(out[n], len - n, "%s%s%s ", g_gHE[s] ? "H" : "", g_gFlash[s] ? (g_gFlash[s] == 2 ? "FF" : "F") : "", g_gSmoke[s] ? "S" : "");
	if (g_gKit[s]) n += formatex(out[n], len - n, "kit");
}

bool:buy_gear(s, g)
{
	if (g_money[s] < GEAR_PRICE[g]) return false;
	if (g <= GEAR_SECONDARY_MAX) { if (g_gSec[s] == g) return false; g_gSec[s] = g; }
	else { if (g_gPrim[s] == g) return false; g_gPrim[s] = g; }
	g_money[s] -= GEAR_PRICE[g]; g_spent[s] += GEAR_PRICE[g]; sync_money(s);
	announce("%s buys %s.", g_seatName[s], GEAR_NAME[g]);
	sfx(GEAR_SND[g]);
	return true;
}

eq_price(s, e) { return (e == EQ_HELMET && g_gArmor[s] == 1) ? 350 : EQ_PRICE[e]; }

bool:can_buy_eq(s, e)
{
	if (g_money[s] < eq_price(s, e)) return false;
	switch (e)
	{
		case EQ_KEVLAR: return g_gArmor[s] == 0;
		case EQ_HELMET: return g_gArmor[s] < 2;
		case EQ_FLASH:  return g_gFlash[s] < 2;
		case EQ_HE:     return g_gHE[s] < 1;
		case EQ_SMOKE:  return g_gSmoke[s] < 1;
		case EQ_KIT:    return !g_gKit[s];
	}
	return false;
}

bool:buy_eq(s, e)
{
	if (!can_buy_eq(s, e)) return false;
	g_spent[s] += eq_price(s, e); g_money[s] -= eq_price(s, e); sync_money(s);
	switch (e)
	{
		case EQ_KEVLAR: g_gArmor[s] = 1;
		case EQ_HELMET: g_gArmor[s] = 2;
		case EQ_FLASH:  g_gFlash[s]++;
		case EQ_HE:     g_gHE[s]++;
		case EQ_SMOKE:  g_gSmoke[s]++;
		case EQ_KIT:    g_gKit[s] = true;
	}
	announce("%s buys %s.", g_seatName[s], EQ_NAME[e]);
	sfx(EQ_SND[e]);
	return true;
}

// ----------------------------------------------------------------- bots --
ai_reserve(s)
{
	new cost = get_pcvar_num(c_hostage), d = g_dist[g_pos[s]][g_hostage];
	if (g_money[s] >= cost && d <= 12) return cost;      // star is in reach: keep the cash
	return g_money[s] * 4 / 10;                          // otherwise save some, spend the rest
}

ai_buy_gear(s)
{
	new reserve = ai_reserve(s);
	#define SUR (g_money[s] - reserve)
	if (g_gPrim[s] < 0)
	{
		if (SUR >= 4750 && random(10) < 3) buy_gear(s, 20);                       // AWP
		else if (SUR >= 3100) buy_gear(s, random(2) ? 16 : 15);                   // M4A1 / AK-47
		else if (SUR >= 2250 && random(10) < 5) buy_gear(s, 14);                  // FAMAS
		else if (SUR >= 1500 && random(10) < 4) buy_gear(s, 10);                  // MP5
	}
	if (g_gArmor[s] < 2 && SUR >= 1000) buy_eq(s, EQ_HELMET);
	else if (g_gArmor[s] == 0 && SUR >= 650) buy_eq(s, EQ_KEVLAR);
	if (g_gSec[s] < 3 && SUR >= 650 && random(10) < 4) buy_gear(s, 3);         // Deagle
	if (SUR >= 300 && random(10) < 4) buy_eq(s, EQ_HE);
	if (SUR >= 200 && random(10) < 4) buy_eq(s, EQ_FLASH);
	#undef SUR
}

ai_use_items(s)
{
	new d = g_dist[g_pos[s]][g_hostage];
	if (has_item(s, IT_INTEL) && g_money[s] >= get_pcvar_num(c_hostage) && d > 6) { use_item(s, IT_INTEL, -1); return; }
	if (d >= 1 && d <= 6 && can_use(s, IT_RIGGED)) use_item(s, IT_RIGGED, d);
	else if (d >= 11 && can_use(s, IT_BHOP)) use_item(s, IT_BHOP, -1);
	else if (d >= 7 && d <= 12 && can_use(s, IT_KNIFE)) use_item(s, IT_KNIFE, -1);
	new L = leader(s);
	if (L >= 0 && g_dist[g_pos[L]][g_hostage] <= 8 && can_use(s, IT_FAKE)) use_item(s, IT_FAKE, L);
	if (L >= 0 && can_use(s, IT_ROTATE) && g_dist[g_pos[L]][g_hostage] + 4 < d) use_item(s, IT_ROTATE, L);
	if (can_use(s, IT_C4) && random(10) < 4) use_item(s, IT_C4, -1);
	new danger = 0;
	for (new k = 0, n = g_pos[s]; k < 7; k++) { n = g_nodeNext[n][0]; if (g_nodeType[n] == NT_CAMPER || (g_traps[n] >= 0 && g_traps[n] != s)) danger++; }
	if (danger && can_use(s, IT_SMOKE)) use_item(s, IT_SMOKE, -1);
}

// Black Market (board item shop) at a buy-zone space
ai_shop(s, side)
{
	g_shopSide = side;
	new reserve = ai_reserve(s);
	#define SUR (g_money[s] - reserve)
	if (SUR >= ITEM_PRICE[IT_INTEL] && in_stock(side, IT_INTEL) && random(10) < 5) buy_item(s, IT_INTEL);
	if (SUR >= ITEM_PRICE[IT_BHOP] && in_stock(side, IT_BHOP) && random(10) < 4) buy_item(s, IT_BHOP);
	if (SUR >= ITEM_PRICE[IT_RIGGED] && in_stock(side, IT_RIGGED) && random(10) < 4) buy_item(s, IT_RIGGED);
	if (SUR >= ITEM_PRICE[IT_KNIFE] && in_stock(side, IT_KNIFE) && random(10) < 5) buy_item(s, IT_KNIFE);
	if (SUR >= ITEM_PRICE[IT_C4] && in_stock(side, IT_C4) && random(10) < 3) buy_item(s, IT_C4);
	if (SUR >= ITEM_PRICE[IT_FAKE] && in_stock(side, IT_FAKE) && random(10) < 3) buy_item(s, IT_FAKE);
	if (SUR >= ITEM_PRICE[IT_SMOKE] && in_stock(side, IT_SMOKE) && random(10) < 3) buy_item(s, IT_SMOKE);
	if (SUR >= ITEM_PRICE[IT_ROTATE] && in_stock(side, IT_ROTATE) && random(10) < 2) buy_item(s, IT_ROTATE);
	#undef SUR
}


// ---------------------------------------------------------------- cursor menus --
// Every CS Party menu also works without number keys: move up/down (stick, D-pad, W/S, touch joystick)
// to move the cursor, Jump to pick, Use to back out. Controllers and phones need this; keyboards still
// have the digits. Read from the movement buttons in each usercmd, so it needs nothing client-side.
// ReHLDS throws away every button from an FL_FROZEN player, and board pawns are frozen. While a menu is
// open the pawn is "thawed" instead: maxspeed 1 (no walking, no jumping) but the buttons get through.

bool:nav_thaw(id)
{
	if (g_navThawed[id] || !is_user_alive(id) || !(entity_get_int(id, EV_INT_flags) & FL_FROZEN)) return false;
	g_navThawed[id] = true;
	entity_set_int(id, EV_INT_flags, entity_get_int(id, EV_INT_flags) & ~FL_FROZEN);
	set_entvar(id, var_maxspeed, 1.0);
	return true;
}

nav_end(id)
{
	if (g_navMenu[id] && is_touch(id)) client_cmd(id, "echo CSP_NAV_CLOSE");
	g_navMenu[id] = 0;
	if (!g_navThawed[id]) return;
	g_navThawed[id] = false;
	if (!is_user_alive(id)) return;
	rg_reset_maxspeed(id);
	if ((g_state == ST_BOARD || g_state == ST_END) && !g_diceOpen) freeze(id);   // the crate phase pins pawns its own way
}

nav_show(id, m, const handler[])
{
	// a seat whose human just dropped: no one to show it to (get_user_button(0) is a native error). The turn
	// timer, already armed by the caller, lets the bot logic decide.
	if (id < 1 || id > MaxClients || !is_user_connected(id) || is_user_bot(id)) { menu_destroy(m); return; }
	copy(g_navHandler[id], charsmax(g_navHandler[]), handler);
	new n = menu_items(m); if (n > NAV_MAX) n = NAV_MAX;
	g_navMenu[id] = m + 1; g_navN[id] = n; g_navPos[id] = 0;
	g_navOld[id] = get_user_button(id);   // a button already held (the Jump that opened this) doesn't count
	if (nav_thaw(id)) g_navOld[id] = -1;  // frozen pawns report no buttons at all: treat everything as held until released
	{ new sw = seat_of(id); if (sw >= 0 && sw == g_cur && g_state == ST_BOARD && g_waitLast[sw]) wait_for(sw, g_waitLast[sw]); }
	new acc, info[8], cb;
	for (new i = 0; i < n; i++) menu_item_getinfo(m, i, acc, info, charsmax(info), g_navName[id][i], charsmax(g_navName[][]), cb);
	g_navSeq[id] = ++g_navSeqCtr;
	nav_draw(id);
	if (is_touch(id)) nav_mirror(id, m);
}

// What a phone needs to draw its own buttons: the items of the menu actually on screen, each with its real
// number (what the key would be), plus where the cursor is and which item is "back". One echo per line
// (a stuffed command stops at 255 characters); the page assembles them and swaps the panel in on _END.
// Greyed items (a leading \d: not usable now) are sent as "-" so the page leaves them out but keeps the numbering.
nav_mirror(id, m)
{
	new back = nav_back_item(id), line[64];
	for (new i = 0; i < g_navN[id]; i++)
	{
		new bool:dim = i != back && g_navName[id][i][0] == '\' && g_navName[id][i][1] == 'd';
		nav_label(g_navName[id][i], line, charsmax(line));
		client_cmd(id, "echo CSP_NAV_I|%d|%d|%d|%s", g_navSeq[id], i, dim ? 0 : 1, line);
	}
	client_cmd(id, "echo CSP_NAV_END|%d|%d|%d|%d", g_navSeq[id], g_navN[id], g_navPos[id], back);
}

// The item that backs out of the menu: the bottom-most "Back", "Done" or "Never mind", or the safe decline ("Walk on", "Keep the money").
// By label, not by info string: info "0" is also seat 0 in the target menus. -1 when the menu has none.
nav_back_item(id)
{
	new lab[24];
	for (new i = g_navN[id] - 1; i >= 0; i--)
	{
		nav_label(g_navName[id][i], lab, charsmax(lab));
		if (equal(lab, "Back") || equal(lab, "Done") || equal(lab, "Never mind") || equal(lab, "Walk on") || equal(lab, "Walk on by") || equal(lab, "Keep the money")) return i;
	}
	return -1;
}

// menu text -> plain label: no \y \w \r \d colour codes, no cursor star, nothing that breaks a stuffed command
nav_label(const src[], dst[], len)
{
	new j = 0;
	for (new i = 0; src[i] && j < len; i++)
	{
		new c = src[i];
		if (c == '\' && src[i + 1]) { i++; continue; }
		if (c == '^n') c = ' ';
		if (c < 32 || c > 126 || c == ';' || c == '"' || c == '|' || c == '%') continue;
		if (j == 0 && (c == '*' || c == ' ')) continue;
		dst[j++] = c;
	}
	dst[j] = 0;
	while (j > 0 && dst[j - 1] == ' ') dst[--j] = 0;
}

nav_draw(id)
{
	new m = g_navMenu[id] - 1;
	for (new i = 0; i < g_navN[id]; i++)
	{
		if (i == g_navPos[id]) { new line[110]; formatex(line, charsmax(line), "\y* %s", g_navName[id][i]); menu_item_setname(m, i, line); }
		else menu_item_setname(m, i, g_navName[id][i]);
	}
	g_navRedraw[id] = true;                 // re-showing a menu cancels the open one: its handler gets MENU_EXIT
	menu_display(id, m, 0);
	g_navRedraw[id] = false;
	if (g_navPosSent[id] != g_navSeq[id] * 100 + g_navPos[id] && is_touch(id)) { g_navPosSent[id] = g_navSeq[id] * 100 + g_navPos[id]; client_cmd(id, "echo CSP_NAV_POS|%d|%d", g_navSeq[id], g_navPos[id]); }
}

bool:nav_open(id)
{
	if (!g_navMenu[id]) return false;
	new menu, newmenu, page;
	player_menu_info(id, menu, newmenu, page);
	if (newmenu != g_navMenu[id] - 1) { nav_end(id); return false; }   // answered, replaced or closed
	return true;
}

nav_pick(id, i, bool:tap = false)
{
	if (!tap && get_gametime() < g_navNext[id]) return;   // a tap on the phone's panel is already tied to one menu by its seq
	g_navNext[id] = get_gametime() + 0.5;
	ui_sfx(id, SFX_UI_PICK);
	// AMXX keeps newmenu selection to itself: nothing server-side can press a menu key, and a stuffed
	// "menuselect" round trip proved unreliable on slow clients. So: forget the menu (the handler sees an
	// exit it ignores), clear the client's display, and call the handler with the item, exactly as a digit would.
	new m = g_navMenu[id] - 1, handler[32]; copy(handler, charsmax(handler), g_navHandler[id]);
	g_navPicking = true; menu_cancel(id); g_navPicking = false;
	show_menu(id, 0, " ", 0);
	nav_end(id);
	if (callfunc_begin(handler) == 1) { callfunc_push_int(id); callfunc_push_int(m); callfunc_push_int(i); callfunc_end(); }
	else log_amx("nav: handler %s not found", handler);
}

// csp_nav pick <seq> <item> | back <seq> | up <seq> | down <seq> | ok <seq>: the phone's menu buttons. Every command carries the
// number of the menu the player saw; once that menu is answered or replaced the number no longer matches and the tap does nothing.
public cmd_nav(id)
{
	if (!is_user_connected(id) || is_user_bot(id) || !g_navMenu[id] || !nav_open(id)) return PLUGIN_HANDLED;
	new act[8], a[12]; read_argv(1, act, charsmax(act)); read_argv(2, a, charsmax(a));
	if (str_to_num(a) != g_navSeq[id]) return PLUGIN_HANDLED;
	if (equal(act, "pick")) { read_argv(3, a, charsmax(a)); new i = str_to_num(a); if (i >= 0 && i < g_navN[id]) nav_pick(id, i, true); }
	else if (equal(act, "ok")) nav_pick(id, g_navPos[id], true);
	else if (equal(act, "back")) { new i = nav_back_item(id); if (i >= 0) nav_pick(id, i, true); }
	else if (equal(act, "up") || equal(act, "down"))
	{
		g_navPos[id] = (g_navPos[id] + (act[0] == 'u' ? g_navN[id] - 1 : 1)) % g_navN[id];
		nav_draw(id); ui_sfx(id, SFX_UI_MOVE);
	}
	return PLUGIN_HANDLED;
}

public fw_nav_cmdstart(id, uc)
{
	if (id >= 1 && id <= 32) get_uc(uc, UC_ForwardMove, g_navMove[id]);
	if (g_pod) pod_cmd(id, uc);
	return FMRES_IGNORED;
}

public hc_nav_prethink(const id)
{
	if (g_navThawed[id] && !nav_open(id)) return HC_CONTINUE;   // closed by a digit key: freeze again
	if (!g_navMenu[id] || is_user_bot(id)) return HC_CONTINUE;
	if (g_navThawed[id]) { new Float:v[3]; entity_get_vector(id, EV_VEC_velocity, v); v[0] = 0.0; v[1] = 0.0; entity_set_vector(id, EV_VEC_velocity, v); }
	new b = get_entvar(id, var_button);
	if (g_navMove[id] > 120.0) b |= IN_FORWARD; else if (g_navMove[id] < -120.0) b |= IN_BACK;
	new pressed = b & ~g_navOld[id];
	g_navOld[id] = b;
	if (!pressed) return HC_CONTINUE;
	if (get_pcvar_num(c_debug) > 1) dbg("nav %d: pressed %x pos=%d/%d", id, pressed, g_navPos[id], g_navN[id]);
	if (!nav_open(id)) return HC_CONTINUE;
	new Float:now = get_gametime();
	if (pressed & IN_JUMP) { nav_pick(id, g_navPos[id]); return HC_CONTINUE; }
	if (pressed & IN_USE)
	{
		// "back": see nav_back_item
		new i = nav_back_item(id); if (i >= 0) nav_pick(id, i);
		return HC_CONTINUE;
	}
	if (now < g_navNext[id]) return HC_CONTINUE;      // analog sticks chatter: one step per 0.15 s
	if (pressed & IN_FORWARD) { g_navPos[id] = (g_navPos[id] + g_navN[id] - 1) % g_navN[id]; g_navNext[id] = now + 0.15; nav_draw(id); ui_sfx(id, SFX_UI_MOVE); }
	else if (pressed & IN_BACK) { g_navPos[id] = (g_navPos[id] + 1) % g_navN[id]; g_navNext[id] = now + 0.15; nav_draw(id); ui_sfx(id, SFX_UI_MOVE); }
	return HC_CONTINUE;
}

// ---------------------------------------------------------------- menus --
// Your turn: buy gear, use items, open a case.
show_turn_menu(s)
{
	new id = g_seatPlayer[s];
	if (!is_user_connected(id)) { g_seatBot[s] = true; flow_bot_buy(); return; }
	wait_for(s, W_TURN);
	tip_moment(id, 0, 1);
	// short lines: the browser client cuts menus at about a third of the screen (gear is on the right-hand table)
	new title[96]; formatex(title, charsmax(title), "\yYour turn  \w$%d^n\dHostages %d away", g_money[s], g_dist[g_pos[s]][g_hostage]);
	new m = menu_create(title, "mh_turn"), line[64], info[4];
	menu_additem(m, "\rOpen a case \d(roll)", "99");
	menu_additem(m, "\wBuy gear \d(minigames)", "97");
	menu_additem(m, g_camMode == CAM_MAP ? "\yMap overlay \d(close)" : "\wMap overlay", "96");
	for (new k = 0; k < g_itemN[s]; k++)
	{
		new it = g_items[s][k];
		formatex(line, charsmax(line), "%sUse %s", can_use(s, it) ? "\w" : "\d", ITEM_NAME[it]);
		menu_hint(line, charsmax(line), 4 + strlen(ITEM_NAME[it]), ITEM_TIP[it]);
		num_to_str(it, info, charsmax(info)); menu_additem(m, line, info);
	}
	if (get_pcvar_num(c_buyany)) menu_additem(m, "\yBlack Market", "98");
	menu_setprop(m, MPROP_EXIT, MEXIT_NEVER);
	nav_show(id, m, "mh_turn");
}

public mh_turn(id, m, item)
{
	if (item < 0 && (g_navRedraw[id] || g_navPicking)) return PLUGIN_HANDLED;   // our own cursor redraw or pick, not a real exit
	if (item < 0 && g_wdCancel) { menu_destroy(m); return PLUGIN_HANDLED; }   // the turn timer or an abort closed it
	if (item >= 0) { new sw = seat_of(id); if (sw >= 0) g_waitKind[sw] = W_NONE; }   // answered: the timer stands down until the next menu
	new info[4], acc, name[2], cb;
	if (item < 0) { menu_destroy(m); return PLUGIN_HANDLED; }
	menu_item_getinfo(m, item, acc, info, charsmax(info), name, charsmax(name), cb);
	menu_destroy(m);
	log_amx("%n picks turn option %s", id, info);   // 97 buy, 98 black market, 99 crate, else an item
	new s = seat_of(id), v = str_to_num(info);
	if (s != g_cur || g_state != ST_BOARD) return PLUGIN_HANDLED;
	switch (v)
	{
		case 96: { toggle_map_view(); show_turn_menu(s); return PLUGIN_HANDLED; }
		case 99: { if (g_camMode == CAM_MAP) toggle_map_view(); set_task(spd(0.2), "flow_roll", TASK_FLOW); return PLUGIN_HANDLED; }
		case 98: { g_shopSide = SIDE_NONE; show_shop_menu(s, true); return PLUGIN_HANDLED; }
		case 97: { show_buy_menu(s); return PLUGIN_HANDLED; }
		case IT_FAKE:   if (can_use(s, IT_FAKE))   { show_target_menu(s, 0); return PLUGIN_HANDLED; }
		case IT_ROTATE: if (can_use(s, IT_ROTATE)) { show_target_menu(s, 4); return PLUGIN_HANDLED; }
		case IT_RIGGED: if (can_use(s, IT_RIGGED)) { show_rigged_menu(s); return PLUGIN_HANDLED; }
	}
	if (!use_item(s, v, -1)) { center_print(id,"Can't use that now."); ui_sfx(id, SFX_UI_DENY); }
	if (v == IT_INTEL) { set_task(spd(2.4), "flow_human_buy", TASK_FLOW); return PLUGIN_HANDLED; }
	show_turn_menu(s);
	return PLUGIN_HANDLED;
}

// the 1.6 buy menu
show_buy_menu(s)
{
	new id = g_seatPlayer[s], title[64];
	formatex(title, charsmax(title), "\yBuy  \w$%d", g_money[s]);
	new m = menu_create(title, "mh_buy");
	menu_additem(m, "Handgun", "1"); menu_additem(m, "Shotgun", "2"); menu_additem(m, "Sub-Machine Gun", "3");
	menu_additem(m, "Rifle", "4"); menu_additem(m, "Machine Gun", "5"); menu_additem(m, "Equipment", "8");
	menu_additem(m, "\rDone", "0");
	menu_setprop(m, MPROP_EXIT, MEXIT_NEVER);
	nav_show(id, m, "mh_buy");
}

public mh_buy(id, m, item)
{
	if (item < 0 && (g_navRedraw[id] || g_navPicking)) return PLUGIN_HANDLED;   // our own cursor redraw or pick, not a real exit
	if (item < 0 && g_wdCancel) { menu_destroy(m); return PLUGIN_HANDLED; }   // the turn timer or an abort closed it
	if (item >= 0) { new sw = seat_of(id); if (sw >= 0) g_waitKind[sw] = W_NONE; }   // answered: the timer stands down until the next menu
	new info[4], acc, name[2], cb, v = 0;
	if (item >= 0) { menu_item_getinfo(m, item, acc, info, charsmax(info), name, charsmax(name), cb); v = str_to_num(info); }
	menu_destroy(m);
	new s = seat_of(id);
	if (s != g_cur || g_state != ST_BOARD) return PLUGIN_HANDLED;
	if (v == 0) { show_turn_menu(s); return PLUGIN_HANDLED; }
	show_buy_cat(s, v);
	return PLUGIN_HANDLED;
}

show_buy_cat(s, cat)
{
	new id = g_seatPlayer[s], title[64], line[64], info[4];
	formatex(title, charsmax(title), "\yBuy  \w$%d", g_money[s]);
	new m = menu_create(title, "mh_buy_cat");
	if (cat == 8)
	{
		for (new e = 0; e < EQ_COUNT; e++)
		{
			formatex(line, charsmax(line), "%s%s \y$%d", can_buy_eq(s, e) ? "\w" : "\d", EQ_NAME[e], eq_price(s, e));
			formatex(info, charsmax(info), "e%d", e); menu_additem(m, line, info);
		}
	}
	else for (new g = 0; g < GEAR_N; g++)
	{
		if (GEAR_CAT[g] != cat) continue;
		formatex(line, charsmax(line), "%s%s \y$%d", g_money[s] >= GEAR_PRICE[g] ? "\w" : "\d", GEAR_NAME[g], GEAR_PRICE[g]);
		formatex(info, charsmax(info), "g%d", g); menu_additem(m, line, info);
	}
	menu_additem(m, "\rBack", "b");
	menu_setprop(m, MPROP_PERPAGE, 0);
	menu_setprop(m, MPROP_EXIT, MEXIT_NEVER);
	nav_show(id, m, "mh_buy_cat");
}

public mh_buy_cat(id, m, item)
{
	if (item < 0 && (g_navRedraw[id] || g_navPicking)) return PLUGIN_HANDLED;   // our own cursor redraw or pick, not a real exit
	if (item < 0 && g_wdCancel) { menu_destroy(m); return PLUGIN_HANDLED; }   // the turn timer or an abort closed it
	if (item >= 0) { new sw = seat_of(id); if (sw >= 0) g_waitKind[sw] = W_NONE; }   // answered: the timer stands down until the next menu
	new info[4], acc, name[2], cb;
	info[0] = 'b';
	if (item >= 0) menu_item_getinfo(m, item, acc, info, charsmax(info), name, charsmax(name), cb);
	menu_destroy(m);
	new s = seat_of(id);
	if (s != g_cur || g_state != ST_BOARD) return PLUGIN_HANDLED;
	// a buy plays its own sound to everyone (buy_gear / buy_eq)
	if (info[0] == 'g') { if (!buy_gear(s, str_to_num(info[1]))) { center_print(id,"Can't buy that."); ui_sfx(id, SFX_UI_DENY); } }
	else if (info[0] == 'e') { if (!buy_eq(s, str_to_num(info[1]))) { center_print(id,"Can't buy that."); ui_sfx(id, SFX_UI_DENY); } }
	show_buy_menu(s);
	return PLUGIN_HANDLED;
}

show_rigged_menu(s)
{
	new id = g_seatPlayer[s], m = menu_create("\yRigged Crate^n\dPick your number", "mh_rigged"), info[4], line[24];
	for (new v = 1; v <= 6; v++) { formatex(line, charsmax(line), "%d %s", v, g_dist[g_pos[s]][g_hostage] == v ? "\y(hostages!)" : ""); num_to_str(v, info, charsmax(info)); menu_additem(m, line, info); }
	menu_additem(m, "\dNever mind", "0");
	menu_setprop(m, MPROP_EXIT, MEXIT_NEVER);
	nav_show(id, m, "mh_rigged");
}

public mh_rigged(id, m, item)
{
	if (item < 0 && (g_navRedraw[id] || g_navPicking)) return PLUGIN_HANDLED;   // our own cursor redraw or pick, not a real exit
	if (item < 0 && g_wdCancel) { menu_destroy(m); return PLUGIN_HANDLED; }   // the turn timer or an abort closed it
	if (item >= 0) { new sw = seat_of(id); if (sw >= 0) g_waitKind[sw] = W_NONE; }   // answered: the timer stands down until the next menu
	new info[4], acc, name[2], cb, v = 0;
	if (item >= 0) { menu_item_getinfo(m, item, acc, info, charsmax(info), name, charsmax(name), cb); v = str_to_num(info); }
	menu_destroy(m);
	new s = seat_of(id);
	if (s != g_cur || g_state != ST_BOARD) return PLUGIN_HANDLED;
	if (v > 0) use_item(s, IT_RIGGED, v);
	show_turn_menu(s);
	return PLUGIN_HANDLED;
}

// adds " hint" (grey) to a menu line when the visible line (len characters so far) still fits
menu_hint(line[], maxlen, len, const hint[])
{
	if (len + 1 + strlen(hint) <= MENU_FIT) format(line, maxlen, "%s \d%s", line, hint);
}

// Black Market at a buy-zone space. fromTurn = opened from the turn menu (buy-anywhere mode)
new bool:g_shopFromTurn;
show_shop_menu(s, bool:fromTurn = false)
{
	g_shopFromTurn = fromTurn;
	new id = g_seatPlayer[s];
	new title[128]; formatex(title, charsmax(title), "\y%s  \w$%d^n\dItems %d/%d", g_shopSide == SIDE_T ? "T Black Market" : (g_shopSide == SIDE_CT ? "CT Black Market" : "Black Market"), g_money[s], g_itemN[s], INV_MAX);
	new m = menu_create(title, "mh_shop"), line[96], info[4];
	for (new it = 0; it < IT_COUNT; it++)
	{
		if (!in_stock(g_shopSide, it)) continue;
		new len = formatex(line, charsmax(line), "%s%s \y$%d", can_buy_item(s, it) ? "\w" : "\d", ITEM_NAME[it], ITEM_PRICE[it]) - 4;
		menu_hint(line, charsmax(line), len, ITEM_TIP[it]);
		num_to_str(it, info, charsmax(info)); menu_additem(m, line, info);
	}
	menu_additem(m, "\rDone", "99");
	menu_setprop(m, MPROP_PERPAGE, 0);
	menu_setprop(m, MPROP_EXIT, MEXIT_NEVER);
	nav_show(id, m, "mh_shop");
}

public mh_shop(id, m, item)
{
	if (item < 0 && (g_navRedraw[id] || g_navPicking)) return PLUGIN_HANDLED;   // our own cursor redraw or pick, not a real exit
	if (item < 0 && g_wdCancel) { menu_destroy(m); return PLUGIN_HANDLED; }   // the turn timer or an abort closed it
	if (item >= 0) { new sw = seat_of(id); if (sw >= 0) g_waitKind[sw] = W_NONE; }   // answered: the timer stands down until the next menu
	new info[4], acc, name[2], cb, v = 99;
	if (item >= 0) { menu_item_getinfo(m, item, acc, info, charsmax(info), name, charsmax(name), cb); v = str_to_num(info); }
	menu_destroy(m);
	new s = seat_of(id);
	if (s != g_cur || g_state != ST_BOARD) return PLUGIN_HANDLED;
	if (v == 99) { if (g_shopFromTurn) show_turn_menu(s); else set_task(spd(0.3), "flow_step", TASK_FLOW); return PLUGIN_HANDLED; }
	if (!buy_item(s, v)) { center_print(id,"Can't buy that."); ui_sfx(id, SFX_UI_DENY); }
	show_shop_menu(s, g_shopFromTurn);
	return PLUGIN_HANDLED;
}

// purpose: 0 fake call, 1 duel, 2 negotiator cash, 3 negotiator star, 4 rotate
show_target_menu(s, purpose)
{
	g_targetPurpose = purpose;
	static const TITLES[5][] = { "\yFake call on who?", "\yDuel who?^n\dUp to $1000 each", "\yTake cash from who?", "\yTake a star from who?", "\ySwap places with who?" };
	new id = g_seatPlayer[s], m = menu_create(TITLES[purpose], "mh_target"), line[64], info[4];
	for (new o = 0; o < SEATS; o++)
	{
		if (o == s || (purpose == 3 && g_stars[o] == 0)) continue;
		formatex(line, charsmax(line), "%s \d$%d *%d %s", g_seatName[o], g_money[o], g_stars[o], g_nodeArea[g_pos[o]]); num_to_str(o, info, charsmax(info)); menu_additem(m, line, info);
	}
	if (purpose != 1) menu_additem(m, "\dNever mind", "9");
	menu_setprop(m, MPROP_EXIT, MEXIT_NEVER);
	wait_for(s, W_TARGET);   // a duel pick nobody answers would hold the party forever
	nav_show(id, m, "mh_target");
}

public mh_target(id, m, item)
{
	if (item < 0 && (g_navRedraw[id] || g_navPicking)) return PLUGIN_HANDLED;   // our own cursor redraw or pick, not a real exit
	if (item < 0 && g_wdCancel) { menu_destroy(m); return PLUGIN_HANDLED; }   // the turn timer or an abort closed it
	if (item >= 0) { new sw = seat_of(id); if (sw >= 0) g_waitKind[sw] = W_NONE; }   // answered: the timer stands down until the next menu
	new s = seat_of(id), t = -1;
	if (item >= 0) { new info[4], acc, name[2], cb; menu_item_getinfo(m, item, acc, info, charsmax(info), name, charsmax(name), cb); t = str_to_num(info); if (t == 9) t = -1; }
	menu_destroy(m);
	if (s != g_cur || g_state != ST_BOARD) return PLUGIN_HANDLED;
	switch (g_targetPurpose)
	{
		case 0: { if (t >= 0) use_item(s, IT_FAKE, t); show_turn_menu(s); }
		case 1:
		{
			if (t < 0) t = (s + 1 + random(SEATS - 1)) % SEATS;
			begin_duel(s, t);
		}
		case 2, 3: { if (t >= 0) negotiate(s, t, g_targetPurpose == 3); set_task(spd(1.5), "flow_step", TASK_FLOW); }
		case 4: { if (t >= 0) use_item(s, IT_ROTATE, t); show_turn_menu(s); }
	}
	return PLUGIN_HANDLED;
}

show_branch_menu(s)
{
	new id = g_seatPlayer[s], cur = g_pos[s];
	new m = menu_create("\yFork in the road", "mh_branch"), line[80], info[4];
	for (new k = 0; k < g_nodeNextN[cur]; k++)
	{
		new n = g_nodeNext[cur][k];
		formatex(line, charsmax(line), "%s \d(%d away)", g_nodeArea[n][0] ? g_nodeArea[n] : "This way", g_dist[n][g_hostage]);
		num_to_str(n, info, charsmax(info)); menu_additem(m, line, info);
	}
	menu_setprop(m, MPROP_EXIT, MEXIT_NEVER);
	nav_show(id, m, "mh_branch");
}

public mh_branch(id, m, item)
{
	if (item < 0 && (g_navRedraw[id] || g_navPicking)) return PLUGIN_HANDLED;   // our own cursor redraw or pick, not a real exit
	if (item < 0 && g_wdCancel) { menu_destroy(m); return PLUGIN_HANDLED; }   // the turn timer or an abort closed it
	if (item >= 0) { new sw = seat_of(id); if (sw >= 0) g_waitKind[sw] = W_NONE; }   // answered: the timer stands down until the next menu
	new s = seat_of(id), info[4], acc, name[2], cb, n;
	if (s < 0) { menu_destroy(m); return PLUGIN_HANDLED; }   // closed on disconnect: the seat was already freed
	if (item < 0) n = g_nodeNext[g_pos[s]][0];
	else { menu_item_getinfo(m, item, acc, info, charsmax(info), name, charsmax(name), cb); n = str_to_num(info); }
	menu_destroy(m);
	if (s == g_cur && g_state == ST_BOARD) step_to(s, n);
	return PLUGIN_HANDLED;
}

show_hostage_menu(s)
{
	new id = g_seatPlayer[s], title[128], cost = get_pcvar_num(c_hostage);
	new m;
	if (g_money[s] >= cost)
	{
		formatex(title, charsmax(title), "\yHostages!^n\wPay $%d to rescue?^n\dYou have $%d", cost, g_money[s]);
		m = menu_create(title, "mh_hostage");
		menu_additem(m, "Rescue", "1"); menu_additem(m, "Keep the money", "0");
	}
	else
	{
		// item 0 must not be Rescue here: mh_hostage treats item 0 as paying
		formatex(title, charsmax(title), "\yHostages!^n\wRescue costs $%d^n\dYou have $%d.^nCome back richer.", cost, g_money[s]);
		m = menu_create(title, "mh_hostage_broke");
		menu_additem(m, "Walk on", "0");
	}
	menu_setprop(m, MPROP_EXIT, MEXIT_NEVER);
	nav_show(id, m, "mh_hostage");
}

public mh_hostage(id, m, item)
{
	if (item < 0 && (g_navRedraw[id] || g_navPicking)) return PLUGIN_HANDLED;   // our own cursor redraw or pick, not a real exit
	if (item < 0 && g_wdCancel) { menu_destroy(m); return PLUGIN_HANDLED; }   // the turn timer or an abort closed it
	if (item >= 0) { new sw = seat_of(id); if (sw >= 0) g_waitKind[sw] = W_NONE; }   // answered: the timer stands down until the next menu
	new s = seat_of(id);
	menu_destroy(m);
	if (s != g_cur || g_state != ST_BOARD) return PLUGIN_HANDLED;
	new Float:pause = spd(0.4);
	if (item == 0) { rescue(s); pause = spd(2.6); }
	set_task(pause, "flow_step", TASK_FLOW);
	return PLUGIN_HANDLED;
}

public mh_hostage_broke(id, m, item)
{
	if (item < 0 && (g_navRedraw[id] || g_navPicking)) return PLUGIN_HANDLED;
	if (item < 0 && g_wdCancel) { menu_destroy(m); return PLUGIN_HANDLED; }
	new s = seat_of(id);
	if (item >= 0 && s >= 0) g_waitKind[s] = W_NONE;
	menu_destroy(m);
	if (s != g_cur || g_state != ST_BOARD) return PLUGIN_HANDLED;
	subline("%s can't pay $%d and walks on.", g_seatName[s], get_pcvar_num(c_hostage));
	set_task(spd(0.4), "flow_step", TASK_FLOW);
	return PLUGIN_HANDLED;
}

// ------------------------------------------------------------ minigames --
start_round_minigame()
{
	new ct = 0, t = 0;
	for (new s = 0; s < SEATS; s++)
	{
		new c = g_lastColor[s] == SIDE_NONE ? random(2) : g_lastColor[s];
		g_mgSide[s] = c; g_mgIn[s] = true; g_lastColor[s] = SIDE_NONE;
		if (c == SIDE_CT) ct++; else t++;
	}
	g_mgFmt = (ct == 0 || t == 0) ? FMT_FFA : (ct == 2 ? FMT_2V2 : FMT_1V3);
	g_mg = pick_minigame(g_mgFmt);
	if (g_mg == MG_HNS && !(MG_FORMATS[g_mg] & g_mgFmt))   // forced (csp_force_mg) onto an all-one-colour round: one seeker
	{
		new k = random(SEATS);
		for (new s = 0; s < SEATS; s++) g_mgSide[s] = s == k ? SIDE_CT : SIDE_T;
		g_mgFmt = FMT_1V3;
	}
	g_cont = CONT_NEXT_TURN; g_mgWager = 0;
	begin_minigame();
}

begin_duel(s, o)
{
	g_duelA = s;
	g_mgWager = min(1000, min(g_money[s], g_money[o]));
	lose(s, g_mgWager); lose(o, g_mgWager);
	for (new k = 0; k < SEATS; k++) { g_mgIn[k] = (k == s || k == o); g_mgSide[k] = SIDE_CT; }
	g_mgFmt = FMT_DUEL; g_mg = pick_minigame(FMT_DUEL);
	g_cont = CONT_NEXT_SEAT;
	announce("Duel! %s calls out %s for $%d.", g_seatName[s], g_seatName[o], g_mgWager);
	sfx(SFX_DUEL);
	set_task(spd(1.5), "task_begin_minigame", TASK_FLOW);
}
public task_begin_minigame() { begin_minigame(); }

// ------------------------------------------------------------ special spaces --
// Camper: an AWPer in a window. Smoke is the only cover.
camper(s)
{
	emit_sound(g_seatPlayer[s] ? g_seatPlayer[s] : 0, CHAN_WEAPON, "weapons/awp1.wav", 1.0, ATTN_NORM, 0, PITCH_NORM);
	// the verdict lands a beat after the shot
	if (g_smoke[s]) { subline("Camper! %s's smoke blocks the shot.", g_seatName[s]); sfx(SFX_BLOCK, 0.35); return; }
	new r = random(100);
	if (r < 12 && g_stars[s] > 0) { g_stars[s]--; sync_score(s); move_hostage(); banner("Headshot. %s loses a star!", g_seatName[s]); sfx(SFX_HEADSHOT, 0.35); return; }
	if (r < 37 && g_gPrim[s] >= 0) { banner("Camper! %s drops their %s.", g_seatName[s], GEAR_NAME[g_gPrim[s]]); g_gPrim[s] = -1; sfx(SFX_DROP, 0.35); return; }
	if (r < 37 && g_itemN[s] > 0) { g_itemN[s] = 0; banner("Camper shoots %s's items to pieces.", g_seatName[s]); sfx(SFX_RIC, 0.35); return; }
	new t = lose(s, max(500, (g_money[s] * 35 / 100) / 50 * 50));
	banner("Camper! %s drops $%d.", g_seatName[s], t);
	sfx(SFX_DROP, 0.35);
}

// Armory: free item off the rack
armory(s)
{
	new it = ARMORY_DROP[random(sizeof ARMORY_DROP)];
	if (give_item(s, it)) { subline("Armory: %s grabs %s.", g_seatName[s], ITEM_NAME[it]); sfx(SFX_GET); }
	else { new g = gain(s, ITEM_PRICE[it] / 2); subline("Armory: kit's full, %s sells a %s for $%d.", g_seatName[s], ITEM_NAME[it], g); sfx(SFX_CASH); }
}

// VIP Escort: slot reel picks who pays whom and what
new g_vipA, g_vipB, g_vipAct, g_vipTick;
new const VIP_ACT[][] = { "gives $1000 to", "gives $2000 to", "swaps money with", "swaps places with", "swaps kit with", "gives a star to" };
vip_escort(s)
{
	banner("VIP Escort! %s rolls the reel.", g_seatName[s]);
	g_vipTick = 0;
	set_task(0.12, "task_vip_reel", TASK_FLOW);
}

public task_vip_reel()
{
	g_vipTick++;
	g_vipA = random(SEATS); do g_vipB = random(SEATS); while (g_vipB == g_vipA);
	g_vipAct = random(sizeof VIP_ACT);
	if (g_vipAct == 5 && g_stars[g_vipA] == 0) g_vipAct = 1;
	new reel[96]; formatex(reel, charsmax(reel), "[ %s ]  %s  [ %s ]", g_seatName[g_vipA], VIP_ACT[g_vipAct], g_seatName[g_vipB]);
	hud_all(CH_SUB, 255, 211, 107, false, 0.2, 0.0, 0.0, reel);
	client_cmd(0, "play ^"buttons/blip1.wav^"");
	if (g_vipTick < 18) { set_task(0.06 + 0.012 * float(g_vipTick), "task_vip_reel", TASK_FLOW); return; }
	new a = g_vipA, b = g_vipB;
	switch (g_vipAct)
	{
		case 0: { new t = lose(a, 1000); gain(b, t); }
		case 1: { new t = lose(a, 2000); gain(b, t); }
		case 2: { new t = g_money[a]; g_money[a] = g_money[b]; g_money[b] = t; sync_money(a); sync_money(b); }
		case 3: { new t = g_pos[a]; g_pos[a] = g_pos[b]; g_pos[b] = t; place_pawn(a); place_pawn(b); }
		case 4:
		{
			new tmp[INV_MAX], tn = g_itemN[a];
			for (new k = 0; k < INV_MAX; k++) tmp[k] = g_items[a][k];
			for (new k = 0; k < INV_MAX; k++) g_items[a][k] = g_items[b][k];
			g_itemN[a] = g_itemN[b];
			for (new k = 0; k < INV_MAX; k++) g_items[b][k] = tmp[k];
			g_itemN[b] = tn;
		}
		case 5: { g_stars[a]--; g_stars[b]++; sync_score(a); sync_score(b); }
	}
	new res[96]; formatex(res, charsmax(res), "%s %s %s!", g_seatName[a], VIP_ACT[g_vipAct], g_seatName[b]);
	hud_all(CH_SUB, 255, 211, 107, false, spd(3.0), 0.0, 0.4, res);
	announce("VIP Escort: %s %s %s.", g_seatName[a], VIP_ACT[g_vipAct], g_seatName[b]);
	sfx(SFX_DING);
	set_task(spd(2.6), "flow_end_seat", TASK_FLOW);
}

// Negotiator (pass-through): pay to take cash or a star from a rival
show_negotiator_menu(s)
{
	new id = g_seatPlayer[s], title[96];
	formatex(title, charsmax(title), "\yThe Negotiator  \w$%d^n\dPay to take from a rival", g_money[s]);
	new m = menu_create(title, "mh_negot");
	menu_additem(m, g_money[s] >= 1500 ? "Take cash \y$1500" : "\dTake cash $1500", "1");
	new bool:anyStar = false; for (new o = 0; o < SEATS; o++) if (o != s && g_stars[o]) anyStar = true;
	menu_additem(m, (g_money[s] >= 5000 && anyStar) ? "Take a star \y$5000" : "\dTake a star $5000", "2");
	menu_additem(m, "Walk on by", "0");
	menu_setprop(m, MPROP_EXIT, MEXIT_NEVER);
	nav_show(id, m, "mh_negot");
}

public mh_negot(id, m, item)
{
	if (item < 0 && (g_navRedraw[id] || g_navPicking)) return PLUGIN_HANDLED;   // our own cursor redraw or pick, not a real exit
	if (item < 0 && g_wdCancel) { menu_destroy(m); return PLUGIN_HANDLED; }   // the turn timer or an abort closed it
	if (item >= 0) { new sw = seat_of(id); if (sw >= 0) g_waitKind[sw] = W_NONE; }   // answered: the timer stands down until the next menu
	new info[4], acc, name[2], cb, v = 0;
	if (item >= 0) { menu_item_getinfo(m, item, acc, info, charsmax(info), name, charsmax(name), cb); v = str_to_num(info); }
	menu_destroy(m);
	new s = seat_of(id);
	if (s != g_cur || g_state != ST_BOARD) return PLUGIN_HANDLED;
	if (v == 1 && g_money[s] >= 1500) { show_target_menu(s, 2); return PLUGIN_HANDLED; }
	if (v == 2 && g_money[s] >= 5000) { show_target_menu(s, 3); return PLUGIN_HANDLED; }
	set_task(spd(0.4), "flow_step", TASK_FLOW);
	return PLUGIN_HANDLED;
}

ai_negotiate(s)
{
	new L = leader(s);
	if (g_money[s] >= 5000 + 1000 && L >= 0 && g_stars[L] > 0 && random(10) < 6) { negotiate(s, L, true); return; }
	new rich = -1; for (new o = 0; o < SEATS; o++) if (o != s && (rich < 0 || g_money[o] > g_money[rich])) rich = o;
	if (g_money[s] >= 2500 && rich >= 0 && g_money[rich] >= 2000 && random(10) < 6) { negotiate(s, rich, false); return; }
	subline("%s walks past the Negotiator.", g_seatName[s]);
}

negotiate(s, t, bool:star)
{
	if (g_smoke[t]) { lose(s, star ? 5000 : 1500); announce("%s pays the Negotiator, but %s is in smoke. Money wasted.", g_seatName[s], g_seatName[t]); sfx(ITEM_SND[IT_SMOKE]); return; }
	if (star)
	{
		if (g_money[s] < 5000 || g_stars[t] == 0) return;
		lose(s, 5000); g_stars[t]--; g_stars[s]++; sync_score(s); sync_score(t);
		banner("%s takes a star from %s!", g_seatName[s], g_seatName[t]);
		sfx(SFX_DING);
	}
	else
	{
		if (g_money[s] < 1500) return;
		lose(s, 1500);
		new amt = lose(t, random_num(10, 30) * 100); gain(s, amt);
		banner("%s takes $%d from %s.", g_seatName[s], amt, g_seatName[t]);
		sfx(SFX_CASH);
	}
}

// Gun rounds weigh most (game night 10/18: too many knife and grenade fights), own-map fights next, races
// after, knives, nades and hide and seek least. A minigame plays once per party: only when every one that fits
// the format has played does the least-played one come back (never the last one). A map-change minigame never
// follows another while there's anything else left.
mg_weight(m)
{
	if (m == MG_KNIFE || m == MG_NADES || m == MG_HNS) return 1;
	if (MG_MAP[m][0]) return mg_fight(m) ? 4 : 2;
	return 6;
}

pick_minigame(fmt)
{
	new pool[MG_COUNT], wt[MG_COUNT], n = 0, total = 0;
	if (g_forceMg >= 0 && g_forceMg < MG_COUNT) return g_forceMg;   // dev override ignores format
	new bool:lastRemote = g_mgLast >= 0 && g_mgLast < MG_COUNT && MG_MAP[g_mgLast][0] != 0;
	// pass 0: unplayed and not a second map change; pass 1: unplayed; pass 2: the least played, not the last one
	for (new pass = 0; pass < 3 && !n; pass++)
	{
		new least = cellmax;
		if (pass == 2) for (new m = 0; m < MG_COUNT; m++)
			if ((MG_FORMATS[m] & fmt) && (!MG_MAP[m][0] || mg_has_map(m)) && m != g_mgLast) least = min(least, g_mgPlayed[m]);
		for (new m = 0; m < MG_COUNT; m++)
		{
			if (!(MG_FORMATS[m] & fmt)) continue;
			if (MG_MAP[m][0] && !mg_has_map(m)) continue;
			if (pass < 2 && g_mgPlayed[m]) continue;
			if (pass == 0 && lastRemote && MG_MAP[m][0]) continue;
			if (pass == 2 && (m == g_mgLast || g_mgPlayed[m] > least)) continue;
			wt[n] = mg_weight(m); total += wt[n]; pool[n++] = m;
		}
	}
	if (!n) { pool[0] = MG_FULLBUY; wt[0] = 1; total = 1; n = 1; }
	new r = random(total), k = 0;
	while (k < n - 1 && r >= wt[k]) { r -= wt[k]; k++; }
	g_mgPlayed[pool[k]]++; g_mgLast = pool[k];
	return pool[k];
}

fmt_name(fmt, out[], len)
{
	switch (fmt) { case FMT_FFA: copy(out, len, "FREE-FOR-ALL"); case FMT_2V2: copy(out, len, "2 v 2"); case FMT_1V3: copy(out, len, "1 v 3"); default: copy(out, len, "DUEL"); }
}

begin_minigame()
{
	g_state = ST_MG_INTRO;
	g_raceMap[0] = 0;
	if (MG_MAP[g_mg][0]) choose_race_map(g_mg);
	g_mgBegan = get_systime();
	{
		new JSON:o = json_init_object(), f[16]; fmt_name(g_mgFmt, f, charsmax(f));
		json_object_set_string(o, "mg", MG_NAME[g_mg]); json_object_set_string(o, "fmt", f); jnum(o, "turn", g_turn);
		if (g_raceMap[0]) json_object_set_string(o, "map", g_raceMap);
		csp_event("minigame_picked", o);
	}
	board_music(false);
	cam_shot(CAM_WIDE);
	new fn[16]; fmt_name(g_mgFmt, fn, charsmax(fn));
	if (g_mg == MG_HNS) hns_pick();
	if (g_mg == MG_HNS && g_hnsAr >= 0) banner("%s  |  %s  |  %s", MG_NAME[g_mg], fn, g_arName[g_hnsAr]);
	else banner("%s  |  %s", MG_NAME[g_mg], fn);
	new sides[160], len;
	if (g_mgFmt == FMT_2V2 || g_mgFmt == FMT_1V3)
	{
		len = formatex(sides, charsmax(sides), "CT:");
		for (new s = 0; s < SEATS; s++) if (g_mgSide[s] == SIDE_CT) len += formatex(sides[len], charsmax(sides) - len, " %s", g_seatName[s]);
		len += formatex(sides[len], charsmax(sides) - len, "   vs   T:");
		for (new s = 0; s < SEATS; s++) if (g_mgSide[s] == SIDE_T) len += formatex(sides[len], charsmax(sides) - len, " %s", g_seatName[s]);
	}
	else if (g_mg == MG_HNS && g_hnsAr >= 0) formatex(sides, charsmax(sides), "%s", MG_DESC[g_mg]);
	else copy(sides, charsmax(sides), MG_DESC[g_mg]);
	subline("%s", sides);
	if (g_mgFmt == FMT_2V2 || g_mgFmt == FMT_1V3) dbg("Sides: %s", sides);
	if (g_mg == MG_HNS && g_hnsAr >= 0) announce("Minigame: %s (%s) in %s. %s", MG_NAME[g_mg], fn, g_arName[g_hnsAr], MG_DESC[g_mg]);
	else announce("Minigame: %s (%s). %s", MG_NAME[g_mg], fn, MG_DESC[g_mg]);
	new Float:introLen = spd(MG_MAP[g_mg][0] ? 4.0 : 6.0);   // an in-map minigame's card needs a few seconds to read
	g_introEnd = get_gametime() + introLen;   // ring dashes drawn now end with the intro
	card_phones();
	set_task(introLen, "flow_minigame_go", TASK_FLOW);
}

// the page draws the intro card for phones (touch clients): CSP_CARD_<minigame>_<format>
card_phones()
{
	for (new id = 1; id <= MaxClients; id++)
		if (is_user_connected(id) && !is_user_bot(id) && is_touch(id)) client_cmd(id, "echo CSP_CARD_%d_%d", g_mg, g_mgFmt);
}

public flow_minigame_go()
{
	if (MG_MAP[g_mg][0]) { go_remote(); return; }
	mg_rules();
	mg_fight_start();
}

// round rules and loadout for the current minigame; also run on own-map fights after the map change
mg_rules()
{
	new bool:ffa = (g_mgFmt == FMT_FFA || g_mgFmt == FMT_DUEL);
	set_cvar_string("mp_round_infinite", "0");
	// csp_towers has no bomb or hostage: without this the round timer never ends a fight there, and since
	// FFA/duels only end on the last kill, a stand-off went on forever. Time-out is a draw, scored by health.
	set_cvar_string("mp_roundover", "1");
	set_cvar_string("mp_freeforall", ffa ? "1" : "0");
	set_cvar_string("bot_stop", "0");
	set_cvar_string("mp_buytime", "0");
	set_cvar_string("sv_gravity", g_mg == MG_SCOUTZ ? "300" : "800");
	set_cvar_string("mp_give_player_c4", mg_objective() ? "1" : "0");
	set_cvar_string("mp_roundtime", g_mg == MG_HNS ? "1.75" : (g_mg == MG_PLANT || g_mg == MG_PISTOL ? "1.75" : (g_mg == MG_TOWERS || mg_respawns(g_mg) ? "2.0" : "1.5")));
	new prim[16], sec[16], gren[16];
	switch (g_mg)
	{
		case MG_PLANT, MG_PISTOL, MG_FULLBUY: { copy(sec, charsmax(sec), "usp"); }   // default pistol; gear replaces it
		case MG_DEAGLE: { copy(sec, charsmax(sec), "deagle"); }
		case MG_SCOUTZ: { copy(prim, charsmax(prim), "scout"); }
		case MG_NADES:  { copy(gren, charsmax(gren), "hegrenade"); }
		case MG_TOWERS: { copy(prim, charsmax(prim), "awp"); copy(sec, charsmax(sec), "deagle"); }
		case MG_DM:     { copy(sec, charsmax(sec), "deagle"); }   // the primary is drawn per life in apply_loadout
		case MG_RIFLES, MG_SHOTGUNS, MG_SMG: { copy(sec, charsmax(sec), "usp"); }
		case MG_AWP:    { copy(prim, charsmax(prim), "awp"); }
		case MG_ELITES: { copy(sec, charsmax(sec), "elite"); }
		case MG_M249:   { copy(prim, charsmax(prim), "m249"); copy(sec, charsmax(sec), "usp"); }
	}
	set_cvar_string("mp_t_default_weapons_primary", prim); set_cvar_string("mp_ct_default_weapons_primary", prim);
	set_cvar_string("mp_ct_default_weapons_secondary", sec);
	set_cvar_string("mp_t_default_weapons_secondary", equal(sec, "usp") ? "glock18" : sec);
	set_cvar_string("mp_t_default_grenades", gren); set_cvar_string("mp_ct_default_grenades", gren);
	copy(g_mgPrim, charsmax(g_mgPrim), prim); copy(g_mgSec, charsmax(g_mgSec), sec); copy(g_mgGren, charsmax(g_mgGren), gren);
}

// seat everyone by side and start the round
mg_fight_start()
{
	for (new s = 0; s < SEATS; s++)
	{
		new id = g_seatPlayer[s];
		if (!is_user_connected(id)) continue;
		rg_set_user_team(id, fight_team(s), MODEL_UNASSIGNED, true, false);
		seat_settle(id);
	}
	g_mgDone = false; g_mgWinnerN = 0;
	for (new s = 0; s < SEATS; s++) g_mgDmg[s] = 0.0;
	g_state = ST_MINIGAME;
	remove_task(TASK_CAM);
	release_cameras();
	if (g_nodeCount) board_show(false);
	// on a freshly loaded own map the game hasn't "commenced": the first kill would fire Game_Commencing and end the round as a draw
	set_member_game(m_bGameStarted, true);
	if (g_mg == MG_HNS)
	{
		arrayset(g_hnsSpUsed, false, sizeof g_hnsSpUsed); g_hnsPushes = 0;
		for (new k = 0; k < SEATS; k++) { g_hnsSeatSp[k] = -1; g_hnsLast[k][2] = -99999.0; }
	}
	g_dmLive = false; remove_task(TASK_DM + 99); remove_task(TASK_DM + 98);
	if (mg_respawns(g_mg))
	{
		arrayset(g_dmKills, 0, sizeof g_dmKills);
		g_dmLive = true; g_dmStart = get_gametime();
		set_task(DM_LEN, "task_dm_end", TASK_DM + 99);
		set_task(1.0, "task_dm_table", TASK_DM + 98, _, _, "b");
	}
	rg_restart_round();
	dbg("Minigame %s started (fmt %d).", MG_NAME[g_mg], g_mgFmt);
	set_task(2.0, "task_log_loadouts", TASK_FLOW + 7);
	remove_task(TASK_HNSB); remove_task(TASK_HNSF);
	if (g_mg == MG_HNS && g_hnsAr >= 0)
	{
		set_task(0.2, "task_hns_bounds", TASK_HNSB, _, _, "b");
		set_task(1.0, "task_hns_fence", TASK_HNSF, _, _, "b");
	}
}

// Standing-hull spot that is inside the map and not embedded in brushes: tries the wanted origin, then smaller
// lateral offsets, then a lift, then the node centre. Falls back to the node centre if nothing fits.
bool:spot_clear(const Float:o[3])
{
	new tr = create_tr2(), bool:ok;
	engfunc(EngFunc_TraceHull, o, o, IGNORE_MONSTERS, HULL_HUMAN, 0, tr);
	ok = !get_tr2(tr, TR_StartSolid) && !get_tr2(tr, TR_AllSolid) && get_tr2(tr, TR_InOpen);
	if (ok)
	{
		new Float:dn[3]; dn = o; dn[2] -= 120.0;
		engfunc(EngFunc_TraceLine, o, dn, IGNORE_MONSTERS, 0, tr);
		new Float:fr; get_tr2(tr, TR_flFraction, fr);
		ok = fr < 1.0;
	}
	free_tr2(tr);
	return ok;
}

safe_spot(Float:o[3], const Float:node[3], const Float:side[2])
{
	new Float:c[3];
	for (new k = 0; k < 4; k++)
	{
		new Float:f = k == 0 ? 1.0 : (k == 1 ? 0.5 : (k == 2 ? -1.0 : 0.0));
		c[0] = node[0] + side[0] * f; c[1] = node[1] + side[1] * f; c[2] = node[2] + 37.0;
		for (new l = 0; l < 3; l++)
		{
			if (spot_clear(c)) { o = c; return;  }
			c[2] += 18.0;
		}
	}
	o[0] = node[0]; o[1] = node[1]; o[2] = node[2] + 37.0;
	dbg("No clear spawn near (%.0f %.0f %.0f); using node centre.", node[0], node[1], node[2]);
}

apply_loadout(s)
{
	new id = g_seatPlayer[s];
	// Hand out the minigame's weapons ourselves. The round's default weapons only go to players who died
	// last round; pawns standing on the board survive it with an empty inventory and would get nothing.
	rg_remove_all_items(id);
	rg_give_item(id, "weapon_knife");
	if (g_mgSec[0]) give_full(id, (equal(g_mgSec, "usp") && get_member(id, m_iTeam) == TEAM_TERRORIST) ? "glock18" : g_mgSec);
	if (g_mgPrim[0]) give_full(id, g_mgPrim);
	if (g_mgGren[0]) give_full(id, g_mgGren);
	switch (g_mg)
	{
		case MG_KNIFE: { rg_remove_all_items(id); rg_give_item(id, "weapon_knife"); set_entvar(id, var_health, 35.0); }
		case MG_RIFLES: give_full(id, (g_mgFmt == FMT_FFA || g_mgFmt == FMT_DUEL) ? (random(2) ? "m4a1" : "ak47") : (g_mgSide[s] == SIDE_CT ? "m4a1" : "ak47"));
		case MG_SHOTGUNS: give_full(id, random(2) ? "xm1014" : "m3");
		case MG_SMG: give_full(id, random(2) ? "p90" : "mp5navy");
		case MG_DM: give_full(id, DM_GUNS[random(sizeof DM_GUNS)]);
		case MG_GUNGAME: gg_equip(s);
	}
	if (mg_respawns(g_mg) || g_mg == MG_RIFLES || g_mg == MG_SHOTGUNS || g_mg == MG_SMG || g_mg == MG_M249) rg_set_user_armor(id, 100, ARMOR_VESTHELM);
	if (mg_respawns(g_mg) && g_dmLive && get_gametime() > g_dmStart + 1.0) { dm_place(s); return; }   // a respawn, not the start
	if (MG_GEAR[g_mg]) give_gear(s, MG_GEAR[g_mg] == 1);
	if (g_mg == MG_HNS)
	{
		rg_remove_all_items(id);
		if (g_hnsAr >= 0) hns_place(s);
		if (g_mgSide[s] == SIDE_CT)
		{
			rg_give_item(id, "weapon_knife");
			freeze(id); set_task(HNS_HIDE, "task_hns_release", TASK_RACE + 40 + s);
			static msg; if (!msg) msg = get_user_msgid("ScreenFade");
			if (!is_user_bot(id)) { message_begin(MSG_ONE, msg, _, id); write_short(4096); write_short(floatround((HNS_HIDE - 1.0) * 4096.0)); write_short(0x0001 | 0x0004); write_byte(0); write_byte(0); write_byte(0); write_byte(255); message_end(); }
			center_print(id,"You're seeking. Lights on in %d seconds.", floatround(HNS_HIDE));
		}
		else
		{
			rg_give_item(id, "weapon_flashbang"); rg_give_item(id, "weapon_smokegrenade");
			center_print(id,"Hide inside the red fence! The seeker opens their eyes in %d seconds.", floatround(HNS_HIDE));
		}
		return;
	}
	// elimination modes fight on a stretch of the board: sides at opposite ends, FFA spread along it
	if (!mg_objective() && g_mg != MG_HNS && g_nodeCount)
	{
		static arena = -1, Float:at;
		if (get_gametime() - at > 2.0) { arena = random(g_nodeCount - 8 > 0 ? g_nodeCount - 8 : 1); at = get_gametime(); }
		new n = arena, hops = 0;
		if (g_mgFmt == FMT_FFA || g_mgFmt == FMT_DUEL)
		{
			for (new k = 0; k < SEATS; k++) if (g_mgIn[k] && k < s) hops++;
			// one space apart was point blank, in each other's sights at the go (5 s duels): duels start four spaces
			// apart like the team modes' sides, FFA two
			hops *= (g_mgFmt == FMT_DUEL) ? 4 : 2;
		}
		else
		{
			new nth = 0; for (new k = 0; k < s; k++) if (g_mgIn[k] && g_mgSide[k] == g_mgSide[s]) nth++;
			hops = (g_mgSide[s] == SIDE_CT ? 0 : (g_mg == MG_KNIFE ? 3 : 4));
		}
		for (new j = 0; j < hops; j++) n = g_nodeNext[n][0];
		new Float:o[3], Float:sd[2];
		if (g_mgFmt != FMT_FFA && g_mgFmt != FMT_DUEL)
		{
			// teammates stand side by side, 40 units apart, across the path
			new nth = 0; for (new k = 0; k < s; k++) if (g_mgIn[k] && g_mgSide[k] == g_mgSide[s]) nth++;
			new m = g_nodeNext[n][0], Float:d[3]; xs_vec_sub_simple(g_nodePos[m], g_nodePos[n], d);
			new Float:l = vector_length(d);
			if (l > 1.0) { new Float:side = (float(nth) - 1.0) * 40.0; sd[0] = -d[1] / l * side; sd[1] = d[0] / l * side; }
		}
		safe_spot(o, g_nodePos[n], sd);
		entity_set_origin(id, o);
	}
}

// a weapon plus a full reserve of its ammo
give_full(id, const short[])
{
	new name[32]; formatex(name, charsmax(name), "weapon_%s", short);
	rg_give_item(id, name, GT_REPLACE);
	new WeaponIdType:wid = WeaponIdType:rg_get_weapon_info(name, WI_ID);
	if (wid != WEAPON_NONE && wid != WEAPON_HEGRENADE && wid != WEAPON_KNIFE)
		rg_set_user_bpammo(id, wid, rg_get_weapon_info(wid, WI_MAX_ROUNDS));
}

give_gear(s, bool:primary)
{
	new id = g_seatPlayer[s];
	if (primary && g_gPrim[s] >= 0) rg_give_item(id, GEAR_ENT[g_gPrim[s]], GT_REPLACE);
	if (g_gSec[s] >= 0) rg_give_item(id, GEAR_ENT[g_gSec[s]], GT_REPLACE);
	if (g_gArmor[s]) rg_set_user_armor(id, 100, g_gArmor[s] == 2 ? ARMOR_VESTHELM : ARMOR_KEVLAR);
	for (new k = 0; k < g_gFlash[s]; k++) rg_give_item(id, "weapon_flashbang", GT_APPEND);
	if (g_gHE[s]) rg_give_item(id, "weapon_hegrenade", GT_APPEND);
	if (g_gSmoke[s]) rg_give_item(id, "weapon_smokegrenade", GT_APPEND);
	if (g_gKit[s] && get_member(id, m_iTeam) == TEAM_CT) rg_give_defusekit(id, true);
	new gs[64]; gear_summary(s, gs, charsmax(gs));
	if (gs[0]) center_print(id,"Your gear: %s", gs);
}

// CS rules after a gear round: survivors keep what they're holding (loot included), the dead lose what they carried in
gear_after_round()
{
	if (!MG_GEAR[g_mg]) return;
	new bool:full = MG_GEAR[g_mg] == 1;
	for (new s = 0; s < SEATS; s++)
	{
		if (!g_mgIn[s]) continue;
		new id = g_seatPlayer[s];
		if (!is_user_alive(id))
		{
			if (full) g_gPrim[s] = -1;
			g_gSec[s] = -1; g_gArmor[s] = 0; g_gFlash[s] = 0; g_gHE[s] = 0; g_gSmoke[s] = 0; g_gKit[s] = false;
			continue;
		}
		new p = -1, sec = -1;
		for (new g = 0; g < GEAR_N; g++)
		{
			if (!user_has_weapon(id, get_weaponid(GEAR_ENT[g]))) continue;
			if (g <= GEAR_SECONDARY_MAX) { if (sec < 0 || GEAR_PRICE[g] > GEAR_PRICE[sec]) sec = g; }
			else if (p < 0 || GEAR_PRICE[g] > GEAR_PRICE[p]) p = g;
		}
		if (full || p >= 0) g_gPrim[s] = p >= 0 ? p : g_gPrim[s];
		if (full && p < 0) g_gPrim[s] = -1;
		g_gSec[s] = (sec == 0 || sec == 1) && g_gSec[s] < 0 ? -1 : sec;   // the free default pistol doesn't count as bought gear
		new Float:armor = Float:get_entvar(id, var_armorvalue);
		g_gArmor[s] = armor > 0.0 ? (get_member(id, m_iKevlar) == ARMOR_VESTHELM ? 2 : 1) : 0;
		g_gFlash[s] = user_has_weapon(id, CSW_FLASHBANG) ? 1 : 0;
		g_gHE[s] = user_has_weapon(id, CSW_HEGRENADE) ? 1 : 0;
		g_gSmoke[s] = user_has_weapon(id, CSW_SMOKEGRENADE) ? 1 : 0;
		g_gKit[s] = bool:get_member(id, m_bHasDefuser) || (g_gKit[s] && get_member(id, m_iTeam) != TEAM_CT);
	}
}

// bomb rounds; only between sides (a forced csp_force_mg can put Pistol Round in a duel or FFA: no C4 there)
bool:mg_objective() { return (g_mg == MG_PLANT || g_mg == MG_PISTOL) && g_mgFmt != FMT_FFA && g_mgFmt != FMT_DUEL; }

// what everyone actually spawned with, for "I had no gun" reports
public task_log_loadouts()
{
	if (g_state != ST_MINIGAME) return;
	for (new s = 0; s < SEATS; s++)
	{
		new id = g_seatPlayer[s];
		if (!g_mgIn[s] || !is_user_connected(id)) continue;
		new w[32], n, line[160], len;
		get_user_weapons(id, w, n);
		len = formatex(line, charsmax(line), "%s (%s):", g_seatName[s], is_user_alive(id) ? "alive" : "dead");
		for (new k = 0; k < n; k++) { new nm[32]; get_weaponname(w[k], nm, charsmax(nm)); len += formatex(line[len], charsmax(line) - len, " %s", nm[7]); }
		if (!n) len += formatex(line[len], charsmax(line) - len, " nothing");
		dbg("Loadout %s", line);
	}
}

// ------------------------------------------------- Hide and Seek arenas --
// drops the spawn points a standing player can't use (in a wall, no floor, outside the boxes); once per map, needs the world loaded
hns_check_spawns()
{
	if (g_hnsSpChecked) return;
	g_hnsSpChecked = true;
	for (new a = 0; a < g_arN; a++)
	{
		new keep = 0, n = g_spN[a];
		for (new i = 0; i < n; i++)
		{
			new Float:o[3]; o = g_sp[a][i]; o[2] += 37.0;   // safe_spot's heights, without its log line per miss
			new bool:ok = false;
			for (new l = 0; l < 3 && !ok; l++) { ok = spot_clear(o) && hns_in_arena(a, o, 0.0); o[2] += 18.0; }
			if (ok) g_sp[a][keep++] = g_sp[a][i];
		}
		g_spN[a] = keep;
		if (keep < n) dbg("HNS arena %s: %d of %d spawns usable.", g_arName[a], keep, n);
	}
}

hns_pick()
{
	hns_check_spawns();
	g_hnsAr = -1;
	new ok[MAX_AR], n = 0;
	for (new a = 0; a < g_arN; a++)
	{
		new boxes = 0; for (new b = 0; b < g_boxN; b++) if (g_boxAr[b] == a) boxes++;
		if (boxes && g_spN[a] >= SEATS) ok[n++] = a;
	}
	if (!n) return;
	if (g_hnsForce >= 0 && g_hnsForce < g_arN && g_spN[g_hnsForce] >= SEATS) g_hnsAr = g_hnsForce;
	else
	{
		g_hnsAr = ok[random(n)];
		if (n > 1) while (g_hnsAr == g_hnsPrev) g_hnsAr = ok[random(n)];
	}
	g_hnsPrev = g_hnsAr;
	hns_build_fence(g_hnsAr);
	dbg("Hide and Seek arena: %s (%d spawns, %d fence segments).", g_arName[g_hnsAr], g_spN[g_hnsAr], g_fenceN);
}

bool:hns_in_box(b, const Float:o[3], Float:inset)
{
	return o[0] >= g_box[b][0] + inset && o[0] <= g_box[b][3] - inset
		&& o[1] >= g_box[b][1] + inset && o[1] <= g_box[b][4] - inset
		&& o[2] >= g_box[b][2] && o[2] <= g_box[b][5];
}

bool:hns_in_arena(ar, const Float:o[3], Float:inset)
{
	for (new b = 0; b < g_boxN; b++) if (g_boxAr[b] == ar && hns_in_box(b, o, inset)) return true;
	return false;
}

// the arena's outline: every box edge, cut into segments, minus the stretches that lie inside another box of the arena
hns_build_fence(ar)
{
	g_fenceN = 0;
	new Float:perim = 0.0;
	for (new b = 0; b < g_boxN; b++) if (g_boxAr[b] == ar) perim += 2.0 * ((g_box[b][3] - g_box[b][0]) + (g_box[b][4] - g_box[b][1]));
	new Float:step = floatmax(160.0, perim / float(MAX_FENCE - 4));
	for (new b = 0; b < g_boxN; b++)
	{
		if (g_boxAr[b] != ar) continue;
		for (new e = 0; e < 4; e++)
		{
			// edge e: 0 south, 1 east, 2 north, 3 west
			new Float:ax, Float:ay, Float:dx, Float:dy, Float:ox, Float:oy, Float:len;
			switch (e)
			{
				case 0: { ax = g_box[b][0]; ay = g_box[b][1]; dx = 1.0; dy = 0.0; ox = 0.0; oy = -1.0; len = g_box[b][3] - g_box[b][0]; }
				case 1: { ax = g_box[b][3]; ay = g_box[b][1]; dx = 0.0; dy = 1.0; ox = 1.0; oy = 0.0; len = g_box[b][4] - g_box[b][1]; }
				case 2: { ax = g_box[b][0]; ay = g_box[b][4]; dx = 1.0; dy = 0.0; ox = 0.0; oy = 1.0; len = g_box[b][3] - g_box[b][0]; }
				default: { ax = g_box[b][0]; ay = g_box[b][1]; dx = 0.0; dy = 1.0; ox = -1.0; oy = 0.0; len = g_box[b][4] - g_box[b][1]; }
			}
			new n = max(1, floatround(len / step, floatround_ceil));
			for (new k = 0; k < n && g_fenceN < MAX_FENCE; k++)
			{
				new Float:t0 = len * float(k) / float(n), Float:t1 = len * float(k + 1) / float(n), Float:tm = (t0 + t1) * 0.5;
				new Float:probe[3];
				probe[0] = ax + dx * tm + ox * 8.0; probe[1] = ay + dy * tm + oy * 8.0; probe[2] = (g_box[b][2] + g_box[b][5]) * 0.5;
				if (hns_in_arena(ar, probe, 0.0)) continue;   // inside a neighbouring box: not an outer edge
				new Float:zref = hns_floor_near(ar, probe[0], probe[1]);
				g_fence[g_fenceN][0] = ax + dx * t0; g_fence[g_fenceN][1] = ay + dy * t0;
				g_fence[g_fenceN][2] = ax + dx * t1; g_fence[g_fenceN][3] = ay + dy * t1;
				g_fence[g_fenceN][4] = zref + 40.0;
				g_fenceN++;
			}
		}
	}
}

// floor height of the arena's spawn point nearest to x,y, refined with a trace down
Float:hns_floor_near(ar, Float:x, Float:y)
{
	new best = 0; new Float:bd = 9.0e9;
	for (new i = 0; i < g_spN[ar]; i++)
	{
		new Float:d = (g_sp[ar][i][0] - x) * (g_sp[ar][i][0] - x) + (g_sp[ar][i][1] - y) * (g_sp[ar][i][1] - y);
		if (d < bd) { bd = d; best = i; }
	}
	new Float:z = g_spN[ar] ? g_sp[ar][best][2] : 0.0;
	new Float:a[3], Float:b[3], Float:hit[3], tr = create_tr2(), Float:fr;
	a[0] = x; a[1] = y; a[2] = z + 100.0; b[0] = x; b[1] = y; b[2] = z - 200.0;
	engfunc(EngFunc_TraceLine, a, b, IGNORE_MONSTERS, 0, tr);
	get_tr2(tr, TR_flFraction, fr);
	if (fr < 1.0 && !get_tr2(tr, TR_StartSolid)) { get_tr2(tr, TR_vecEndPos, hit); z = hit[2]; }
	free_tr2(tr);
	return z;
}

// best of a few random free spawn spots: the one farthest from everyone already placed
hns_place(s)
{
	new id = g_seatPlayer[s], ar = g_hnsAr;
	if (g_hnsSeatSp[s] >= 0) { g_hnsSpUsed[g_hnsSeatSp[s]] = false; g_hnsSeatSp[s] = -1; }
	new best = -1; new Float:bd = -1.0;
	for (new t = 0; t < 8; t++)
	{
		new i = random(g_spN[ar]), tries = 0;
		while (g_hnsSpUsed[i] && tries++ < g_spN[ar]) i = (i + 1) % g_spN[ar];
		if (g_hnsSpUsed[i]) continue;
		new Float:mind = 9.0e9;
		for (new k = 0; k < SEATS; k++)
		{
			if (k == s || g_hnsSeatSp[k] < 0) continue;
			new Float:d = floatsqroot((g_sp[ar][i][0] - g_sp[ar][g_hnsSeatSp[k]][0]) * (g_sp[ar][i][0] - g_sp[ar][g_hnsSeatSp[k]][0]) + (g_sp[ar][i][1] - g_sp[ar][g_hnsSeatSp[k]][1]) * (g_sp[ar][i][1] - g_sp[ar][g_hnsSeatSp[k]][1]));
			if (d < mind) mind = d;
		}
		if (mind > bd) { bd = mind; best = i; }
	}
	if (best < 0) best = random(g_spN[ar]);
	g_hnsSpUsed[best] = true; g_hnsSeatSp[s] = best;
	new Float:o[3], Float:none[2];
	safe_spot(o, g_sp[ar][best], none);
	entity_set_origin(id, o);
	new Float:zero[3]; set_entvar(id, var_velocity, zero);
	g_hnsLast[s] = o;
	dbg("HNS %s (%s) placed at %.0f %.0f %.0f.", g_seatName[s], g_mgSide[s] == SIDE_CT ? "seeker" : "hider", o[0], o[1], o[2]);
}

public task_hns_bounds()
{
	if (g_state != ST_MINIGAME || g_mg != MG_HNS || g_hnsAr < 0) { remove_task(TASK_HNSB); return; }
	for (new s = 0; s < SEATS; s++)
	{
		new id = g_seatPlayer[s];
		if (!g_mgIn[s] || !is_user_alive(id) || g_hnsSeatSp[s] < 0) continue;
		new Float:o[3]; get_entvar(id, var_origin, o);
		if (hns_in_arena(g_hnsAr, o, 0.0))
		{
			if (hns_in_arena(g_hnsAr, o, 24.0)) g_hnsLast[s] = o;
			continue;
		}
		g_hnsPushes++;
		new Float:back[3], Float:none[2], Float:zero[3];
		if (g_hnsLast[s][2] > -90000.0) back = g_hnsLast[s];
		else safe_spot(back, g_sp[g_hnsAr][g_hnsSeatSp[s]], none);
		if (get_gametime() - g_hnsLog[s] > 2.0) { g_hnsLog[s] = get_gametime(); dbg("HNS %s left the arena at %.0f %.0f %.0f; sent back.", g_seatName[s], o[0], o[1], o[2]); }
		entity_set_origin(id, back); set_entvar(id, var_velocity, zero);
		if (!is_user_bot(id) && get_gametime() - g_hnsWarn[s] > 1.5)
		{
			g_hnsWarn[s] = get_gametime();
			center_print(id, "Stay inside the red fence!");
		}
	}
}

public task_hns_fence()
{
	if (g_state != ST_MINIGAME || g_mg != MG_HNS || g_hnsAr < 0) { remove_task(TASK_HNSF); return; }
	new Float:pos[SEATS][3], n = 0;
	for (new s = 0; s < SEATS; s++)
	{
		new id = g_seatPlayer[s];
		if (is_user_connected(id) && !is_user_bot(id) && is_user_alive(id)) { get_entvar(id, var_origin, pos[n]); n++; }
	}
	if (!n) return;
	for (new i = 0; i < g_fenceN; i++)
	{
		new Float:mx = (g_fence[i][0] + g_fence[i][2]) * 0.5, Float:my = (g_fence[i][1] + g_fence[i][3]) * 0.5, bool:near = false;
		for (new k = 0; k < n && !near; k++)
			near = (pos[k][0] - mx) * (pos[k][0] - mx) + (pos[k][1] - my) * (pos[k][1] - my) < 1000.0 * 1000.0;
		if (!near) continue;
		new Float:a[3], Float:b[3];
		a[0] = g_fence[i][0]; a[1] = g_fence[i][1]; a[2] = g_fence[i][4];
		b[0] = g_fence[i][2]; b[1] = g_fence[i][3]; b[2] = g_fence[i][4];
		beam(a, b, 255, 60, 40, 30, 1.05);
	}
}

// dev: csp_hns_arena <index>  forces the next Hide and Seek arena (-1 = random)
public cmd_hns_arena()
{
	new a[8]; read_argv(1, a, charsmax(a)); g_hnsForce = str_to_num(a);
	server_print("[CSP] next Hide and Seek arena forced to %d", g_hnsForce);
	return PLUGIN_HANDLED;
}

// dev: arenas, boxes and spawns, with a walkability check of every spawn
public cmd_hns_probe()
{
	hns_check_spawns();
	server_print("[CSP] hns arenas: %d, boxes: %d", g_arN, g_boxN);
	for (new a = 0; a < g_arN; a++)
	{
		new boxes = 0, inb = 0, clear = 0;
		for (new b = 0; b < g_boxN; b++) if (g_boxAr[b] == a) boxes++;
		for (new i = 0; i < g_spN[a]; i++)
		{
			new Float:o[3], Float:none[2]; safe_spot(o, g_sp[a][i], none);
			if (hns_in_arena(a, o, 0.0)) inb++;
			if (spot_clear(o)) clear++;
		}
		hns_build_fence(a);
		server_print("[CSP] hns arena %d '%s': %d boxes, %d spawns (%d in bounds, %d clear), %d fence segments", a, g_arName[a], boxes, g_spN[a], inb, clear, g_fenceN);
	}
	return PLUGIN_HANDLED;
}

// dev: csp_hns_corners [seat]  during a Hide and Seek round, throw the seat (default: the first one playing) past every outer corner of the arena (and the middle of each outer
// edge) and report whether the boundary check brought them back
new g_cornerStep, g_cornerFail, g_cornerSeat;
public cmd_hns_corners()
{
	if (g_state != ST_MINIGAME || g_mg != MG_HNS || g_hnsAr < 0) { server_print("[CSP] corners: no Hide and Seek round"); return PLUGIN_HANDLED; }
	new a[8]; read_argv(1, a, charsmax(a)); g_cornerSeat = a[0] ? clamp(str_to_num(a), 0, SEATS - 1) : -1;
	for (new k = 0; k < SEATS && g_cornerSeat < 0; k++) if (g_mgIn[k] && is_user_alive(g_seatPlayer[k])) g_cornerSeat = k;   // no seat: the first one playing
	if (g_cornerSeat < 0) { server_print("[CSP] corners: nobody alive in the round"); return PLUGIN_HANDLED; }
	remove_task(TASK_HNSB + 5); remove_task(TASK_HNSB + 6);   // a second request restarts the test instead of interleaving with it
	g_cornerStep = 0; g_cornerFail = 0;
	set_task(0.5, "task_hns_corner", TASK_HNSB + 5);
	return PLUGIN_HANDLED;
}

public task_hns_corner(taskid)
{
	new id = g_seatPlayer[g_cornerSeat], ar = g_hnsAr;
	if (g_state != ST_MINIGAME || !is_user_alive(id)) { server_print("[CSP] corners: aborted"); return; }
	// step k: box k/8, point k%8 (4 corners, 4 edge middles), pushed 90 units outward
	new k = g_cornerStep, bi = -1, seen = 0;
	for (new b = 0; b < g_boxN; b++) if (g_boxAr[b] == ar) { if (seen == k / 8) { bi = b; break; } seen++; }
	if (bi < 0) { server_print("[CSP] corners: done, %d escaped", g_cornerFail); return; }
	new p = k % 8, Float:o[3];
	new Float:cx = (g_box[bi][0] + g_box[bi][3]) * 0.5, Float:cy = (g_box[bi][1] + g_box[bi][4]) * 0.5;
	switch (p)
	{
		case 0: { o[0] = g_box[bi][0] - 90.0; o[1] = g_box[bi][1] - 90.0; }
		case 1: { o[0] = g_box[bi][3] + 90.0; o[1] = g_box[bi][1] - 90.0; }
		case 2: { o[0] = g_box[bi][3] + 90.0; o[1] = g_box[bi][4] + 90.0; }
		case 3: { o[0] = g_box[bi][0] - 90.0; o[1] = g_box[bi][4] + 90.0; }
		case 4: { o[0] = cx; o[1] = g_box[bi][1] - 90.0; }
		case 5: { o[0] = g_box[bi][3] + 90.0; o[1] = cy; }
		case 6: { o[0] = cx; o[1] = g_box[bi][4] + 90.0; }
		default: { o[0] = g_box[bi][0] - 90.0; o[1] = cy; }
	}
	o[2] = (g_box[bi][2] + g_box[bi][5]) * 0.5;
	g_cornerStep++;
	if (hns_in_arena(ar, o, 0.0)) { set_task(0.05, "task_hns_corner", TASK_HNSB + 5); return; }   // inside a neighbouring box
	new Float:zero[3]; freeze(id); entity_set_origin(id, o); set_entvar(id, var_velocity, zero);
	set_task(0.6, "task_hns_corner_check", TASK_HNSB + 6, o, 3);
}

public task_hns_corner_check(const Float:from[3])
{
	new id = g_seatPlayer[g_cornerSeat], Float:o[3];
	if (is_user_alive(id)) get_entvar(id, var_origin, o);
	new bool:ok = is_user_alive(id) && hns_in_arena(g_hnsAr, o, 0.0);
	if (is_user_alive(id) && g_mgSide[g_cornerSeat] != SIDE_CT) unfreeze(id);
	if (!ok) g_cornerFail++;
	server_print("[CSP] corner test from (%.0f %.0f %.0f): %s now at (%.0f %.0f %.0f)", from[0], from[1], from[2], ok ? "back inside," : "ESCAPED,", o[0], o[1], o[2]);
	set_task(0.05, "task_hns_corner", TASK_HNSB + 5);
}

// dev: csp_hns_fenceview <seat> [n]  puts the seat 140 units inside the n-th fence segment that crosses open ground,
// facing it, for screenshots of the fence
public cmd_hns_fenceview()
{
	if (g_state != ST_MINIGAME || g_mg != MG_HNS || g_hnsAr < 0) { server_print("[CSP] fenceview: no Hide and Seek round"); return PLUGIN_HANDLED; }
	new a[8]; read_argv(1, a, charsmax(a)); new s = clamp(str_to_num(a), 0, SEATS - 1), id = g_seatPlayer[s];
	read_argv(2, a, charsmax(a)); new want = str_to_num(a), found = 0;
	if (!is_user_alive(id)) { server_print("[CSP] fenceview: seat %d isn't alive", s); return PLUGIN_HANDLED; }
	for (new i = 0; i < g_fenceN; i++)
	{
		new Float:m[3], Float:dx = g_fence[i][2] - g_fence[i][0], Float:dy = g_fence[i][3] - g_fence[i][1];
		new Float:len = floatsqroot(dx * dx + dy * dy); if (len < 1.0) continue;
		dx /= len; dy /= len;
		m[0] = (g_fence[i][0] + g_fence[i][2]) * 0.5; m[1] = (g_fence[i][1] + g_fence[i][3]) * 0.5; m[2] = g_fence[i][4];
		new Float:ox = dy, Float:oy = -dx, Float:t[3];          // outward normal: the side that leaves the arena
		t[0] = m[0] + ox * 16.0; t[1] = m[1] + oy * 16.0; t[2] = m[2];
		if (hns_in_arena(g_hnsAr, t, 0.0)) { ox = -ox; oy = -oy; }
		new Float:p[3]; p[0] = m[0] - ox * 140.0; p[1] = m[1] - oy * 140.0; p[2] = m[2] - 40.0 + 37.0;
		if (!spot_clear(p) || !hns_in_arena(g_hnsAr, p, 24.0)) continue;
		new tr = create_tr2(), Float:fr; engfunc(EngFunc_TraceLine, p, m, IGNORE_MONSTERS, 0, tr); get_tr2(tr, TR_flFraction, fr); free_tr2(tr);
		if (fr < 1.0) continue;                                // fence behind a wall from here
		if (found++ < want) continue;
		new Float:ang[3], Float:zero[3]; ang[1] = floatatan2(oy, ox, degrees);
		entity_set_origin(id, p); set_entvar(id, var_velocity, zero);
		entity_set_vector(id, EV_VEC_angles, ang); entity_set_vector(id, EV_VEC_v_angle, ang); entity_set_int(id, EV_INT_fixangle, 1);
		server_print("[CSP] fenceview: seat %d at (%.0f %.0f %.0f) facing fence segment %d", s, p[0], p[1], p[2], i);
		return PLUGIN_HANDLED;
	}
	server_print("[CSP] fenceview: only %d open fence segments", found);
	return PLUGIN_HANDLED;
}

public task_hns_release(taskid)
{
	new s = taskid - TASK_RACE - 40;
	if (s < 0 || s >= SEATS || g_state != ST_MINIGAME) return;
	new id = g_seatPlayer[s];
	if (!is_user_alive(id)) return;
	unfreeze(id);
	if (!is_user_bot(id)) fade_one(id, 0.4);
	center_print(id,"Ready or not!");
}

fade_one(id, Float:secs)
{
	static msg; if (!msg) msg = get_user_msgid("ScreenFade");
	message_begin(MSG_ONE, msg, _, id); write_short(floatround(secs * 4096.0)); write_short(0); write_short(0); write_byte(0); write_byte(0); write_byte(0); write_byte(255); message_end();
}

public hc_throw_he_post(const index)
{
	if (g_state == ST_MINIGAME && g_mg == MG_NADES) set_task(1.0, "task_regive_he", TASK_NADE + index);
}
public task_regive_he(taskid) { new id = taskid - TASK_NADE; if (is_user_alive(id) && g_state == ST_MINIGAME) rg_give_item(id, "weapon_hegrenade"); }

// damage dealt to opponents this fight: the tiebreak when time runs out with equal survivors and health
public hc_takedmg_pre(const victim, const inflictor, const attacker, Float:damage, bitsDamageType)
{
	if (g_pod && g_podArmed && victim != attacker && attacker == g_seatPlayer[g_podSeat[0]] && is_user_connected(attacker)) SetHookChainArg(4, ATYPE_FLOAT, 1000.0);
	return HC_CONTINUE;
}

public hc_takedmg_post(const victim, const inflictor, const attacker, Float:damage, bitsDamageType)
{
	if (g_state != ST_MINIGAME || g_mgDone || victim == attacker || !(1 <= attacker <= MaxClients)) return HC_CONTINUE;
	new sv = seat_of(victim), sa = seat_of(attacker);
	if (sv < 0 || sa < 0 || !g_mgIn[sv] || !g_mgIn[sa]) return HC_CONTINUE;
	if (g_mgFmt != FMT_FFA && g_mgFmt != FMT_DUEL && g_mgSide[sv] == g_mgSide[sa]) return HC_CONTINUE;
	g_mgDmg[sa] += damage;
	return HC_CONTINUE;
}

public hc_killed_post(const victim, const killer)
{
	hat_hide(victim);
	if (g_pod) { if (killer != victim && seat_of(victim) >= 0) g_podKills++; return; }
	if (g_state != ST_MINIGAME || g_mgDone) return;
	if (mg_respawns(g_mg)) { dm_killed(victim, killer); return; }
	if (g_mgFmt != FMT_FFA && g_mgFmt != FMT_DUEL) return;
	new alive = 0, last = -1;
	for (new s = 0; s < SEATS; s++) if (g_mgIn[s] && is_user_alive(g_seatPlayer[s])) { alive++; last = s; }
	if (alive <= 1)
	{
		g_mgWinnerN = 0;
		if (last >= 0) g_mgWinners[g_mgWinnerN++] = last;
		else g_mgWinners[g_mgWinnerN++] = seat_of(victim) >= 0 ? seat_of(victim) : g_duelA;
		g_mgDone = true;
		rg_round_end(3.0, WINSTATUS_DRAW, ROUND_END_DRAW, "", "", true);
	}
}

public hc_round_end(WinStatus:status, ScenarioEventEndRound:event, Float:delay)
{
	if (g_state != ST_MINIGAME) return HC_CONTINUE;
	// the last of a side just dropped out: their stand-in is a moment away, so the fight isn't over
	if (!g_mgDone) for (new s = 0; s < SEATS; s++) if (g_standin[s]) { SetHookChainReturn(ATYPE_BOOL, false); return HC_SUPERCEDE; }
	if (!g_mgDone && mg_respawns(g_mg)) { SetHookChainReturn(ATYPE_BOOL, false); return HC_SUPERCEDE; }   // only task_dm_end ends it
	if (!g_mgDone && event == ROUND_GAME_COMMENCE) { set_member_game(m_bGameStarted, true); SetHookChainReturn(ATYPE_BOOL, false); return HC_SUPERCEDE; }   // not a result
	// FFA and duels sit on two CS teams only so the spawns go round. CS still ends the round when one of those
	// teams is all dead (ReGameDLL's elimination check ignores mp_freeforall), which handed the win to the
	// healthiest of the fighters still standing. While two are up it isn't over; hc_killed_post calls the end.
	if (!g_mgDone && (g_mgFmt == FMT_FFA || g_mgFmt == FMT_DUEL) && (event == ROUND_CTS_WIN || event == ROUND_TERRORISTS_WIN))
	{
		new alive = 0;
		for (new s = 0; s < SEATS; s++) if (g_mgIn[s] && is_user_alive(g_seatPlayer[s])) alive++;
		if (alive >= 2) { SetHookChainReturn(ATYPE_BOOL, false); return HC_SUPERCEDE; }
	}
	if (!g_mgDone && g_mg == MG_HNS)
	{
		g_mgWinnerN = 0;
		new hidersAlive = 0;
		for (new s = 0; s < SEATS; s++) if (g_mgIn[s] && g_mgSide[s] == SIDE_T && is_user_alive(g_seatPlayer[s])) hidersAlive++;
		new side = hidersAlive ? SIDE_T : SIDE_CT;
		for (new s = 0; s < SEATS; s++) if (g_mgIn[s] && g_mgSide[s] == side) g_mgWinners[g_mgWinnerN++] = s;
		g_mgDone = true;
	}
	if (!g_mgDone)
	{
		g_mgWinnerN = 0;
		if (g_mgFmt == FMT_FFA || g_mgFmt == FMT_DUEL)
		{
			// time ran out: healthiest survivor wins; a tie at the top (a stand-off at full health) or nobody
			// standing is a draw, not a win for whoever sits in the lower seat
			new best = -1, bh = 0, bool:tie = false;
			for (new s = 0; s < SEATS; s++) if (g_mgIn[s] && is_user_alive(g_seatPlayer[s]))
			{
				new h = floatround(Float:get_entvar(g_seatPlayer[s], var_health));
				if (h > bh) { bh = h; best = s; tie = false; } else if (h == bh) tie = true;
			}
			if (best >= 0 && !tie) g_mgWinners[g_mgWinnerN++] = best;
			else if (best >= 0)
			{
				// level on health: whoever dealt more damage (bots that never engage still draw)
				new Float:bd = 0.0; tie = false; best = -1;
				for (new s = 0; s < SEATS; s++) if (g_mgIn[s] && is_user_alive(g_seatPlayer[s]))
				{
					if (g_mgDmg[s] > bd) { bd = g_mgDmg[s]; best = s; tie = false; } else if (g_mgDmg[s] == bd && best >= 0) tie = true;
				}
				if (best >= 0 && !tie) g_mgWinners[g_mgWinnerN++] = best;
			}
		}
		else if (!mg_objective() && (event == ROUND_TARGET_SAVED || event == ROUND_END_DRAW || event == ROUND_HOSTAGE_NOT_RESCUED || status == WINSTATUS_DRAW))
		{
			new alive[2], hp[2];
			for (new s = 0; s < SEATS; s++) if (g_mgIn[s] && is_user_alive(g_seatPlayer[s]))
				{ alive[g_mgSide[s]]++; hp[g_mgSide[s]] += floatround(Float:get_entvar(g_seatPlayer[s], var_health)); }
			new side = -1;
			if (alive[SIDE_CT] != alive[SIDE_T]) side = alive[SIDE_CT] > alive[SIDE_T] ? SIDE_CT : SIDE_T;
			else if (hp[SIDE_CT] != hp[SIDE_T]) side = hp[SIDE_CT] > hp[SIDE_T] ? SIDE_CT : SIDE_T;
			else
			{
				// level on both: the side that dealt more damage
				new Float:dm[2];
				for (new s = 0; s < SEATS; s++) if (g_mgIn[s]) dm[g_mgSide[s]] += g_mgDmg[s];
				if (dm[SIDE_CT] != dm[SIDE_T]) side = dm[SIDE_CT] > dm[SIDE_T] ? SIDE_CT : SIDE_T;
			}
			if (side >= 0) for (new s = 0; s < SEATS; s++) if (g_mgIn[s] && g_mgSide[s] == side) g_mgWinners[g_mgWinnerN++] = s;
		}
		else if (status == WINSTATUS_CTS || status == WINSTATUS_TERRORISTS)
		{
			new side = status == WINSTATUS_CTS ? SIDE_CT : SIDE_T;
			for (new s = 0; s < SEATS; s++) if (g_mgIn[s] && g_mgSide[s] == side) g_mgWinners[g_mgWinnerN++] = s;
		}
		g_mgDone = true;
	}
	g_state = ST_MG_RESULT;
	g_dmLive = false; remove_task(TASK_DM + 99); remove_task(TASK_DM + 98);
	// CS would restart the round on its own 3-5 s from now, in the middle of the results: everyone respawned at
	// the map spawns, armed, bots loose, before the board took over. The board's own restart (enter_board) or the
	// changelevel comes first and clears this.
	SetHookChainArg(3, ATYPE_FLOAT, 60.0);
	gear_after_round();
	if (MG_MAP[g_mg][0])
	{
		new names[96], len;
		for (new k = 0; k < g_mgWinnerN; k++) len += formatex(names[len], charsmax(names) - len, "%s%s", k ? ", " : "", g_seatName[g_mgWinners[k]]);
		banner("%s wins %s!", g_mgWinnerN ? names : "Nobody", MG_NAME[g_mg]);
		set_task(5.0, "task_race_over", TASK_RACE + 2);
		return HC_CONTINUE;
	}
	set_task(0.1, "flow_minigame_result", TASK_FLOW);
	return HC_CONTINUE;
}

// ------------------------------------------------------------ deathmatch --
dm_killed(victim, killer)
{
	new sv = seat_of(victim), sk = (1 <= killer <= MaxClients) ? seat_of(killer) : -1;
	new bool:teams = g_mgFmt != FMT_FFA && g_mgFmt != FMT_DUEL;
	if (sk >= 0 && sk != sv && g_mgIn[sk] && !(teams && sv >= 0 && g_mgSide[sk] == g_mgSide[sv])) g_dmKills[sk]++;
	else if (sv >= 0 && g_dmKills[sv] > 0 && (sk == sv || sk < 0)) g_dmKills[sv]--;   // fell, blew themselves up
	set_task(DM_RESPAWN, "task_dm_respawn", TASK_DM + victim);
	if (sk < 0 || sk == sv) return;
	if (g_mg != MG_GUNGAME) { center_print(g_seatPlayer[sk], "Kill! %d so far.", g_dmKills[sk]); return; }
	if (g_dmKills[sk] >= sizeof GG_GUNS)   // the knife kill
	{
		banner("%s finishes the Gun Game!", g_seatName[sk]);
		g_mgWinnerN = 0;
		new bool:teams = g_mgFmt != FMT_FFA && g_mgFmt != FMT_DUEL;
		for (new s = 0; s < SEATS; s++) if (g_mgIn[s] && (s == sk || (teams && g_mgSide[s] == g_mgSide[sk]))) g_mgWinners[g_mgWinnerN++] = s;
		g_mgDone = true; g_dmLive = false;
		rg_round_end(3.0, WINSTATUS_DRAW, ROUND_END_DRAW, "", "", true);
		return;
	}
	if (is_user_alive(g_seatPlayer[sk])) { gg_equip(sk); center_print(g_seatPlayer[sk], "Level %d of %d: %s", g_dmKills[sk] + 1, sizeof GG_GUNS, GG_GUNS[g_dmKills[sk]]); }
}

// Gun Game: knife plus this seat's rung (just the knife on the last one)
gg_equip(s)
{
	new id = g_seatPlayer[s], k = clamp(g_dmKills[s], 0, sizeof GG_GUNS - 1);
	rg_remove_all_items(id);
	rg_give_item(id, "weapon_knife");
	if (!equal(GG_GUNS[k], "knife")) give_full(id, GG_GUNS[k]);
}

public task_dm_respawn(taskid)
{
	new id = taskid - TASK_DM, s = seat_of(id);
	if (g_state != ST_MINIGAME || !mg_respawns(g_mg) || g_mgDone || !g_dmLive) return;
	if (!is_user_connected(id) || is_user_alive(id) || s < 0 || !g_mgIn[s]) return;
	rg_round_respawn(id);
}

// a respawn: of a few random board spaces, the one whose nearest living opponent is closest to DM_GAP away
// (farthest-away put everyone across the map from each other: 3 kills in 75 s with four bots)
dm_place(s)
{
	new id = g_seatPlayer[s], best = -1, Float:bestD = 999999.0;
	new bool:teams = g_mgFmt != FMT_FFA && g_mgFmt != FMT_DUEL;
	if (!g_nodeCount) return;
	for (new t = 0; t < 8; t++)
	{
		new n = random(g_nodeCount), Float:near = 999999.0;
		for (new k = 0; k < SEATS; k++)
		{
			if (k == s || !g_mgIn[k] || !is_user_alive(g_seatPlayer[k]) || (teams && g_mgSide[k] == g_mgSide[s])) continue;
			new Float:o[3]; entity_get_vector(g_seatPlayer[k], EV_VEC_origin, o);
			near = floatmin(near, get_distance_f(o, g_nodePos[n]));
		}
		new Float:off = floatabs(floatmin(near, 4000.0) - DM_GAP);
		if (off < bestD) { bestD = off; best = n; }
	}
	new Float:o[3], Float:sd[2];
	safe_spot(o, g_nodePos[best], sd);
	entity_set_origin(id, o);
}

public task_dm_table()
{
	if (g_state != ST_MINIGAME || !mg_respawns(g_mg) || !g_dmLive) { remove_task(TASK_DM + 98); return; }
	new line[160], len = 0, left = max(0, floatround(g_dmStart + DM_LEN - get_gametime()));
	len = formatex(line, charsmax(line), "%s  %d:%02d  |", g_mg == MG_GUNGAME ? "GUN GAME (level)" : "DEATHMATCH (kills)", left / 60, left % 60);
	if (g_mgFmt == FMT_2V2 || g_mgFmt == FMT_1V3)
	{
		new k[2]; for (new s = 0; s < SEATS; s++) if (g_mgIn[s]) k[g_mgSide[s]] += g_dmKills[s];
		formatex(line[len], charsmax(line) - len, "  CT %d  -  T %d", k[SIDE_CT], k[SIDE_T]);
	}
	else for (new s = 0; s < SEATS; s++) if (g_mgIn[s]) len += formatex(line[len], charsmax(line) - len, "  %s %d", g_seatName[s], g_dmKills[s]);
	hud_all(CH_SUB, 221, 215, 196, false, 1.2, 0.0, 0.0, line);
}

public task_dm_end()
{
	if (g_state != ST_MINIGAME || !mg_respawns(g_mg) || g_mgDone) return;
	g_mgWinnerN = 0;
	if (g_mgFmt == FMT_2V2 || g_mgFmt == FMT_1V3)
	{
		new k[2], Float:dm[2], side = -1;
		for (new s = 0; s < SEATS; s++) if (g_mgIn[s]) { k[g_mgSide[s]] += g_dmKills[s]; dm[g_mgSide[s]] += g_mgDmg[s]; }
		if (k[SIDE_CT] != k[SIDE_T]) side = k[SIDE_CT] > k[SIDE_T] ? SIDE_CT : SIDE_T;
		else if (dm[SIDE_CT] != dm[SIDE_T]) side = dm[SIDE_CT] > dm[SIDE_T] ? SIDE_CT : SIDE_T;
		if (side >= 0) for (new s = 0; s < SEATS; s++) if (g_mgIn[s] && g_mgSide[s] == side) g_mgWinners[g_mgWinnerN++] = s;
	}
	else
	{
		// most kills; level at the top goes to damage dealt; level on both is a draw
		new best = -1, bool:tie = false;
		for (new s = 0; s < SEATS; s++) if (g_mgIn[s])
		{
			if (best < 0 || g_dmKills[s] > g_dmKills[best] || (g_dmKills[s] == g_dmKills[best] && g_mgDmg[s] > g_mgDmg[best])) { best = s; tie = false; }
			else if (g_dmKills[s] == g_dmKills[best] && g_mgDmg[s] == g_mgDmg[best]) tie = true;
		}
		if (best >= 0 && !tie) g_mgWinners[g_mgWinnerN++] = best;
	}
	dbg("%s over: score %d %d %d %d", MG_NAME[g_mg], g_dmKills[0], g_dmKills[1], g_dmKills[2], g_dmKills[3]);
	g_mgDone = true; g_dmLive = false;
	rg_round_end(3.0, WINSTATUS_DRAW, ROUND_END_DRAW, "", "", true);
}

public flow_minigame_result()
{
	new names[96], len, before[SEATS];
	for (new s = 0; s < SEATS; s++) before[s] = g_money[s];
	for (new k = 0; k < g_mgWinnerN; k++) len += formatex(names[len], charsmax(names) - len, "%s%s", k ? ", " : "", g_seatName[g_mgWinners[k]]);
	if (g_mgFmt == FMT_DUEL && !g_mgWinnerN)
	{
		// a stand-off to the time limit: both get their stake back
		for (new k = 0; k < SEATS; k++) if (g_mgIn[k]) { if (g_mgWager > 0) gain(k, g_mgWager); sync_score(k); }
		banner("Draw. Stakes returned.");
	}
	else if (g_mgFmt == FMT_DUEL)
	{
		new w = g_mgWinners[0];
		new g = g_mgWager > 0 ? gain(w, g_mgWager * 2) : gain(w, 500);
		banner("%s wins the duel. +$%d", g_seatName[w], g);
		client_cmd(0, "play ^"events/task_complete.wav^"");
		voice(w, VO_WON, 0.8); for (new k = 0; k < SEATS; k++) if (g_mgIn[k] && k != w) voice(k, VO_LOST, 2.2);
	}
	else
	{
		for (new s = 0; s < SEATS; s++)
		{
			new bool:won = false;
			for (new k = 0; k < g_mgWinnerN; k++) if (g_mgWinners[k] == s) won = true;
			if (won) { gain(s, get_pcvar_num(c_mgwin)); g_mgWins[s]++; g_streak[s] = 0; }
			else
			{
				new b = min(get_pcvar_num(c_lbase) + get_pcvar_num(c_lstep) * g_streak[s], get_pcvar_num(c_lcap));
				g_streak[s]++; if (b > 0) gain(s, b);
			}
			sync_score(s);
		}
		if (g_mgWinnerN) banner("%s win%s! +$%d", names, g_mgWinnerN > 1 ? "" : "s", get_pcvar_num(c_mgwin));
		if (g_mgWinnerN) client_cmd(0, "play ^"events/task_complete.wav^"");
		else banner("Draw. Loss bonus for everyone.");
		mg_voices();
	}
	announce("Result: %s", g_mgWinnerN ? names : "draw");
	results_block(names, before);
	set_task(spd(4.5), "flow_after_minigame", TASK_FLOW);
	new JSON:o = json_init_object(), JSON:w = json_init_array(), n = 0;
	for (new k = 0; k < g_mgWinnerN; k++) json_array_append_string(w, SKIN_NAME[g_seatSkin[g_mgWinners[k]]]);
	for (new k = 0; k < SEATS; k++) if (g_mgIn[k]) n++;
	json_object_set_string(o, "mg", MG_NAME[g_mg]); json_object_set_value(o, "winners", w); json_free(w);
	jnum(o, "participants", n); jnum(o, "turn", g_turn); jnum(o, "secs", g_mgBegan ? get_systime() - g_mgBegan : -1);
	csp_event("minigame_result", o);
}

// One results block for every minigame, 3 s: the banner names the winner; each human also gets their own
// placement and money change. Phones: the page's card (CSP_RES|winner|placement|change|money); the rest: a HUD line.
results_block(const names[], const before[])
{
	for (new s = 0; s < SEATS; s++)
	{
		new id = g_seatPlayer[s];
		if (!g_mgIn[s] || g_seatBot[s] || !is_user_connected(id)) continue;
		new bool:won = false;
		for (new k = 0; k < g_mgWinnerN; k++) if (g_mgWinners[k] == s) won = true;
		new place[16]; copy(place, charsmax(place), won ? "WINNER" : (g_mgWinnerN ? "NOT THIS TIME" : "DRAW"));
		new delta = g_money[s] - before[s];
		if (g_mgFmt == FMT_DUEL && g_mgWager > 0) delta -= g_mgWager;   // the stake left the purse when the duel was called, before the snapshot
		if (is_touch(id))
		{
			new w[64]; copy(w, charsmax(w), g_mgWinnerN ? names : "Nobody");
			for (new c = 0; w[c]; c++) if (w[c] == ',') w[c] = '&'; else if (w[c] == '|' || w[c] == '"' || w[c] == ';' || w[c] == '/' || w[c] == '%' || w[c] == 39 || w[c] == '{' || w[c] == '}') w[c] = ' ';
			client_cmd(id, "echo CSP_RES|%s|%s|%d|%d", w, place, delta, g_money[s]);
		}
		else
		{
			set_hudmessage(221, 215, 196, -1.0, hud_sub_y(id), 0, 0.0, spd(3.0), 0.1, 0.3, CH_SUB);
			show_hudmessage(id, "%s   %s$%d   (you have $%d)", place, delta >= 0 ? "+" : "-", abs(delta), g_money[s]);
		}
	}
}

public flow_after_minigame()
{
	enter_board();
	if (g_cont == CONT_NEXT_SEAT) { set_task(spd(2.0), "flow_end_seat", TASK_FLOW); return; }
	if (g_turn >= g_maxTurns) { set_task(spd(2.0), "flow_finish", TASK_FLOW); return; }
	g_turn++;
	{ new JSON:o = json_init_object(); jnum(o, "turn", g_turn); jnum(o, "of", g_maxTurns); csp_event("turn", o); }
	if (get_pcvar_num(c_ot) > 0 && g_turn == g_maxTurns - get_pcvar_num(c_ot) + 1) announce("Overtime. Blue and red spaces pay and cost double for the last %d turns.", get_pcvar_num(c_ot));
	g_cur = 0;
	set_task(spd(2.5), "flow_begin_seat", TASK_FLOW);
}

// ---------------------------------------------------------------- finish --
public flow_finish()
{
	g_state = ST_END;
	board_music(false);   // the theme takes over at the winner banner
	// the bonus awards go under the winner banner (as banners of their own they printed over it)
	g_awardLines[0] = 0;
	for (new k = 0; k < g_awardN; k++) award(g_awardCat[k], get_pcvar_num(c_awards) == 3);
	if (g_awardLines[0]) subline("%s", g_awardLines);
	new order[SEATS]; for (new s = 0; s < SEATS; s++) order[s] = s;
	for (new i = 0; i < SEATS; i++) for (new j = i + 1; j < SEATS; j++)
	{
		new a = order[i], b = order[j];
		if (g_stars[b] > g_stars[a] || (g_stars[b] == g_stars[a] && g_money[b] > g_money[a])) { order[i] = b; order[j] = a; }
	}
	g_cur = order[0];
	new bool:pod = pod_start(order);   // the podium shot, or else the winner front-on (it was left on the last minigame's wide shot)
	if (!pod) { g_camSnap = true; cam_shot(CAM_INTRO); }
	banner("%s wins CS Party!", g_seatName[order[0]]);
	{
		new JSON:o = json_init_object(), humans = 0; for (new s = 0; s < SEATS; s++) if (!g_seatBot[s]) humans++;
		json_object_set_string(o, "winner", SKIN_NAME[g_seatSkin[order[0]]]); json_object_set_bool(o, "winner_bot", g_seatBot[order[0]]);
		jnum(o, "stars", g_stars[order[0]]); jnum(o, "turns", g_turn); jnum(o, "humans", humans); jnum(o, "awards", g_awardN);
		jnum(o, "secs", g_matchBegan ? get_systime() - g_matchBegan : -1);
		csp_event("match_finished", o);
		// one seat_result per human seat that has a lobby player id: the only events that carry an id. The pool-agent
		// maps pid -> PHATT ID (lobby Worker) and forwards members' results to the arcade service; it never ships these
		// to analytics. Guests' pids map to nothing and are dropped there.
		for (new k = 0; k < SEATS; k++)
		{
			new s = order[k];
			if (g_seatBot[s] || !g_seatPid[s][0]) continue;
			new JSON:r = json_init_object();
			json_object_set_string(r, "pid", g_seatPid[s]); jnum(r, "seat", s); jnum(r, "place", k + 1);
			jnum(r, "stars", g_stars[s]); jnum(r, "money", g_money[s]); jnum(r, "mg_wins", g_mgWins[s]);
			jnum(r, "awards", g_seatAwards[s]); jnum(r, "timeouts", g_seatTmo[s]); jnum(r, "turns", g_turn);
			jnum(r, "secs", g_matchBegan ? get_systime() - g_matchBegan : -1);
			csp_event("seat_result", r);
		}
	}
	client_cmd(0, "echo CSP_THEME_PLAY");   // the browser page plays the theme over the results
	for (new i = 0; i < SEATS; i++) { new s = order[i]; announce("%d. %s  %d stars  $%d  (%d minigame wins)", i + 1, g_seatName[s], g_stars[s], g_money[s], g_mgWins[s]); sync_score(s); }
	if (pod) set_task(POD_SONG + 2.0, "task_pod_done", TASK_FLOW);   // real seconds: the song doesn't speed up with csp_speed
	else set_task(spd(15.0), "flow_reset", TASK_FLOW);
}

draw_awards()
{
	new mode = get_pcvar_num(c_awards);
	g_awardN = 0;
	if (mode == 2) { g_awardCat[0] = AW_FRAGGER; g_awardCat[1] = AW_MAXMONEY; g_awardCat[2] = AW_ECO; g_awardN = 3; return; }   // classic, revealed at the end
	if (mode != 1 && mode != 3) return;
	new pool[AW_COUNT]; for (new i = 0; i < AW_COUNT; i++) pool[i] = i;
	for (new i = AW_COUNT - 1; i > 0; i--) { new j = random(i + 1), t = pool[i]; pool[i] = pool[j]; pool[j] = t; }
	g_awardCat[0] = pool[0]; g_awardCat[1] = pool[1]; g_awardN = 2;
	announce("Bonus %s this match: %s (%s) and %s (%s).", mode == 3 ? "cash" : "stars", AW_NAME[pool[0]], AW_WHY[pool[0]], AW_NAME[pool[1]], AW_WHY[pool[1]]);
}

award_value(cat, s)
{
	switch (cat)
	{
		case AW_FRAGGER:   return g_mgWins[s];
		case AW_MAXMONEY:  return g_maxMoney[s];
		case AW_ECO:       return g_reds[s];
		case AW_SPENDER:   return g_spent[s];
		case AW_RUSHER:    return g_moved[s];
		case AW_BOMBSQUAD: return g_c4Take[s];
	}
	return 0;
}

// current leader text for the HUD: "Greg 4" / "Greg, Pat 4" / "nobody yet"
award_leader(cat, out[], len)
{
	new best = 0; for (new s = 0; s < SEATS; s++) best = max(best, award_value(cat, s));
	if (best <= 0) { copy(out, len, "nobody yet"); return; }
	new n = 0, tied = 0; out[0] = 0;
	for (new s = 0; s < SEATS; s++) if (award_value(cat, s) == best) tied++;
	// three or four names wrapped onto a second line and read as a list of players, not a lead
	if (tied > 2) { formatex(out, len, "%d tied at %d", tied, best); return; }
	for (new s = 0; s < SEATS; s++) if (award_value(cat, s) == best) n += formatex(out[n], len - n, "%s%.10s", n ? ", " : "", g_seatName[s]);
	formatex(out[n], len - n, " %d", best);
}

award(cat, bool:cash)
{
	new best = 0; for (new s = 0; s < SEATS; s++) best = max(best, award_value(cat, s));
	if (best <= 0) { announce("%s goes unclaimed.", AW_NAME[cat]); return; }
	new names[96], len;
	for (new s = 0; s < SEATS; s++) if (award_value(cat, s) == best)
	{
		if (cash) gain(s, 3000); else g_stars[s]++;
		g_seatAwards[s]++;
		len += formatex(names[len], charsmax(names) - len, "%s%s", len ? ", " : "", g_seatName[s]);
	}
	new l = strlen(g_awardLines);
	formatex(g_awardLines[l], charsmax(g_awardLines) - l, "%s%s: %s", l ? "^n" : "", AW_NAME[cat], names);
	announce("Bonus %s - %s (%s): %s", cash ? "$3000" : "star", AW_NAME[cat], AW_WHY[cat], names);
}

// ================================================================ podium ==
// The ending. At the winner banner the four pawns stand on a 1-2-3 podium (4th on the floor beside it) in an open
// spot of the board map (no map change: a reload would kill the punchline) and dance to the theme, which the
// browser page starts from the top on the same CSP_THEME_PLAY. On "Fire in the hole!" 1st place quietly gets a
// Deagle with 3 rounds: no prompt, no callout, their own view back. Whether they shoot is up to them. A bot winner
// holds it and never fires (bot_stop is on at the end). Native clients don't hear the theme: the steps and the
// Deagle run off the server clock from the same moment.
// Is there room for the podium at floor point C, the camera out along F? Fills spots, camera and look point.
bool:pod_fit(const Float:C[3], const Float:F[3], Float:spots[SEATS][3], Float:cam[3], Float:look[3])
{
	new Float:L[3]; L[0] = -F[1]; L[1] = F[0]; L[2] = 0.0;   // the camera's right, looking back along -F
	new tr = create_tr2(), bool:ok = true;
	for (new k = 0; k < SEATS && ok; k++)
	{
		new Float:x[3], Float:dn[3], Float:fr;
		for (new i = 0; i < 2; i++) x[i] = C[i] + L[i] * POD_LAT[k] * POD_W;
		x[2] = C[2] + 40.0; dn = x; dn[2] = C[2] - 40.0;
		engfunc(EngFunc_TraceLine, x, dn, IGNORE_MONSTERS, 0, tr);
		get_tr2(tr, TR_flFraction, fr);
		if (get_tr2(tr, TR_StartSolid) || fr >= 1.0) { ok = false; break; }
		new Float:floorZ = x[2] + (dn[2] - x[2]) * fr;
		if (floatabs(floorZ - C[2]) > 10.0) { ok = false; break; }
		// room for the block (a pawn standing on the floor there) and for the pawn on top, with head room to hop
		x[2] = floorZ + 37.0; if (!spot_clear(x)) { ok = false; break; }
		x[2] = floorZ + POD_H[k] + 37.0; if (!spot_clear(x)) { ok = false; break; }
		new Float:up[3]; up = x; up[2] += 110.0;
		engfunc(EngFunc_TraceHull, x, up, IGNORE_MONSTERS, HULL_HUMAN, 0, tr);
		get_tr2(tr, TR_flFraction, fr); if (fr < 1.0) { ok = false; break; }
		spots[k] = x;
	}
	free_tr2(tr);
	if (!ok) return false;
	for (new i = 0; i < 2; i++) look[i] = C[i] + L[i] * 0.9 * POD_W;   // a little right of the middle: the group sits left of the score table
	look[2] = C[2] + 62.0;
	for (new i = 0; i < 2; i++) cam[i] = look[i] + F[i] * 250.0;
	cam[2] = look[2] + 34.0;
	new Float:got[3];
	if (!cam_open(cam) || cam_reach(look, cam, got) < 0.99) return false;
	for (new k = 0; k < SEATS; k++) { new Float:h[3]; h = spots[k]; h[2] += 20.0; if (cam_reach(cam, h, got) < 0.99) return false; }   // everyone in plain view
	return true;
}

// The podium goes on the first board space (from the start space on, which is a spawn and usually open) with room
// for it, facing whichever way leaves room for the camera.
bool:pod_find()
{
	for (new i = 0; i < g_nodeCount; i++)
	{
		new n = (g_startNode + i) % g_nodeCount, Float:C[3], Float:dn[3], Float:fr, tr = create_tr2();
		C = g_nodePos[n]; C[2] += 36.0; dn = C; dn[2] -= 140.0;
		engfunc(EngFunc_TraceLine, C, dn, IGNORE_MONSTERS, 0, tr);
		get_tr2(tr, TR_flFraction, fr); free_tr2(tr);
		if (fr >= 1.0) continue;
		C[2] += (dn[2] - C[2]) * fr;
		for (new a = 0; a < 16; a++)
		{
			new Float:yaw = float(a) * 22.5, Float:F[3];
			F[0] = floatcos(yaw, degrees); F[1] = floatsin(yaw, degrees); F[2] = 0.0;
			if (!pod_fit(C, F, g_podSpot, g_podCam, g_podLook)) continue;
			g_podYaw = yaw;
			dbg("Podium at space %d (%s), facing %.0f: floor %.0f %.0f %.0f, camera %.0f %.0f %.0f.", n, g_nodeArea[n], yaw, C[0], C[1], C[2], g_podCam[0], g_podCam[1], g_podCam[2]);
			return true;
		}
	}
	dbg("No room for a podium on this board: plain results.");
	return false;
}

pod_ent(const model[], const Float:o[3], Float:yaw)
{
	new e = create_entity("info_target");
	if (!is_valid_ent(e)) return 0;
	entity_set_string(e, EV_SZ_classname, "csp_podium");
	entity_set_model(e, model);
	entity_set_origin(e, o);
	new Float:ang[3]; ang[1] = yaw; entity_set_vector(e, EV_VEC_angles, ang);
	entity_set_int(e, EV_INT_movetype, MOVETYPE_NONE);
	entity_set_int(e, EV_INT_solid, SOLID_NOT);
	if (g_podEntN < sizeof g_podEnt) g_podEnt[g_podEntN++] = e;
	return e;
}

// Blocks: board tiles stacked every 4 units, tinted gold, silver and bronze, the place number on a coin out front
// (csp_case.mdl's number bodies). The top tile carries the block's solid box, so the client predicts standing on it.
pod_build()
{
	new Float:F[3]; F[0] = floatcos(g_podYaw, degrees); F[1] = floatsin(g_podYaw, degrees);
	new Float:L[3]; L[0] = -F[1]; L[1] = F[0];
	for (new k = 0; k < 3; k++)
	{
		new Float:base[3]; base = g_podSpot[k]; base[2] -= POD_H[k] + 37.0;
		for (new Float:z = POD_H[k] - 2.0; z > 0.0; z -= 4.0)
		{
			new Float:o[3]; o = base; o[2] += z;
			new e = pod_ent("models/csp_tile.mdl", o, g_podYaw);
			if (!e) continue;
			entity_set_int(e, EV_INT_skin, NT_START);
			entity_set_int(e, EV_INT_renderfx, kRenderFxGlowShell);
			new Float:col[3]; for (new i = 0; i < 3; i++) col[i] = float(POD_COL[k][i]);
			entity_set_vector(e, EV_VEC_rendercolor, col);
			entity_set_float(e, EV_FL_renderamt, 6.0);
			if (z == POD_H[k] - 2.0)
			{
				entity_set_int(e, EV_INT_solid, SOLID_BBOX);
				new Float:mn[3], Float:mx[3]; mn[0] = -30.0; mn[1] = -30.0; mn[2] = -z; mx[0] = 30.0; mx[1] = 30.0; mx[2] = 2.0;
				entity_set_size(e, mn, mx);
			}
		}
		new Float:p[3];
		for (new i = 0; i < 2; i++) p[i] = base[i] + F[i] * 47.0 - L[i] * 16.5;   // the coin sits 16.5 off the model's origin (build_case.py)
		p[2] = base[2] + POD_H[k] * 0.5 - 12.5;
		new c = pod_ent("models/csp_case.mdl", p, g_podYaw);
		if (!c) continue;
		entity_set_int(c, EV_INT_body, 8 + k + 1);
		// the model's origin is under the coin, and on the 3rd block under the floor: with no size the entity sits in a
		// solid leaf and is never sent. A box around the coin links it where it can be seen.
		entity_set_size(c, Float:{-20.0, -20.0, 0.0}, Float:{20.0, 20.0, 26.0});   // world axes, any yaw
	}
}

// A pawn on its spot: facing the camera, frozen, solid (it has to be hittable once the Deagle shows up).
pod_place(k)
{
	new s = g_podSeat[k], id = g_seatPlayer[s];
	if (!is_user_alive(id)) return;
	rg_remove_all_items(id);
	rg_set_user_model(id, SKIN_MODEL[g_seatSkin[s]]);
	entity_set_int(id, EV_INT_solid, SOLID_SLIDEBOX);
	entity_set_origin(id, g_podSpot[k]);
	entity_set_vector(id, EV_VEC_velocity, Float:{0.0, 0.0, 0.0});
	new Float:ang[3]; ang[1] = g_podYaw;
	entity_set_vector(id, EV_VEC_angles, ang); entity_set_vector(id, EV_VEC_v_angle, ang);
	entity_set_int(id, EV_INT_fixangle, 1);
	freeze(id);
}

bool:pod_start(const order[SEATS])
{
	if (!get_pcvar_num(c_podium) || !pod_find()) return false;
	for (new k = 0; k < SEATS; k++) { g_podSeat[k] = order[k]; g_podPlaceOf[order[k]] = k; }
	g_pod = true; g_podArmed = false; g_podStand = false; g_podKills = 0; g_podDeagle = 0;
	g_podEntN = 0;
	pod_build();
	set_cvar_string("mp_freeforall", "1");   // whatever teams the pawns are on, the winner's shots count (restored by match_abort)
	for (new k = 0; k < SEATS; k++)
	{
		new id = g_seatPlayer[g_podSeat[k]];
		if (!is_user_connected(id)) continue;
		if (!is_user_alive(id)) rg_round_respawn(id);   // hc_spawn_post puts them on the podium
		else pod_place(k);
	}
	// the dance's sequences, looked up on any pawn: the CS player models share one sequence table
	g_podSeqUp[0] = g_podSeqUp[1] = g_podSeqDown = g_podGaitIdle = g_podGaitDuck = g_podGaitJump = -1;
	for (new k = 0; k < SEATS; k++)
	{
		new p = g_seatPlayer[g_podSeat[k]];
		if (!is_user_alive(p)) continue;
		g_podSeqUp[0] = lookup_sequence(p, "ref_aim_dualpistols"); g_podSeqUp[1] = lookup_sequence(p, "ref_aim_c4");
		g_podSeqDown = lookup_sequence(p, "crouch_aim_dualpistols");
		g_podGaitIdle = lookup_sequence(p, "idle1"); g_podGaitDuck = lookup_sequence(p, "crouch_idle"); g_podGaitJump = lookup_sequence(p, "jump");
		break;
	}
	if (!g_podFwd) g_podFwd = register_forward(FM_AddToFullPack, "fw_pod_pack", 1);
	g_camSnap = true; cam_shot(CAM_PODIUM);
	fade(0, 0.4);   // cut in from black like a turn does (and clears a fade a cut-short turn left on the screen)
	g_podT0 = get_gametime();
	set_task(POD_FITH, "task_pod_arm", TASK_POD);
	return true;
}

// Where the song is, in beats from the first downbeat (negative before it)
Float:pod_beat() { return (get_gametime() - g_podT0 - POD_ONE) / POD_BEAT; }

bool:pod_dancing(id)
{
	if (!g_pod || !is_user_alive(id)) return false;
	new s = seat_of(id);
	if (s < 0) return false;
	if (g_ownView[id]) return false;   // the winner holding the Deagle, a knife in the last stand
	return true;
}

// Half-time bounce: one crouch every other beat, 1st and 3rd on the even beats, 2nd and 4th on the odd ones, so the
// line ripples instead of moving in lockstep. Each pawn sways a little, and in every 8-beat phrase one of them
// (in turn) spins all the way round; every 16 beats each one hops once, on its own beat.
#define POD_HOP_BEATS 1.5
Float:pod_hop(k, Float:b)
{
	if (b < 0.0) return -1.0;
	new Float:start = float(floatround(b / 16.0, floatround_floor)) * 16.0 + 2.0 + 4.0 * float(k);
	new Float:h = (b - start) / POD_HOP_BEATS;
	return (h >= 0.0 && h < 1.0) ? h : -1.0;
}

public fw_pod_pack(es, e, ent, host, hostflags, player, pSet)
{
	if (!player || !g_pod || !pod_dancing(ent)) return FMRES_IGNORED;
	new s = seat_of(ent), k = g_podPlaceOf[s];
	new Float:b = pod_beat();
	if (b < 0.0) return FMRES_IGNORED;
	new Float:ang[3]; get_es(es, ES_Angles, ang);
	new Float:sway = 18.0 * floatsin((b + float(k) * 1.5) * 3.14159 / 4.0);   // 8-beat sway, out of phase per pawn
	new phrase = floatround(b / 8.0, floatround_floor), Float:inPhrase = b - float(phrase) * 8.0;
	if (phrase % 4 == k && inPhrase >= 4.0 && inPhrase < 6.0) sway += 360.0 * (inPhrase - 4.0) / 2.0;
	ang[0] = 0.0; ang[1] = g_podYaw + sway;
	set_es(es, ES_Angles, ang);
	if (pod_hop(k, b) >= 0.0) { if (g_podGaitJump >= 0) set_es(es, ES_GaitSequence, g_podGaitJump); return FMRES_IGNORED; }
	new Float:cyc = b + float(k % 2);                       // 2nd and 4th a beat behind
	new Float:ph = cyc - float(floatround(cyc / 2.0, floatround_floor)) * 2.0;   // 0..2 through this pawn's 2-beat cycle
	new bounce = floatround(cyc / 2.0, floatround_floor);
	if (ph < 0.9 && g_podSeqDown >= 0 && g_podGaitDuck >= 0)
	{
		set_es(es, ES_Sequence, g_podSeqDown); set_es(es, ES_GaitSequence, g_podGaitDuck);
		new Float:o[3]; get_es(es, ES_Origin, o); o[2] -= POD_DUCK; set_es(es, ES_Origin, o);
	}
	else
	{
		new up = g_podSeqUp[(bounce + k) % 2];
		if (up >= 0) set_es(es, ES_Sequence, up);
		if (g_podGaitIdle >= 0) set_es(es, ES_GaitSequence, g_podGaitIdle);
	}
	return FMRES_IGNORED;
}

// every server frame while the podium is up: the hops (the pawns are frozen, so they're moved like the board's hops)
pod_step()
{
	new Float:b = pod_beat();
	for (new k = 0; k < SEATS; k++)
	{
		new id = g_seatPlayer[g_podSeat[k]];
		if (!pod_dancing(id)) continue;
		new Float:h = pod_hop(k, b), Float:o[3];
		o = g_podSpot[k];
		if (h >= 0.0) o[2] += 4.0 * 30.0 * h * (1.0 - h);
		entity_set_origin(id, o);
		entity_set_vector(id, EV_VEC_velocity, Float:{0.0, 0.0, 0.0});
	}
}

// The winner's own view back, everyone else still on the camera
pod_own_view(id, bool:on)
{
	g_ownView[id] = on;
	if (is_user_bot(id)) return;
	attach_view(id, on ? id : g_cam);
}

public fw_pod_sound(ent, chan, const sample[]) { return equal(sample, "items/", 6) ? FMRES_SUPERCEDE : FMRES_IGNORED; }

public task_pod_arm()
{
	if (!g_pod || g_state != ST_END) return;
	new w = g_seatPlayer[g_podSeat[0]];
	if (!is_user_alive(w)) { dbg("Podium: the winner isn't there, no Deagle."); return; }
	g_podArmed = true;
	pod_own_view(w, true);
	unfreeze(w);
	entity_set_origin(w, g_podSpot[0]);
	new Float:ang[3]; ang[1] = g_podYaw;
	entity_set_vector(w, EV_VEC_angles, ang); entity_set_vector(w, EV_VEC_v_angle, ang); entity_set_int(w, EV_INT_fixangle, 1);
	// no pickup icon, no pickup sound: they find it in their hand
	set_msg_block(get_user_msgid("WeapPickup"), BLOCK_ONCE); set_msg_block(get_user_msgid("AmmoPickup"), BLOCK_ONCE);
	g_podSndFwd = register_forward(FM_EmitSound, "fw_pod_sound");
	g_podDeagle = rg_give_item(w, "weapon_deagle");
	unregister_forward(FM_EmitSound, g_podSndFwd); g_podSndFwd = 0;
	if (is_valid_ent(g_podDeagle)) set_member(g_podDeagle, m_Weapon_iClip, 3);
	rg_set_user_bpammo(w, WEAPON_DEAGLE, 0);
	set_entvar(w, var_maxspeed, 1.0);
	dbg("Podium: %s has the Deagle.", g_seatName[g_podSeat[0]]);
	if (get_pcvar_num(c_laststand))
	{
		g_podStand = true;
		for (new k = 1; k < SEATS; k++)
		{
			new id = g_seatPlayer[g_podSeat[k]];
			if (!is_user_alive(id)) continue;
			pod_own_view(id, true);
			unfreeze(id);
			entity_set_origin(id, g_podSpot[k]);
			rg_give_item(id, "weapon_knife");
		}
		set_task(POD_STAND, "task_pod_stand_over", TASK_POD + 1);
	}
}

public task_pod_stand_over()
{
	g_podStand = false;
	if (!g_pod) return;
	for (new k = 1; k < SEATS; k++)
	{
		new id = g_seatPlayer[g_podSeat[k]];
		if (!is_user_connected(id) || !g_ownView[id]) continue;
		pod_own_view(id, false);
		if (is_user_alive(id)) pod_place(k);
	}
}

// the winner stays put while holding the Deagle: they can turn and shoot, not walk or jump off
pod_cmd(id, uc)
{
	if (!g_podArmed || id != g_seatPlayer[g_podSeat[0]] || !is_user_alive(id)) return;
	set_uc(uc, UC_ForwardMove, 0.0); set_uc(uc, UC_SideMove, 0.0); set_uc(uc, UC_UpMove, 0.0);
	set_uc(uc, UC_Buttons, get_uc(uc, UC_Buttons) & ~(IN_JUMP | IN_DUCK | IN_FORWARD | IN_BACK | IN_MOVELEFT | IN_MOVERIGHT));
}

public task_pod_done()
{
	new JSON:o = json_init_object();
	new clip = is_valid_ent(g_podDeagle) ? get_member(g_podDeagle, m_Weapon_iClip) : 3;
	json_object_set_bool(o, "armed", g_podArmed); jnum(o, "shots", g_podArmed ? 3 - clip : 0); jnum(o, "kills", g_podKills);
	json_object_set_bool(o, "winner_bot", g_seatBot[g_podSeat[0]]);
	csp_event("podium", o);
	dbg("Podium over: %d shots, %d kills.", g_podArmed ? 3 - clip : 0, g_podKills);
	flow_reset();
}

// Gone with the match (match_abort, after the state is idle so the respawns below are plain spawns)
pod_clear()
{
	if (!g_pod) return;
	g_pod = false; g_podArmed = false; g_podStand = false;
	remove_task(TASK_POD); remove_task(TASK_POD + 1);
	if (g_podFwd) { unregister_forward(FM_AddToFullPack, g_podFwd, 1); g_podFwd = 0; }
	for (new i = 0; i < g_podEntN; i++) if (is_valid_ent(g_podEnt[i])) remove_entity(g_podEnt[i]);
	g_podEntN = 0;
	for (new id = 1; id <= MaxClients; id++)
	{
		g_ownView[id] = false;
		if (!is_user_connected(id) || seat_of(id) < 0) continue;
		if (is_user_alive(id)) rg_remove_all_items(id);
		else
		{
			new TeamName:tm = get_member(id, m_iTeam);
			if (tm == TEAM_TERRORIST || tm == TEAM_CT) rg_round_respawn(id);
		}
	}
}

public flow_reset()
{
	// lobby servers play one match: the page takes everyone back to the lobby for the rematch (boot.js)
	if (get_pcvar_num(c_onematch)) { g_matchOver = true; client_cmd(0, "echo CSP_BACK_TO_LOBBY"); }
	match_abort();
	if (g_matchOver) for (new id = 1; id <= MaxClients; id++) if (is_user_connected(id) && !is_user_bot(id)) center_print(id, "Match over. Back to the lobby...");
}

// ================================================================ own-map minigames ==
// The board map hands off to a CS Party map (csp_surf, csp_bhop, csp_climb, csp_maze) for a race and gets the
// result back. Everything about the match is written to data/cs_party_state.json, which
// survives the map change. phase 1 = race pending on the minigame map, 2 = result pending on the board.

new Float:g_zStart[2][3], Float:g_zFinish[2][3], bool:g_zonesOk, bool:g_raceOver;

// in a directory of its own: lobby servers run with a read-only root and a tmpfs mounted here (web/pool-agent.js)
state_path(out[], len) { new d[96]; get_datadir(d, charsmax(d)); formatex(out, len, "%s/csp_state", d); if (!dir_exists(out)) mkdir(out); formatex(out, len, "%s/csp_state/cs_party_state.json", d); }
delete_state() { new p[128]; state_path(p, charsmax(p)); if (file_exists(p)) delete_file(p); }

// game.cfg also sets bot_join_after_player 1, and with it the bot quota drops to zero whenever no human is on a team
// (also after amxx.cfg) adminhelp's "Type 'amx_help'..." on every join landed in the browser's chat area
public task_no_rotation()
{
	set_cvar_num("mp_timelimit", 0); set_cvar_num("mp_maxrounds", 0); set_cvar_num("mp_winlimit", 0); set_cvar_num("bot_join_after_player", 0);
	if (cvar_exists("amx_help_display_msg")) set_cvar_num("amx_help_display_msg", 0);
}

public plugin_cfg()
{
	get_mapname(g_boardMap, charsmax(g_boardMap));
	{ new JSON:o = json_init_object(); json_object_set_string(o, "map", g_boardMap); csp_event("server_ready", o); }
	scan_pools();
	set_task(2.0, "task_no_rotation");   // after game.cfg, which ReGameDLL runs late and sets mp_timelimit 20
	set_cvar_num("pausable", 0);   // any client's "pause" (a controller's Back button is bound to it) would freeze the party
	new p[128]; state_path(p, charsmax(p));
	if (!file_exists(p)) return;
	new phase = load_state();
	new map[32]; get_mapname(map, charsmax(map));
	// a state file from before race pools has no raceMap: then every own map was a csp_ one
	new bool:onMinigameMap = g_nodeCount == 0 && (g_raceMap[0] ? (equali(map, g_raceMap) != 0) : (equal(map, "csp_", 4) != 0));
	if (phase == 1 && onMinigameMap) { start_remote_wait(); return; }
	if (phase == 2 && !onMinigameMap) { start_resume(); return; }
	dbg("Stale state file (phase %d on %s); discarding.", phase, map);
	delete_state();
}

// ---------------------------------------------------------------- save / load --
jnum(JSON:o, const k[], v) { json_object_set_number(o, k, v); }

save_state(phase)
{
	new JSON:o = json_init_object();
	jnum(o, "phase", phase);
	json_object_set_string(o, "board", g_boardMap);
	json_object_set_string(o, "hostageArea", g_nodeArea[g_hostage]);   // for the table on minigame maps, which have no board nodes
	jnum(o, "turn", g_turn); jnum(o, "maxTurns", g_maxTurns); jnum(o, "cur", g_cur); jnum(o, "hostage", g_hostage);
	jnum(o, "cont", g_cont); jnum(o, "mg", g_mg); jnum(o, "mgFmt", g_mgFmt); jnum(o, "wager", g_mgWager); jnum(o, "duelA", g_duelA);
	jnum(o, "awardN", g_awardN); for (new k = 0; k < 3; k++) { new key[8]; formatex(key, charsmax(key), "aw%d", k); jnum(o, key, g_awardCat[k]); }
	new JSON:seats = json_init_array();
	for (new s = 0; s < SEATS; s++)
	{
		new JSON:q = json_init_object();
		json_object_set_string(q, "name", g_seatName[s]); json_object_set_bool(q, "bot", g_seatBot[s]); json_object_set_string(q, "owner", g_seatOwner[s]); json_object_set_string(q, "pid", g_seatPid[s]);
		jnum(q, "skin", g_seatSkin[s]); jnum(q, "money", g_money[s]); jnum(q, "stars", g_stars[s]); jnum(q, "streak", g_streak[s]);
		jnum(q, "mgWins", g_mgWins[s]); jnum(q, "reds", g_reds[s]); jnum(q, "maxMoney", g_maxMoney[s]); jnum(q, "pos", g_pos[s]);
		jnum(q, "lastColor", g_lastColor[s]); jnum(q, "flashed", g_flashed[s]); json_object_set_bool(q, "smoke", g_smoke[s]);
		jnum(q, "extra", g_extraCrates[s]); jnum(q, "rigged", g_rigged[s]);
		jnum(q, "gPrim", g_gPrim[s]); jnum(q, "gSec", g_gSec[s]); jnum(q, "gArmor", g_gArmor[s]); jnum(q, "gFlash", g_gFlash[s]);
		jnum(q, "gHE", g_gHE[s]); jnum(q, "gSmoke", g_gSmoke[s]); json_object_set_bool(q, "gKit", g_gKit[s]);
		jnum(q, "mgSide", g_mgSide[s]); json_object_set_bool(q, "mgIn", g_mgIn[s]);
		// a human seat whose owner isn't here as the map changes (dropped earlier, a stand-in has it): after the
		// map change, don't hold the whole party up waiting for them to load
		new sp = g_seatPlayer[s];
		json_object_set_bool(q, "away", !g_seatBot[s] && (!sp || !is_user_connected(sp) || bool:is_user_bot(sp)));
		jnum(q, "spent", g_spent[s]); jnum(q, "moved", g_moved[s]); jnum(q, "c4Take", g_c4Take[s]);
		new JSON:it = json_init_array(); for (new k = 0; k < g_itemN[s]; k++) json_array_append_number(it, g_items[s][k]);
		json_object_set_value(q, "items", it); json_free(it);
		json_array_append_value(seats, q); json_free(q);
	}
	json_object_set_value(o, "seats", seats); json_free(seats);
	// every slot, not g_nodeCount: that's 0 on a minigame map, and the phase 2 save would drop every C4 on the board
	new JSON:tr = json_init_array(); for (new i = 0; i < MAX_NODES; i++) json_array_append_number(tr, g_traps[i]);
	json_object_set_value(o, "traps", tr); json_free(tr);
	// the server's own cvars from before the match, so the end of a match on any map puts them back
	if (g_cvarsSaved)
	{
		new JSON:cv = json_init_array(); for (new i = 0; i < sizeof SAVE_CVARS; i++) json_array_append_string(cv, g_saved[i]);
		json_object_set_value(o, "cvars", cv); json_free(cv);
	}
	new JSON:w = json_init_array(); for (new k = 0; k < g_mgWinnerN; k++) json_array_append_number(w, g_mgWinners[k]);
	json_object_set_value(o, "winners", w); json_free(w);
	jnum(o, "mgLast", g_mgLast); jnum(o, "matchBegan", g_matchBegan); jnum(o, "mgBegan", g_mgBegan);
	json_object_set_string(o, "raceMap", g_raceMap); json_object_set_string(o, "mapsUsed", g_mapsUsed);
	new JSON:pl = json_init_array(); for (new m = 0; m < MG_COUNT; m++) json_array_append_number(pl, g_mgPlayed[m]);
	json_object_set_value(o, "mgPlayed", pl); json_free(pl);
	new p[128]; state_path(p, charsmax(p));
	json_serial_to_file(o, p, true);
	json_free(o);
}

load_state()
{
	new p[128]; state_path(p, charsmax(p));
	new JSON:o = json_parse(p, true);
	if (o == Invalid_JSON) return 0;
	new phase = json_object_get_number(o, "phase");
	json_object_get_string(o, "board", g_boardMap, charsmax(g_boardMap));
	g_turn = json_object_get_number(o, "turn"); g_maxTurns = json_object_get_number(o, "maxTurns"); g_cur = json_object_get_number(o, "cur");
	g_hostage = json_object_get_number(o, "hostage");
	if (json_object_has_value(o, "hostageArea") && !g_nodeArea[g_hostage][0]) json_object_get_string(o, "hostageArea", g_nodeArea[g_hostage], charsmax(g_nodeArea[]));
	g_cont = json_object_get_number(o, "cont"); g_mg = json_object_get_number(o, "mg");
	g_mgFmt = json_object_get_number(o, "mgFmt"); g_mgWager = json_object_get_number(o, "wager"); g_duelA = json_object_get_number(o, "duelA");
	g_awardN = json_object_get_number(o, "awardN");
	for (new k = 0; k < 3; k++) { new key[8]; formatex(key, charsmax(key), "aw%d", k); g_awardCat[k] = json_object_get_number(o, key); }
	new JSON:seats = json_object_get_value(o, "seats");
	for (new s = 0; s < SEATS && s < json_array_get_count(seats); s++)
	{
		new JSON:q = json_array_get_value(seats, s);
		json_object_get_string(q, "name", g_seatName[s], charsmax(g_seatName[])); g_seatBot[s] = json_object_get_bool(q, "bot");
		g_seatOwner[s][0] = 0; if (json_object_has_value(q, "owner")) json_object_get_string(q, "owner", g_seatOwner[s], charsmax(g_seatOwner[]));
		if (g_seatOwner[s][0]) copy(g_seatName[s], charsmax(g_seatName[]), g_seatOwner[s]);
		g_seatPid[s][0] = 0; if (json_object_has_value(q, "pid")) json_object_get_string(q, "pid", g_seatPid[s], charsmax(g_seatPid[]));
		g_seatSkin[s] = json_object_get_number(q, "skin"); g_money[s] = json_object_get_number(q, "money"); g_stars[s] = json_object_get_number(q, "stars");
		g_streak[s] = json_object_get_number(q, "streak"); g_mgWins[s] = json_object_get_number(q, "mgWins"); g_reds[s] = json_object_get_number(q, "reds");
		g_maxMoney[s] = json_object_get_number(q, "maxMoney"); g_pos[s] = json_object_get_number(q, "pos"); g_lastColor[s] = json_object_get_number(q, "lastColor");
		g_flashed[s] = json_object_get_number(q, "flashed"); g_smoke[s] = json_object_get_bool(q, "smoke");
		g_extraCrates[s] = json_object_get_number(q, "extra"); g_rigged[s] = json_object_get_number(q, "rigged");
		g_gPrim[s] = json_object_get_number(q, "gPrim"); g_gSec[s] = json_object_get_number(q, "gSec"); g_gArmor[s] = json_object_get_number(q, "gArmor");
		g_gFlash[s] = json_object_get_number(q, "gFlash"); g_gHE[s] = json_object_get_number(q, "gHE"); g_gSmoke[s] = json_object_get_number(q, "gSmoke");
		g_gKit[s] = json_object_get_bool(q, "gKit"); g_mgSide[s] = json_object_get_number(q, "mgSide"); g_mgIn[s] = json_object_get_bool(q, "mgIn");
		g_seatAway[s] = json_object_has_value(q, "away") && json_object_get_bool(q, "away");
		g_spent[s] = json_object_get_number(q, "spent"); g_moved[s] = json_object_get_number(q, "moved"); g_c4Take[s] = json_object_get_number(q, "c4Take");
		new JSON:it = json_object_get_value(q, "items");
		g_itemN[s] = min(INV_MAX, json_array_get_count(it));
		for (new k = 0; k < g_itemN[s]; k++) g_items[s][k] = json_array_get_number(it, k);
		json_free(it); json_free(q);
		g_seatPlayer[s] = 0;
	}
	json_free(seats);
	new JSON:tr = json_object_get_value(o, "traps");
	for (new i = 0; i < MAX_NODES; i++) g_traps[i] = (i < json_array_get_count(tr)) ? json_array_get_number(tr, i) : -1;
	json_free(tr);
	g_cvarsSaved = false;
	if (json_object_has_value(o, "cvars"))
	{
		new JSON:cv = json_object_get_value(o, "cvars");
		if (json_array_get_count(cv) == sizeof SAVE_CVARS)
		{
			for (new i = 0; i < sizeof SAVE_CVARS; i++) json_array_get_string(cv, i, g_saved[i], charsmax(g_saved[]));
			g_cvarsSaved = true;
		}
		json_free(cv);
	}
	new JSON:w = json_object_get_value(o, "winners");
	g_mgWinnerN = min(SEATS, json_array_get_count(w));
	for (new k = 0; k < g_mgWinnerN; k++) g_mgWinners[k] = json_array_get_number(w, k);
	json_free(w);
	g_mgLast = json_object_has_value(o, "mgLast") ? json_object_get_number(o, "mgLast") : -1;
	g_matchBegan = json_object_has_value(o, "matchBegan") ? json_object_get_number(o, "matchBegan") : 0;
	g_mgBegan = json_object_has_value(o, "mgBegan") ? json_object_get_number(o, "mgBegan") : 0;
	g_raceMap[0] = 0; g_mapsUsed[0] = 0;
	if (json_object_has_value(o, "raceMap")) json_object_get_string(o, "raceMap", g_raceMap, charsmax(g_raceMap));
	if (json_object_has_value(o, "mapsUsed")) json_object_get_string(o, "mapsUsed", g_mapsUsed, charsmax(g_mapsUsed));
	if (json_object_has_value(o, "mgPlayed"))
	{
		new JSON:pl = json_object_get_value(o, "mgPlayed");
		for (new m = 0; m < MG_COUNT; m++) g_mgPlayed[m] = m < json_array_get_count(pl) ? json_array_get_number(pl, m) : 0;
		json_free(pl);
	}
	json_free(o);
	return phase;
}

// another empty seat's bot would wear this name
bool:name_wanted(const name[], except)
{
	for (new k = 0; k < SEATS; k++)
	{
		if (k == except || (g_seatPlayer[k] && is_user_connected(g_seatPlayer[k]))) continue;
		new nm[32]; stand_in_name(k, nm, charsmax(nm));
		if (equal(nm, name)) return true;
	}
	return false;
}

// after a map change: humans by name (and put back on a team), bots fill the remaining seats
bool:rebind_seats()
{
	new bool:all = true;
	for (new s = 0; s < SEATS; s++)
	{
		if (g_seatPlayer[s] && is_user_connected(g_seatPlayer[s])) continue;
		g_seatPlayer[s] = 0;
		if (!g_seatBot[s])
		{
			new back = seat_owner_back(s);
			if (back)
			{
				g_seatPlayer[s] = back;
				new TeamName:tm = get_member(back, m_iTeam);
				if (tm != TEAM_TERRORIST && tm != TEAM_CT) seat_join(back, s);
			}
			// still loading the map. Not for an owner who was already gone when the map changed: a stand-in
			// takes the seat now (they reclaim it when they're back) instead of the board stalling 45 s.
			if (!g_seatPlayer[s] && !g_seatAway[s] && get_gametime() - g_waitStart < 45.0) { all = false; continue; }
		}
		if (!g_seatPlayer[s])
		{
			// the bot plays as the seat's character; rename it so the scoreboard doesn't reshuffle every map change.
			// A human's seat gets "Name (bot)", never the bare name: that would make the owner "(1)Name" on return.
			// A fresh bot may already wear that name (zBot profiles include Dan, Rick...): it gets the seat first. Renaming
			// it away doesn't free the name in time for another bot, which would come out as "(1)Dan".
			new nm[32]; stand_in_name(s, nm, charsmax(nm));
			for (new pass = 0; pass < 3 && !g_seatPlayer[s]; pass++) for (new id = 1; id <= MaxClients; id++)
			{
				if (!is_user_connected(id) || !is_user_bot(id) || seat_of(id) >= 0) continue;
				new TeamName:tm = get_member(id, m_iTeam);
				if (tm != TEAM_TERRORIST && tm != TEAM_CT) continue;
				new cur[32]; get_user_name(id, cur, charsmax(cur));
				if (pass == 0 && !equal(cur, nm)) continue;
				if (pass == 1 && name_wanted(cur, s)) continue;   // leave it for the empty seat of that name
				g_seatPlayer[s] = id;
				if (pass) set_user_info(id, "name", nm);
				break;
			}
		}
		if (!g_seatPlayer[s]) all = false;
	}
	return all;
}

// ---------------------------------------------------------------- hand-off --
go_remote()
{
	g_mgWinnerN = 0;
	save_state(1);
	banner("%s", MG_NAME[g_mg]);
	subline("Loading %s...", g_raceMap);
	announce("%s is on its own map (%s). Back on the board after the %s.", MG_NAME[g_mg], g_raceMap, mg_fight(g_mg) ? "fight" : "race");
	if (MG_TUT[g_mg][0]) client_cmd(0, "echo CSP_HOWTO_%d", g_mg);   // the browser page shows the card over the loading screen
	client_cmd(0, "echo CSP_MAP_%s", g_raceMap);   // again: anyone who joined since the intro fetches its map pack too
	set_task(MG_TUT[g_mg][0] ? 6.0 : 3.0, "task_changelevel_remote", TASK_FLOW);
}
public task_changelevel_remote() { server_cmd("changelevel %s", g_raceMap); }

// ---------------------------------------------------------------- race map pools --
// Which race a minigame map belongs to: its .ini's "pool" line, else its name. -1 = none.
pool_mode_of(const name[], const pool[])
{
	if (pool[0])
	{
		if (equali(pool, "surf")) return MG_SURF;
		if (equali(pool, "bhop")) return MG_BHOP;
		if (equali(pool, "climb") || equali(pool, "kz")) return MG_CLIMB;
		if (equali(pool, "maze")) return MG_MAZE;
		return -1;   // "pool none" keeps a map out of every pool
	}
	if (equali(name, "surf_", 5) || equali(name, "csp_surf", 8)) return MG_SURF;
	if (equali(name, "bhop_", 5) || equali(name, "csp_bhop", 8)) return MG_BHOP;
	if (equali(name, "kz_", 3) || equali(name, "bkz_", 4) || equali(name, "climb_", 6) || equali(name, "csp_climb", 9)) return MG_CLIMB;
	if (equali(name, "maze_", 5) || equali(name, "csp_maze", 8)) return MG_MAZE;
	return -1;
}

zone_ini_path(const map[], path[], len)
{
	new cfg[96]; get_configsdir(cfg, charsmax(cfg));
	formatex(path, len, "%s/cs_party/minigames/%s.ini", cfg, map);
}

// The .ini's "pool" line, and whether it has a way to finish (a finish box, or kreedz stop buttons).
bool:zone_ini_peek(const map[], pool[], plen)
{
	new path[192]; zone_ini_path(map, path, charsmax(path));
	pool[0] = 0;
	new f = fopen(path, "rt"); if (!f) return false;
	new line[160], key[16], val[32], bool:fin = false;
	while (!feof(f))
	{
		fgets(f, line, charsmax(line)); trim(line);
		if (!line[0] || line[0] == ';') continue;
		parse(line, key, charsmax(key), val, charsmax(val));
		if (equal(key, "pool")) copy(pool, plen, val);
		else if (equal(key, "finish") || (equal(key, "buttons") && str_to_num(val) != 0)) fin = true;
	}
	fclose(f);
	return fin;
}

// Can the server load this map without dying? HLDS quits on the spot ("Host_Error") when a WAD in the
// worldspawn "wad" key is missing, and third-party maps name WADs from their author's disk. Also checks the
// BSP version (30 = Half-Life; Quake and Source maps crash) and that the zone .ini has a finish.
bool:race_map_ok(const map[], why[], len)
{
	new bsp[64], pool[16]; formatex(bsp, charsmax(bsp), "maps/%s.bsp", map);
	if (!zone_ini_peek(map, pool, charsmax(pool))) { copy(why, len, "no zone .ini with a finish or buttons"); return false; }
	new f = fopen(bsp, "rb");
	if (!f) { copy(why, len, "no .bsp"); return false; }
	new hdr[3]; fread_blocks(f, hdr, 3, BLOCK_INT);   // version, entity lump offset, entity lump length
	if (hdr[0] != 30) { fclose(f); formatex(why, len, "BSP version %d, not 30", hdr[0]); return false; }
	static ent[3072];   // worldspawn is the first entity; its keys fit in this
	fseek(f, hdr[1], SEEK_SET);
	new n = fread_blocks(f, ent, min(hdr[2], charsmax(ent)), BLOCK_CHAR);
	fclose(f);
	ent[max(0, n)] = 0;
	new close = contain(ent, "}"); if (close > 0) ent[close] = 0;
	new at = contain(ent, "^"wad^""); if (at < 0) return true;   // every texture inside the BSP
	new q1 = contain(ent[at + 5], "^""); if (q1 < 0) return true;
	new p = at + 5 + q1 + 1, wad[64], wn = 0;
	for (;; p++)
	{
		new c = ent[p];
		if (c == ';' || c == '^"' || !c)
		{
			wad[wn] = 0; trim(wad);
			if (wad[0] && !file_exists(wad, true)) { formatex(why, len, "missing WAD %s", wad); return false; }
			wn = 0;
			if (c != ';') break;
		}
		else if (c == '\' || c == '/') wn = 0;   // keep the file name only: the key holds the mapper's full path
		else if (wn < charsmax(wad)) wad[wn++] = c;
	}
	return true;
}

scan_pools()
{
	g_poolN = 0;
	new cfg[96], dir[128], file[64]; get_configsdir(cfg, charsmax(cfg));
	formatex(dir, charsmax(dir), "%s/cs_party/minigames", cfg);
	new h = open_dir(dir, file, charsmax(file)); if (!h) return;
	do {
		new len = strlen(file);
		if (len < 5 || len > 35 || !equali(file[len - 4], ".ini")) continue;
		file[len - 4] = 0;
		new pool[16], why[64]; zone_ini_peek(file, pool, charsmax(pool));
		new mg = pool_mode_of(file, pool); if (mg < 0) continue;
		if (g_poolN >= POOL_MAX) { log_amx("Race pools: more than %d maps, %s left out.", POOL_MAX, file); continue; }
		if (!race_map_ok(file, why, charsmax(why))) { log_amx("Race pools: %s left out (%s).", file, why); continue; }
		if (!race_map_nav(file)) { log_amx("Race pools: %s left out (no maps/%s.nav: bots can't join the map without one).", file, file); continue; }
		copy(g_poolMap[g_poolN], 31, file); g_poolMg[g_poolN++] = mg;
	} while (next_file(h, file, charsmax(file)));
	close_dir(h);
}

list_pools()
{
	for (new m = 0; m < MG_COUNT; m++)
	{
		if (!MG_MAP[m][0] || mg_fight(m)) continue;
		new line[400], len = formatex(line, charsmax(line), "[CSP] pool %d %s:", m, MG_NAME[m]), n = 0;
		for (new i = 0; i < g_poolN; i++) if (g_poolMg[i] == m) { len += formatex(line[len], charsmax(line) - len, " %s", g_poolMap[i]); n++; }
		server_print("%s%s", line, n ? "" : " (empty: plays its default map if that loads)");
	}
	server_print("[CSP] played this match: %s", g_mapsUsed[0] ? g_mapsUsed : "-");
}

// zBots won't join a map that has no nav mesh (and the race then waits for their seats, and they never finish)
bool:race_map_nav(const map[]) { new nav[64]; formatex(nav, charsmax(nav), "maps/%s.nav", map); return bool:file_exists(nav); }

bool:mg_has_map(m)
{
	for (new i = 0; i < g_poolN; i++) if (g_poolMg[i] == m) return true;
	new bsp[64]; formatex(bsp, charsmax(bsp), "maps/%s.bsp", MG_MAP[m]);
	return bool:file_exists(bsp);
}

bool:map_used(const map[]) { new k[40]; formatex(k, charsmax(k), "|%s|", map); return containi(g_mapsUsed, k) >= 0; }

// A random map from the minigame's pool that this match hasn't played yet (any of them once all have been).
// Tells browser clients at once, so they fetch its map pack during the intro (boot.js, CSP_MAP_).
choose_race_map(mg)
{
	new cand[POOL_MAX], n = 0, fresh = 0;
	for (new pass = 0; pass < 2 && !n; pass++)
		for (new i = 0; i < g_poolN; i++)
			if (g_poolMg[i] == mg && (pass || !map_used(g_poolMap[i]))) cand[n++] = i;
	for (new i = 0; i < g_poolN; i++) if (g_poolMg[i] == mg && !map_used(g_poolMap[i])) fresh++;
	set_race_map(n ? g_poolMap[cand[random(n)]] : MG_MAP[mg]);
	dbg("%s plays on %s (drawn from %d; %d unplayed).", MG_NAME[mg], g_raceMap, n, fresh);
}

set_race_map(const map[])
{
	copy(g_raceMap, charsmax(g_raceMap), map);
	if (!map_used(map) && strlen(g_mapsUsed) + strlen(map) + 2 < charsmax(g_mapsUsed))
		format(g_mapsUsed, charsmax(g_mapsUsed), "%s|%s|", g_mapsUsed, map);
	client_cmd(0, "echo CSP_MAP_%s", map);
}

// ---------------------------------------------------------------- zones --
// configs/cs_party/minigames/<map>.ini, one entry per line:
//   start  x1 y1 z1  x2 y2 z2   the start box; racers line up across it facing +x (when there are no spawn lines)
//   finish x1 y1 z1  x2 y2 z2   reach it to finish
//   checkpoint ...              for the map's own respawn triggers; the plugin doesn't use them
//   spawn  x y z yaw            a start spot (one per racer is best); overrides the start-box row
//   buttons 1                   kreedz: pressing the map's stop-timer button finishes (counter_off, ...)
//   progress x|-x|y|-y|z|-z|dist   who got furthest when time runs out (default: x on csp_ maps, else dist to the finish)
//   pool surf|bhop|climb|maze|none   which race's pool the map is in (default: by its name)
//   time <seconds>              the race's time limit (default 120)
//   bottime <lo> <hi>           the window bots finish in, seconds (default: the race's MG_BOT_TIME)
// No start box and no spawn lines: racers start on the map's own spawn points.
#define ZSPAWN_MAX 8
new Float:g_zSpawn[ZSPAWN_MAX][4], g_zSpawnN, bool:g_zStartOk, bool:g_zFinishOk, Float:g_zGoal[3], g_zProg;
new Float:g_zTime = 120.0, Float:g_zBotLo, Float:g_zBotHi;
new bool:g_zButtons, g_btnStops, bool:g_btnHit[SEATS];
new const KZ_STOP[][] = { "counter_off", "clockstopbutton", "clockstop", "but_stop", "counter_stop_button", "multi_stop", "stop_counter", "m_counter_end_emi" };

bool:kz_stop_target(ent)
{
	new t[32]; entity_get_string(ent, EV_SZ_target, t, charsmax(t));
	for (new i = 0; i < sizeof KZ_STOP; i++) if (equali(t, KZ_STOP[i])) return true;
	return false;
}

load_zones()
{
	new map[32], path[192]; get_mapname(map, charsmax(map)); zone_ini_path(map, path, charsmax(path));
	g_zonesOk = false; g_zStartOk = false; g_zFinishOk = false; g_zSpawnN = 0; g_zButtons = false; g_btnStops = 0; g_zTime = 120.0; g_zBotLo = 0.0; g_zBotHi = 0.0;
	g_zProg = equal(map, "csp_", 4) ? 1 : 0;   // 0 dist, +-1/2/3 = axis x/y/z
	new f = fopen(path, "rt"); if (!f) { log_amx("No zones for %s (%s).", map, path); return; }
	new line[160], key[16], v[6][16];
	while (!feof(f))
	{
		fgets(f, line, charsmax(line)); trim(line);
		if (!line[0] || line[0] == ';') continue;
		parse(line, key, charsmax(key), v[0], 15, v[1], 15, v[2], 15, v[3], 15, v[4], 15, v[5], 15);
		new Float:lo[3], Float:hi[3];
		for (new k = 0; k < 3; k++) { lo[k] = str_to_float(v[k]); hi[k] = str_to_float(v[k + 3]); }
		if (equal(key, "start")) { g_zStart[0] = lo; g_zStart[1] = hi; g_zStartOk = true; }
		else if (equal(key, "finish")) { g_zFinish[0] = lo; g_zFinish[1] = hi; g_zFinishOk = true; }
		else if (equal(key, "spawn") && g_zSpawnN < ZSPAWN_MAX) { for (new k = 0; k < 4; k++) g_zSpawn[g_zSpawnN][k] = str_to_float(v[k]); g_zSpawnN++; }
		else if (equal(key, "buttons")) g_zButtons = str_to_num(v[0]) != 0;
		else if (equal(key, "time")) { new Float:t = str_to_float(v[0]); if (t >= 30.0) g_zTime = floatmin(t, 1800.0); }
		else if (equal(key, "bottime")) { new Float:a = str_to_float(v[0]), Float:b = str_to_float(v[1]); if (a > 0.0 && b >= a) { g_zBotLo = a; g_zBotHi = b; } }
		else if (equal(key, "progress"))
		{
			new sgn = v[0][0] == '-' ? -1 : 1, c = v[0][sgn < 0 ? 1 : 0];
			g_zProg = c == 'x' ? sgn : c == 'y' ? 2 * sgn : c == 'z' ? 3 * sgn : 0;
		}
	}
	fclose(f);
	if (g_zFinishOk) for (new k = 0; k < 3; k++) g_zGoal[k] = (g_zFinish[0][k] + g_zFinish[1][k]) / 2.0;
	if (g_zButtons)
	{
		new ent = -1;
		while ((ent = find_ent_by_class(ent, "func_button")) > 0)
		{
			if (!kz_stop_target(ent)) continue;
			if (!g_btnStops++ && !g_zFinishOk)
			{
				new Float:mn[3], Float:mx[3]; entity_get_vector(ent, EV_VEC_absmin, mn); entity_get_vector(ent, EV_VEC_absmax, mx);
				for (new k = 0; k < 3; k++) g_zGoal[k] = (mn[k] + mx[k]) / 2.0;
			}
		}
		if (!g_btnStops) log_amx("%s: buttons 1, but no kreedz stop button found.", map);
	}
	g_zonesOk = g_zFinishOk || g_btnStops > 0;
	dbg("Zones for %s: start %d finish %d spawns %d stop buttons %d progress %d.", map, g_zStartOk, g_zFinishOk, g_zSpawnN, g_btnStops, g_zProg);
}

// kreedz maps stop their timer with a button: on a "buttons 1" map, pressing it is the finish
public ham_button_use(ent, caller, activator)
{
	if (g_state != ST_REMOTE_RACE || !g_zButtons || activator < 1 || activator > MaxClients || !kz_stop_target(ent)) return HAM_IGNORED;
	new s = seat_of(activator);
	if (s >= 0 && g_mgIn[s]) g_btnHit[s] = true;
	return HAM_IGNORED;
}

// how far along the course: what "got the furthest" compares when time runs out
Float:race_progress(const Float:o[3])
{
	if (!g_zProg) return -get_distance_f(o, g_zGoal);
	new ax = abs(g_zProg) - 1;
	return g_zProg > 0 ? o[ax] : -o[ax];
}

bool:in_box(const Float:o[3], const Float:b[2][3]) { return o[0] >= b[0][0] && o[0] <= b[1][0] && o[1] >= b[0][1] && o[1] <= b[1][1] && o[2] >= b[0][2] - 40.0 && o[2] <= b[1][2] + 40.0; }

race_place(s)
{
	new id = g_seatPlayer[s]; if (!is_user_alive(id)) return;
	new slot = 0; for (new k = 0; k < s; k++) if (g_mgIn[k]) slot++;
	// racers stay solid: SOLID_NOT players never touch triggers, and the course teleports are triggers.
	// bots finish on a clock and never use the course, so they can't block anyone
	entity_set_int(id, EV_INT_solid, is_user_bot(id) ? SOLID_NOT : SOLID_SLIDEBOX);
	if (!g_zSpawnN && !g_zStartOk) return;   // the map's own spawn points are the start
	new Float:o[3], Float:ang[3];
	if (g_zSpawnN)
	{
		new k = slot % g_zSpawnN;
		for (new j = 0; j < 3; j++) o[j] = g_zSpawn[k][j];
		ang[1] = g_zSpawn[k][3];
	}
	else
	{
		// one row across the start, facing down the course (+x), 70 units apart (wider than a 32-unit hull)
		o[0] = g_zStart[0][0] + 60.0;
		o[1] = (g_zStart[0][1] + g_zStart[1][1]) / 2.0 - 105.0 + float(slot) * 70.0;
		o[2] = g_zStart[0][2] + 40.0;
		new map[32]; get_mapname(map, charsmax(map));
		if (equal(map, "csp_maze"))
		{
			// the lobby is a huge room whose only exit is a gap in its far corner: line up in front of it, facing it
			o[0] = g_zStart[1][0] - 70.0 - float(slot / 2) * 60.0;
			o[1] = g_zStart[0][1] + 50.0 + float(slot % 2) * 60.0;
		}
	}
	entity_set_origin(id, o);
	entity_set_vector(id, EV_VEC_velocity, Float:{0.0, 0.0, 0.0});
	entity_set_vector(id, EV_VEC_angles, ang); entity_set_vector(id, EV_VEC_v_angle, ang); entity_set_int(id, EV_INT_fixangle, 1);
}

// ---------------------------------------------------------------- race (on the minigame map) --
start_remote_wait()
{
	load_zones();
	g_state = ST_REMOTE_WAIT;
	apply_match_cvars();
	set_cvar_num("mp_round_infinite", 1); set_cvar_num("mp_freeforall", 1); set_cvar_num("bot_stop", 1);
	set_cvar_num("sv_gravity", 800);                            // whatever the last map left behind, races run at normal gravity
	set_cvar_num("sv_airaccelerate", 100);                      // surf and bhop need real air control
	set_cvar_num("sv_autobunnyhopping", (g_mg == MG_BHOP && get_pcvar_num(c_autobhop)) ? 1 : 0);
	set_cvar_num("mp_buytime", 0);
	g_waitStart = get_gametime();
	dbg("Remote minigame %s: waiting for players.", MG_NAME[g_mg]);
	set_task(1.0, "task_remote_wait", TASK_RACE, _, _, "b");
}

public task_remote_wait()
{
	new bool:all = rebind_seats();
	new Float:waited = get_gametime() - g_waitStart;
	if (!all && waited < 50.0) return;   // humans can take a while to load the map
	if (waited < 4.0) return;            // let bots finish joining
	remove_task(TASK_RACE);
	if (mg_fight(g_mg))
	{
		set_cvar_num("sv_airaccelerate", 10); set_cvar_num("sv_autobunnyhopping", 0);
		mg_rules();
		mg_fight_start();
		return;
	}
	for (new s = 0; s < SEATS; s++)
	{
		g_finished[s] = false; g_finishTime[s] = 0.0; g_btnHit[s] = false;
		g_botFinish[s] = g_zBotHi > 0.0 ? random_float(g_zBotLo, g_zBotHi) : random_float(MG_BOT_TIME[g_mg][0], MG_BOT_TIME[g_mg][1]);
		new id = g_seatPlayer[s];
		if (!is_user_connected(id)) continue;
		rg_set_user_team(id, (s % 2) ? TEAM_TERRORIST : TEAM_CT, MODEL_UNASSIGNED, true, false);
	}
	g_finishN = 0; g_mgWinnerN = 0;
	rg_restart_round();
	g_countdown = 4;
	set_task(1.0, "task_countdown", TASK_RACE, _, _, "a", 4);
}

public task_countdown()
{
	g_countdown--;
	if (g_countdown > 0)
	{
		banner("%s  |  %d", MG_NAME[g_mg], g_countdown);
		if (MG_TIP[g_mg][0]) subline("%s", MG_TIP[g_mg]);
		client_cmd(0, "play ^"buttons/blip1.wav^"");
		return;
	}
	banner("GO!");
	client_cmd(0, "play ^"radio/go.wav^"");
	g_state = ST_REMOTE_RACE;
	g_raceStart = get_gametime();
	card_phones();   // the race map is loaded now: the card again, over the countdown's end
	for (new s = 0; s < SEATS; s++) if (g_mgIn[s] && is_user_alive(g_seatPlayer[s])) unfreeze(g_seatPlayer[s]);
	set_task(0.1, "task_race", TASK_RACE + 1, _, _, "b");
}

// A human on a race map must be able to run: not frozen, not crawling at menu speed, not dead on the start line.
race_unstick(s, id, Float:t)
{
	static Float:lastFix[33];
	if (!is_user_alive(id))
	{
		if (t > 1.5 && get_gametime() - lastFix[id] > 2.0) { lastFix[id] = get_gametime(); dbg("%s is dead in the race: respawning.", g_seatName[s]); rg_round_respawn(id); }
		return;
	}
	if (g_navThawed[id] && !nav_open(id)) nav_end(id);
	if ((entity_get_int(id, EV_INT_flags) & FL_FROZEN) && !g_navMenu[id]) { unfreeze(id); dbg("%s was frozen in the race: released.", g_seatName[s]); }
	if (get_entvar(id, var_maxspeed) < 100.0 && !g_navMenu[id]) { rg_reset_maxspeed(id); dbg("%s was slowed in the race: restored.", g_seatName[s]); }
}

public task_race()
{
	new Float:t = get_gametime() - g_raceStart;
	static dbgOnce; if (get_pcvar_num(c_debug) > 1 && dbgOnce++ % 50 == 0)
	{
		new alive = 0; for (new s = 0; s < SEATS; s++) if (g_mgIn[s] && is_user_alive(g_seatPlayer[s])) alive++;
		dbg("race t=%.1f start=%.1f now=%.1f alive=%d zones=%d", t, g_raceStart, get_gametime(), alive, g_zonesOk);
	}
	for (new s = 0; s < SEATS; s++)
	{
		if (!g_mgIn[s] || g_finished[s]) continue;
		new id = g_seatPlayer[s];
		new bool:done = false;
		if (is_user_connected(id) && !is_user_bot(id)) race_unstick(s, id, t);
		if (is_user_alive(id))
		{
			new Float:o[3]; entity_get_vector(id, EV_VEC_origin, o);
			if ((g_zFinishOk && in_box(o, g_zFinish)) || g_btnHit[s]) done = true;
			if (is_user_bot(id) && t >= g_botFinish[s] && g_zonesOk)
			{
				// to the finish box for anyone watching; a stop button sits in a wall, so stay put there
				if (g_zFinishOk) { new Float:f[3]; f = g_zGoal; f[2] = g_zFinish[0][2] + 40.0; entity_set_origin(id, f); }
				done = true;
			}
		}
		if (!done) continue;
		g_finished[s] = true; g_finishTime[s] = t; g_finishN++;
		announce("%s finishes in %.1f s.", g_seatName[s], t);
		if (g_mgWinnerN == 0)
		{
			if (g_mgFmt == FMT_2V2) { for (new k = 0; k < SEATS; k++) if (g_mgIn[k] && g_mgSide[k] == g_mgSide[s]) g_mgWinners[g_mgWinnerN++] = k; }
			else g_mgWinners[g_mgWinnerN++] = s;
			banner("%s wins the %s!", g_seatName[s], MG_NAME[g_mg]);
			set_task(5.0, "task_race_over", TASK_RACE + 2);
		}
	}
	// HUD: race clock (top centre on PCs, under the spectator bar when watching; phones have their Menu and
	// Fullscreen buttons up there, and the race table already counts the seconds)
	for (new id = 1; id <= MaxClients; id++)
	{
		if (!is_user_connected(id) || is_user_bot(id) || is_touch(id)) continue;
		set_hudmessage(242, 163, 58, -1.0, hud_spec(id) ? 0.22 : 0.08, 0, 0.0, 0.2, 0.0, 0.0, CH_SUB);
		show_hudmessage(id, "%s  %.1f", MG_NAME[g_mg], t);
	}
	static Float:rebindAt;
	if (get_gametime() - rebindAt >= 1.0 || get_gametime() < rebindAt) { rebindAt = get_gametime(); race_rebind(); }
	if (t > g_zTime && g_mgWinnerN == 0 && !g_raceOver)
	{
		g_raceOver = true;   // with nobody left to win it, this ran (and queued a changelevel) every tick
		// nobody made it: furthest along the course wins (race_progress)
		new best = -1, Float:bx = -999999.0;
		for (new s = 0; s < SEATS; s++) if (g_mgIn[s] && is_user_alive(g_seatPlayer[s])) { new Float:o[3]; entity_get_vector(g_seatPlayer[s], EV_VEC_origin, o); new Float:pr = race_progress(o); if (pr > bx) { bx = pr; best = s; } }
		if (best >= 0) g_mgWinners[g_mgWinnerN++] = best;
		banner("Time! %s got the furthest.", best >= 0 ? g_seatName[best] : "Nobody");
		set_task(4.0, "task_race_over", TASK_RACE + 2);
	}
}

// A human leaving makes ReHLDS drop every bot too, and bot_quota re-adds them a second later. Mid-race those
// seats used to stay empty ("loading..." for the rest of the race, and the bot never finished): seat the new
// bots, and put any that should be racing back on the start line.
race_rebind()
{
	new old[SEATS];
	for (new s = 0; s < SEATS; s++) old[s] = (g_seatPlayer[s] && is_user_connected(g_seatPlayer[s])) ? g_seatPlayer[s] : 0;
	rebind_seats();
	for (new s = 0; s < SEATS; s++)
	{
		new id = g_seatPlayer[s];
		if (!id || id == old[s] || !is_user_connected(id) || !is_user_bot(id)) continue;
		dbg("Race: %n takes seat %d.", id, s);
		if (!g_mgIn[s] || g_finished[s]) continue;
		if (!is_user_alive(id)) rg_round_respawn(id);
		race_place(s);
	}
}

public task_race_over()
{
	remove_task(TASK_RACE + 1);
	set_cvar_num("sv_airaccelerate", 10); set_cvar_num("sv_autobunnyhopping", 0);
	save_state(2);
	announce("Back to the board.");
	server_cmd("changelevel %s", g_boardMap);
}

// ---------------------------------------------------------------- resume (back on the board map) --
start_resume()
{
	g_state = ST_RESUME;
	apply_match_cvars();
	set_cvar_num("sv_airaccelerate", 10); set_cvar_num("sv_autobunnyhopping", 0);
	set_cvar_num("sv_gravity", 800); set_cvar_num("bot_stop", 1);   // bots stay put while everyone reconnects
	g_waitStart = get_gametime();
	set_task(1.0, "task_resume_wait", TASK_RACE, _, _, "b");
}

public task_resume_wait()
{
	new bool:all = rebind_seats();
	new Float:waited = get_gametime() - g_waitStart;
	if ((!all && waited < 50.0) || waited < 4.0) return;
	remove_task(TASK_RACE);
	delete_state();
	dbg("Resumed on %s after %s.", g_boardMap, MG_NAME[g_mg]);
	enter_board();
	g_state = ST_MG_RESULT;
	set_task(2.0, "flow_minigame_result", TASK_FLOW);
}
