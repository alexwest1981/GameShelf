# Roadmap

The ten from 1.11.0 are closed: nine built and tested, one dropped with its reason.
The next list starts here, in the same shape — one change per line, an acceptance
line each, and the measurement that decided it.

Status: `[ ]` planned · `[~]` dropped (with the reason on the line) · `[x]` done.

## The ten

- [x] **1. A download's size on its row.** 61 of 96 folder rows point at an archive
      or an installer and show nothing where the unpacked games show `684 MB`. The
      size is `stat()` on the file the row already names — no `du`, no cache.
      *Done:* a download carries its bytes (the filter's number); the row keeps the
      size the classifier measured rather than printing a second one.
- [x] **2. `size:` in the filter.** "What is eating the disk" is a question about
      the list, and the filter is where questions about the list already go:
      `size:>5GB`, `size:<500MB`. Needs the row to carry bytes, which #1 gives it.
      *Done:* `size:>5gb`, `size:<500mb`, both bounds at once; a row with no number
      matches neither.
- [x] **3. Hide a row from the panel.** `hiddenIds` is the one setting that still
      needs `omarchy bar set` in a terminal; the row already shows its id on hover.
      *Done:* a hover-only **Hide** writes `hiddenIds` through the bar; measured
      107 rows → 106 → 107 with the same list cleared again.

## After

- [x] **4. Open the game's folder.** Saves and prefixes live in `~/Games/<game>` and
      `~/.local/share/gameshelf/wine/<name>-<hash>`; the row names them, nothing
      opens them.
- [x] **5. Fold everything** (`Ctrl+Shift+←`). `Ctrl+→` already opens every fold;
      the other direction is how you start over at the top of 107 rows.
- [~] **6. Hide the dead shortcuts — dropped.** The one error line left (8 shortcuts
      pointing at files that are gone) planned as a "hide them" button. It cannot be
      done: `hiddenIds` hides rows, and a dead shortcut makes no row, so the error
      line is the only report. A button there would hide the one warning and leave
      the mess.
- [x] **7. A letter tile where there is no picture.** 23 rows are blank on the left;
      a coloured square with the first letter costs no network and no theme key.
- [x] **8. Played time in the bar's tooltip.** The number exists in `launched.json`
      and shows on rows; the tooltip still only counts.
- [x] **9. Remember the scroll position.** With Recent on top the list starts at the
      top on every open, which is wrong once you were reading the F's.
- [x] **10. Launch arguments per game** (`-windowed`, `-dx11`). A hover-only **Args**
      opens a field; the words go on the end of that row's argv, split like a shell
      would. Own file (`args.json`) so the engine store keeps its shape. A launcher
      row takes none: arguments appended to a `steam://` URL are arguments to nothing.

## The next ten (from Known limits and the panel's own gaps)

Written 2026-12-12. Each item names the file and function it lands in and the
measurement/check that decides it. Everything below is on
`feat/ten-improvements`; `main` at `8adcd7e` stays frozen for marketplace
issue #18034 until that verification closes.

- [x] **1. Respect a Steam shortcut's `LaunchOptions`.** README's known limit:
      `scan_shortcuts()` never reads the field. `shlex`-split it and append the
      words *after* the executable in argv (never before: `game-wine.sh` treats
      a leading `-` as its own flag); broken quotes drop the options, not the row.
      *Done:* a fixture shortcut with `-windowed -dx11` yields that argv for both
      the native and the `.exe` row; a quoted arg with spaces survives as one word.
- [x] **2. A wider filter language.** `visibleGames` in `Panel.qml` answers only
      substring, `src:` and `size:`. Add `played:>1h`, `recent:7d` / `never:`,
      `engine:wine`, `compat:borked` / `compat:unknown`, `action:unpack` — every
      token already on the row, no new scan field.
      *Done:* `tests/panel-keys.mjs` covers each token, including `compat:unknown`
      matching only rows with no verdict.
- [x] **3. Source toggles in the panel.** Only folders, hidden ids and view are
      settable without a terminal; `sources` is not. Chips beside the Folders
      row write through the same `omarchy bar set` path as `setFolders`/
      `setHidden`, update `optionsJson` and rescan.
      *Done:* turning Steam off drops its section, survives a shell restart, and
      the bar count recounts without a terminal.
- [x] **4. See and un-hide hidden rows.** Hide exists; the way back is the CLI.
      A "Hidden (n)" control opens an overlay over one extra scan run with
      `hidden` removed (the main list is untouched), with Unhide per row and
      Unhide all.
      *Done:* a hidden game returns to the list without a terminal.
- [x] **5. Background passes from the bar, not only the panel.** `--classify`,
      `--sizes`, `--covers` and `--compat` start only when the panel opens, so
      the bar count can miss a download until then. `BarWidget.qml` runs them
      sequentially when its scan reports pending work; a `flock` in each
      pass mode keeps panel and bar from running the same pass twice.
      *Done:* a fresh archive gets its row and the count updates with the panel
      closed; two simultaneous passes still run once.
- [x] **6. Measure and remove installed prefixes.** `--sizes` measures only
      folders under the games dir, and Remove game exists only for unpacked
      folders. An installer's prefix (`--in` on the row) gets measured too, its
      bytes for `size:` and the size column, and a `removePrefix` behind the same
      strict-descendant guard in `game-setup.sh` (the wine dir, never its root;
      the dialog warns that saves in `drive_c` go with it).
      *Done:* self-test refuses the wine root, removes one prefix child.
- [x] **7. Native Linux starters without a `.sh`.** `STARTER` (archive rule) and
      `LAUNCHER` (folder walk) both miss a bare `Game.x86_64`. Add `.x86_64` /
      `.linux` to both, ranked below `start.n`.
      *Done:* a zip holding only `Game.x86_64` classifies as a game and launches
      after unpack; a `.so`-only pack still classifies as not a game.
- [x] **8. Parse `.desktop` Exec properly.** `scan_desktop()` takes the first
      token and always launches via `gio`, so quotes, `env VAR=…`, field codes
      (`%U`) and a dead `TryExec` all misbehave. `shlex`-split, drop field
      codes, respect `TryExec`, launch the binary directly when it exists
      (gio fallback otherwise) — which also earns those rows the Args button.
      *Done:* `Exec=env FOO=1 "/opt/My Game/run" --fullscreen %U` yields a clean
      argv in the fixture; `TryExec` pointing nowhere drops the row.
- [x] **9. Choose the starter per folder.** `walk_launchers()` yields only the
      best starter (the `ponytail:` ceiling in its docstring, and a README known
      limit). Return the candidates, keep a per-folder override in
      `starters.json` (the `engines.json` pattern, a `--starter` CLI), and cycle
      it from the row when a folder has more than one candidate.
      *Done:* `start.n.sh` + `start.e-w.sh` in one folder can be flipped to the
      Wine starter and it sticks; a deleted override target falls back to auto.
- [x] **10. Refuse path-traversal entries before unpacking.** `unpack_into()`
      in `bin/game-setup.sh` extracts blind. List the names first (the scanner's
      `archive_names` logic ported to the shell) and refuse any absolute path or
      `..` component with state `failed`, before anything is written.
      *Done:* a zip with a `../evil` entry leaves nothing outside the staging
      folder; a normal repack still unpacks.

## Where the line is

- **Not doing:** removing dead shortcuts from `shortcuts.vdf` (Steam's file, needs
  Steam closed, a broken VDF costs every shortcut), name-matching games against
  ProtonDB for non-Steam titles (a wrong green is worse than none), micro-tuning the
  scan (0.18 s), and a gamepad/TV mode (a different product).
- **Known limits** are listed at the end of [README.md](README.md#known-limits); they
  are the places where the honest answer is "this is what we can see from here".
