import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// GameShelf bar widget: one icon for every game installed on this machine.
// Left click opens the launcher panel, right click toggles it. The panel does
// the launching; this widget only counts, so the icon can show a number.
BarWidget {
  id: root
  moduleName: "io.github.alexwest1981.gameshelf"

  // The helper sits next to this file; find it by position, not by plugin name,
  // so a renamed copy still works.
  readonly property string helper: Qt.resolvedUrl("scan-games.py").toString().replace("file://", "")

  property var games: []
  property string scanError: ""

  // A download that is not unpacked yet is a row, not a game: the icon counts
  // what you can actually start.
  readonly property int gameCount: {
    var n = 0
    for (var i = 0; i < games.length; i++) {
      // A Recent row is the same game again: counting it twice makes the icon lie.
      if (games[i].dupeOf) continue
      if (games[i].launch && games[i].launch.length > 0) n++
    }
    return n
  }
  // Under an hour it is minutes; under a minute it is nothing worth saying.
  function playedText(seconds) {
    if (seconds < 60) return ""
    if (seconds < 3600) return Math.round(seconds / 60) + "m"
    var h = Math.floor(seconds / 3600), m = Math.round((seconds % 3600) / 60)
    return h + "h" + (m > 0 ? " " + m + "m" : "")
  }
  readonly property string tooltip: {
    if (scanError !== "") return "GameShelf — " + scanError
    if (gameCount === 0) return "GameShelf — no games found"
    // What the number is made of: "100 games" never said whether they were folders
    // or Steam, and that decides where you go looking.
    var per = {}, names = []
    for (var i = 0; i < games.length; i++) {
      var g = games[i]
      if (g.dupeOf) continue            // a Recent row is the same game again
      if (!g.launch || g.launch.length === 0) continue
      var s = String(g.source || "?")
      if (!per[s]) { per[s] = 0; names.push(s) }
      per[s]++
    }
    names.sort()
    var parts = []
    for (var j = 0; j < names.length; j++) {
      var n = names[j]
      parts.push(per[n] + " " + n.charAt(0).toUpperCase() + n.slice(1))
    }
    // Played time, summed from the rows: a count says how much is there, not whether
    // any of it is used.
    var played = 0
    for (var k = 0; k < games.length; k++) {
      if (!games[k].dupeOf) played += Number(games[k].played || 0)
    }
    var spent = playedText(played)
    // A task in flight is the one thing a glance at the bar is for: name it
    // and how long it has been running, in the row's own words.
    var running = ""
    for (var r = 0; r < games.length; r++) {
      if (games[r].state === "running" && !games[r].dupeOf) {
        running = " · " + String(games[r].status || "working")
        break
      }
    }
    return "GameShelf — " + gameCount + " game" + (gameCount === 1 ? "" : "s")
      + " (" + parts.join(" · ") + ")"
      + (spent !== "" ? " · " + spent + " played" : "")
      + running
  }

  // Settings arrive as strings; the helper wants a JSON object. Built at scan
  // time, not as a property binding: a binding evaluated before the host hands
  // the widget its settings can stay empty, and an empty argument silently
  // makes the scanner fall back to its own defaults (measured: the widget's
  // scan ran with an empty argv[2] while the panel's worked).
  //
  // A key the settings do not carry is left out rather than filled in here: the
  // manifest and the scanner own their defaults, and a third copy in the widget
  // is the one that goes stale when either of them changes.
  function optionsJson() {
    var opts = { hidden: [] }
    var sources = settings ? settings.sources : undefined
    var folders = settings ? settings.folders : undefined
    var hidden = settings ? settings.hiddenIds : undefined
    var view = settings ? settings.view : undefined
    // "" is a real setting — the panel writes it when the last folder chip is
    // removed — so only undefined/null mean "use the scanner's default".
    if (sources !== undefined && sources !== null) opts.sources = String(sources)
    if (folders !== undefined && folders !== null) opts.folders = String(folders)
    if (view !== undefined && view !== null) opts.view = String(view)
    if (hidden !== undefined && hidden !== null) {
      opts.hidden = String(hidden).split(",").filter(function(s) { return s.trim() !== "" })
    }
    return JSON.stringify(opts)
  }

  // A vertical bar is a narrow column: take the bar's own thickness, so the glyph
  // keeps the optical margin it has in a horizontal bar instead of inheriting a
  // horizontal cell's proportions.
  implicitWidth: root.vertical ? root.barSize : button.implicitWidth
  implicitHeight: root.vertical ? root.barSize : button.implicitHeight

  function applyScan(text) {
    try {
      var data = JSON.parse(String(text).trim())
      root.games = data.games || []
      root.scanError = (data.errors && data.errors.length > 0) ? data.errors.join("; ") : ""
      root.passFails = {}
      root.kickPasses(data)
    } catch (e) {
      root.scanError = "scan produced no JSON"
    }
  }

  // One pass at a time, in the order they matter: classify changes the count,
  // sizes and covers only dress rows. The scanner's own flock keeps a pass
  // the panel started from running twice.
  property var passQueue: []
  property bool passRunning: false

  // A pass that fails on every run must not retry forever, five minutes apart,
  // for the life of the shell: count its failures, drop it after three, and
  // let the next clean scan (which re-reports the same work as stale) re-arm
  // it. Keyed by argv[1], the pass name.
  property var passFails: ({})

  function kickPasses(data) {
    var want = []
    if (data.pendingClassification > 0) want.push("--classify")
    if (data.sizeStale > 0) want.push("--sizes")
    if (data.pendingCovers > 0) want.push("--covers")
    if (data.compatStale > 0) want.push("--compat")
    for (var i = 0; i < want.length; i++) {
      var name = want[i]
      if ((root.passFails[name] || 0) >= 3) continue
      if (root.passQueue.indexOf(name) < 0) root.passQueue.push(name)
    }
    root.nextPass()
  }

  function nextPass() {
    if (root.passRunning || root.passQueue.length === 0) return
    root.passRunning = true
    passProc.command = ["python3", root.helper, root.passQueue[0], root.optionsJson()]
    passProc.running = true
  }

  function rescan() {
    if (!root.helper) return
    // A scan landing while a pass runs would report the same work stale and
    // refill the queue from a half-finished answer — and the pass's own
    // onExited already rescans when the queue empties. Skip; the timer firing
    // mid-pass is the common case, not an error.
    if (root.passRunning || scanProc.running) return
    scanProc.command = ["python3", root.helper, root.optionsJson()]
    scanProc.running = true
  }

  Process {
    id: scanProc
    running: false
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyScan(text)
    }
    onExited: function(exitCode) {
      if (exitCode !== 0) root.scanError = "scan failed (exit " + exitCode + ")"
    }
  }

  Process {
    id: passProc
    running: false
    onExited: function(exitCode) {
      var name = root.passQueue[0] || ""
      if (exitCode !== 0 && name !== "") {
        root.passFails[name] = (root.passFails[name] || 0) + 1
        // Name it on the first failure, drop it after the third (#6/#7): one
        // failure followed by a clean scan must not pass silently.
        root.scanError = "background pass " + name + " failed"
        if (root.passFails[name] >= 3) root.scanError = "background pass " + name + " keeps failing"
      }
      root.passRunning = false
      root.passQueue.shift()
      if (root.passQueue.length === 0) root.rescan()
      else root.nextPass()
    }
  }

  Component.onCompleted: rescan()
  onSettingsChanged: rescan()

  // A game installed while the shell runs (Steam, a manual unpack) otherwise
  // appears only after a shell restart. Five minutes is slow enough to cost
  // nothing and fast enough to be right by the next glance.
  Timer {
    interval: 300000
    running: true
    repeat: true
    onTriggered: root.rescan()
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // The shelf logo at bar size (icon-bar.png, 96px downscaled from icon.png):
    // a picture, not a glyph, so this widget's character survives a theme change.
    // The glyph text stays empty — BarIconButton draws iconComponent instead.
    iconComponent: Component {
      Image {
        source: Qt.resolvedUrl("icon-bar.png")
        fillMode: Image.PreserveAspectFit
        smooth: true
        antialiasing: true
      }
    }
    // A source that failed say so in the colour, not only in the tooltip: the
    // icon then looks wrong instead of looking empty.
    foreground: root.scanError !== "" ? Commons.Color.urgent
                : root.gameCount > 0 ? Commons.Color.accent : Commons.Color.muted
    tooltipText: root.tooltip
    onPressed: function(b) {
      if (!root.bar || !root.bar.shell) return
      // Settings live on the bar's layout entry, and only this widget can read
      // them (there is no `omarchy bar get`), so the panel is handed them with
      // the summon: without the payload it scans the defaults and the folder
      // row would show folders that are not the configured ones.
      var payload = root.optionsJson()
      if (b === Qt.RightButton) root.bar.shell.toggle(root.moduleName, payload)
      else root.bar.shell.summon(root.moduleName, payload)
    }
  }
}
