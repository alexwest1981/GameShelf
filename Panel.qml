import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// GameShelf launcher panel: every game found on this machine, grouped by where
// it came from. Summon with:  omarchy-shell shell summon io.github.alexwest1981.gameshelf '<options>'
// The bar widget passes its own settings in that payload, so the panel and the
// widget always scan with the same sources and folders.
Item {
  id: root

  property var bar: null
  property var shell: null
  property var service: null
  property var manifest: null

  property bool opened: false
  property var games: []
  property bool scanning: false
  property string scanError: ""
  // What the panel was asked to do and could not (a launch, a background pass).
  // Kept apart from scanError, which every scan replaces.
  property string actionError: ""
  readonly property string shownError: scanError !== "" ? scanError : actionError
  property string launchName: ""
  // Bumped whenever the scanner's JSON shape changes in a way this panel would
  // misread; the scanner sends its own and a mismatch is said out loud.
  readonly property int helperSchema: 2

  // A scan never lists an archive itself (a cold 16 GB rar would hold the panel
  // for half a minute). It reports how many downloads are still unclassified,
  // then one background pass answers them and we rescan.
  property int pendingClassify: 0
  property bool classifyTried: false
  // Rows with no picture of their own: one out-of-band pass asks Steam, so a
  // panel open never waits on the network.
  property int pendingCovers: 0
  property bool coversTried: false
  property int compatStale: 0
  property bool compatTried: false
  property int sizeStale: 0
  property bool sizeTried: false
  // The ids hidden from the list, as the bar has them: the panel writes this list,
  // never the scanner's file.
  property var hiddenList: []
  // How far down the list you were when it closed, so the next open starts there.
  property real scrollMemory: 0
  property bool pendingRestore: false
  // One flat run in section order: the grid's model. Folds are a list idea, so a
  // folded section is still browsable here.
  readonly property var gridGames: {
    var out = []
    for (var i = 0; i < root.sectionOrder.length; i++) {
      var key = root.sectionOrder[i]
      for (var j = 0; j < root.visibleGames.length; j++) {
        if (root.visibleGames[j].source === key) out.push(root.visibleGames[j])
      }
    }
    return out
  }
  property bool gridMode: false
  property int gridColumns: 1
  // The row whose launch arguments are being edited, and the field's text.
  property var argsTarget: null

  // Winetricks verbs for one row: the runtime a game wants and the panel
  // cannot guess (vcrun2022, d3dcompiler_47, xact). --setup runs detached;
  // the helper is game-wine.sh, not scan-games.py.
  property var setupTarget: null
  property string argsText: ""
  // The row whose Remove archive was pressed, waiting for trash-or-delete.
  property var removeTarget: null
  // What the dialog is about: the download ("archive") or the game we unpacked.
  property string removeWhat: "archive"

  readonly property bool hasBusy: {
    for (var i = 0; i < games.length; i++) if (games[i].state === "running") return true
    return false
  }

  // What a scanner state means for a row, in one place: running disables the
  // buttons (the helper is working), failed colours the status urgent, gone
  // disables launch (the binary is not there) and colours it urgent too. A
  // new state earns its row here or it is half-wired by accident.
  function stateInfo(game) {
    var st = game ? String(game.state || "") : ""
    if (st === "running") return { busy: true, launchable: false, urgent: false }
    if (st === "failed") return { busy: false, launchable: false, urgent: true }
    if (st === "gone") return { busy: false, launchable: false, urgent: true }
    return { busy: false, launchable: true, urgent: false }
  }

  // The folders the scanner walks, as the panel's own list: shown under the
  // game list, added with a folder picker, written back as a bar setting.
  property var foldersList: []

  readonly property string pluginId: "io.github.alexwest1981.gameshelf"
  readonly property string helper: Qt.resolvedUrl("scan-games.py").toString().replace("file://", "")
  // Says so when a launched game never opens a window: the panel closes either way,
  // so without this "nothing happened" is silent.
  readonly property string watcher: Qt.resolvedUrl("bin/game-watch.sh").toString().replace("file://", "")
  readonly property string wineRun: Qt.resolvedUrl("bin/game-wine.sh").toString().replace("file://", "")

  readonly property color themeBg: Commons.Color.background
  readonly property color themeFg: Commons.Color.foreground
  readonly property color themeAccent: Commons.Color.accent
  readonly property color themeMuted: Commons.Color.muted   // chrome only: chrome is not read
  // The theme's muted token is #414868 here: 1.91:1 on the panel, under AA for text.
  // 70 % of the foreground is the lowest alpha that clears 4.5:1 (4.64:1).
  readonly property color themeDim: Qt.rgba(themeFg.r, themeFg.g, themeFg.b, 0.7)
  readonly property color themeUrgent: Commons.Color.urgent
  readonly property color surfaceBg: Qt.rgba(themeBg.r, themeBg.g, themeBg.b, 0.96)
  readonly property color lineColor: Qt.rgba(themeFg.r, themeFg.g, themeFg.b, 0.14)
  readonly property string fontFamily: {
    var families = Qt.fontFamilies()
    if (families.indexOf("JetBrainsMono Nerd Font") >= 0) return "JetBrainsMono Nerd Font"
    if (families.indexOf("JetBrains Mono") >= 0) return "JetBrains Mono"
    return families[0] || "sans-serif"
  }

  readonly property var sectionOrder: ["recent", "steam", "shortcuts", "lutris", "heroic", "desktop", "folders"]
  readonly property var sectionLabels: ({
    recent: "Recent", steam: "Steam", shortcuts: "Steam shortcuts", lutris: "Lutris",
    heroic: "Heroic", desktop: "Desktop", folders: "Folders"
  })

  // The filter narrows what the list shows; sections without a hit drop out
  // by themselves because rows skips empty ones.
  property string filter: ""
  // Sections folded away, by source key. Kept in a file beside the engine choices:
  // a fold that forgets itself on the next open is not worth a click.
  property var collapsed: []
  // Keyboard selection: an index into listedGames (the order the list shows),
  // -1 is "nothing picked". Hover does not write it — it is keyboard state.
  property int selectedIndex: -1
  // What the bar icon counts. A scan that changes it tells the widget to
  // recount, or the number stays stale until the shell restarts.
  property int knownLaunchable: -1
  readonly property var visibleGames: {
    // -word hides what it names, src:steam keeps one source, anything else is a
    // substring of name/detail/source. Every token has to match.
    var raw = String(filter).trim().toLowerCase().split(/\s+/)
    var use = []
    for (var t = 0; t < raw.length; t++) if (raw[t] !== "") use.push(raw[t])
    if (use.length === 0) return games
    var elapsed = { s: 1, m: 60, h: 3600, d: 86400 }
    var now = Date.now() / 1000
    return games.filter(function(g) {
      var hay = (String(g.name) + " " + String(g.detail) + " " + String(g.source)).toLowerCase()
      for (var i = 0; i < use.length; i++) {
        var tok = use[i]
        if (tok.indexOf("src:") === 0) { if (String(g.source) !== tok.slice(4)) return false }
        else if (tok.indexOf("size:") === 0) {
          // size:>5gb, size:<500mb, size:>=10gb: a question about the disk,
          // answered by the number the row already carries.
          var m = /^size:(>=|<=|>|<)([0-9.]+)([gmk]?)b?$/.exec(tok)
          if (!m) return false
          var want = parseFloat(m[2]) * (({ g: 1073741824, m: 1048576, k: 1024 })[m[3]] || 1)
          var have = Number(g.bytes || 0)
          if (!have) return false        // a row with no number is not smaller than anything
          if (m[1] === ">" ? !(have > want)
            : m[1] === "<" ? !(have < want)
            : m[1] === ">=" ? !(have >= want)
            : !(have <= want)) return false
        }
        else if (tok.indexOf("played:") === 0) {
          var pm = /^played:(>=|<=|>|<)([0-9.]+)([smhd])?$/.exec(tok)
          if (!pm) return false
          var pwant = parseFloat(pm[2]) * (elapsed[pm[3] || "s"] || 1)
          var phave = Number(g.played || 0)
          if (pm[1] === ">" ? !(phave > pwant)
            : pm[1] === "<" ? !(phave < pwant)
            : pm[1] === ">=" ? !(phave >= pwant)
            : !(phave <= pwant)) return false
        }
        else if (tok.indexOf("recent:") === 0) {
          var rm = /^recent:([0-9]+)([smhd])?$/.exec(tok)
          if (!rm) return false
          var last = Number(g.lastPlayed || 0)
          if (!last || now - last > parseFloat(rm[1]) * (elapsed[rm[2] || "s"] || 1)) return false
        }
        else if (tok === "never:") { if (g.lastPlayed) return false }
        else if (tok.indexOf("engine:") === 0) {
          if (String(g.engine || "") !== tok.slice(7)) return false
        }
        else if (tok.indexOf("compat:") === 0) {
          var want2 = tok.slice(7)
          if (want2 === "unknown") { if (g.compat !== undefined) return false }
          else if (!g.compat || String(g.compat.tier || "") !== want2) return false
        }
        else if (tok.indexOf("action:") === 0) {
          if (String(g.action || "").toLowerCase().indexOf(tok.slice(7)) !== 0) return false
        }
        else if (tok.charAt(0) === "-" && tok.length > 1) { if (hay.indexOf(tok.slice(1)) >= 0) return false }
        else if (/^[a-z]+:/.test(tok)) { /* an unknown key: token: ignored, not a mystery empty list */ }
        else if (hay.indexOf(tok) < 0) return false
      }
      return true
    })
  }

  // Section header + game rows flattened into one model for a single ListView.
  readonly property var rows: {
    var out = []
    var pos = 0
    for (var i = 0; i < sectionOrder.length; i++) {
      var key = sectionOrder[i]
      var mine = visibleGames.filter(function(g) { return g.source === key })
      if (mine.length === 0) continue
      out.push({ header: sectionLabels[key], count: mine.length, key: key })
      // A folded section keeps its header and its count, and nothing else.
      if (root.folded(key)) continue
      for (var j = 0; j < mine.length; j++) out.push({ game: mine[j], pos: pos++ })
    }
    return out
  }

  // The games in the order the rows show them (section order, not the scanner's
  // alphabetical one). A row's `pos` is an index into this, so the arrow keys and
  // the highlight always mean the same row.
  readonly property var listedGames: {
    var out = []
    for (var r = 0; r < root.rows.length; r++) {
      if (root.rows[r].game) out.push(root.rows[r].game)
    }
    return out
  }

  // ── Panel lifecycle ───────────────────────────────────────────────────
  property string optionsJson: ""

  function defaultOptions() {
    // The manifest owns the defaults (it also seeds shell.json). No literals
    // here: a key it does not name is left out and the scanner answers it.
    var d = (manifest && manifest.barWidget && manifest.barWidget.defaults) || {}
    return {
      sources: d.sources,
      folders: d.folders,
      hidden: []
    }
  }

  function open(payloadJson) {
    opened = true
    classifyTried = false
    coversTried = false
    compatTried = false
    removeTarget = null
    // A panel closed while the remove dialog was up would otherwise reopen with
    // that dialog over an empty target and nothing to remove.
    removeConfirm.visible = false
    argsDialog.visible = false
    actionError = ""
    selectedIndex = -1
    filterField.text = ""   // a launcher opens on a fresh search, not last one's
    var opts = defaultOptions()
    try {
      var given = JSON.parse(String(payloadJson || ""))
      // The payload is whatever the caller sends; the scanner ignores keys it
      // does not know, so pass everything through (a test can point `home` at
      // a made-up library, for instance).
      for (var key in given) {
        if (given[key] !== undefined && given[key] !== null) opts[key] = given[key]
      }
    } catch (e) { /* empty payload: defaults are fine */ }
    optionsJson = JSON.stringify(opts)
    foldersList = parseList(opts.folders)
    hiddenList = opts.hidden || []
    gridMode = String(opts.view || "") === "cards"
    pendingRestore = true
    rescan()
  }

  function close() {
    // Where the list was, so reopening in the F's does not put you back at the A's.
    // Only while nothing is filtered: a filtered list's offset means nothing once
    // the filter is gone.
    if (filter.trim() === "") scrollMemory = listView.contentY
    opened = false
  }

  // The bar counts on its own and only rescans when its settings change: after
  // an unpack or an install the number next to the icon would stay stale until
  // the shell restarted, so tell every live widget to recount.
  function recountBar() {
    var n = 0
    for (var i = 0; i < root.games.length; i++) {
      if (root.games[i].dupeOf) continue      // a Recent row is the same game again
      if (root.games[i].launch && root.games[i].launch.length > 0) n++
    }
    if (root.knownLaunchable >= 0 && n !== root.knownLaunchable) root.broadcastRescan()
    root.knownLaunchable = n
  }

  function broadcastRescan() {
    if (!root.bar || typeof root.bar.moduleWidgets !== "function") return
    var widgets = root.bar.moduleWidgets(root.pluginId)
    for (var i = 0; i < widgets.length; i++) {
      if (widgets[i] && typeof widgets[i].rescan === "function") widgets[i].rescan()
    }
  }

  function applyScan(text) {
    scanning = false
    try {
      var data = JSON.parse(String(text).trim())
      root.games = data.games || []
      root.scanError = (data.errors && data.errors.length > 0) ? data.errors.join("; ") : ""
      // A panel and a scanner from different versions misread each other's
      // fields; saying so beats showing whatever happens to line up. An older
      // scanner sends no schema at all, which is not a claim of a mismatch.
      if (data.schema !== undefined && data.schema !== root.helperSchema) {
        root.scanError = (root.scanError ? root.scanError + "; " : "")
          + "scanner speaks " + data.schema + ", this panel speaks " + root.helperSchema
          + " — run install.sh, then omarchy restart shell"
      }
      // What was actually walked, expanded: one source for the chips, so an
      // unset setting and a set one show the same list.
      if (data.folders) root.foldersList = data.folders
      // Folds live in a file: a scan that was already running must not undo a
      // toggle the user just made.
      if (data.collapsed && !collapseProc.running) root.collapsed = data.collapsed
      root.pendingClassify = data.pendingClassification || 0
      // One pass per panel open: an archive no tool can read would otherwise
      // start the pass again on every scan, forever.
      if (root.pendingClassify > 0 && !root.classifyTried) {
        root.classifyTried = true
        classifyProc.command = ["python3", root.helper, "--classify", root.optionsJson]
        classifyProc.running = true
      }
      root.pendingCovers = data.pendingCovers || 0
      if (root.pendingCovers > 0 && !root.coversTried) {
        root.coversTried = true
        coversProc.command = ["python3", root.helper, "--covers", root.optionsJson]
        coversProc.running = true
      }
      // ProtonDB's verdicts, asked out of band and remembered for a week; the
      // count is the cache's own staleness, not a network round trip per open.
      root.compatStale = data.compatStale || 0
      if (root.compatStale > 0 && !root.compatTried) {
        root.compatTried = true
        compatProc.command = ["python3", root.helper, "--compat", root.optionsJson]
        compatProc.running = true
      }
      // What the folders take on disk, measured once in the background: a cold du
      // over a terabyte is minutes, and no row is worth waiting for the number.
      root.sizeStale = data.sizeStale || 0
      if (root.sizeStale > 0 && !root.sizeTried) {
        root.sizeTried = true
        sizesProc.command = ["python3", root.helper, "--sizes", root.optionsJson]
        sizesProc.running = true
      }
      root.recountBar()
    } catch (e) {
      root.scanError = "scan produced no JSON"
    }
  }

  function rescan() {
    if (!root.helper) return
    scanning = true
    scanProc.command = ["python3", root.helper, root.optionsJson]
    scanProc.running = true
  }

  function launch(game) {
    if (!game || !game.launch || game.launch.length === 0) return
    // Started before the game, so its own look at the window list is the "before":
    // a game that dies on a broken prefix, a missing runtime or the wrong engine
    // then says so, instead of leaving a panel that closed and nothing else.
    if (root.watcher)
      Quickshell.execDetached(["sh", root.watcher, "60", String(game.name), String(game.id || "")])
    // Steam/Heroic/Lutris go through a URI handler: it is short-lived, and it is
    // the path where "nothing happened" is the whole failure mode. A folder game
    // is its own process and outlives the panel, so it is detached unwatched —
    // collecting its output for hours would be a leak, not a feature.
    var uri = game.launch.length >= 2
      && (game.launch[0] === "xdg-open" || game.launch[0] === "gio")
    if (!uri) {
      root.close()
      Quickshell.execDetached(game.launch)
      return
    }
    root.actionError = ""
    launchName = game.name
    launchProc.command = game.launch
    launchProc.running = true
    launchSettle.restart()      // a handler that works is done in milliseconds
  }

  // The arrow keys walk the games, never the section headers, and wrap at the
  // ends the way the rest of the shell does.
  // The first listedGames index of each section, in the order the list shows them.
  // Read off `rows`, so it follows a fold without a second definition of the order.
  function sectionStarts() {
    var out = []
    var last = null
    for (var r = 0; r < root.rows.length; r++) {
      var row = root.rows[r]
      if (row.game && row.game.source !== last) { out.push(row.pos); last = row.game.source }
    }
    return out
  }

  // Ctrl+Up/Down walks section by section: a hundred rows is four presses of this
  // and one of nothing else.
  function moveSection(delta) {
    if (root.gridMode) return
    var starts = root.sectionStarts()
    if (starts.length === 0) return
    var at = root.selectedIndex
    var target = starts[0]
    if (delta > 0) {
      target = starts[starts.length - 1]
      for (var i = 0; i < starts.length; i++) if (starts[i] > at) { target = starts[i]; break }
    } else {
      for (var j = 0; j < starts.length; j++) if (starts[j] < at) target = starts[j]
    }
    root.selectedIndex = target
    // Put the section's own header at the top of the list: a jump should show the
    // section's name, not a game row from inside it.
    var game = root.listedGames[target]
    for (var r = 0; r < root.rows.length; r++) {
      if (root.rows[r].game === game) {
        listView.positionViewAtIndex(Math.max(0, r - 1), ListView.Beginning)
        break
      }
    }
    root.moveSelection(0)      // clamps and keeps the row in view
  }

  // Left folds the section the cursor is in, Right opens everything folded. The
  // sledgehammer on Right is deliberate: a fold is one click to undo anyway.
  function foldAtCursor(open) {
    if (root.gridMode) return
    if (open) { root.openAllSections(); return }
    var game = root.listedGames[root.selectedIndex]
    if (game && root.collapsed.indexOf(game.source) < 0) root.toggleSection(game.source)
  }

  // The row whose Args dialog is up, and what its field holds: same shape as the
  // remove dialog, one text field instead of three buttons.
  function askArgs(game) {
    if (!game) return
    root.argsTarget = game
    root.argsText = String(game.args || "")
    argsField.text = root.argsText
    argsDialog.visible = true
  }

  function saveArgs() {
    var game = root.argsTarget
    argsDialog.visible = false
    root.argsTarget = null
    if (!game || !game.id) return
    argsProc.command = ["python3", root.helper, "--args",
                        JSON.stringify({ id: game.id, args: argsField.text })]
    argsProc.running = true
  }

  // Install a runtime into one game's prefix by hand: the verb the log
  // could not name. Only rows the scanner built with a real executable
  // qualify (a launcher URI has no prefix to prepare).
  function askSetup(game) {
    if (!game || !game.launch || game.launch.length === 0) return
    if (game.launch.length >= 2
        && (game.launch[0] === "xdg-open" || game.launch[0] === "gio")) return
    root.setupTarget = game
    setupField.text = ""
    setupDialog.visible = true
  }

  function saveSetup() {
    var game = root.setupTarget
    setupDialog.visible = false
    root.setupTarget = null
    if (!game) return
    var verb = String(setupField.text || "").trim()
    if (verb === "") return
    var exe = game.launch[game.launch.length - 1]
    Quickshell.execDetached([root.wineRun, "--setup", exe, verb])
    root.actionError = verb + " installing into " + String(game.name || "")
    settleTimer.restart()
  }

  // Opening the folder a game lives in: saves, mods and logs are in there, and the
  // row already names the path.
  function openFolder(game) {
    if (!game || !game.folder) return
    Quickshell.execDetached(["xdg-open", String(game.folder)])
  }

  // A grid moves in rows: up/down is one row of cards, left/right one card.
  function moveGrid(step) {
    var n = root.gridGames.length
    if (n === 0) return
    root.selectedIndex = root.selectedIndex < 0 ? 0
      : Math.max(0, Math.min(n - 1, root.selectedIndex + step))
    gridView.positionViewAtIndex(root.selectedIndex, GridView.Contain)
  }

  function setView(mode) {
    root.gridMode = mode === "cards"
    root.selectedIndex = -1
    setProc.command = ["omarchy", "bar", "set", root.pluginId, "view", root.gridMode ? "cards" : "list"]
    setProc.running = true
  }

  function foldAllSections() {
    // Everything that has rows: the point is to start at the top of the list, and a
    // fold on a section with no rows would only be a fold waiting to surprise you.
    var keys = []
    for (var i = 0; i < root.sectionOrder.length; i++) {
      var key = root.sectionOrder[i]
      if (root.sectionCount(key) > 0) keys.push(key)
    }
    root.setCollapsed(keys)
  }

  function openAllSections() {
    if (root.collapsed.length === 0) return
    root.setCollapsed([])
  }

  // The section you are inside once its own header has scrolled out of view. Empty
  // while a header is on screen, so nothing is said twice.
  function hereSection() {
    var at = listView.indexAt(0, listView.contentY + 2)
    var row = at >= 0 ? root.rows[at] : null
    return (row && row.game) ? row.game.source : ""
  }

  function sectionCount(key) {
    var n = 0
    for (var i = 0; i < root.listedGames.length; i++) if (root.listedGames[i].source === key) n++
    return n
  }

  function moveSelection(delta) {
    var count = root.listedGames.length
    if (count === 0) { root.selectedIndex = -1; return }
    if (root.selectedIndex < 0) root.selectedIndex = delta > 0 ? 0 : count - 1
    else root.selectedIndex = Math.max(0, Math.min(count - 1, root.selectedIndex + delta))
    var game = root.listedGames[root.selectedIndex]
    for (var r = 0; r < root.rows.length; r++) {
      if (root.rows[r].game === game) { listView.positionViewAtIndex(r, ListView.Contain); break }
    }
  }

  // Enter plays the selected row; with a single match there is nothing to pick
  // first, so it plays that one.
  function currentGames() { return root.gridMode ? root.gridGames : root.listedGames }

  function launchSelected() {
    var game = root.currentGames()[root.selectedIndex]
    if (!game && root.currentGames().length === 1) game = root.currentGames()[0]
    if (!game) return
    // Enter plays a game and presses the row's own button on everything else
    // (Unpack, Install, Remove archive): the keys reach the whole list, not just
    // its playable half.
    if (game.launch && game.launch.length > 0) root.launch(game)
    else if (game.action) root.act(game)
  }

  // Folded while nothing is being filtered: a search is a request to see the hits,
  // so it opens every section — without forgetting the folds.
  function folded(key) {
    return root.filter.trim() === "" && root.collapsed.indexOf(key) >= 0
  }

  function toggleSection(key) {
    if (!key) return
    var next = root.collapsed.slice()
    var at = next.indexOf(key)
    if (at >= 0) next.splice(at, 1)
    else next.push(key)
    root.setCollapsed(next)
  }

  // One writer for the fold list: every direction ends in the same file, and
  // --collapse "" is how the scanner is told that nothing is folded.
  function setCollapsed(list) {
    root.collapsed = list
    collapseProc.command = ["python3", root.helper, "--collapse", list.join(",")]
    collapseProc.running = true
  }

  // Each source's own mark. An icon theme without it draws nothing; the presence
  // of the file is what decides, not the key.
  function sourceIcon(key) {
    var names = { recent: "document-open-recent", steam: "steam", shortcuts: "steam",
                  lutris: "lutris",
                  heroic: "heroic", desktop: "applications-games", folders: "folder" }
    return names[key] ? Quickshell.iconPath(names[key], true) : ""
  }

  // A status light, not decoration: the theme has no green or amber, and a grey
  // accent next to muted grey text says nothing. Three literals earnt their keep.
  function compatColor(game) {
    var tier = (game && game.compat) ? String(game.compat.tier || "") : ""
    if (tier === "platinum" || tier === "gold") return root.themeAccent
    if (tier === "silver" || tier === "bronze") return root.themeDim
    if (tier === "borked") return Commons.Color.urgent
    return root.themeDim
  }

  function compatWhy(game) {
    var c = game ? game.compat : undefined
    if (c === undefined) return ""
    var word = c.tier || "no reports yet"
    return "ProtonDB " + word + (c.total ? " · " + c.total + " report" + (c.total === 1 ? "" : "s") : "")
  }

  // Which engine starts this .exe, and the cycle the row's button walks. A
  // shortcut's auto is Steam's own mapping (read from config.vdf by the scanner),
  // so it shows as "Steam" rather than "Auto".
  function engineLabel(game) {
    if (!game || game.engine === undefined) return ""
    if (game.engine === "wine") return "Wine"
    if (game.engine === "steam") return "Steam"
    return "Proton"
  }

  function cycleEngine(game) {
    if (!game) return
    var order = ["auto", "proton", "wine"]
    var next = order[(order.indexOf(String(game.engineChoice || "auto")) + 1) % order.length]
    root.actionError = ""
    engineProc.command = ["python3", root.helper, "--engine", game.id, next]
    engineProc.running = true
  }

  // The row's own button: Unpack, Install <game>, or Remove archive.
  function act(game) {
    if (!game) return
    if (game.remove) {
      root.removeWhat = "archive"
      root.removeTarget = game
      removeConfirm.visible = true
      return
    }
    if (!game.run || game.run.length === 0) return
    Quickshell.execDetached(game.run)
    // The helper writes state=running before it starts working, and the poll
    // takes over from there.
    settleTimer.restart()
  }

  // The game folder, not the download: the dialog is the same question about a
  // different path, and it is the only thing in this panel that can destroy a game.
  function askRemoveGame(game) {
    if (!game || !game.removeGame) return
    root.removeWhat = "game"
    root.removeTarget = game
    removeConfirm.visible = true
  }

  function confirmRemove(mode) {
    var target = root.removeTarget
    root.removeTarget = null
    removeConfirm.visible = false
    // The dialog had the keyboard; give it back, or typing after a cancel goes
    // nowhere.
    Qt.callLater(function() { filterField.forceActiveFocus() })
    if (mode === "cancel" || !target) return
    var spec = root.removeWhat === "game" ? target.removeGame
      : root.removeWhat === "prefix" ? target.removePrefix
      : target.remove
    if (!spec) return
    var argv = (mode === "delete") ? spec.delete : spec.trash
    if (argv && argv.length > 0) Quickshell.execDetached(argv)
    settleTimer.restart()
  }

  // ── Folders: pick them here, no CLI ──────────────────────────────────
  // A comma string in the settings, a trimmed list in the panel. Anything
  // else (a payload from a test, an array) is accepted too.
  function parseList(value) {
    if (value === undefined || value === null) return []
    var raw = (typeof value === "string") ? value.split(",") : value
    var out = []
    for (var i = 0; i < raw.length; i++) {
      var item = String(raw[i]).trim()
      if (item !== "" && out.indexOf(item) < 0) out.push(item)
    }
    return out
  }

  function homePath() {
    var opts = {}
    try { opts = JSON.parse(root.optionsJson) } catch (e) { }
    return String(opts.home || "")
  }

  // Show a path the way the settings carry it: home as ~.
  function prettyPath(path) {
    var home = homePath()
    if (home !== "" && path.indexOf(home + "/") === 0) return "~" + path.substring(home.length)
    var m = String(path).match("^/home/[^/]+")
    return m ? "~" + path.substring(m[0].length) : path
  }

  function setFolders(list) {
    foldersList = list
    var value = list.join(",")
    // The shell owns the settings; writing them is the CLI's job, and the
    // widget re-reads them from shell.json and rescans (onSettingsChanged).
    setProc.command = ["omarchy", "bar", "set", root.pluginId, "folders", value]
    setProc.running = true
    // The panel scans with what it just picked even before that lands.
    try {
      var opts = JSON.parse(root.optionsJson)
      opts.folders = value
      optionsJson = JSON.stringify(opts)
    } catch (e) { }
    rescan()
  }

  // Hiding is the bar's setting, written the way the folder list is: the shell
  // owns it, and the widget re-reads it from shell.json.
  function setHidden(list) {
    hiddenList = list
    var value = list.join(",")
    setProc.command = ["omarchy", "bar", "set", root.pluginId, "hiddenIds", value]
    setProc.running = true
    try {
      var opts = JSON.parse(root.optionsJson)
      opts.hidden = list
      optionsJson = JSON.stringify(opts)
    } catch (e) { }
    rescan()
  }

  function hide(game) {
    // A Recent row is the same game under another section: hiding it must hide the
    // row it repeats, and it carries the same id.
    if (!game || !game.id) return
    if (hiddenList.indexOf(game.id) >= 0) return
    setHidden(hiddenList.concat([game.id]))
  }

  // ── Sources: the same write, for the one setting the terminal owned ──
  // Written the way folders and hidden ids are. An empty list is a choice the
  // scanner must honour, so the empty string goes through like any other value.
  readonly property var allSources: ["steam", "shortcuts", "lutris", "heroic", "desktop", "folders"]

  function sourcesList() {
    var opts = {}
    try { opts = JSON.parse(root.optionsJson) } catch (e) { }
    var raw = opts.sources
    if (raw === undefined || raw === null || raw === "") return root.allSources.slice()
    var list = (typeof raw === "string") ? raw.split(",") : raw
    var out = []
    for (var i = 0; i < list.length; i++) {
      var s = String(list[i]).trim()
      if (s !== "" && out.indexOf(s) < 0) out.push(s)
    }
    return out
  }

  function setSources(list) {
    var value = list.join(",")
    setProc.command = ["omarchy", "bar", "set", root.pluginId, "sources", value]
    setProc.running = true
    try {
      var opts = JSON.parse(root.optionsJson)
      opts.sources = value
      optionsJson = JSON.stringify(opts)
    } catch (e) { }
    rescan()
  }

  function toggleSource(key) {
    var list = root.sourcesList()
    var at = list.indexOf(key)
    if (at >= 0) list.splice(at, 1)
    else list.push(key)
    setSources(list)
  }

  // ── Hidden rows: the way back from Hide, without a terminal ──────────
  // One extra scan with `hidden` removed answers "what is hidden"; the main
  // list is never touched by it. Unhide writes the bar setting like Hide does.
  property var hiddenGames: []
  property bool hiddenOpen: false

  function openHidden() {
    hiddenOpen = true
    var opts = {}
    try { opts = JSON.parse(root.optionsJson) } catch (e) { }
    opts.hidden = []
    hiddenScanProc.command = ["python3", root.helper, JSON.stringify(opts)]
    hiddenScanProc.running = true
  }

  function closeHidden() { hiddenOpen = false }

  function unhide(game) {
    if (!game || !game.id) return
    setHidden(hiddenList.filter(function(id) { return id !== game.id }))
    hiddenGames = hiddenGames.filter(function(g) { return g.id !== game.id })
  }

  function unhideAll() {
    setHidden([])
    hiddenGames = []
  }

  // The folder's other starters, cycled like the engine button cycles. The
  // scanner keeps the pick in starters.json; "" would mean the rank's guess,
  // and this button only exists where there is a choice to make.
  function cycleStarter(game) {
    if (!game || !game.starters || game.starters.length < 2 || !game.starterFolder) return
    var current = String(game.id || "").replace(/^file:/, "")
    var at = -1
    for (var i = 0; i < game.starters.length; i++) {
      if (String(game.starters[i]) === current) { at = i; break }
    }
    var next = game.starters[(at + 1) % game.starters.length]
    root.actionError = ""
    starterProc.command = ["python3", root.helper, "--starter",
      JSON.stringify({ folder: game.starterFolder, path: next })]
    starterProc.running = true
  }

  // The prefix an installer made, asked about the same way an unpacked folder
  // is: saves in drive_c go with it, and the dialog has to say so.
  function askRemovePrefix(game) {
    if (!game || !game.removePrefix) return
    root.removeWhat = "prefix"
    root.removeTarget = game
    removeConfirm.visible = true
  }

  function addFolder(folder) {
    var path = String(folder || "")
    if (path.indexOf("file://") === 0) path = path.substring(7)
    try { path = decodeURIComponent(path) } catch (e) { }
    // A trailing slash is the same folder as no slash: FolderDialog sends one.
    while (path.length > 1 && path.charAt(path.length - 1) === "/") path = path.slice(0, -1)
    if (path === "" || foldersList.indexOf(path) >= 0) return
    setFolders(foldersList.concat([path]))
  }

  function removeFolder(folder) {
    setFolders(foldersList.filter(function(f) { return f !== folder }))
  }

  // The picker lives in the window (a Qt dialog needs the window that opens
  // it), and the button goes through here so a test can open it too.
  function openFolderPicker() {
    folderDialog.open()
  }

  Process {
    id: setProc
    running: false
    stderr: StdioCollector { id: setErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode === 0) return
      root.scanError = "could not save the setting (exit " + exitCode + ")"
        + (setErr.text ? ": " + String(setErr.text).trim() : "")
    }
  }

  Process {
    id: scanProc
    running: false
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyScan(text)
    }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.scanning = false
        root.scanError = "scan failed (exit " + exitCode + ")"
      }
    }
  }

  // The hidden-rows look-up: the same scan with nothing hidden, kept apart
  // from the main list so opening the overlay never reshapes it.
  Process {
    id: hiddenScanProc
    running: false
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: function(text) {
        try {
          var data = JSON.parse(String(text).trim())
          var shown = {}
          for (var i = 0; i < root.games.length; i++) shown[root.games[i].id] = true
          root.hiddenGames = (data.games || []).filter(function(g) {
            return root.hiddenList.indexOf(g.id) >= 0 && !shown[g.id]
          })
        } catch (e) { root.hiddenGames = [] }
      }
    }
  }

  // The folder's starter pick, written like the engine choice, then rescanned.
  Process {
    id: starterProc
    running: false
    stderr: StdioCollector { id: starterErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.actionError = "could not save the starter choice (exit " + exitCode + ")"
          + (starterErr.text ? ": " + String(starterErr.text).trim() : "")
      }
      root.rescan()
    }
  }

  // A URI handler that refuses (no steam:// owner, a broken gio) says so on
  // stderr; without this the panel closed and nothing at all happened.
  Process {
    id: launchProc
    running: false
    stderr: StdioCollector { id: launchErr; waitForEnd: true }
    onExited: function(exitCode) {
      launchSettle.stop()
      if (exitCode === 0) { root.close(); return }
      root.actionError = "could not start " + root.launchName + " (exit " + exitCode + ")"
        + (launchErr.text ? ": " + String(launchErr.text).trim() : "")
    }
  }

  // A handler hands off and exits at once; one still running after this is the
  // game itself (Hermic, Steam's shim), which started fine.
  Timer {
    id: launchSettle
    interval: 700
    repeat: false
    onTriggered: root.close()
  }

  // The engine choice is one line in a file the scanner reads: write it, then
  // rescan, so the row's argv and its label change together.
  Process {
    id: engineProc
    running: false
    stderr: StdioCollector { id: engineErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.actionError = "could not save the engine choice (exit " + exitCode + ")"
          + (engineErr.text ? ": " + String(engineErr.text).trim() : "")
      }
      root.rescan()
    }
  }

  // The one-off pass that lists the archives; it makes the panel rescan, so a
  // new download turns into a row without the panel ever waiting for it.
  Process {
    id: classifyProc
    running: false
    stderr: StdioCollector { id: classifyErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.actionError = "the archive pass failed (exit " + exitCode + ")"
          + (classifyErr.text ? ": " + String(classifyErr.text).trim() : "")
      }
      root.rescan()
    }
  }

  // The one-off pass that fetches covers for folder rows; a miss is remembered,
  // so the next open asks nothing.
  Process {
    id: coversProc
    running: false
    stderr: StdioCollector { id: coversErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.actionError = "the cover pass failed (exit " + exitCode + ")"
          + (coversErr.text ? ": " + String(coversErr.text).trim() : "")
      }
      root.rescan()
    }
  }

  // What each game folder takes on disk, filled in behind the list and remembered
  // by folder mtime, so it is measured once and not on every open.
  Process {
    id: sizesProc
    running: false
    stderr: StdioCollector { id: sizesErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.actionError = "the size pass failed (exit " + exitCode + ")"
          + (sizesErr.text ? ": " + String(sizesErr.text).trim() : "")
      }
      root.rescan()
    }
  }

  // One game's launch arguments: written to args.json, and the row comes back with
  // them on the end of its own argv.
  Process {
    id: argsProc
    running: false
    stderr: StdioCollector { id: argsErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.actionError = "the arguments were not saved"
          + (argsErr.text ? ": " + String(argsErr.text).trim() : "")
      }
      root.rescan()
    }
  }

  // Folding is written down as it happens and needs no rescan: the panel already
  // shows the new shape.
  Process {
    id: collapseProc
    running: false
  }

  // The pass that asks ProtonDB, one appid at a time; it exits at once when the
  // cache is fresh, so this costs nothing on a normal open.
  Process {
    id: compatProc
    running: false
    stderr: StdioCollector { id: compatErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.actionError = "the ProtonDB pass failed (exit " + exitCode + ")"
          + (compatErr.text ? ": " + String(compatErr.text).trim() : "")
      }
      root.rescan()
    }
  }

  // A row that is unpacking or installing: keep the status fresh.
  Timer {
    interval: 2000
    repeat: true
    running: root.hasBusy
    onTriggered: root.rescan()
  }

  // One look shortly after a click, before the helper has written its state.
  Timer {
    id: settleTimer
    interval: 800
    repeat: false
    onTriggered: root.rescan()
  }

  FloatingWindow {
    id: window
    title: "GameShelf"
    // One width for both views: a grid has no text to measure itself against, and a
    // grid that sizes from its own content opened the panel across the whole screen.
    implicitWidth: 900
    implicitHeight: 620
    minimumSize: Qt.size(460, 380)
    color: root.themeBg
    visible: root.opened

    onVisibleChanged: {
      if (visible) {
        // The filter has the keyboard: the panel exists to be typed into.
        Qt.callLater(function() { filterField.forceActiveFocus() })
        return
      }
      if (root.opened) root.close()
    }

    Item {
      id: content
      anchors.fill: parent
      focus: true
      // Escape cancels the remove dialog first; the panel stays open behind it,
      // because a press aimed at the dialog must not close the whole panel.
      Keys.onEscapePressed: {
        if (removeConfirm.visible) root.confirmRemove("cancel")
        else root.close()
      }

      ColumnLayout {
        anchors.fill: parent
        anchors.margins: Style.space(16)
        spacing: Style.space(8)

        // ── Header ──────────────────────────────────────────────────
        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(10)

          Rectangle {
            Layout.preferredWidth: 32
            Layout.preferredHeight: 32
            radius: 6
            color: root.themeAccent
            Text {
              textFormat: Text.PlainText
              anchors.centerIn: parent
              text: String.fromCodePoint(0xF0B82)
              color: root.themeBg
              font.family: root.fontFamily
              font.pixelSize: 17
            }
          }

          ColumnLayout {
            Layout.fillWidth: true
            spacing: 1
            Text {
              textFormat: Text.PlainText
              text: "GameShelf"
              color: root.themeFg
              font.family: root.fontFamily
              font.pixelSize: Style.font.subtitle
              font.bold: true
            }
            Text {
              textFormat: Text.PlainText
              text: {
                if (root.scanning && root.games.length === 0) return "Scanning…"
                if (root.games.length === 0) return "No games found in the selected sources"
                if (root.filter.trim() !== "") {
                  return root.visibleGames.length + " of " + root.games.length + " games match"
                }
                var n = root.games.length
                return n + " game" + (n === 1 ? "" : "s") + " · grouped by launcher"
              }
              color: root.themeDim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          Button {
            text: root.gridMode ? "List" : "Cards"
            foreground: root.themeDim
            tooltipText: root.gridMode
              ? "One row per game, grouped by launcher"
              : "Browse by picture: icons with the title under them"
            onClicked: root.setView(root.gridMode ? "list" : "cards")
          }

          Button {
            text: "Refresh"
            foreground: root.themeFg
            tooltipText: "Scan the sources again"
            onClicked: root.rescan()
          }

          Button {
            text: "Close"
            foreground: root.themeFg
            tooltipText: "Close (Esc)"
            onClicked: root.close()
          }
        }

        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: root.lineColor }

        // ── Filter: with every source on, the list is longer than the panel
        TextField {
          id: filterField
          Layout.fillWidth: true
          placeholderText: "Type to filter " + root.games.length + " games"
          onTextChanged: { root.filter = text; root.selectedIndex = -1; root.pendingRestore = false }
          // Ctrl walks sections and folds them; a bare arrow still moves the caret
          // and the list, which is what the field is for.
          Keys.onUpPressed: function(event) {
            if (event.modifiers & Qt.ControlModifier) root.moveSection(-1)
            else if (root.gridMode) root.moveGrid(-root.gridColumns)
            else root.moveSelection(-1)
          }
          Keys.onDownPressed: function(event) {
            if (event.modifiers & Qt.ControlModifier) root.moveSection(1)
            else if (root.gridMode) root.moveGrid(root.gridColumns)
            else root.moveSelection(1)
          }
          Keys.onLeftPressed: function(event) {
            // Shift alone selects text in this field; the two modifiers together do
            // not mean anything to a caret, so that is where fold-all lives.
            if ((event.modifiers & Qt.ControlModifier) && (event.modifiers & Qt.ShiftModifier)) { root.foldAllSections(); event.accepted = true }
            else if (event.modifiers & Qt.ControlModifier) { root.foldAtCursor(false); event.accepted = true }
            else if (root.gridMode) { root.moveGrid(-1); event.accepted = true }
            else event.accepted = false
          }
          Keys.onRightPressed: function(event) {
            if ((event.modifiers & Qt.ControlModifier) && (event.modifiers & Qt.ShiftModifier)) { root.openAllSections(); event.accepted = true }
            else if (event.modifiers & Qt.ControlModifier) { root.foldAtCursor(true); event.accepted = true }
            else if (root.gridMode) { root.moveGrid(1); event.accepted = true }
            else event.accepted = false
          }
          // The row's hover buttons, on the keyboard: none of these keys mean
          // anything to a one-line field with Ctrl held.
          Keys.onPressed: function(event) {
            if (!(event.modifiers & Qt.ControlModifier)) return
            var game = root.currentGames()[root.selectedIndex]
            if (!game && event.key !== Qt.Key_R) return
            if (event.key === Qt.Key_H) { root.hide(game); event.accepted = true }
            else if (event.key === Qt.Key_O) { root.openFolder(game); event.accepted = true }
            else if (event.key === Qt.Key_E) { root.askArgs(game); event.accepted = true }
            else if (event.key === Qt.Key_S) { root.askSetup(game); event.accepted = true }
            else if (event.key === Qt.Key_R) { root.rescan(); event.accepted = true }
          }
          Keys.onReturnPressed: root.launchSelected()
          Keys.onEnterPressed: root.launchSelected()
          // Grid browsing ends: Home/End are the first and last card, PgUp/PgDn
          // three rows at a time — the same jumps the list view gives its own
          // field. Accepted so the field's caret does not also move.
          Keys.onHomePressed: function(event) {
            if (root.gridMode) { root.moveGrid(-root.gridGames.length); event.accepted = true }
          }
          Keys.onEndPressed: function(event) {
            if (root.gridMode) { root.moveGrid(root.gridGames.length); event.accepted = true }
          }
          Keys.onPageDownPressed: function(event) {
            if (root.gridMode) { root.moveGrid(3 * root.gridColumns); event.accepted = true }
          }
          Keys.onPageUpPressed: function(event) {
            if (root.gridMode) { root.moveGrid(-3 * root.gridColumns); event.accepted = true }
          }
          // Escape empties the field first, and only then closes the panel — but
          // while the remove dialog is up the press belongs to that dialog.
          Keys.onEscapePressed: function(event) {
            if (removeConfirm.visible) { event.accepted = false; return }
            if (text !== "") { text = ""; event.accepted = true }
            else event.accepted = false
          }
        }

        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          visible: root.shownError !== ""
          text: root.shownError
          color: root.themeUrgent
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }

        // ── Game list, grouped by source ────────────────────────────
        // Where you are in the list. A section's header scrolls away with its rows,
        // and on a hundred-row section the name is what you lose track of; the
        // strip only appears while that is true. Clicking it folds the section.
        RowLayout {
          id: hereBar
          Layout.fillWidth: true
          spacing: Style.space(6)
          readonly property string key: root.hereSection()
          visible: !root.gridMode && key !== ""

          Image {
            readonly property string mark: root.sourceIcon(hereBar.key)
            visible: mark !== ""
            source: mark
            sourceSize.width: Style.space(13)
            sourceSize.height: Style.space(13)
            fillMode: Image.PreserveAspectFit
            asynchronous: true
          }

          Text {
            textFormat: Text.PlainText
            text: hereBar.key === "" ? ""
              : "\u25b4  " + (root.sectionLabels[hereBar.key] || hereBar.key)
                + "  \u00b7  " + root.sectionCount(hereBar.key)
            color: root.themeDim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          TapHandler {
            cursorShape: Qt.PointingHandCursor
            enabled: hereBar.visible
            onTapped: root.toggleSection(hereBar.key)
          }
        }

        // The same games as cards: a bigger picture, the title under it, for
        // browsing rather than reading. Sections and folds are list ideas, so the
        // grid is one flat run in section order.
        GridView {
          id: gridView
          visible: root.gridMode
          Layout.fillWidth: true
          Layout.fillHeight: true
          clip: true
          cellWidth: Style.space(118)
          cellHeight: Style.space(150)
          model: root.gridGames
          cacheBuffer: Style.space(300)
          ScrollBar.vertical: ScrollBar {}
          onWidthChanged: root.gridColumns = Math.max(1, Math.floor(width / cellWidth))
          Component.onCompleted: root.gridColumns = Math.max(1, Math.floor(width / cellWidth))

          delegate: Item {
            id: card
            width: gridView.cellWidth
            height: gridView.cellHeight
            readonly property var game: modelData

            Rectangle {
              anchors.fill: parent
              anchors.margins: Style.space(4)
              radius: Style.cornerRadius
              color: (cardHover.hovered || root.selectedIndex === index)
                ? Qt.rgba(root.themeFg.r, root.themeFg.g, root.themeFg.b, 0.07)
                : root.surfaceBg
              border.color: root.selectedIndex === index ? root.themeAccent : root.lineColor
              border.width: 1

              HoverHandler { id: cardHover }
              TapHandler { onTapped: root.launch(card.game) }

              ColumnLayout {
                anchors.fill: parent
                anchors.margins: Style.space(8)
                spacing: Style.space(5)

                Item {
                  Layout.fillWidth: true
                  Layout.preferredHeight: Style.space(92)
                  Image {
                    anchors.centerIn: parent
                    width: Style.space(88)
                    height: Style.space(88)
                    visible: !!card.game && !!(card.game.iconFile || card.game.iconName)
                    source: {
                      if (!card.game) return ""
                      if (card.game.iconFile) return "file://" + card.game.iconFile
                      if (card.game.iconName) return Quickshell.iconPath(card.game.iconName, true)
                      return ""
                    }
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: true
                  }
                  // No picture: the same quiet tile the row uses, at card size.
                  Rectangle {
                    anchors.centerIn: parent
                    width: Style.space(88)
                    height: Style.space(88)
                    visible: !(card.game && (card.game.iconFile || card.game.iconName))
                    radius: Style.cornerRadius
                    color: Qt.rgba(root.themeFg.r, root.themeFg.g, root.themeFg.b, 0.06)
                    Text {
                      textFormat: Text.PlainText
                      anchors.centerIn: parent
                      text: card.game ? String(card.game.name || "?").trim().charAt(0).toUpperCase() : ""
                      color: root.themeDim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.heading
                    }
                  }
                }

                Text {
                  textFormat: Text.PlainText
                  Layout.fillWidth: true
                  text: card.game ? String(card.game.name || card.game.id) : ""
                  color: root.themeFg
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  horizontalAlignment: Text.AlignHCenter
                  wrapMode: Text.Wrap
                  maximumLineCount: 2
                  elide: Text.ElideRight
                }
              }
            }
          }
        }

        ListView {
          id: listView
          // The list comes back where it was: Recent put ten rows on top, and a
          // reopen at the top of 107 rows is a scroll you already did.
          onCountChanged: {
            if (root.pendingRestore && count > 0) {
              root.pendingRestore = false
              contentY = Math.min(root.scrollMemory, Math.max(0, contentHeight - height))
            }
          }
          visible: !root.gridMode
          Layout.fillWidth: true
          Layout.fillHeight: true
          clip: true
          spacing: Style.space(6)
          model: root.rows
          ScrollBar.vertical: ScrollBar {}

          // One delegate for both kinds of row: a Loader would create the item
          // in its own context, where the delegate's modelData is not visible
          // (measured: every header and name rendered as "undefined").
          delegate: Item {
            id: delegateRoot
            width: listView.width
            readonly property bool isHeader: modelData !== undefined && modelData.header !== undefined
            readonly property var game: (modelData && modelData.game) ? modelData.game : null
            readonly property bool selected: delegateRoot.game !== null && modelData.pos === root.selectedIndex
            implicitHeight: isHeader ? headerLabel.implicitHeight + Style.space(6) : rowCard.height

            // The header is the fold control: icon, name, count, and a caret that
            // says which way the section goes.
            RowLayout {
              id: headerLabel
              visible: delegateRoot.isHeader
              anchors.left: parent.left
              anchors.bottom: parent.bottom
              spacing: Style.space(6)

              Image {
                readonly property string mark: delegateRoot.isHeader ? root.sourceIcon(modelData.key) : ""
                visible: mark !== ""
                source: mark
                sourceSize.width: Style.space(14)
                sourceSize.height: Style.space(14)
                fillMode: Image.PreserveAspectFit
                asynchronous: true
              }

              Text {
                textFormat: Text.PlainText
                text: delegateRoot.isHeader
                  ? (root.folded(modelData.key) ? "\u25b8  " : "\u25be  ") + modelData.header + "  \u00b7  " + modelData.count
                  : ""
                color: root.folded(modelData.key) ? root.themeDim : root.themeAccent
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
              }

              TapHandler {
                cursorShape: Qt.PointingHandCursor
                enabled: delegateRoot.isHeader
                onTapped: root.toggleSection(modelData.key)
              }
            }

            Rectangle {
              id: rowCard
              visible: !delegateRoot.isHeader
              width: parent.width
              height: Math.max(56, rowLayout.implicitHeight + Style.space(12))
              radius: Style.cornerRadius
              color: (rowHover.hovered || delegateRoot.selected)
                ? Qt.rgba(root.themeFg.r, root.themeFg.g, root.themeFg.b, 0.07)
                : root.surfaceBg
              border.color: delegateRoot.selected ? root.themeAccent : root.lineColor
              border.width: 1

              HoverHandler { id: rowHover }

              // The id is what hiddenIds takes, and nothing else in the panel
              // shows it; the hover is where it costs no layout.
              PanelToolTip {
                visible: rowHover.hovered && delegateRoot.game !== null
                text: {
                  if (!delegateRoot.game) return ""
                  var why = root.compatWhy(delegateRoot.game)
                  // The id is what hiddenIds takes, and nothing else shows it; the
                  // hover is where both facts cost no layout.
                  return (why ? why + " · " : "") + String(delegateRoot.game.id)
                }
              }

              RowLayout {
                id: rowLayout
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Style.space(12)
                anchors.rightMargin: Style.space(10)
                spacing: Style.space(10)

                Item {
                  id: iconSlot
                  // A game that knows its own picture shows it; one that does not gets
                  // its initial on a quiet square, so every row starts on the same
                  // edge and 23 blank rows stop looking like missing pieces.
                  readonly property var g: delegateRoot.game
                  readonly property bool hasArt: !!g && !!(g.iconFile || g.iconName)
                  visible: !!g
                  Layout.preferredWidth: Style.space(22)
                  Layout.preferredHeight: Style.space(22)
                  Rectangle {
                    anchors.fill: parent
                    visible: !iconSlot.hasArt
                    radius: Style.space(4)
                    // 16 % of the muted token was 1.09:1 — a tile you could not see.
                    color: Qt.rgba(root.themeFg.r, root.themeFg.g, root.themeFg.b, 0.06)
                  }
                  Text {
                    textFormat: Text.PlainText
                    anchors.centerIn: parent
                    visible: !iconSlot.hasArt
                    text: iconSlot.g ? String(iconSlot.g.name || "?").trim().charAt(0).toUpperCase() : ""
                    color: root.themeDim
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                  }
                  Image {
                    anchors.fill: parent
                    source: {
                      if (!iconSlot.g) return ""
                      if (iconSlot.g.iconFile) return "file://" + iconSlot.g.iconFile
                      if (iconSlot.g.iconName) return Quickshell.iconPath(iconSlot.g.iconName, true)
                      return ""
                    }
                    // Square crop: a square app icon is unaffected, and Steam's
                    // portrait art loses its edges instead of its middle.
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: true
                  }
                }

                // ProtonDB's verdict where the row has one: the theme's accent
                // for "it works", muted for caveats, red for borked. No verdict,
                // no dot — a wrong colour is worse than none.
                Rectangle {
                  visible: delegateRoot.game !== null && delegateRoot.game.compat !== undefined
                  implicitWidth: Style.space(7)
                  implicitHeight: Style.space(7)
                  radius: width / 2
                  color: root.compatColor(delegateRoot.game)
                  Layout.alignment: Qt.AlignVCenter
                }

                ColumnLayout {
                  Layout.fillWidth: true
                  spacing: 1
                  Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: delegateRoot.game ? (delegateRoot.game.name || delegateRoot.game.id) : ""
                    color: root.themeFg
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.bold: true
                    elide: Text.ElideRight
                  }
                  Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: delegateRoot.game ? String(delegateRoot.game.detail || "") : ""
                    color: root.themeDim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    elide: Text.ElideRight
                  }
                }

                // What it takes on disk, right-aligned: a number to scan down a
                // column, not the tail of an elided path. The theme font is
                // monospace, so the digits already line up.
                Text {
                  textFormat: Text.PlainText
                  visible: delegateRoot.game && !!delegateRoot.game.size
                  Layout.preferredWidth: Style.space(62)
                  horizontalAlignment: Text.AlignRight
                  text: delegateRoot.game ? String(delegateRoot.game.size || "") : ""
                  color: root.themeDim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                }

                Text {
                  textFormat: Text.PlainText
                  visible: delegateRoot.game && !!delegateRoot.game.status
                  text: delegateRoot.game ? String(delegateRoot.game.status || "") : ""
                  color: delegateRoot.game && root.stateInfo(delegateRoot.game).urgent
                    ? root.themeUrgent : root.themeDim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }

                Button {
                  visible: delegateRoot.game && !!delegateRoot.game.action
                  enabled: delegateRoot.game && !root.stateInfo(delegateRoot.game).busy
                  text: delegateRoot.game ? String(delegateRoot.game.action || "") : ""
                  foreground: root.themeFg
                  bordered: true
                  tooltipText: delegateRoot.game ? String(delegateRoot.game.action || "") : ""
                  onClicked: root.act(delegateRoot.game)
                }

                // A duplicate title's loser hands over its button here, so one row
                // can still offer both Unpack and Install.
                Repeater {
                  model: delegateRoot.game && delegateRoot.game.extraActions
                    ? delegateRoot.game.extraActions : []
                  Button {
                    text: String(modelData.label || "")
                    foreground: root.themeDim
                    bordered: true
                    tooltipText: String(modelData.label || "")
                    onClicked: {
                      root.actionError = ""
                      Quickshell.execDetached(modelData.run)
                      settleTimer.restart()
                    }
                  }
                }

                // Deleting the game itself, not the download: it exists because we
                // unpacked it, so it is ours to remove — behind the same dialog.
                Button {
                  visible: delegateRoot.game && !!delegateRoot.game.removeGame
                  text: "Remove game"
                  foreground: Commons.Color.urgent
                  bordered: true
                  tooltipText: "Delete the unpacked folder in the games dir"
                  onClicked: root.askRemoveGame(delegateRoot.game)
                }

                // The installer's prefix: the saves Proton keeps in drive_c go
                // with it, which is why it asks through the same dialog.
                Button {
                  visible: delegateRoot.game && !!delegateRoot.game.removePrefix
                  text: "Remove prefix"
                  foreground: Commons.Color.urgent
                  bordered: true
                  tooltipText: "Delete this game's Wine/Proton prefix (saves inside drive_c go with it)"
                  onClicked: root.askRemovePrefix(delegateRoot.game)
                }

                // Which of the folder's starters starts it: the rank's guess,
                // or the folder's own pick. Only where there is a choice.
                Button {
                  visible: delegateRoot.game && !!delegateRoot.game.starters
                            && delegateRoot.game.starters.length > 1
                  text: "Starter"
                  foreground: root.themeDim
                  bordered: true
                  tooltipText: delegateRoot.game
                    ? "Start with: " + String(delegateRoot.game.id || "").replace(/^file:/, "")
                    : ""
                  onClicked: root.cycleStarter(delegateRoot.game)
                }

                // Hiding is the one setting the panel could not reach before: it is
                // reversible in the same place, and only shown while you can see
                // which row you are hiding.
                Button {
                  // Always in the layout: visible:false made RowLayout re-elide the
                  // name on hover, so the text moved under the cursor.
                  visible: delegateRoot.game !== null
                  enabled: rowHover.hovered
                  opacity: rowHover.hovered ? 1 : 0
                  Behavior on opacity { NumberAnimation { duration: 120 } }
                  text: "Hide"
                  foreground: root.themeDim
                  tooltipText: "Hide this row from the list"
                  onClicked: root.hide(delegateRoot.game)
                }

                // Saves, mods, logs: the folder the game lives in, opened where you
                // can see the row that names it.
                Button {
                  visible: !!delegateRoot.game && !!delegateRoot.game.folder
                  enabled: rowHover.hovered
                  opacity: rowHover.hovered ? 1 : 0
                  Behavior on opacity { NumberAnimation { duration: 120 } }
                  text: "Folder"
                  foreground: root.themeDim
                  tooltipText: "Open " + (delegateRoot.game ? delegateRoot.game.folder : "")
                  onClicked: root.openFolder(delegateRoot.game)
                }

                // Steam keeps launch options per game; a row that starts a real argv
                // gets the same, on the end of that argv.
                Button {
                  visible: !!delegateRoot.game && !!delegateRoot.game.launch
                           && String(delegateRoot.game.launch[0] || "").charAt(0) === "/"
                  enabled: rowHover.hovered
                  opacity: rowHover.hovered ? 1 : 0
                  Behavior on opacity { NumberAnimation { duration: 120 } }
                  text: "Args"
                  foreground: root.themeDim
                  tooltipText: delegateRoot.game && delegateRoot.game.args
                    ? "Arguments: " + delegateRoot.game.args : "Add launch arguments"
                  onClicked: root.askArgs(delegateRoot.game)
                }

                // A runtime the game wants and the log could not name: one
                // winetricks verb into this game's prefix, by hand.
                Button {
                  visible: !!delegateRoot.game && !!delegateRoot.game.launch
                           && String(delegateRoot.game.launch[0] || "").charAt(0) === "/"
                           && delegateRoot.game.engine !== undefined
                  enabled: rowHover.hovered
                  opacity: rowHover.hovered ? 1 : 0
                  Behavior on opacity { NumberAnimation { duration: 120 } }
                  text: "Setup"
                  foreground: root.themeDim
                  tooltipText: "Install a runtime (a winetricks verb) into this game's prefix"
                  onClicked: root.askSetup(delegateRoot.game)
                }

                // Which engine starts this .exe: Wine, Proton, or Steam's own
                // choice for a shortcut. One per game — a title that only works
                // one way is a per-game thing.
                Button {
                  visible: delegateRoot.game !== null && delegateRoot.game.engine !== undefined
                  text: root.engineLabel(delegateRoot.game)
                  foreground: root.themeDim
                  bordered: true
                  tooltipText: delegateRoot.game && delegateRoot.game.engineChoice === "auto"
                    ? "Auto — currently " + root.engineLabel(delegateRoot.game) + ", click to change"
                    : "Chosen for this game: " + root.engineLabel(delegateRoot.game) + ", click to change"
                  onClicked: root.cycleEngine(delegateRoot.game)
                }

                Button {
                  text: "Launch"
                  enabled: delegateRoot.game && delegateRoot.game.launch
                           && delegateRoot.game.launch.length > 0
                           && root.stateInfo(delegateRoot.game).launchable
                  foreground: root.themeAccent
                  selected: true
                  bordered: true
                  tooltipText: (delegateRoot.game && delegateRoot.game.launch
                                && delegateRoot.game.launch.length > 0
                                && root.stateInfo(delegateRoot.game).launchable)
                    ? "Start " + delegateRoot.game.name
                    : "Unpack or install it first"
                  onClicked: root.launch(delegateRoot.game)
                }
              }
            }
          }
        }

        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          visible: !root.scanning && root.games.length === 0 && root.scanError === ""
          horizontalAlignment: Text.AlignHCenter
          topPadding: Style.space(20)
          text: "Nothing found in the sources you selected."
          color: root.themeDim
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
        }

        // ── Folders: picked here, stored as a bar setting ───────────
        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: root.lineColor }

        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(8)

          Text {
            textFormat: Text.PlainText
            text: "Folders"
            color: root.themeDim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          Flow {
            Layout.fillWidth: true
            spacing: Style.space(6)

            Repeater {
              model: root.foldersList
              delegate: Rectangle {
                id: chip
                readonly property string folder: String(modelData)
                width: Math.min(chipRow.implicitWidth + Style.space(14), 240)
                height: Style.space(24)
                radius: Style.cornerRadius
                color: "transparent"
                border.color: root.lineColor
                border.width: 1

                RowLayout {
                  id: chipRow
                  anchors.fill: parent
                  anchors.leftMargin: Style.space(7)
                  anchors.rightMargin: Style.space(3)
                  spacing: Style.space(2)

                  Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: root.prettyPath(chip.folder)
                    color: root.themeFg
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideMiddle
                  }

                  Text {
                    textFormat: Text.PlainText
                    Layout.preferredWidth: Style.space(16)
                    text: String.fromCodePoint(0x00D7)
                    color: removeHover.hovered ? root.themeUrgent : root.themeDim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    HoverHandler { id: removeHover }
                    MouseArea {
                      anchors.fill: parent
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.removeFolder(chip.folder)
                    }
                  }
                }
              }
            }
          }

          Button {
            text: "+ Add"
            foreground: root.themeAccent
            bordered: true
            tooltipText: "Pick a folder that holds your game launchers"
            onClicked: root.openFolderPicker()
          }
        }

        // ── Sources: which launchers to scan, the same write as folders ──
        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(8)

          Text {
            textFormat: Text.PlainText
            text: "Sources"
            color: root.themeDim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          Flow {
            Layout.fillWidth: true
            spacing: Style.space(6)

            Repeater {
              model: root.allSources
              delegate: Button {
                readonly property string srcKey: String(modelData)
                readonly property bool on: root.sourcesList().indexOf(srcKey) >= 0
                text: root.sectionLabels[srcKey] || srcKey
                foreground: on ? root.themeFg : root.themeDim
                selected: on
                bordered: true
                tooltipText: on ? "Stop scanning " + (root.sectionLabels[srcKey] || srcKey)
                                 : "Start scanning " + (root.sectionLabels[srcKey] || srcKey)
                onClicked: root.toggleSource(srcKey)
              }
            }
          }

          Button {
            text: "Hidden (" + root.hiddenList.length + ")"
            foreground: root.themeDim
            bordered: true
            tooltipText: "Rows hidden with Hide, and how to bring one back"
            onClicked: root.openHidden()
          }
        }
      }

      // A Qt dialog needs the window that opens it, so the picker belongs to
      // this window, not to the panel object outside it.
      FolderDialog {
        id: folderDialog
        title: "Add a folder to scan"
        onAccepted: root.addFolder(folderDialog.selectedFolder)
      }

      // Remove archive asks first: the trash is one click and recoverable, a
      // permanent delete is a second, deliberate one.
      Rectangle {
        id: removeConfirm
        visible: false
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.45)
        // The dialog owns the keyboard while it is up: Enter takes the
        // recoverable path, Delete the permanent one, Escape nothing.
        focus: visible
        onVisibleChanged: if (visible) forceActiveFocus()
        Keys.onEscapePressed: root.confirmRemove("cancel")
        Keys.onReturnPressed: root.confirmRemove("trash")
        Keys.onEnterPressed: root.confirmRemove("trash")
        Keys.onDeletePressed: root.confirmRemove("delete")

        Rectangle {
          anchors.centerIn: parent
          width: Math.min(parent.width - Style.space(40), 440)
          height: confirmColumn.implicitHeight + Style.space(28)
          radius: Style.cornerRadius
          color: root.themeBg
          border.color: root.lineColor
          border.width: 1

          ColumnLayout {
            id: confirmColumn
            anchors.fill: parent
            anchors.margins: Style.space(16)
            spacing: Style.space(10)

            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: "Remove " + (root.removeTarget ? root.removeTarget.name : "") + "?"
              color: root.themeFg
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              font.bold: true
              elide: Text.ElideRight
            }
            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: root.removeWhat === "game"
                ? "This deletes the unpacked game folder, not the download. Enter takes the trash, Del deletes."
                : root.removeWhat === "prefix"
                ? "This deletes the game's Wine/Proton prefix. Saves kept inside drive_c go with it. Enter takes the trash, Del deletes."
                : "The unpacked game stays; only the download is removed. Enter takes the trash, Del deletes."
              color: root.themeDim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(8)

              Button {
                text: "To the trash"
                foreground: root.themeAccent
                selected: true
                bordered: true
                tooltipText: "Recoverable, the file lands in the trash"
                onClicked: root.confirmRemove("trash")
              }
              Button {
                text: "Delete permanently"
                foreground: root.themeUrgent
                bordered: true
                tooltipText: "Frees the disk now, cannot be undone"
                onClicked: root.confirmRemove("delete")
              }
              Item { Layout.fillWidth: true }
              Button {
                text: "Cancel"
                foreground: root.themeFg
                onClicked: root.confirmRemove("cancel")
              }
            }
          }
        }
      }

      // Launch arguments: one field, Enter saves, Escape leaves it as it was. The
      // same overlay as the remove dialog, because the panel has one of those.
      Rectangle {
        id: argsDialog
        visible: false
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.45)
        focus: visible
        onVisibleChanged: if (visible) argsField.forceActiveFocus()

        Rectangle {
          anchors.centerIn: parent
          width: Math.min(parent.width - Style.space(40), 440)
          height: argsColumn.implicitHeight + Style.space(28)
          radius: Style.cornerRadius
          color: root.themeBg
          border.color: root.lineColor
          border.width: 1

          ColumnLayout {
            id: argsColumn
            anchors.fill: parent
            anchors.margins: Style.space(16)
            spacing: Style.space(10)

            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: (root.argsTarget ? root.argsTarget.name : "") + " — launch arguments"
              color: root.themeFg
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              font.bold: true
              elide: Text.ElideRight
            }
            TextField {
              id: argsField
              Layout.fillWidth: true
              placeholderText: "-windowed -dx11"
              color: root.themeFg
              Keys.onReturnPressed: root.saveArgs()
              Keys.onEnterPressed: root.saveArgs()
              Keys.onEscapePressed: function(event) {
                argsDialog.visible = false
                root.argsTarget = null
                event.accepted = true
              }
            }
            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: "Added to the end of this game's own command line; empty removes them."
              color: root.themeDim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(8)
              Item { Layout.fillWidth: true }
              Button {
                text: "Cancel"
                foreground: root.themeFg
                onClicked: { argsDialog.visible = false; root.argsTarget = null }
              }
              Button {
                text: "Save"
                foreground: Commons.Color.accent
                onClicked: root.saveArgs()
              }
            }
          }
        }
      }

      // One winetricks verb into one game's prefix: the runtime the log could
      // not name. Same overlay shape as the args dialog.
      Rectangle {
        id: setupDialog
        visible: false
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.45)
        focus: visible
        onVisibleChanged: if (visible) setupField.forceActiveFocus()

        Rectangle {
          anchors.centerIn: parent
          width: Math.min(parent.width - Style.space(40), 440)
          height: setupColumn.implicitHeight + Style.space(28)
          radius: Style.cornerRadius
          color: root.themeBg
          border.color: root.lineColor
          border.width: 1

          ColumnLayout {
            id: setupColumn
            anchors.fill: parent
            anchors.margins: Style.space(16)
            spacing: Style.space(10)

            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: (root.setupTarget ? root.setupTarget.name : "") + " — install a runtime"
              color: root.themeFg
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              font.bold: true
              elide: Text.ElideRight
            }
            TextField {
              id: setupField
              Layout.fillWidth: true
              placeholderText: "vcrun2022"
              color: root.themeFg
              Keys.onReturnPressed: root.saveSetup()
              Keys.onEnterPressed: root.saveSetup()
              Keys.onEscapePressed: function(event) {
                setupDialog.visible = false
                root.setupTarget = null
                event.accepted = true
              }
            }
            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: "A winetricks verb (dotnet48, vcrun2022, d3dcompiler_47, xact). It runs in the background in this game's prefix."
              color: root.themeDim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(8)
              Item { Layout.fillWidth: true }
              Button {
                text: "Cancel"
                foreground: root.themeFg
                onClicked: { setupDialog.visible = false; root.setupTarget = null }
              }
              Button {
                text: "Install"
                foreground: Commons.Color.accent
                onClicked: root.saveSetup()
              }
            }
          }
        }
      }

      // Hidden rows: what Hide took away, with the way back in the same place.
      // The list comes from a scan with nothing hidden; this dialog never
      // touches the main list behind it.
      Rectangle {
        id: hiddenDialog
        visible: root.hiddenOpen
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.45)
        focus: visible
        onVisibleChanged: if (visible) forceActiveFocus()
        Keys.onEscapePressed: root.closeHidden()

        Rectangle {
          anchors.centerIn: parent
          width: Math.min(parent.width - Style.space(40), 520)
          height: Math.min(parent.height - Style.space(40), hiddenColumn.implicitHeight + Style.space(28))
          radius: Style.cornerRadius
          color: root.themeBg
          border.color: root.lineColor
          border.width: 1

          ColumnLayout {
            id: hiddenColumn
            anchors.fill: parent
            anchors.margins: Style.space(16)
            spacing: Style.space(8)

            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: "Hidden rows (" + root.hiddenGames.length + ")"
              color: root.themeFg
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              font.bold: true
            }

            ListView {
              Layout.fillWidth: true
              Layout.fillHeight: true
              clip: true
              model: root.hiddenGames
              delegate: RowLayout {
                width: parent.width
                spacing: Style.space(8)
                readonly property var hg: modelData
                Text {
                  textFormat: Text.PlainText
                  Layout.fillWidth: true
                  text: hg ? String(hg.name || hg.id) : ""
                  color: root.themeFg
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  elide: Text.ElideRight
                }
                Text {
                  textFormat: Text.PlainText
                  text: hg ? String(hg.source || "") : ""
                  color: root.themeDim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
                Button {
                  text: "Unhide"
                  foreground: root.themeAccent
                  bordered: true
                  tooltipText: "Show this row again"
                  onClicked: root.unhide(hg)
                }
              }
            }

            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              visible: root.hiddenGames.length === 0
              text: "Nothing is hidden."
              color: root.themeDim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(8)
              Button {
                text: "Unhide all"
                foreground: root.themeAccent
                bordered: true
                enabled: root.hiddenGames.length > 0
                tooltipText: "Show every hidden row again"
                onClicked: root.unhideAll()
              }
              Item { Layout.fillWidth: true }
              Button {
                text: "Close"
                foreground: root.themeFg
                onClicked: root.closeHidden()
              }
            }
          }
        }
      }
    }
  }
}
