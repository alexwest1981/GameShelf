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

## The ten after that (2026-12-12, second round)

Same shape. Everything below lands on `feat/ten-improvements`; `main` at
`8adcd7e` stays frozen for marketplace issue #18034.

- [x] **1. Steam target path and install size from the manifest.**
      `scan_steam()` reads only `appid`/`name` from the `.acf`: the row has no
      folder to open, no size to show, and a second library's manifest silently
      shadows... actually `seen` dedupes by manifest path, so a game in two
      libraries shows twice. Read `"installdir"` and `"SizeOnDisk"`, keep one
      row per appid (first library wins), and put the folder on the row so
      **Folder**, `size:` and sizes all work for Steam rows.
      *Done:* fixture with two manifests for one appid in two libraries yields
      one row carrying `folder`, `bytes` and its `size` text.
- [x] **2. Per-row winetricks verbs.** `.NET` has a button; `vcrun2022`,
      `d3dcompiler_47`, `xact` do not, and the only way in is the CLI.
      `game-wine.sh --setup` exists. Give the row a **Setup** button that opens
      the args-style dialog with a verb field plus the common ones, runs
      `--setup` detached, and says when it starts. A failed install's
      `log_hint()` already spots dotnet; the button covers the rest by hand.
      *Done:* the panel test drives the dialog's save path and the argv reaching
      `game-wine.sh` is `--setup <exe> <verb>`; self-test of `game-wine.sh`
      already covers the verb landing in the right prefix.
- [x] **3. Lutris: real launch and runner.** `scan_lutris()` builds
      `xdg-open lutris:rungame/<slug>` for every yml, installed or not, and the
      URI handler can fail silently (the panel's `launchProc` already says so,
      but the row itself promises nothing). Read the yml's `game.exe`/`runner`,
      run the exe through `engine_row` when it exists, else keep the URI and
      mark the detail. `ponytail:` the field names come from Lutris' own yml
      layout — this box has no Lutris games to measure against.
      *Done:* fixture with an installed yml yields a direct argv; a missing
      exe keeps the URI row.
- [x] **4. Cache hits must not go stale silently.** `cached_answer()` keys on
      `path|size|mtime`, but a re-downloaded archive with the same size and
      mtime (a `--touch` copy, a restored backup) keeps the old verdict.
      `cached_walk` has the same shape keyed on the root's own mtime only.
      Add `dir_stamp` of the parent folder to the archive key... simpler:
      verify the cached 1 still has a starter by checking the file's mtime
      against the cache entry's `at`. Measured first: build a zip, classify,
      replace it with different content at the same size/mtime, show the row.
      *Done:* the swapped archive reclassifies; unchanged archives still hit.
- [x] **5. Watch the process, not just the window.** `game-watch.sh` counts a
      new Hyprland window as "started" — Steam opening its own library window
      counts too (its own `shortcut:` comment). Compare process names before
      and after: a new `game.exe`/`wine`/`proton` process tree is the signal,
      windows the corroboration. Keep the window diff as fallback.
      *Done:* self-test scenario where only Steam's window appears now fails
      (names the game); a new game process passes.
- [x] **6. ProtonDB for shortcuts.** `compat_pass` is keyed by Steam appid and
      the panel colours only `source == "steam"`. A shortcut with a real appid
      mapping (`steam_compat`) already resolves a build; colour shortcut rows
      from the same cache when the mapping exists. No name-matching against
      ProtonDB for non-Steam titles — that stays out (see "not doing").
      *Done:* fixture shortcut with a cached tier shows `compat` on the row;
      a folder row still shows none.
- [x] **7. Sizes for Steam rows, and `size:>=`/`size:<=`.** The filter's
      `size:` takes strict `>`/`<` only, and Steam rows carry no `bytes`, so
      "biggest Steam games" is unanswerable. #1 gives Steam rows `bytes` from
      `SizeOnDisk`; extend the operator set to `>=`/`<=` in `visibleGames`.
      *Done:* `size:>=10gb` includes the row at exactly 10 GB in the panel
      test; `size:>10gb` still excludes it.
