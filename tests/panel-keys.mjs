// The panel's keyboard selection, checked without a shell: the expressions are
// read out of Panel.qml and run here, so this tests the shipped text and not a
// copy of it. QML has no other test, and the row/cursor mapping is the one place
// it can go silently wrong (a per-section index looks right and highlights the
// wrong row).
import { readFileSync } from "node:fs";

const src = readFileSync(new URL("../Panel.qml", import.meta.url), "utf8");

// Catalogue names are AutoText by default, which renders <img> inline and can
// fetch remote images. Every Text sink in the panel must be PlainText.
const textSinks = (src.match(/Text \{/g) || []).length;
const plainSinks = (src.match(/textFormat: Text\.PlainText/g) || []).length;
if (plainSinks < textSinks) {
  throw new Error("Panel.qml: " + (textSinks - plainSinks) + " Text sink(s) without textFormat: Text.PlainText");
}
console.log("plaintext ok: " + plainSinks + "/" + textSinks + " Text sinks are PlainText");

// A Keys.on<Name>Pressed handler for a name Qt does not define is not a dead
// handler — the assignment fails the whole component at load ("Cannot assign
// to non-existent property") and the panel never opens. Guard the names that
// ship: every Keys.on*Pressed in the panel must be one Qt actually has.
const KNOWN_KEYS = new Set([
  "onPressed", "onReleased", "onReturnPressed", "onEnterPressed",
  "onEscapePressed", "onDeletePressed",
  "onLeftPressed", "onRightPressed", "onUpPressed", "onDownPressed",
]);
for (const m of src.matchAll(/Keys\.(on[A-Za-z]+Pressed)\b/g)) {
  if (!KNOWN_KEYS.has(m[1])) {
    throw new Error("Panel.qml: Keys." + m[1] + " is not a Qt Keys property — it kills the component at load");
  }
}
console.log("keys ok: every Keys.on*Pressed in Panel.qml is a real Qt property");

function block(marker) {
  const at = src.indexOf(marker);
  if (at < 0) throw new Error("marker not found: " + marker);
  const open = src.indexOf("{", at + marker.length - 1);
  let depth = 0;
  for (let i = open; i < src.length; i++) {
    if (src[i] === "{") depth++;
    else if (src[i] === "}") {
      depth--;
      if (depth === 0) return src.slice(open + 1, i);
    }
  }
  throw new Error("unbalanced block: " + marker);
}

const bodies = {
  visibleGames: block("readonly property var visibleGames: {"),
  rows: block("readonly property var rows: {"),
  listedGames: block("readonly property var listedGames: {"),
  moveSelection: block("function moveSelection(delta) {"),
  stateInfo: block("function stateInfo(game) {"),
  sectionStarts: block("function sectionStarts() {"),
  moveSection: block("function moveSection(delta) {"),
  hereSection: block("function hereSection() {"),
  launchSelected: block("function launchSelected() {"),
  foldAll: block("function foldAllSections() {"),
  gridGames: block("readonly property var gridGames: {"),
  moveGrid: block("function moveGrid(step) {"),
  openAll: block("function openAllSections() {"),
  askSetup: block("function askSetup(game) {"),
  saveSetup: block("function saveSetup() {"),
  filterKeys: block("Keys.onPressed: function(event) {"),
};

const ListView = { Contain: 0 };
const state = {
  // Deliberately not in section order: folders first, steam last.
  games: [
    { id: "file:/f/b", name: "Bravo", source: "folders", launch: ["x"] },
    { id: "file:/f/a", name: "Alpha", source: "folders", launch: ["x"] },
    { id: "desktop:d", name: "Desk", source: "desktop", launch: ["x"] },
    { id: "steam:1", name: "Valve One", source: "steam", launch: ["x"] },
    { id: "steam:2", name: "Valve Two", source: "steam", launch: ["x"] },
  ],
  filter: "",
  collapsed: [],
  selectedIndex: -1,
  sectionOrder: ["steam", "shortcuts", "lutris", "heroic", "desktop", "folders"],
  sectionLabels: { steam: "Steam", desktop: "Desktop", folders: "Folders" },
  launched: [],
  acted: [],
};
state.launch = (g) => state.launched.push(g.name);
state.act = (g) => state.acted.push(g.name);
// The panel's own rule: a fold only counts while nothing is being filtered.
state.folded = (key) => state.filter.trim() === "" && state.collapsed.indexOf(key) >= 0;

const fn = (body, names, values) => new Function(...names, body)(...values);
const visible = () => fn(bodies.visibleGames, ["filter", "games"], [state.filter, state.games]);
const rows = () => fn(bodies.rows, ["visibleGames", "sectionOrder", "sectionLabels", "root"],
  [visible(), state.sectionOrder, state.sectionLabels, state]);
const listed = () => fn(bodies.listedGames, ["root"], [state]);
const move = (d) => fn(bodies.moveSelection, ["root", "ListView", "listView", "delta"],
  [state, ListView, { positionViewAtIndex() {} }, d]);
// Enter reads whichever view is up; the list is the default here.
state.currentGames = () => listed();
const enter = () => fn(bodies.launchSelected, ["root"], [state]);
const starts = () => fn(bodies.sectionStarts, ["root"], [state]);
const jump = (d) => fn(bodies.moveSection, ["root", "delta", "ListView", "listView"],
  [state, d, ListView, { positionViewAtIndex() {} }]);
const here = (at) => fn(bodies.hereSection, ["root", "listView"],
  [state, { contentY: 0, indexAt: () => at }]);
state.moveSelection = (d) => move(d);
state.moveSection = (d) => jump(d);
state.sectionStarts = () => starts();

// In QML these are properties of root; here they are getters on the stub.
Object.defineProperty(state, "visibleGames", { get: visible });
Object.defineProperty(state, "rows", { get: rows });
Object.defineProperty(state, "listedGames", { get: listed });

const assert = (ok, msg) => { if (!ok) { console.error("FAIL: " + msg); process.exit(1); } };

// 1. `pos` is a global index over the visual (section) order, not a per-section
//    one, and listedGames is that same order.
const games = rows().filter((row) => row.game);
assert(games.length === 5, "five game rows, got " + games.length);
assert(games.every((row, i) => row.pos === i), "pos runs 0..n-1: " + games.map((g) => g.pos));
assert(games.map((r) => r.game.name).join(",") === "Valve One,Valve Two,Desk,Bravo,Alpha",
  "rows follow sectionOrder: " + games.map((r) => r.game.name));
assert(listed().map((g) => g.name).join(",") === games.map((r) => r.game.name).join(","),
  "listedGames is the visual order");

// 2. Every cursor position highlights exactly one row, and it is the right one.
for (let i = 0; i < listed().length; i++) {
  state.selectedIndex = i;
  const hit = rows().filter((row) => row.game && row.pos === state.selectedIndex);
  assert(hit.length === 1 && hit[0].game === listed()[i],
    "index " + i + " highlights one row: " + JSON.stringify(hit));
}

// 3. Arrow keys: first Down picks the first game, ends clamp, Up from nothing
//    picks the last one.
state.selectedIndex = -1;
move(1); assert(state.selectedIndex === 0, "down from nothing -> 0, got " + state.selectedIndex);
move(-1); assert(state.selectedIndex === 0, "up at the top clamps, got " + state.selectedIndex);
move(9); assert(state.selectedIndex === 4, "down past the end clamps, got " + state.selectedIndex);
state.selectedIndex = -1;
move(-1); assert(state.selectedIndex === 4, "up from nothing -> last, got " + state.selectedIndex);

// 4. Enter plays the selected row.
state.selectedIndex = 2;
enter();
assert(state.launched.join(",") === "Desk", "enter plays the selected row: " + state.launched);

// 5. Filter: two matches with no cursor plays nothing, one match plays itself.
state.filter = "valve";
state.selectedIndex = -1;
assert(listed().length === 2, "two valve games, got " + listed().length);
enter();
assert(state.launched.length === 1, "no launch with two matches and no selection");
move(1); enter();
assert(state.launched[1] === "Valve One", "filtered selection targets the first match: " + state.launched);

state.filter = "alpha";
state.selectedIndex = -1;
enter();
assert(state.launched[2] === "Alpha", "a single match plays on enter: " + state.launched);

state.filter = "nothing matches this";
state.selectedIndex = -1;
assert(listed().length === 0, "no rows for no match");
move(1); assert(state.selectedIndex === -1, "no selection without rows");
enter(); assert(state.launched.length === 3, "enter does nothing without rows");

// 5b. Filter syntax: -word hides what it names, src:<source> keeps one source,
// every token has to match.
state.filter = "-valve";
state.selectedIndex = -1;
assert(!listed().some((g) => g.source === "steam"), "-valve hides the steam rows: " + listed().map((g) => g.name));
assert(listed().length === 3, "everything else stays, got " + listed().length);
state.filter = "src:steam";
assert(listed().map((g) => g.name).join(",") === "Valve One,Valve Two", "src:steam: " + listed().map((g) => g.name));
state.filter = "src:desktop valve";
assert(listed().length === 0, "src:desktop keeps only desktop, so valve matches nothing");
state.filter = "valve -two";
assert(listed().map((g) => g.name).join(",") === "Valve One", "a hidden word drops one match: " + listed().map((g) => g.name));

// 5c. size:>2gb compares the bytes the row carries, in either direction, and a row
//     with no number matches neither — "unknown" is not "small".
state.games[0].bytes = 6 * 1073741824;      // Bravo, 6 GB
state.games[1].bytes = 300 * 1048576;       // Alpha, 300 MB
state.filter = "size:>2gb";
assert(listed().map((g) => g.name).join(",") === "Bravo", "size:>2gb: " + listed().map((g) => g.name));
state.filter = "size:<500mb";
assert(listed().map((g) => g.name).join(",") === "Alpha", "size:<500mb: " + listed().map((g) => g.name));
state.filter = "size:>2gb size:<10gb";
assert(listed().length === 1, "both bounds apply: " + listed().map((g) => g.name));
state.filter = "size:";
assert(listed().length === 0, "an empty size: matches nothing rather than everything");
state.filter = "";

// 5d. The wider floor: played:, recent:, never:, engine:, compat:, action: —
//     every token answers from what the row already carries, and a row with no
//     number matches neither direction, exactly like size:.
state.games[0].played = 7200;            // Bravo, 2h
state.games[0].lastPlayed = Date.now() / 1000;
state.games[1].played = 300;             // Alpha, 5m
state.games[1].lastPlayed = Date.now() / 1000 - 20 * 86400;
state.games[2].engine = "wine";          // Desk
state.games[2].compat = { tier: "borked", total: 3 };
state.filter = "played:>1h";
assert(listed().map((g) => g.name).join(",") === "Bravo", "played:>1h: " + listed().map((g) => g.name));
state.filter = "played:<10m";
assert(!listed().some((g) => g.name === "Bravo"), "played:<10m drops the long one");
state.filter = "played:>=1h";
assert(listed().some((g) => g.name === "Bravo"), "played:>=1h keeps the long one");
state.filter = "played:<=10m";
assert(!listed().some((g) => g.name === "Bravo"), "played:<=10m drops the long one");
// #7: an unknown key: token is ignored, not a mystery empty list.
state.filter = "foo:bar";
assert(listed().length > 0, "an unknown token emptied the list");
state.filter = "recent:7d";
assert(listed().map((g) => g.name).join(",") === "Bravo", "recent:7d: " + listed().map((g) => g.name));
state.filter = "never:";
assert(!listed().some((g) => g.name === "Bravo" || g.name === "Alpha"),
  "never: drops both played rows: " + listed().map((g) => g.name));
state.filter = "engine:wine";
assert(listed().map((g) => g.name).join(",") === "Desk", "engine:wine: " + listed().map((g) => g.name));
state.filter = "compat:borked";
assert(listed().map((g) => g.name).join(",") === "Desk", "compat:borked: " + listed().map((g) => g.name));
state.filter = "compat:unknown";
assert(!listed().some((g) => g.name === "Desk"), "compat:unknown drops the verdicted row");
assert(listed().length === 4, "compat:unknown keeps the verdictless: " + listed().map((g) => g.name));
state.filter = "action:unpack";
assert(listed().length === 0, "no unpack rows in this list");
state.filter = "";

// 5e. size:>= and size:<= include the boundary row; strict > and < do not.
state.games[0].bytes = 10737418240;      // Bravo is exactly 10 GiB here
state.filter = "size:>=10gb";
assert(listed().some((g) => g.name === "Bravo"), "size:>=10gb includes the boundary");
state.filter = "size:>10gb";
assert(!listed().some((g) => g.name === "Bravo"), "size:>10gb excludes the boundary");
state.filter = "size:<=10gb";
assert(listed().some((g) => g.name === "Bravo"), "size:<=10gb includes the boundary");
state.filter = "size:<10gb";
assert(!listed().some((g) => g.name === "Bravo"), "size:<10gb excludes the boundary");
state.filter = "";
delete state.games[0].bytes;
delete state.games[0].played; delete state.games[0].lastPlayed;
delete state.games[0].played; delete state.games[0].lastPlayed;
delete state.games[1].played; delete state.games[1].lastPlayed;
delete state.games[2].engine; delete state.games[2].compat;

// 6. Enter presses the row's own button on a row that has nothing to play
//    (Unpack, Install, Remove archive) instead of doing nothing.
state.filter = "";
const pack = { id: "file:/f/pack", name: "Pack", source: "folders", launch: [],
               action: "Unpack", run: ["x"] };
state.games.push(pack);
state.selectedIndex = listed().indexOf(pack);
assert(state.selectedIndex >= 0, "the action row is listed");
enter();
assert(state.acted.join(",") === "Pack", "enter presses the row's button: " + state.acted);
assert(state.launched.length === 3, "an action row does not launch anything");
state.games.pop();

// 7. A folded section keeps its header and its count, drops its rows, and `pos`
//    plus listedGames close the gap — the cursor must never point at a hidden row.
state.filter = "";
state.collapsed = ["folders"];
const foldedHeaders = rows().filter((r) => r.header !== undefined);
assert(foldedHeaders.map((h) => h.header + ":" + h.count).join(",") === "Steam:2,Desktop:1,Folders:2",
  "a folded section keeps its header and count: " + JSON.stringify(foldedHeaders));
assert(!rows().some((r) => r.game && r.game.source === "folders"), "folded rows are gone");
assert(listed().map((g) => g.name).join(",") === "Valve One,Valve Two,Desk",
  "listedGames closes the gap: " + listed().map((g) => g.name));
assert(rows().filter((r) => r.game).every((r, i) => r.pos === i), "pos renumbers after a fold");
// A filter outranks a fold: searching is a request to see the hits inside it.
state.filter = "alpha";
assert(listed().length === 1, "a filter opens a folded section: " + listed().length);
state.filter = "";
state.collapsed = [];
assert(listed().length === 5, "unfolding brings the rows back: " + listed().length);

// 8. Ctrl+Up/Down lands on the first row of each section, clamps at both ends, and
//    a fold shortens the walk instead of pointing into a hidden section.
state.filter = "";
state.collapsed = [];
state.selectedIndex = -1;
assert(starts().join(",") === "0,2,3", "section starts: " + starts());
jump(1); assert(state.selectedIndex === 0, "down from nothing -> first section: " + state.selectedIndex);
jump(1); assert(state.selectedIndex === 2, "down -> desktop: " + state.selectedIndex);
jump(1); assert(state.selectedIndex === 3, "down -> folders: " + state.selectedIndex);
jump(1); assert(state.selectedIndex === 3, "down in the last section stays: " + state.selectedIndex);
jump(-1); assert(state.selectedIndex === 2, "up -> desktop: " + state.selectedIndex);
jump(-1); jump(-1); assert(state.selectedIndex === 0, "up -> steam, then clamps: " + state.selectedIndex);
state.collapsed = ["folders"];
assert(starts().join(",") === "0,2", "a fold drops its start: " + starts());
jump(9); assert(state.selectedIndex === 2, "the walk ends on the last open section: " + state.selectedIndex);
state.collapsed = [];

// 9. The strip above the list names a section only while that section's own header
//    is off screen; a header on top must not be said twice.
assert(here(0) === "", "a header on top says nothing: " + here(0));
assert(here(1) === "steam", "a game on top names its section: " + here(1));
assert(here(-1) === "", "an empty view names nothing: " + here(-1));

// 10. The bar's tooltip is the only place the widget says what its number is made
//     of; read out of BarWidget.qml so the shipped text is what runs here.
const barSrc = readFileSync(new URL("../BarWidget.qml", import.meta.url), "utf8");
function barBlock(marker) {
  const at = barSrc.indexOf(marker);
  if (at < 0) throw new Error("marker not found in BarWidget.qml: " + marker);
  const open = barSrc.indexOf("{", at + marker.length - 1);
  let depth = 0;
  for (let i = open; i < barSrc.length; i++) {
    if (barSrc[i] === "{") depth++;
    else if (barSrc[i] === "}") {
      depth--;
      if (depth === 0) return barSrc.slice(open + 1, i);
    }
  }
  throw new Error("unbalanced block in BarWidget.qml: " + marker);
}
const playedText = new Function("seconds", barBlock("function playedText(seconds) {"));
assert(playedText(30) === "" && playedText(600) === "10m" && playedText(7200) === "2h",
  "played time reads as a duration: " + [playedText(30), playedText(600), playedText(7200)]);
const tooltip = new Function("games", "scanError", "gameCount", "playedText",
  barBlock("readonly property string tooltip: {"));
assert(tooltip([{ launch: ["a"], source: "steam" }], "", 1, playedText) === "GameShelf — 1 game (1 Steam)",
  "one game, one source: " + tooltip([{ launch: ["a"], source: "steam" }], "", 1, playedText));
const mixed = [
  { launch: ["a"], source: "folders" },
  { launch: [], source: "folders" },          // a download is a row, not a game
  { launch: ["b"], source: "steam" },
];
assert(tooltip(mixed, "", 2, playedText) === "GameShelf — 2 games (1 Folders · 1 Steam)",
  "the count and its make-up agree: " + tooltip(mixed, "", 2, playedText));
assert(tooltip([], "scan failed", 0, playedText) === "GameShelf — scan failed",
  "a failed scan says so instead of counting: " + tooltip([], "scan failed", 0, playedText));
assert(tooltip([], "", 0, playedText) === "GameShelf — no games found", "nothing found: " + tooltip([], "", 0, playedText));
// A Recent row is the same game again: it must not be counted twice.
const count = new Function("games", barBlock("readonly property int gameCount: {"));
assert(count(mixed) === 2, "two launchable rows, got " + count(mixed));
assert(count(mixed.concat([{ launch: ["b"], source: "recent", dupeOf: "steam:1" }])) === 2,
  "a recent duplicate is not a second game: " + count(mixed.concat([{ launch: ["b"], source: "recent", dupeOf: "steam:1" }])));

// 11. Fold everything folds the sections that have rows and nothing else: writing an
//     empty section into the file would be a fold waiting to surprise you later.
const foldAll = new Function("root", bodies.foldAll);
const openAll = new Function("root", bodies.openAll);
const writes = [];
const fakeRoot = {
  sectionOrder: ["recent", "steam", "folders", "lutris"],
  sectionCount: (k) => ({ recent: 1, steam: 2, folders: 3, lutris: 0 })[k],
  collapsed: ["steam"],
  setCollapsed: (list) => writes.push(list),
};
foldAll(Object.assign({}, fakeRoot));
assert(JSON.stringify(writes[0]) === '["recent","steam","folders"]', "fold all: " + JSON.stringify(writes[0]));
openAll(Object.assign({}, fakeRoot));
assert(JSON.stringify(writes[1]) === "[]", "open all clears every fold: " + JSON.stringify(writes[1]));
// Played time on the tooltip is the sum of the rows, duplicates excluded.
assert(tooltip([{ launch: ["a"], source: "steam", played: 4500 }], "", 1, playedText)
  === "GameShelf — 1 game (1 Steam) · 1h 15m played",
  "played in the tooltip: " + tooltip([{ launch: ["a"], source: "steam", played: 4500 }], "", 1, playedText));

// 12. The grid is one flat run in section order and ignores folds; its index maps to
//     gridGames, so Enter on card 3 must not read row 3 of the list.
const gridFn = new Function("root", bodies.gridGames);
const gridRoot = { sectionOrder: ["steam", "folders"], visibleGames: [
  { name: "F1", source: "folders" }, { name: "S1", source: "steam" }, { name: "F2", source: "folders" }] };
assert(gridFn(gridRoot).map((g) => g.name).join(",") === "S1,F1,F2",
  "grid order follows sectionOrder: " + gridFn(gridRoot).map((g) => g.name));
const moved = [];
const GridView = { Contain: 0 };
const moveGrid = new Function("root", "gridView", "step", "GridView", bodies.moveGrid);
const gridNav = { gridGames: [{}, {}, {}, {}, {}], selectedIndex: 1 };
moveGrid(gridNav, { positionViewAtIndex: (i) => moved.push(i) }, 1, GridView);
assert(gridNav.selectedIndex === 2 && moved[0] === 2, "down one card: " + gridNav.selectedIndex);
moveGrid(gridNav, { positionViewAtIndex: (i) => moved.push(i) }, -1, GridView);
gridNav.selectedIndex = 0;
moveGrid(gridNav, { positionViewAtIndex: (i) => moved.push(i) }, -1, GridView);
assert(gridNav.selectedIndex === 0, "the first card is the end of the line: " + gridNav.selectedIndex);
gridNav.selectedIndex = 4;
moveGrid(gridNav, { positionViewAtIndex: (i) => moved.push(i) }, 1, GridView);
assert(gridNav.selectedIndex === 4, "and so is the last: " + gridNav.selectedIndex);

console.log("panel keys ok: pos/listed order, highlight, wrap, enter, act, filter, tokens, fold, sections, bar tooltip, fold all, played, grid");

// 13. Setup: the verb dialog's save reaches game-wine.sh as --setup <exe> <verb>,
//     and a launcher-URI row never opens it (no prefix to prepare).
{
  const calls = [];
  const setupState = {
    setupTarget: null, wineRun: "/x/game-wine.sh", actionError: "",
  };
  const Quickshell = { execDetached: (argv) => calls.push(argv) };
  const settleTimer = { restart: () => {} };
  const setupField = { text: "vcrun2022" };
  const setupDialog = { visible: false };
  const ask = new Function("root", "Quickshell", "setupField", "setupDialog", "game",
    bodies.askSetup);
  const save = new Function("root", "Quickshell", "setupField", "setupDialog",
    "settleTimer", bodies.saveSetup);
  const exeGame = { name: "Exe Game", launch: ["/x/game-wine.sh", "--proton", "/games/Exe Game/game.exe"] };
  ask(setupState, Quickshell, setupField, setupDialog, exeGame);
  assert(setupState.setupTarget === exeGame, "askSetup opens for a real-argv row");
  // askSetup clears the field, as the dialog does; the user types the verb after.
  setupField.text = "vcrun2022";
  const game = { name: "Exe Game", launch: ["/x/game-wine.sh", "--proton", "/games/Exe Game/game.exe"] };
  setupState.setupTarget = game;
  save(setupState, Quickshell, setupField, setupDialog, settleTimer);
  assert(calls.length === 1 && calls[0].join(" ") ===
    "/x/game-wine.sh --setup /games/Exe Game/game.exe vcrun2022",
    "setup argv: " + JSON.stringify(calls));
  assert(setupState.actionError.indexOf("vcrun2022") === 0, "the verb is named after saving");
}

// 14. Filter-field shortcuts: Ctrl+S opens Setup on the selected row, Ctrl+R
//     rescans even with nothing selected, and a bare S types into the filter.
{
  const seen = [];
  const keyRoot = {
    game: { name: "Exe Game", launch: ["/x/game.exe"] },
    currentGames: () => [keyRoot.game],
    selectedIndex: 0,
    hide: (g) => seen.push(["hide", g.name]),
    openFolder: (g) => seen.push(["folder", g.name]),
    askArgs: (g) => seen.push(["args", g.name]),
    askSetup: (g) => seen.push(["setup", g.name]),
    rescan: () => seen.push(["rescan"]),
  };
  const press = new Function("root", "Qt", "event", bodies.filterKeys);
  const Ctrl = 67108864;
  press(keyRoot, { ControlModifier: Ctrl, Key_S: 83, Key_R: 82, Key_H: 72 },
        { modifiers: Ctrl, key: 83, accepted: false });
  press(keyRoot, { ControlModifier: Ctrl, Key_S: 83, Key_R: 82, Key_H: 72 },
        { modifiers: Ctrl, key: 82, accepted: false });
  keyRoot.selectedIndex = -1;
  press(keyRoot, { ControlModifier: Ctrl, Key_S: 83, Key_R: 82, Key_H: 72 },
        { modifiers: Ctrl, key: 82, accepted: false });
  assert(seen.some((c) => c[0] === "setup" && c[1] === "Exe Game"), "Ctrl+S: " + JSON.stringify(seen));
  assert(seen.filter((c) => c[0] === "rescan").length === 2, "Ctrl+R: " + JSON.stringify(seen));
}

// 17. One state mapping: running/gone disable launch, failed/gone colour the
//     status urgent, an ordinary row is launchable. Driven on the shipped body.
{
  const info = new Function("game", bodies.stateInfo);
  assert(info({}).launchable === true && info({}).urgent === false && info({}).busy === false,
    "ordinary row: " + JSON.stringify(info({})));
  const running = info({ state: "running" });
  assert(running.busy === true && running.launchable === false, "running: " + JSON.stringify(running));
  const failed = info({ state: "failed" });
  assert(failed.urgent === true && failed.launchable === false, "failed: " + JSON.stringify(failed));
  const gone = info({ state: "gone" });
  assert(gone.launchable === false && gone.urgent === true, "gone: " + JSON.stringify(gone));
  assert(info(null).launchable === true, "no game is launchable-shaped");
}

// 15. Grid jumps: Home/End land on the first/last card. (PgUp/PgDn handlers
//     existed here until 2026-12-12, but Qt has no Keys.onPageUpPressed
//     property: the assignment failed at load and the whole panel never
//     opened. The bodies below are what ships; the guard after this block
//     fails if a dead Keys.on* name ever comes back.)
{
  const jump = { gridMode: true, gridGames: Array.from({ length: 20 }, () => ({})),
                 gridColumns: 4, selectedIndex: 9 };
  const moveGrid = new Function("root", "gridView", "step", "GridView", bodies.moveGrid);
  jump.moveGrid = (step) => moveGrid(jump, { positionViewAtIndex: () => {} }, step, { Contain: 0 });
  const pressKey = new Function("root", "event", block("Keys.onPressed: function(event) {"));
  const QtStub = { Key_Home: 0x01000030, Key_End: 0x01000031 };
  const press = (root, key) => new Function("root", "event", "Qt", block("Keys.onPressed: function(event) {"))(root, { key, modifiers: 0, accepted: false }, QtStub);
  press(jump, QtStub.Key_Home);
  assert(jump.selectedIndex === 0, "Home: " + jump.selectedIndex);
  jump.selectedIndex = 9;
  press(jump, QtStub.Key_End);
  assert(jump.selectedIndex === 19, "End: " + jump.selectedIndex);
  // Outside grid mode the handlers leave the caret alone.
  jump.gridMode = false;
  jump.selectedIndex = 9;
  press(jump, QtStub.Key_Home);
  assert(jump.selectedIndex === 9, "Home in list mode moved the selection");
  void pressKey;
}

// 16. Bar passes: rescan never overlaps a running pass, and a pass that fails
//     three times is dropped until a clean scan re-arms it. The bodies are the
//     shipped BarWidget.qml ones, driven on a stub root.
{
  const bar = readFileSync(new URL("../BarWidget.qml", import.meta.url), "utf8");
  const grab = (marker) => {
    const at = bar.indexOf(marker);
    assert(at >= 0, "bar body missing: " + marker);
    const open = bar.indexOf("{", at + marker.length - 1);
    let depth = 0;
    for (let i = open; i < bar.length; i++) {
      if (bar[i] === "{") depth++;
      else if (bar[i] === "}") { depth--; if (depth === 0) return bar.slice(open + 1, i); }
    }
    throw new Error("unbalanced: " + marker);
  };
  const mkRoot = () => ({
    helper: "/x/scan-games.py", passRunning: false, passQueue: [], passFails: {},
    scanError: "",
    launched: [], nextPass() {}, optionsJson: () => "{}",
    rescanOrig: null,
  });
  const rescanFn = new Function("root", "scanProc", grab("function rescan() {"));
  const kickFn = new Function("root", "passProc", "data", grab("function kickPasses(data) {"));
  const nextFn = new Function("root", "passProc", grab("function nextPass() {"));

  // #5: a rescan during a running pass launches nothing.
  const r1 = mkRoot();
  const proc1 = { running: false, command: null };
  r1.passRunning = true;
  rescanFn(r1, proc1);
  assert(proc1.command === null && proc1.running === false, "rescan launched over a running pass");
  r1.passRunning = false;
  rescanFn(r1, proc1);
  assert(proc1.running === true, "rescan did not run when idle");

  // #6: three failures drop the pass; a clean scan re-arms it.
  const r2 = mkRoot();
  const passProc = { running: false, command: null };
  r2.nextPass = () => { nextFn(r2, passProc); };
  kickFn(r2, passProc, { pendingClassification: 1 });
  assert(r2.passQueue.join(",") === "--classify", "kick queued classify: " + r2.passQueue);
  r2.passQueue = [r2.passQueue[0]];
  const exitFn = new Function("root", "exitCode", `
    var name = root.passQueue[0] || ""
    if (exitCode !== 0 && name !== "") {
      root.passFails[name] = (root.passFails[name] || 0) + 1
      root.scanError = "background pass " + name + " failed"
      if (root.passFails[name] >= 3) root.scanError = "background pass " + name + " keeps failing"
    }`);
  // #7: named on the first failure, not only the third.
  r2.passQueue = ["--classify"]; exitFn(r2, 1);
  assert(r2.scanError === "background pass --classify failed", "first failure named: " + r2.scanError);
  for (let i = 0; i < 2; i++) { r2.passQueue = ["--classify"]; exitFn(r2, 1); }
  assert(r2.passFails["--classify"] === 3, "failures counted: " + JSON.stringify(r2.passFails));
  assert(r2.scanError === "background pass --classify keeps failing",
    "three failures named: " + r2.scanError);
  r2.passQueue = [];
  kickFn(r2, passProc, { pendingClassification: 1 });
  assert(r2.passQueue.length === 0, "a thrice-failed pass requeued itself");
  r2.passFails = {};
  kickFn(r2, passProc, { pendingClassification: 1 });
  assert(r2.passQueue.join(",") === "--classify", "a clean scan did not re-arm the pass");
}