# GameShelf

One bar icon for every game on this machine — Steam (including the non-Steam
games you added to it), Lutris, Heroic, anything with a game entry in your
application menu, and any folder you point it at. Click the controller, type a
few letters, play.

A download that is not a game yet shows up here too: a repack archive gets
**Unpack**, a downloaded installer gets **Install <game>**, and the same row
turns into **Launch** when the game exists. See
[Downloads that are not games yet](#downloads-that-are-not-games-yet).

![GameShelf](preview.jpg)

[OmaGames](https://github.com/davidsmorais/omarchy-omagames) lists Omarchy *game
plugins*. A Steam, Lutris or Heroic library is not a plugin and can never appear
there. GameShelf is the other half: it reads the launchers themselves, plus plain
folders full of repacks, and starts the real games. The two sit happily side by
side — one icon for widget games, one for everything else.

## Install

```bash
omarchy plugin add https://github.com/alexwest1981/GameShelf --enable
```

From a clone instead:

```bash
bash install.sh              # copy into ~/.config/omarchy/plugins, validate, enable
bash install.sh --no-enable  # same, but leave it out of the bar
```

The repository owns the sources; the plugin folder is a build artifact, so run
`install.sh` again after `git pull`. `install.sh` also installs the two runtimes
the plugin starts games with — system `wine` (through pacman, so it asks for
root) and `Proton - Experimental` (a 1.5 GB anonymous SteamCMD download) — and
skips either when it is already there. A changed `Panel.qml` needs
`omarchy restart shell`: the shell reloads the bar widget on a file change but
keeps a panel it has already created, which shows up as a panel with the old
buttons and the new data.

## Remove

```bash
omarchy plugin remove io.github.alexwest1981.gameshelf --yes
```

`omarchy plugin disable io.github.alexwest1981.gameshelf` only takes the icon out
of the bar and keeps the plugin installed. Settings live on the bar layout entry,
so removing the plugin removes them with it.

## Settings

Folders are picked in the panel: **Folders → + Add** opens a folder picker, and
the × on a chip takes that folder out again. Rows are hidden the same way — hover a
row and press **Hide** — which is the `hiddenIds` below, so nothing here needs a
terminal any more. The list is written to the bar
layout entry, so it lives with the widget and survives a reinstall. A folder
that is already listed (with or without a trailing slash) is not added twice.

Sources and hidden games are set on the command line, and `folders` still works
there too — for a script, or for a machine you are setting up over ssh:

```bash
omarchy bar set io.github.alexwest1981.gameshelf sources "steam,heroic,folders"   # drop lutris
omarchy bar set io.github.alexwest1981.gameshelf folders "~/Downloads,~/Games"    # same list as the panel
omarchy bar set io.github.alexwest1981.gameshelf hiddenIds "steam:892970"         # never list this one
```

| Key | Default | What it does |
|---|---|---|
| `sources` | `steam,shortcuts,lutris,heroic,desktop,folders` | Which launchers to scan, comma separated. |
| `folders` | `~/Downloads,~/Games` | Folders searched (three levels down) when `folders` is on. |
| `hiddenIds` | *(empty)* | Ids to hide. Hover a row in the panel to see its id: `steam:892970`, `shortcut:123456`, `heroic:<app_name>`, `desktop:<entry>`, `file:/path/to/game`. An id that matches nothing is reported in the panel — a typo looked exactly like a setting that worked. |

The panel groups the list by where each game came from, so `sources` is also the
grouping: turn a launcher off and its section disappears. The bar icon counts what
you can actually start, and its tooltip says what the number is made of —
`GameShelf — 105 games (2 Steam · 94 Folders · …)` — because "100 games" never
told you whether they were folders or Steam. It ends with the time the list has been
played in total (`· 4h 20m played`) once the watcher has a record worth summing.

A second open is instant: the folder walk is remembered in
`~/.local/share/gameshelf/walk.json` and only repeated for a folder whose own
mtime (or one of its children's) moved. Measured: 12.9 s the first time on a cold
disk, 0.18 s after that.

With every source on the list is longer than the panel, so there is a filter
field under the header: type part of a name, a detail or a source and the
sections narrow to the matches (Escape empties the field, a second Escape closes
the panel). Every space-separated word has to match, and two prefixes do the
things plain words cannot: `-word` hides what it names, `src:steam` keeps one
source and `size:>5gb` / `size:<500mb` keep what is big or small — `src:folders -tidy`
is the folder games that are not another tidy-up sim, and `size:>5gb` is what is
eating the disk. The keyboard stays in the filter: ↑/↓ picks a row and Enter presses
the row's own button — it starts a game, and unpacks, installs or offers to remove
the download on a row whose only button is that. With a single match Enter takes
that one. In the remove dialog Enter sends the archive to the trash, `Del` deletes
it for good, Escape cancels.

The second line of a row is drawn at body size in 70 % of the foreground rather than
at the theme's muted token: muted is `#414868` on this theme, 1.91:1 on the panel — under
half of the 4.5:1 body text needs — while 70 % of the foreground is 4.64:1. Hierarchy
comes from colour, not from two pixels. A game's size is its own right-aligned column
instead of the tail of an elided path, so the number you scan for is always there.

`Ctrl+↑`/`Ctrl+↓` jump section by section, `Ctrl+←` folds the section the cursor is
in, `Ctrl+→` opens everything folded, and `Ctrl+Shift+←` folds every section that has
rows — the fastest way to the top of a hundred rows. `Ctrl+Shift+→` opens them all
again. (Shift alone still selects text in the field.) A bare ← / → still moves the text caret, which is what the field is for. When
a section's own header has scrolled away, a strip under the filter names the
section you are inside (with its icon and count) so you always know where you are;
clicking that strip folds the section.

A row shows a **Hide** that remembers the row in `hiddenIds`, and a
**Folder** that opens the game's own folder — saves, mods and logs live in there, and
the panel already names the path. A row with no picture shows its initial on a quiet
square rather than nothing, so every row starts on the same edge. Both keep their slot
in the row when the pointer is elsewhere and fade in on hover, so the name does not
re-elide under the cursor, and the keys do the same work without a mouse: `Ctrl+H`
hides, `Ctrl+O` opens the folder, `Ctrl+E` edits the arguments. Reopening the panel
comes back to where the list was.

The top section, **Recent**, repeats the ten games you played last, newest first.
It is started from the panel and not from Steam's own record, so the folder games
are in it too; a row carries how long the game's window was up (`played 1h 15m`)
once that is a minute or more, and the bar count does not count the repeat twice.

## What it finds

| Source | Where it reads | How it starts |
|---|---|---|
| **Steam** | `appmanifest_*.acf` in every library listed in `libraryfolders.vdf` — other drives included — minus Proton and the Steam Linux Runtimes, which are not games | `steam://rungameid/<appid>` |
| **Steam shortcuts** | `userdata/<id>/config/shortcuts.vdf`: the non-Steam games you added to Steam by hand | the shortcut's own executable through `bin/game-wine.sh`, under the Proton build Steam picked for that shortcut (`CompatToolMapping` in `config.vdf`) — Steam's `steam://rungameid/` will not start these ids, measured below |
| **Lutris** | `~/.config/lutris/games/*.yml` | `lutris:rungame/<slug>` |
| **Heroic** | side-loaded apps, Epic (`legendary`) and GOG libraries under `~/.config/heroic/` | the game's own executable, otherwise `heroic://launch/<runner>/<app_name>` |
| **Desktop** | `.desktop` entries with `Categories=Game` in `~/.local/share/applications`, `/usr/share/applications` and the Flatpak exports. Entries that are a front end for another library (Steam, Lutris, Heroic, Moonlight, Bottles, itch, RetroArch, Prism) are left to the source that owns their games | `gio launch <entry>` |
| **Folders** | one starter per folder: the native starter if there is one, then an AppImage, then a bare `.exe` through Wine; helper scripts, checksum files (`.md5`, `.sfv`, `.sha*`) and the repack's own checksum tools (`QuickSFV.EXE`, `md5sum.exe`) and crash handlers are skipped, and a folder whose only starter is an installer becomes an **Install** row | the executable itself — a script that lost its exec bit in the unpack goes through `bash` — and an `.exe` through `bin/game-wine.sh` |
| **Archives** | `.rar`, `.zip` and `.7z` in a folder you scan, when the archive holds a starter, minus archives that already have an unpacked folder beside them | **Unpack** to `~/Games` (the game row appears when it is done) |
| **Installers** | a folder whose only starter is `setup.exe` / `Install.exe` — FitGirl, KaOs, Vanya repacks, a GOG setup | **Install <game>** through Proton, then **Launch** |

A folder whose only playable thing is a Windows `.exe` (a repack with `game/Game.exe`
and nothing else) becomes a normal row, started through Wine in a **prefix of its
own** under `~/.local/share/gameshelf/wine/<folder>-<hash>`. One prefix per game
means a `winetricks` tweak or a 32-bit title in one prefix cannot break the next,
nothing is written into the game folder, and deleting the prefix is the whole
uninstall. Point `GAMESHELF_WINE_DIR` somewhere else to move them.

A bare `.exe` row — a repack you already unpacked by hand — starts through system
Wine. Anything GameShelf itself produced (an unpacked archive, an installed game)
starts through the newest numbered Proton build Steam has installed
(`Proton 10.0` before `Proton 9.0`, and a numbered build before
`Proton - Experimental`, which tracks Steam's daily changes), and falls back to
system Wine when there is none. `GAMESHELF_PROTON` overrides the pick. A
`winetricks` tweak (`bin/game-wine.sh --setup`) follows the same split: bare Wine
for a bare-Wine prefix, Proton's own wine for a Proton one. A game with anti-cheat
still belongs in Steam — add it there as a non-Steam game, which is what the
`Steam shortcuts` source above is for.

Steam, Lutris and Heroic each register a URI handler on a normal install, so
everything GameShelf does not own is started through `xdg-open`. One code path,
no per-launcher quoting, and no guessed command-line arguments. That handler is
watched for ~700 ms: if it exits non-zero (no owner for `steam://`, a broken
`gio`) the panel stays open and says so instead of vanishing and leaving you to
wonder. A game's own process is detached unwatched — it outlives the panel.

One source does not go through Steam, on purpose. `steam://rungameid/<id>` answers
`steamid.cpp: Unknown GameID type` for a Non-Steam shortcut's appid on the current
build — measured four ways (`rungameid` with the unsigned id, with the signed one,
`steam://run/<id>` and `steam -applaunch <id>`, where the last two resolve to an
unrelated store app) — so a shortcut row starts the shortcut's own executable,
which is what the September log shows Steam doing anyway (`Proton - Experimental`
under `SteamLinuxRuntime_4`). The cost is Steam's overlay and playtime for those
launches; the game itself runs.

A shortcut outlives the file it points at: the drive is unmounted, or a download
was unpacked somewhere else. Those are not listed at all — a row whose button
cannot start anything is worse than a missing row — and the panel says
`8 shortcuts point at files that are gone: … — fix them in Steam`.

The list is built when the panel opens, so a new install shows up without a
restart. Launching happens detached — the game keeps running if the panel closes.

**Which engine, per game.** A row that starts a Windows `.exe` carries a small
button showing what will start it: `Wine`, `Proton`, or `Steam` — a shortcut whose
engine Steam has picked for it. Clicking walks Auto → Proton → Wine and back.
`Auto` is the row's own default (Wine for a bare `.exe` from a folder, Proton for
anything GameShelf unpacked or installed), and for a Steam shortcut it is Steam's
answer, read from `CompatToolMapping` in Steam's `config.vdf` — measured: all
eight shortcuts on this machine are mapped to `proton_experimental`. Nothing is
mapped, and a Windows shortcut falls back to the newest Proton build.

The choice is one line in `~/.local/share/gameshelf/engines.json`, so it is also
one command away — useful over ssh, or when a game dies before the panel does:

```
python3 scan-games.py --engine 'steam:4020967232' wine     # or proton, auto
```

Per game rather than one global switch, because a title that only works the other
way round is a per-game thing, and a global switch plus a list of exceptions is
that same data with more UI on top.

**Launch arguments, per game.** A row that starts a real command line carries a
hover-only **Args** — `-windowed`, `-dx11`, whatever the game's own flags are — and
the words are appended to the end of that row's argv, split the way a shell
would split them. They live in `~/.local/share/gameshelf/args.json`:

```
python3 scan-games.py --args '{"id": "file:/home/me/Games/Foo/foo.exe", "args": "-windowed"}'
```

A launcher row (`steam://`, `xdg-open`, `gtk-launch`, Lutris) takes none of ours:
Steam and the desktop entry own that command line, and arguments appended to a URL
are arguments to nothing. An unbalanced quote is refused rather than half-written.

**Cards, if you would rather look than read.** The header's **Cards** button turns the
list into a grid: the game's own picture at 88 px with the title under it, seven to a
row at the default width. It is one flat run in section order — folding is a list
idea, so a folded section is still browsable here — and the arrow keys move a card at
a time (up/down a row, left/right one card). The choice is the `view` setting, so it
is the same on the next open. A game with no picture shows its initial at card size.

**One section at a time.** A section header is the fold control: click `Steam` and
its rows go away, its count stays, and the caret turns to `▸`. Each header carries
its source's own mark from the icon theme (`steam`, `heroic`, `applications-games`,
`folder`) — a theme without it draws nothing rather than a placeholder. The fold is
written to `~/.local/share/gameshelf/collapsed.json` as it happens, so it is the
same on the next open:

```sh
python3 scan-games.py --collapse "steam,heroic"   # "" folds nothing
```

Typing a filter overrides the folds: a search is a request to see its hits, so it
opens every section without forgetting which ones were folded.

## Downloads that are not games yet

A repack or an installer sitting in a folder you already scan becomes a row with
its own button instead of something you unpack by hand first:

| You downloaded | The row says | Pressing it |
|---|---|---|
| `Some.Game.rar` / `.zip` / `.7z` with a game inside | **Unpack** | unpacks into `~/Games/Some.Game` (`~/Games` is created if missing) |
| `setup.exe` / `Install.exe` — FitGirl, KaOs, Vanya, a GOG setup | **Install Some Game** | runs the installer once, through Proton, in a prefix of its own |

While the work runs the row says `Unpacking… 4m 12s` or `Installing… 1m 03s` —
the time is the part that tells a slow extraction from a dead one — and its
button is greyed out. When it finishes the same row grows a working **Launch**,
and its own button becomes **Remove archive** — which asks once whether the
download should go to the trash (recoverable) or be deleted for good. The
unpacked game is never touched by either answer; deleting the game itself is the
separate **Remove game** button, which asks the same question about
`~/Games/Some.Game`.

- **Where it lands.** Unpacking goes to `~/Games` (`GAMESHELF_GAMES_DIR` moves it),
  which is in the default folder list, so the game keeps showing up after the row
  is removed. An installed game lives inside its prefix under
  `~/.local/share/gameshelf/wine/<name>-<hash>`, and the row carries that path.
- **A repack is told where to extract.** FitGirl and friends default to a folder
  beside their own `setup.exe`, and that file is on `Z:` — which is the root of
  the filesystem in Wine, so the install dies with `Unable to create the
  directory "Z:\Games". Error 5: Access denied.` Measured on DOOM + DOOM II.
  GameShelf passes Inno's `/DIR=C:\Games\<title>` instead, i.e. inside the game's
  own prefix, where it belongs and where the candidate search can find it.
- **Proton, not bare Wine.** Installers, and the games they leave behind, run
  through the Proton build Steam already has installed — with no Proton they fall
  back to system Wine. That is what makes DXVK-era repacks and installers work, and
  it costs one prefix per game, created on first use (a minute, once).
- **The work outlives the panel.** `bin/game-setup.sh` does it and writes one state
  file per task under `~/.local/share/gameshelf/tasks`; close the panel mid-unpack
  and it keeps going, open it again and the row is still `Unpacking…`. The panel
  rescans every two seconds while something is running.
- **Which archives count.** One that holds a starter: an `.exe`, an `.AppImage`, a
  Godot `.pck`, an Unreal `.pak`. Measured on this box: 15 of 16 flagged archives
  were games and no texture or sound pack was flagged. Listing an archive is slow
  the first time (a cold 16 GB rar takes ~20 s), so the scan never does it — the
  panel runs `scan-games.py --classify` once in the background and rescans. Answers
  are cached by size and mtime in `~/.local/share/gameshelf/archives.json`.
- **An unpacked twin wins.** If `Some.Game/` already sits beside `Some.Game.rar`,
  the folder row is the game and the archive is not offered again — and the same
  holds when the archive was moved somewhere else, which is what a `~/Downloads`
  clean-up does (measured: two games showed an Unpack button while their own
  folders were playable).
- **One row per title.** Two copies of a download, or a repack plus its unpacked
  folder, are one game, not two: the playable row keeps the slot and the other
  row's button moves onto it — named by its folder when both would say the same
  thing (`Install Teardown · Teardown.v20260901.REPACK-KaOs`). Measured: 111 rows
  became 105, and the six that went were five repeats and one duplicate copy.
- **Only inside the games dir.** `Remove game` refuses any folder outside
  `~/Games` — the button exists because GameShelf put the folder there.
- **A launch that opens nothing says so.** The panel closes either way, so
  `bin/game-watch.sh` starts first: it reads the window list before the game, again
  after 60 s, and only when nothing new is there does it say *`<game>` has no window
  after 60s — it may have failed to start*. Silence is the normal answer, and it
  never delays the launch. Known limit: Steam opening its own library window counts
  as the game coming up.
- **What it remembers.** The same watcher writes `~/.local/share/gameshelf/launched.json`:
  the start as soon as a window is up, and the played time when that window's class
  is gone (checked every 30 s, so a window whose title changes is still the same
  game). That file is the whole of Recent — nothing else is logged, and the time is
  measured from the window rather than remembered.
- **What it takes on disk.** Each folder game's row ends with its size (`42 GB`),
  measured by a `du` that runs behind the list (`--sizes`) and is remembered per
  folder in `sizes.json`, keyed by the folder's mtime — a game you have not touched
  is never measured twice. Steam's own games are not in this: Steam already says
  what they take, and a second opinion there would only be a second number.
- **Hiding one** works like any other id:

  ```bash
  omarchy bar set io.github.alexwest1981.gameshelf hiddenIds "file:/home/you/Downloads/Some.Game.rar"
  ```

## A game that wants .NET

Proton ships Wine-Mono (Experimental 11.0 carries `wine-mono-11.3.0`), and that is
enough for many small .NET apps. A repack installer or a game built against the
real framework wants the real framework, so name the winetricks verbs and they go
into that game's own prefix before the installer runs:

```sh
GAMESHELF_VERBS=dotnet48 ./bin/game-setup.sh install ~/Downloads/Game/Setup.exe
GAMESHELF_VERBS="dotnet48 vcrun2022" ...        # several, space-separated
```

Measured on this machine, because it is not the obvious path: **Proton's own wine
cannot install .NET** (`dotnet48` ends at `dotNetFx40 … status 67` after 70–78 s and
leaves no `v4\Full` key at all; the `mscoree=d` override changes nothing). System
Wine can — into a Proton prefix — and Proton then reads it: `Release 0x80eb1`
(528049), `Version 4.8.03761`, 1.3 GB of prefix, **273 s including the download**
(118 s with winetricks' cache warm). So `--setup` on a Proton prefix runs
`winetricks` with system Wine against `<prefix>/pfx`, and the game still starts
under Proton, DXVK included. An existing prefix takes verbs afterwards with
`bin/game-wine.sh --proton --setup --in <prefix> <game>.exe dotnet48`.

Costs `winetricks` and `cabextract` (both in Dependencies) and a network for the
redistributable, once. A game that wants a *bare* Wine prefix (no Proton at all)
gets one from a plain `.exe` row; nothing here forces Proton.

When an install fails and the log it left names the framework, the row's one
button becomes **Prepare .NET**: one press puts `dotnet48` in that prefix and runs
the installer again, while the status line keeps the line the installer wrote, so
it is still clear why. Nothing is detected in any other case — a row that fails
for another reason keeps its `Install <game>` button.

## Covers for downloads

A repack on disk carries no picture, so the name is looked up once in Steam's
store search (no API key, nothing to sign up for) and the header art is cached
under `~/.local/share/gameshelf/covers/`. The pass runs out of band — the panel
never waits for the network — and only once per name:

```sh
python3 scan-games.py --covers '{"folders":["~/Downloads"]}'   # what the panel runs
GAMESHELF_COVERS=0 ...                                        # turn the lookup off
```

Matching is deliberately blunt: the name has to come out equal after normalising
(punctuation, case, a version tag), or prefix the result exactly, so an artbook
sitting above the game in Steam's results never becomes its cover. A name that
does not match is remembered as a miss and never asked again. Measured on this
library: 86 lookups, 57 covers, 29 misses, 76 s, 3.0 MB — the covers belong to
Valve's CDN and are only used to draw a private list.

## Does it work on Linux?

[ProtonDB](https://www.protondb.com) is the crowd's answer to that, and its
summary per Steam app is one JSON call:
`api/v1/reports/summaries/<appid>.json` → `tier`, `score`, `total`. A Steam row
shows a small dot in that colour:

| Dot | Tier | Means |
|---|---|---|
| green | platinum, gold | people run it without trouble |
| amber | silver, bronze | it runs, with a caveat or a fix-up |
| red | borked | people report it does not run |
| grey | pending | reports exist, not enough of them to judge |
| *none* | — | there is no page for this row |

The verdict rides along from a cache, `~/.local/share/gameshelf/protondb.json`, so
the panel never touches the network. The out-of-band pass asks one appid at a
time, a week apart, and remembers "nobody has reported this" too — otherwise it
would ask again on every open. Hover a row for the exact word and how many reports
stand behind it.

```sh
python3 scan-games.py --compat   # what the panel runs, one appid at a time
GAMESHELF_COMPAT=0 ...           # turn the lookup off
```

**Only a Steam appid has a page.** Games from Lutris, Heroic, a `.desktop` entry or
a folder have none, so they get no dot — matching by name would guess, and a wrong
"it works" is worse than no answer. On this machine that leaves 2 rows of 116; the
dot fills in as Steam games are added. Steam's own Deck rating
(`resolved_category`: verified / playable / unsupported) is a second, Valve-tested
source, and Are We Anti-Cheat Yet a third for online games — neither is read here.

## Environment

Every variable is optional — the defaults are what the panel uses:

| Variable | Default | What it moves |
|---|---|---|
| `GAMESHELF_GAMES_DIR` | `~/Games` | where **Unpack** puts a game |
| `GAMESHELF_WINE_DIR` | `~/.local/share/gameshelf/wine` | the per-game Wine/Proton prefixes |
| `GAMESHELF_PROTON` | *(newest numbered build)* | which Proton to run instead of the newest `~/.local/share/Steam/steamapps/common/Proton <version>` |
| `GAMESHELF_STATE_DIR` | `~/.local/share/gameshelf/tasks` | the one-file-per-task state the panel reads, and the archive cache beside it |
| `GAMESHELF_PROTON_LOG` | *(off)* | set to `1` and Proton keeps its own log per launch under `~/.local/share/gameshelf/proton-logs` — the only thing that says anything about a game that hangs |
| `GAMESHELF_COMPAT` | *(on)* | set to `0` and no ProtonDB lookup happens; a cached verdict still colours a row |

The bar icon counts what can actually be started, so a download waiting to be
unpacked does not inflate the number next to it.

## Manual scan and tests

The scanner is a standalone script; the widget and the panel both just run it.
CI runs all three selftests on every push (`.github/workflows/selftest.yml`).

```bash
python3 scan-games.py '{"sources":["steam","heroic","folders"],"folders":["~/Downloads"]}' | python3 -m json.tool
python3 scan-games.py --classify '{"sources":["folders"],"folders":["~/Downloads"]}'   # fill the archive cache
python3 scan-games.py --sizes    '{"sources":["folders"]}'                                # measure what each game folder takes
python3 scan-games.py --selftest   # builds a fixture tree: every source must find its game, and the noise must stay out
bash bin/game-wine.sh --selftest   # prefix under the configured dir, and --in wins over it
bash bin/game-setup.sh --selftest  # unpack, state file, --trash, --delete, the game-folder guard, candidate search
bash bin/game-watch.sh --selftest  # a game with no window is named, a working one stays quiet
node tests/panel-keys.mjs          # the panel's arrow keys/Enter/filter tokens/folds, run against the QML text itself
```

## Dependencies

- `python3` — standard library only, nothing to install.
- `xdg-open` and the URI handlers for `steam://`, `lutris://`, `heroic://` (each
  launcher ships its own `.desktop` handler).
- The launchers themselves. GameShelf never calls Steam's, Lutris' or Heroic's
  APIs and never writes into their libraries — it only reads their manifest files.
- `wine` — installed by `install.sh` if it is missing; needed only for a
  `Folders` row that is a bare `.exe`. `md5sum` comes with the base system.
- `unrar` and `7z` — installed by `install.sh` if they are missing; only for
  archives (`unrar` because 7z cannot read RAR5, `7z` for RAR5-less archives and
  every unpack), plus `zipfile` from python to list `.zip`.
- `gio` — only for **Remove archive → To the trash**.
- `notify-send` — optional; the unpack/install helper announces start and finish
  when it exists.
- A Proton build (`~/.local/share/Steam/steamapps/common/Proton*`) — optional;
  installers and the games they install use it, everything Wine falls back to
  system `wine` without it. `install.sh` fetches `Proton - Experimental` when
  Steam is installed and no Proton build is in the library.
- `winetricks` and `cabextract` — optional, only for `GAMESHELF_VERBS` / `--setup`
  (a .NET or a VC++ runtime in a game's prefix).

## Known limits

- **Media libraries come from the Steam Linux Runtime.** A game GameShelf starts
  runs Proton directly, without `SteamLinuxRuntime_4`, so Wine's GStreamer plugins
  cannot find libraries the runtime provides (`libnettle.so.8`, `libvpx.so.9`,
  `libtheoradec.so.1` — `libnettle.so*` is not in Proton's own `files/`, measured).
  Every such launch logs those warnings; games run, but a game whose cutscenes go
  through Wine's media stack may have no video. Launching it from Steam is the
  workaround; running Proton through the runtime's `_v2-entry-point` is the fix
  if it ever bites.
- **A Steam shortcut's `LaunchOptions` are not passed on.** Starting the
  shortcut's own executable works, but a flag the shortcut carries (`-windowed`,
  `-dx11`) is only used when Steam itself launches it.
- **One row per folder.** A repack shipping both `start.n.sh` and `start.e-w.sh`
  shows once, native preferred. A per-folder override is the fix if that ever
  guesses wrong.
- **A starter directly in the folder you scan is not a row.** That folder is a
  container — otherwise it would itself be a game called `Downloads` — so a lone
  `.AppImage` or `.exe` dropped straight into `~/Downloads` is found once it sits
  in a folder of its own. An archive at the top is still offered, because
  unpacking it is what creates that folder.
- **`.exe` rows are Wine, warts and all.** The system `wine` with its wine-mono
  and wine-gecko, no DXVK: enough for the small Unity/GameMaker repacks this
  source finds, wrong for a game that wants real Proton and untuned for a game
  with its own `winetricks` recipe. The prefix is per game but nobody tunes it
  for you. Measured on SCRAPSCRAP (Unity 6, GPU-driven instancing): under bare
  Wine the 3D device came up (`Direct3D 11.0 [level 11.1]`) and the menu drew,
  while the world stayed black under the HUD — the same `.exe` under the row's
  own **Proton** button renders the full scrapyard. Press the engine button
  (Auto → Proton) for that kind of title; it needs no Steam entry.
- **A modern Unreal title under Wine is unproven.** Measured on an Unreal Engine
  5.6 repack: Wine 11 + `vcrun2022` in the game's own prefix reached its main menu
  with the menu drawn, while the 3D viewport stayed white — but that run was on a
  virtual display with no GPU (`Xvfb`, and Wine's own EGL init failed there with
  `MESA-EGL: egl: failed to create dri2 screen`), so it says nothing about a real
  GPU. If it stays white on your own screen, that one belongs in Steam, where
  Proton brings DXVK. The `.exe` row is still the right row to *find* it with.
- **Installers are a one-shot guess.** The installer runs once, through Proton, and
  then up to three executables it left in the prefix are offered (biggest first,
  minus uninstallers, redistributables and crash handlers). One that wants a
  runtime, a reboot or another launcher can end with nothing found: the row shows
  the last line the installer wrote, and it says why. `GAMESHELF_VERBS=dotnet48`
  (see above) prepares the prefix against that; `bin/game-wine.sh --in <prefix>`
  starts whatever it did leave.
- **An archive needs a starter inside** to be offered: an `.exe`, an `.AppImage`, a
  `.pck`, a `.pak`. A native Linux game zipped around a bare `.x86_64` binary is not
  offered — unpack that one by hand; the folder row finds it.
- **An install counts by what it left, not by its exit code.** A repack's
  `Setup.exe` often ends non-zero after a successful extract (its last page
  starts the game, and that child dies), so the game in the prefix decides.
  Pressing Install on a row whose prefix already holds a game skips the
  installer and adopts it. A helper that dies mid-run is offered as a retry
  after two hours instead of sitting on `Installing…`.
- **One row per download.** Two repacks of the same game (a FitGirl and a KaOs) are
  two rows. Hide one.
- **The background classify pass runs from the panel.** The bar icon's count can be
  one download short until the panel has been opened once.
- **Epic and GOG libraries are read defensively** — neither was installed when
  this was written, so those branches are unverified until they hold a game.
- **A shortcut without an appid is skipped.** Steam writes one for every entry it
  has launched since 2022; an older entry has none, and there is nothing to
  start it with.
- **A `.desktop` entry that only runs `steam://rungameid/...` is not listed
  twice** — the Steam source already has it.
- Folder titles come from the directory name, so a folder called
  `Project.Zomboid-jc141` shows up as "Project Zomboid jc141" — except when the
  game sits in a container a repack made (`game/`, `files/win64/`), where the
  name is taken from the folder above it rather than from `game`.

## License

MIT — see [LICENSE](LICENSE).

Not affiliated with, sponsored by or endorsed by Omarchy, Steam, Valve, Lutris,
Heroic Games Launcher or OmaGames.