- [x] **8. A `--help` that answers.** Every other mode silently exits 0/2 with
      a usage line on stderr; the main scan prints nothing a human can use.
      `--help` prints the modes, the env knobs (`GAMESHELF_*`) and the opts
      keys, and exits 0. The panel never sends it; a human at a terminal does.
      *Done:* `scan-games.py --help` exits 0 and names `--classify`, `--sizes`,
      `--engine`, `--args`, `--starter`, `--collapse`, `--compat`, `--covers`.
- [x] **9. Bar icon: show what's downloading.** The tooltip breaks the count
      down by source but says nothing about rows in `state=running`, which is
      the one thing a user glances at the bar for. Tooltip suffix:
      "· unpacking X, 4m" when a running state exists; the glyph colour
      already knows urgent for errors, muted for a running task is enough.
      *Done:* fixture scan with a running state shows the suffix; finished
      rows show nothing extra.
- [x] **10. README: close the stale Known limits.** Four limits were fixed by
      the last ten (LaunchOptions, per-folder starter, `.x86_64` archives,
      background classify from the bar) but README still lists them as limits.
      Rewrite those four bullets to say what happens now; add the new ones
      (prefix removal, starter choice, source toggles) where they belong.
      *Done:* `grep -n "not passed on\|One row per folder\|not offered\|runs from the panel" README.md` finds nothing.

## The ten after that (2026-12-12, third round)

Same shape. Everything below lands on `feat/ten-improvements`; `main` at
`8adcd7e` stays frozen for marketplace issue #18034.

- [x] **1. Skip Steam runtimes and tools properly.** `scan_steam()` filters by
      `NOT_A_GAME` on the display name only (currently: Proton). A manifest for
      `SteamLinuxRuntime*`, a redistributable, or a tool still becomes a row.
      Filter on the `installdir` slug and a known-tool set instead.
      *Done:* fixture manifests for a runtime and a redist become no row; a
      game whose *name* merely contains the word stays.
- [x] **2. Heroic: folder and size from the install record.** `_titles()`
      yields the executable but `scan_heroic()` drops the install path, so a
      Heroic row has no **Folder** button and no size... `install_path`/
      `installPath` ride in the same entry. Carry the folder onto the row.
      *Done:* fixture sideload entry with an install path gets `folder`.
- [x] **3. Bar rescan on a timer.** `BarWidget.qml` scans once at load and on
      settings change; a game installed while the shell runs (Steam, a manual
      unpack) never appears in the count until the shell restarts. A slow
      `Timer` (5 min) rescans; the passes already queue behind it.
      *Done:* the widget test... the panel-keys harness cannot drive the bar,
      so: a `Timer` exists with the interval, and a manual
      `python3 scan-games.py` run between two widget scans is the check.
- [x] **4. Filter field shortcuts.** Ctrl+H/O/E exist for Hide/Folder/Args.
      Add Ctrl+S for Setup (the new dialog), Ctrl+R for Refresh, and make
      Escape close the setup dialog (it already does via its own handler —
      verify, don't assume). All on the filter field, where the keyboard lives.
      *Done:* panel test drives Ctrl+S/Ctrl+R through the extracted bodies and
      records `askSetup`/`rescan` being called.
- [x] **5. `game-wine.sh`: `--list` what Proton would pick.** `proton_build()`
      is debugged blind: a user with five builds cannot see why 9.0 wins over
      10.0, and `GAMESHELF_PROTON` pinning is undiscoverable. `--list` prints
      every candidate build with the chosen one marked.
      *Done:* self-test fixture with Experimental + 9.0 + 10.0 prints all
      three, 10.0 marked; `GAMESHELF_PROTON` pinned prints that one marked.
- [x] **6. ProtonDB pass must also ask for shortcuts.** `compat_pass()` walks
      `scan_steam()` only, so a shortcut's appid is never fetched — its row
      colours only if something else cached the tier. Walk the shortcuts'
      appids too (same cache, same TTL).
      *Done:* fixture with a mapped shortcut and an empty cache fetches its
      appid in the pass (stubbed `protondb_json` records the call).
- [x] **7. Covers pass must not re-ask forever.** A `miss` is remembered
      (`q` gate), but a *failed* fetch returns `{"miss": 1, "q": ...}` too —
      a network blip is remembered as a permanent miss. Distinguish: miss
      (asked, no match) vs error (nothing answered). Error entries retry.
      *Done:* fixture where `fetch_cover` errors leaves no remembered miss;
      the next pass tries again.
- [x] **8. `read_vdf`: survive a truncated file.** `data.index(...)` raises
      `ValueError` on a half-written `shortcuts.vdf` (Steam rewriting it
      while we read). `scan_shortcuts` catches `Exception` around the whole
      file — one bad entry loses *every* shortcut. Catch per-entry: a
      truncated tail keeps the entries before it.
      *Done:* fixture with a valid first entry and a truncated second yields
      the first row, not zero rows.
- [x] **9. Folder rows: the exe's own folder, not the container's.** A bare
      `.exe` row's **Folder** opens `row_game_dir()`'s first level under the
      games dir... for a game outside `~/Games` there is no folder at all.
      Put `folder` = the exe's directory on every folder row.
      *Done:* fixture exe outside the games dir carries `folder`; panel test
      already covers the button.
- [x] **10. `steam://` rows: launch by appid is fine, but say which library.**
      Two libraries, one appid — dedup keeps the first (sorted `steam_libraries`
      order is arbitrary). The row's detail should name the library it came
      from, so a wrong-library row is at least diagnosable; and `folder`
      already does this implicitly. Detail: `appid 123 · <library basename>`
      only when there is more than one library.
      *Done:* two-library fixture shows the library in `detail`; one-library
      fixture keeps the plain `appid` detail.

## The ten after that (2026-12-12, fourth round)

Same shape. Everything below lands on `feat/ten-improvements`; `main` at
`8adcd7e` stays frozen for marketplace issue #18034.

- [x] **1. `cached_walk` keyed on the children, not only the root.**
      `dir_stamp(root)` is the folder's own mtime plus its direct children's, so
      a starter added *inside* an existing game folder is invisible until the
      root moves (the `ponytail:` in `cached_walk`). Key on the max mtime over
      root and depth-1 children instead.
      *Done:* fixture where `start.sh` appears inside an already-cached folder
      shows up in the next scan without the root's stamp changing on its own…
      the child's own mtime is what moves, and that is the key.
- [x] **2. `--sizes` measures a row's own folder wherever it is.**
      `game_dirs()` yields `row_game_dir()` (games-dir children only) plus
      `--in` prefixes, so a shortcut/Lutris row whose exe lives in its own
      folder outside `~/Games` never gets `bytes`. Measure `folder` too when
      the row carries one and no other row shares it.
      *Done:* fixture shortcut row with an outside folder gets `bytes` after
      the pass; a shared container is still never measured once for many games.
- [x] **3. `remove` refuses a folder that is being unpacked right now.**
      `game-setup.sh remove()` guards the roots but not an in-flight task: a
      live state file whose `dest` is the target must refuse `--delete` (and
      `--trash`) while its pid lives.
      *Done:* self-test with a live pid state for the same folder refuses;
      a dead pid frees the remove again.
- [x] **4. The watch poll follows the process, not only the window.**
      `game-watch.sh`'s loop breaks when the window *classes* vanish, so a game
      that lost its window but whose process lives (a console-mode crash
      handler, a fullscreen alt-tab quirk) stops counting time early. Keep
      polling while either the class is up or a new game process is present.
      *Done:* self-test where the window goes but `game.exe` stays in the ps
      list keeps the played time running.
- [x] **5. The bar must not rescan over a running pass.**
      `BarWidget.rescan()` assigns `scanProc.running = true` unconditionally;
      the 5-minute Timer fires mid-pass and the queue refills from a scan that
      still reports the same work stale. Guard: skip when `passRunning` or the
      scan itself is already running (the pass's `onExited` rescans anyway).
      *Done:* harness test — `rescan()` during `passRunning` launches nothing.
- [x] **6. A failing background pass gives up after three tries.**
      `passProc.onExited` ignores the exit code and `kickPasses` requeues the
      same pass at every rescan: a pass that crashes on every run retries
      forever, five minutes apart, for the life of the shell. Count failures
      per pass; drop it after three; a clean scan resets the count.
      *Done:* harness test — three failed exits drop the pass from the queue;
      a successful scan re-arms it.
- [x] **7. `cover_key` includes the source.**
      Two games sharing a title across sources (a Steam row and a folder row)
      share one cache key, so one source's miss hides the other's cover and a
      hit from one dresses the other. Key on name + source.
      *Done:* fixture with the same title in steam and folders yields two
      cache entries after the pass.
- [x] **8. Grid keyboard: Home/End/PageUp/PageDown.**
      The grid moves by arrows and `±gridColumns`; Home/End/PgUp/PgDn do
      nothing there while list users expect them. Handle them on the filter
      field when `gridMode`: Home→0, End→last, PgUp/PgDn→∓3 rows.
      *Done:* panel test drives Home/End in grid mode and the index lands on
      0 and n−1.
- [x] **9. `install.sh --dry-run`.**
      The installer copies and enables blind. `--dry-run` prints what it would
      copy, which manifest id it would find (ours, foreign, or none) and whether
      it would enable, then touches nothing.
      *Done:* sandboxed HOME — `--dry-run` leaves the destination untouched and
      exits 0; the foreign-folder refusal still fires without the flag.
- [x] **10. `game-wine.sh --list` warns when the pin is not on disk.**
      `GAMESHELF_PROTON` returns from `proton_build()` even when no such build
      exists, so `--list` marks it chosen while every `--proton` launch fails
      in silence. `--list` names a missing pin as such and exits non-zero.
      *Done:* self-test — pinned-but-absent prints the warning and exits 1;
      pinned-and-present still marks it chosen.

## The ten after that (2026-12-12, fifth round)

Same shape, on `feat/fifth-ten`: `main` at `5ef8d7c` stays frozen for
marketplace issue #18034 (retargeted there today).

- [x] **1. The sizes lookup in `scan()` must read `folder` too.**
      Round four (#2) made `game_dirs()` measure a row's own `folder`, but the
      display lookup still only tried `row_game_dir()` and the prefix — a
      shortcut row outside `~/Games` is measured and never shown.
      *Done:* fixture shortcut row gets `bytes` from the cache entry keyed by
      its `folder`.
- [x] **2. `.desktop` rows carry their folder.**
      `Path=` (the entry's working directory) or the exe's own directory
      becomes `folder`, so Open folder works there like everywhere else.
      *Done:* fixture entry with `Path=` yields `folder` on the row.
- [x] **3. Lutris yml values are unquoted.**
      `name: 'Quoted: Title'` keeps its quotes today, and an `exe:` path with a
      colon-space breaks the same way. Strip one layer of surrounding single
      or double quotes from `name`/`slug`/`exe`/`runner`.
      *Done:* fixture with quoted name and exe yields a clean title and a
      working launch.
- [x] **4. Heroic `_titles` accepts the list form.**
      An `installed.json` that is a bare list of entries falls through to
      `entries = []` silently. Accept `[ {...}, ... ]` like the sideload dict.
      *Done:* fixture list-form library yields its rows.
- [x] **5. `scan_shortcuts` dedupes by appid across roots.**
      The same `shortcuts.vdf` reachable under both Steam roots yields one row
      per appid, not two — first root wins, like Steam libraries.
      *Done:* fixture with the same appid in both roots yields one row.
- [x] **6. `played:` takes `>=`/`<=` like `size:` does.**
      The panel filter parses only `>`/`<` for played while size takes all
      four; unify the operator set.
      *Done:* panel test — `played:>=1h` matches a 1h01m row, `played:<=10m`
      does not.
- [x] **7. An unknown `prefix:` token is not a mystery empty list.**
      `foo:bar` falls through to free text, matches nothing, and the panel
      silently shows zero rows. An unknown `key:` token is ignored (the rest
      of the filter still applies) instead.
      *Done:* panel test — `foo:bar` alone shows the unfiltered list.
- [x] **8. The Steam name fallback only refuses tool-shaped names.**
      With no `installdir` slug, `NOT_A_GAME`'s `^proton\b` eats a game called
      "Proton Racing Club". The fallback refuses only `Proton - Experimental`,
      `Proton <n>` and the exact runtime names.
      *Done:* fixture manifest without installdir named "Proton Racing Club"
      shows; "Proton - Experimental" without installdir does not.
- [x] **9. The watch poll follows any post-baseline process, not one name.**
      `game-watch.sh` polls for the start-time `newproc` comm; a game whose
      process changes name (launcher → real binary) loses the proc signal.
      Poll for "a process that was not in the baseline list" instead.
      *Done:* self-test scenario where the comm changes mid-watch still counts
      played time.
- [x] **10. A row whose binary vanished says so instead of looking launchable.**
      A desktop/shortcut row whose `launch[0]` no longer exists is greyed by
      the scanner (`state`/`status`), not a button that does nothing.
      *Done:* fixture desktop entry whose binary is deleted after scan yields
      a row with a status, not a launch.

## The ten after that (2026-12-12, sixth round)

Same shape, still on `feat/fifth-ten`: `main` at `5ef8d7c` stays frozen for
marketplace issue #18034.

- [x] **1. The panel greys `gone` rows.**
      The scanner marks a row whose binary is gone (`state=gone` + status, fifth
      round #10) but `Panel.qml` never reads it: the row still looks launchable.
      A `gone` row shows its status and its launch affordance is disabled.
      *Done:* panel test — a `gone` row's `buttonFor`-equivalent state is
      disabled and its status text is the scanner's.
- [x] **2. `read_vdf` skips unknown types instead of stopping.**
      One uint64/float entry mid-file currently drops every shortcut after it.
      Skip the value's bytes (uint64/int64/float = 8, pointer = 4 on the types
      Valve emits) and keep walking.
      *Done:* fixture with a uint64 entry between two shortcuts yields both.
- [x] **3. `scan_desktop` dedupes by gid, not only by path.**
      The same stem in two dirs (user apps + flatpak exports) yields two rows
      with one `desktop:<stem>` id. First dir wins, like shortcuts.
      *Done:* fixture with the same stem in two dirs yields one row.
- [x] **4. `install.sh --check` reports drift without writing.**
      `--dry-run` says what *would* happen; `--check` compares the destination
      against the repo files *now* and exits non-zero on any difference —
      the post-`git pull` question.
      *Done:* sandboxed HOME — matching destination exits 0, edited file
      exits 1 naming it, nothing written either way.
- [x] **5. README Known limits stops describing fixed things as limits.**
      LaunchOptions, the starter choice, `.exe` under Proton and the archive
      readers are all handled now; the section still reads as if they were not.
      Rewrite as behaviour notes, keep the real limits (media libraries, the
      top-level starter rule, install-is-a-guess).
      *Done:* no Known-limits bullet names a behaviour the code has.
- [x] **6. One place says what each `state` means in the panel.**
      `failed`/`running`/`gone` are read in separate spots; a single mapping
      (state → button enabled?, colour, label) so the next state cannot be
      half-wired.
      *Done:* panel test drives all three states through the mapping.
- [x] **7. The bar names a pass failure on the first failure.**
      `passFails` only surfaces in `scanError` at three; one failure followed
      by a clean scan is invisible. Name it at one, keep dropping at three.
      *Done:* harness — one failed exit sets the error text.
- [x] **8. `--sizes` also measures the prefix's `pfx` separately.**
      An installed row shows one number for the whole prefix including saves
      under `drive_c`. The row carries `prefixBytes` (the `pfx` share) beside
      `bytes`, so "what does the game take?" has its own answer.
      *Done:* fixture prefix with a `pfx` subdir yields both numbers, and a
      prefix without one yields only `bytes`.
- [x] **9. Heroic rows name the runner the way Steam names its library.**
      Steam detail carries the library when there are several; Heroic detail
      is the bare runner. With more than one Heroic source present, detail
      becomes `sideload · legendary`-style per row (its own runner, kept).
      *Done:* fixture with two Heroic sources — detail still names the row's
      own runner (regression guard for the existing shape).
- [x] **10. The watch poll runs faster for the first minute.**
      `GAMESHELF_WATCH_POLL` is a flat 30 s, so a sub-minute session rounds
      badly. Poll every 5 s for the first minute, then the configured rate.
      *Done:* self-test scenario proves the early polls happen (call count
      rises within the first minute) and the later ones still end the watch.

## Where the line is

- **Not doing:** removing dead shortcuts from `shortcuts.vdf` (Steam's file, needs
  Steam closed, a broken VDF costs every shortcut), name-matching games against
  ProtonDB for non-Steam titles (a wrong green is worse than none), micro-tuning the
  scan (0.18 s), and a gamepad/TV mode (a different product).
- **Known limits** are listed at the end of [README.md](README.md#known-limits); they
  are the places where the honest answer is "this is what we can see from here".
