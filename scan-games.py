#!/usr/bin/env python3
"""Scan this machine for installed games and print one JSON line.

Sources, each switchable in the plugin settings:

  steam    appmanifest_*.acf in every Steam library (libraryfolders.vdf lists
           them, so games on other drives are found too), minus Proton and
           the Steam Linux Runtimes, which are not games
  shortcuts  non-Steam games added to Steam (userdata/<id>/config/shortcuts.vdf),
           started through their own executable — Steam's rungameid refuses these
           ids (measured) — and skipped when the file they point at is gone
  lutris   ~/.config/lutris/games/*.yml
  heroic   ~/.config/heroic/ side-loaded apps, Epic (legendary) and GOG
  desktop  .desktop entries with Categories=Game (native, /usr/share and
           Flatpak exports), minus the launchers of the other sources
  folders  executables that look like game launchers, up to DEPTH levels
           below each folder you configure

A download that is not a game yet shows up as a row that turns it into one: a
repack archive (.rar/.zip/.7z holding a starter) gets Unpack, a downloaded
installer (setup.exe, Install.exe) gets Install. bin/game-setup.sh does the work
and writes one <hash>.state file per task under
~/.local/share/gameshelf/tasks; the state is read here so a row can show status
and only offer Launch once the game really exists.

Usage:
  scan-games.py '{"sources":["steam","heroic","folders"],"folders":["~/Downloads"],"hidden":["steam:892970"]}'
  scan-games.py --selftest          # fixture tree in a temp dir, no real home

Output is a single JSON line:
  {"games":[{id,name,source,sourceLabel,detail,launch:[argv]}],"counts":{source:n},"errors":[..]}

`launch` is an argv list for Quickshell.execDetached(). Steam, Lutris and Heroic
all register a URI handler on this box (steam://, lutris://, heroic://), so
every launcher we do not own goes through xdg-open — one code path, no
per-launcher shell quoting.
"""

import glob
import hashlib
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile

DEPTH = 3  # how deep below a configured folder we look for a game launcher

# What the folders source walks when the setting does not name any folder.
# Kept equal to manifest.json's `folders` default: that one seeds shell.json, this
# one answers a scan whose options carry no key at all.
DEFAULT_FOLDERS = ["~/Downloads", "~/Games"]

# Bumped when the JSON shape changes in a way a panel built for the old one
# would misread. The panel compares it and says so instead of showing nonsense.
SCHEMA = 2

SOURCE_LABELS = {
    "steam": "Steam",
    "shortcuts": "Steam shortcuts",
    "lutris": "Lutris",
    "heroic": "Heroic",
    "desktop": "Desktop",
    "folders": "Folders",
}

# Proton and the Steam Linux Runtimes live in steamapps like games do.
# Steam library entries that are infrastructure, not games: runtimes, Proton
# builds, redistributables. Matched on the installdir slug (what Steam calls
# the folder), not the display name — a game *called* "Proton..." still shows.
# ponytail: a slug list, not a manifest-field rule; Steam adds new runtimes
# (SteamLinuxRuntime_sniper, _soldier, ...) by suffix, covered by the prefix.
STEAM_TOOL = re.compile(
    r"^steamlinuxruntime|^proton(\s*-\s*experimental|\s*\d)|^steampowered\b|redistributable|directx|physx|runtime$",
    re.I)
# A .desktop entry whose *name* is a runtime: there is no installdir slug to
# match on, and a launcher called Proton is not a game row either way. Only
# tool-shaped names refuse here — a game called "Proton Racing Club" is a game.
NOT_A_GAME = re.compile(r"^steam linux runtime$|^proton(\s*-\s*experimental|\s*\d)|^steamworks common redistributables$", re.I)

# A file that looks like something you double-click to play. Note there is no
# bare ".sh" case: a repack folder is full of helper scripts (actions.sh,
# patch.sh) that would each become a "game".
LAUNCHER = re.compile(r"^(start|run|launch|play|game)|.*\.(AppImage|run|x86_64|linux)$", re.I)
SKIP_FILE = re.compile(
    r"\.(so|dll|py|desktop|txt|md|json|log|bat|zip|7z|tar|gz|md5|sha1|sha256|sfv)$"
    r"|install|setup|uninstall|patch|update|config|fix|readme|actions|library",
    re.I,
)
# Something that ships inside a game folder but is never the game you came for.
NOT_THE_GAME = re.compile(
    r"unitycrashhandler|crashhandler|crashreport|errorreport|blizzarderror|unins"
    r"|vcredist|vc_redist|dxsetup|dxwebsetup|oalinst|dotnetfx|prereq|redist"
    r"|setup|install|updater|notification_helper|steamclient_loader"
    r"|quicksfv|quicksfw|md5sum|hashcheck",   # the repack's own checksum tools
    re.I,
)
# Folders a repack drops the game into; the title comes from further up.
GENERIC_DIR = re.compile(
    r"^(game|games|bin|x64|x86|win64|win32|data|files|dist|build|release|app|contents|windows|linux|macos"
    r"|setup|install|installer)$",
    re.I,
)
# The Wine starter, found next to this file so a renamed plugin folder still works.
WINE_RUN = os.path.join(os.path.dirname(os.path.realpath(__file__)), "bin", "game-wine.sh")
# The unpack/install helper, next to it for the same reason.
GAME_SETUP = os.path.join(os.path.dirname(os.path.realpath(__file__)), "bin", "game-setup.sh")

# A download you have to unpack. What makes an archive a game rather than a
# texture or sound pack is a starter inside it: a Windows/Linux executable, a
# Godot .pck, an Unreal .pak. Measured on this box: 15 of 16 flagged archives in
# ~/Downloads were games, and no asset pack was flagged.
ARCHIVE = re.compile(r"\.(rar|zip|7z)$", re.I)
STARTER = re.compile(r"\.(exe|AppImage|pck|pak|x86_64|linux)$|_data/", re.I)
# Something you run once to get a game: FitGirl/KaOs/Vanya repacks, a GOG setup.
INSTALLER = re.compile(r"(^|[\s._-])(setup|install|installer)", re.I)
ARCHIVE_TIMEOUT = 60   # seconds to list one archive: a cold 16 GB rar takes ~20,
                       # and this runs in the background pass, not in the scan


def home_of(opts):
    return os.path.expanduser(opts.get("home") or "~")


def run(argv, timeout=10):
    try:
        return subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
    except Exception:
        return None


# ── Steam ────────────────────────────────────────────────────────────────────

def steam_libraries(home):
    """Every library path in libraryfolders.vdf, plus the defaults."""
    roots = [f"{home}/.steam/steam/steamapps", f"{home}/.local/share/Steam/steamapps"]
    libs = set()
    for root in roots:
        vdf = os.path.join(root, "libraryfolders.vdf")
        if os.path.exists(vdf):
            text = open(vdf, errors="replace").read()
            libs.update(m.replace("\\\\", "/") for m in re.findall(r'"path"\s+"([^"]+)"', text))
        if os.path.isdir(root):
            libs.add(os.path.dirname(root))
    return libs


def steam_icon(home, appid):
    """Steam's own art for an appid: the portrait capsule first (a square crop of
    it reads like an app icon), then the wide header. Nothing is downloaded."""
    for client in (f"{home}/.local/share/Steam", f"{home}/.steam/steam"):
        for name in ("library_600x900.jpg", "header.jpg"):
            path = f"{client}/appcache/librarycache/{appid}/{name}"
            if os.path.exists(path):
                return path
    return ""


def scan_steam(home, hidden):
    games, seen, seen_appid = [], set(), set()
    for lib in sorted(steam_libraries(home)):
        for man in sorted(glob.glob(f"{lib}/steamapps/appmanifest_*.acf")):
            man = os.path.realpath(man)
            if man in seen:
                continue
            seen.add(man)
            text = open(man, errors="replace").read()
            appid = re.search(r'"appid"\s+"(\d+)"', text)
            name = re.search(r'"name"\s+"([^"]+)"', text)
            if not (appid and name):
                continue
            appid = appid.group(1)
            if appid in seen_appid:
                continue    # the same game installed in a second library
            seen_appid.add(appid)
            name = name.group(1)
            installdir = re.search(r'"installdir"\s+"([^"]+)"', text)
            if installdir:
                if STEAM_TOOL.search(installdir.group(1)):
                    continue    # a runtime or redistributable, judged by its slug
            elif NOT_A_GAME.search(name):
                continue    # no slug to judge by: the name is all there is
            gid = f"steam:{appid}"
            if gid in hidden:
                continue
            libraries = steam_libraries(home)
            detail = f"appid {appid}"
            if len(libraries) > 1:
                detail += " · " + os.path.basename(lib.rstrip("/"))
            entry = {
                "id": gid,
                "name": name,
                "source": "steam",
                "detail": detail,
                "launch": ["xdg-open", f"steam://rungameid/{appid}"],
            }
            # Where it lives and what it takes: the manifest knows both, and
            # the row otherwise has no folder to open and no size to show.
            if installdir:
                folder = os.path.join(lib, "steamapps", "common", installdir.group(1))
                if os.path.isdir(folder):
                    entry["folder"] = os.path.realpath(folder)
            size = re.search(r'"SizeOnDisk"\s+"(\d+)"', text)
            if size:
                entry["bytes"] = int(size.group(1))
                entry["size"] = human_bytes(int(size.group(1)))
            icon = steam_icon(home, appid)
            if icon:
                entry["iconFile"] = icon
            games.append(entry)
    return games


# ── Steam non-Steam shortcuts ────────────────────────────────────────────────

def read_vdf(data, pos=0):
    """Parse the binary KeyValues Steam writes for shortcuts.

    Valve's types here are object (0x00), string (0x01) and int32 (0x02).
    Newer builds also emit uint64 (0x07) and float (0x03) in other VDF files;
    an unknown key is skipped by size instead of ending the walk, so one
    stray entry cannot drop every shortcut after it. A truncated file (Steam
    rewriting it while we read) returns whatever completed before the cut
    instead of raising: the caller never loses every entry to one bad tail.
    """
    out = {}
    try:
        while pos < len(data):
            kind = data[pos]
            pos += 1
            if kind == 0x08:                      # end of this object
                return out, pos
            end = data.index(b"\x00", pos)
            key = data[pos:end].decode("utf-8", "replace")
            pos = end + 1
            if kind == 0x00:                      # nested object
                value, pos = read_vdf(data, pos)
            elif kind == 0x01:                    # string
                end = data.index(b"\x00", pos)
                value = data[pos:end].decode("utf-8", "replace")
                pos = end + 1
            elif kind == 0x02:                    # int32
                value = int.from_bytes(data[pos:pos + 4], "little")
                pos += 4
            elif kind in (0x03, 0x07):            # float / uint64: skip 8 bytes
                if pos + 8 > len(data):
                    return out, len(data)
                value = None
                pos += 8
            elif kind == 0x05:                    # pointer: skip 4 bytes
                if pos + 4 > len(data):
                    return out, len(data)
                value = None
                pos += 4
            else:
                return out, len(data)
            out[key] = value
    except (ValueError, IndexError):
        return out, len(data)
    return out, pos


def scan_shortcuts(opts, home, hidden):
    """Games added to Steam by hand, started through their own executable.

    Steam keeps the launchable appid in the entry, so nothing has to be recomputed
    from the exe path. The URI is not used: `steam://rungameid/<shortcut appid>`
    answers "Unknown GameID type" on the current build for these ids — measured
    with the unsigned id, the signed one, `steam://run/` and `steam -applaunch`,
    the last two resolving to an unrelated store app. A row whose button does
    nothing is worse than one that starts the game itself.
    """
    games, gone, seen = [], [], set()
    seen_gids = set()
    engines, compat = engine_overrides(opts), steam_compat(opts)
    for root in (f"{home}/.steam/steam", f"{home}/.local/share/Steam"):
        for path in sorted(glob.glob(f"{root}/userdata/*/config/shortcuts.vdf")):
            real = os.path.realpath(path)
            if real in seen:
                continue
            seen.add(real)
            try:
                entries = read_vdf(open(real, "rb").read())[0].get("shortcuts") or {}
            except Exception:
                continue
            for key in sorted(entries, key=lambda k: int(k) if str(k).isdigit() else 0):
                entry = entries[key]
                name = str(entry.get("AppName") or "").strip()
                appid = entry.get("appid")
                if not name or not isinstance(appid, int):
                    continue
                gid = f"shortcut:{appid}"
                if gid in hidden or gid in seen_gids:
                    continue
                seen_gids.add(gid)
                exe = str(entry.get("Exe") or "").strip().strip('"')
                title = re.sub(r"\.exe$", "", name, flags=re.I)
                if not os.path.exists(exe):
                    # A shortcut outlives the file it points at: the drive is
                    # unmounted, or the download was unpacked somewhere else.
                    # Listing it would be a row that cannot start.
                    gone.append(title)
                    continue
                row = {
                    "id": gid,
                    "name": title,
                    "source": "shortcuts",
                    "detail": "Steam shortcut · " + (os.path.basename(exe) or name),
                    "launch": [exe],        # a native shortcut runs as it is
                }
                # Steam's own per-shortcut options ride behind the executable,
                # never in front of it: game-wine.sh reads a leading "-" as its
                # own flag. Broken quotes drop the options, not the row.
                opts_words = []
                raw_opts = str(entry.get("LaunchOptions") or "").strip()
                if raw_opts:
                    try:
                        opts_words = shlex.split(raw_opts)
                    except ValueError:
                        opts_words = []
                if exe.lower().endswith(".exe"):
                    # A shortcut's default engine is Steam's own pick, read from
                    # config.vdf; Steam cannot launch the id itself (measured:
                    # Unknown GameID type), so the build runs the game.
                    row["launch"], row["engine"], row["engineChoice"] = engine_row(
                        engines, compat, gid, exe, default="steam",
                        extra=tuple(opts_words))
                elif opts_words:
                    row["launch"] = [exe] + opts_words
                if opts_words:
                    row["detail"] += " · " + raw_opts
                games.append(row)
    return games, gone


# ── Desktop entries that are games ───────────────────────────────────────────

DESKTOP_DIRS = (
    "{home}/.local/share/applications",
    "/usr/share/applications",
    "{home}/.local/share/flatpak/exports/share/applications",
    "/var/lib/flatpak/exports/share/applications",
)

# Front ends for other libraries or for streaming: they start games, they are
# not games. Whatever is inside them comes from the sources that own it. Matched
# on the entry's own name (a reverse-DNS id ends in it), so a game that merely
# has "steam" in its title is left alone.
LAUNCHER_ENTRY = {
    "steam", "lutris", "heroic", "heroicgameslauncher", "moonlight", "playnite",
    "bottles", "itch", "itchio", "retroarch", "prism", "prismlauncher", "heroic-launcher",
}


def scan_desktop(opts, hidden):
    """Games that ship a .desktop entry. `desktopDirs` overrides where to look
    (the selftest uses it so the real system directories stay out)."""
    home = home_of(opts)
    dirs = opts.get("desktopDirs") or DESKTOP_DIRS
    if isinstance(dirs, str):
        dirs = dirs.split(",")
    games, seen, seen_gids = [], set(), set()
    for pattern in dirs:
        for path in sorted(glob.glob(os.path.join(pattern.format(home=home), "*.desktop"))):
            real = os.path.realpath(path)
            if real in seen:
                continue
            seen.add(real)
            try:
                text = open(real, errors="replace").read()
            except OSError:
                continue
            if not re.search(r"^Categories=.*\bGame\b", text, re.M):
                continue
            if re.search(r"^NoDisplay=true", text, re.M):
                continue
            name = re.search(r"^Name=(.+)$", text, re.M)
            command = re.search(r"^Exec=(.+)$", text, re.M)
            if not (name and command):
                continue
            stem = os.path.splitext(os.path.basename(path))[0]
            # "net.lutris.Lutris" -> "lutris": the entry's own name is the last
            # part of a reverse-DNS id.
            if stem.split(".")[-1].lower() in LAUNCHER_ENTRY or NOT_A_GAME.search(name.group(1)):
                continue
            # A shortcut to a Steam game: the Steam source already lists it.
            if "steam://rungameid/" in command.group(1):
                continue
            gid = f"desktop:{stem}"
            if gid in hidden or gid in seen_gids:
                continue
            seen_gids.add(gid)
            # TryExec names a program that must exist for the entry to mean
            # anything; an entry pointing at nothing is not a game we can start.
            tryexec = re.search(r"^TryExec=(.+)$", text, re.M)
            if tryexec:
                prog = tryexec.group(1).strip()
                if "/" in prog:
                    if not os.path.isfile(prog):
                        continue
                elif not shutil.which(prog):
                    continue
            # Exec is a miniature shell line: quotes group, %u/%U/%f/%F/%i are
            # field codes a game never needs files for, and env VAR=… prefixes
            # must be peeled off so the binary is the thing we launch (and the
            # thing the Args button appends to).
            argv = []
            try:
                argv = [w for w in shlex.split(command.group(1))
                        if w not in ("%u", "%U", "%f", "%F", "%i", "%%")]
            except ValueError:
                argv = []
            env = []
            while argv and (argv[0] == "env" or re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", argv[0])):
                if argv[0] == "env":
                    argv.pop(0)
                else:
                    env.append(argv.pop(0))
            if not argv:
                continue
            binary = os.path.basename(argv[0])
            # Direct argv when the program is there (absolute path, or on PATH);
            # gio stays the fallback for entries that only a helper knows how
            # to start (a Flatpak export, a wrapper script).
            head = argv[0]
            direct = os.path.isabs(head) and os.path.exists(head)
            if not direct and "/" not in head and shutil.which(head):
                direct = True
            launch = (["env"] + env + argv) if (direct and env) else argv if direct else ["gio", "launch", path]
            entry = {
                "id": gid,
                "name": name.group(1).strip(),
                "source": "desktop",
                "detail": binary,
                "launch": launch,
            }
            # #10: an absolute Exec whose binary is not there is a row that
            # cannot start — say so here, where direct-vs-gio is decided.
            if os.path.isabs(argv[0]) and not os.path.exists(argv[0]):
                entry["state"] = "gone"
                entry["status"] = "Its file is gone — reinstall or remove the entry"
            # The entry's own Icon= is either a path or a theme name; the panel
            # resolves the name itself.
            icon = re.search(r"^Icon=(.+)$", text, re.M)
            if icon:
                icon = icon.group(1).strip()
                entry["iconFile" if icon.startswith("/") else "iconName"] = icon
            # Path= is the entry's working directory: the game's own folder.
            # Without it the executable's directory is the folder we have.
            path_line = re.search(r"^Path=(.+)$", text, re.M)
            folder = path_line.group(1).strip() if path_line else ""
            if folder and os.path.isdir(folder):
                entry["folder"] = os.path.realpath(folder)
            elif argv and os.path.isabs(argv[0]) and os.path.isfile(argv[0]):
                entry["folder"] = os.path.dirname(os.path.realpath(argv[0]))
            games.append(entry)
    return games


# ── Lutris ───────────────────────────────────────────────────────────────────

def scan_lutris(home, hidden, opts=None):
    """Lutris games, started through their own exe when the yml names one.

    ponytail: no Lutris games on this box, so `game.exe`/`runner` come from
    Lutris' own yml layout; the rungame URI stays the fallback for an entry
    whose exe is gone or never was recorded.
    """
    opts = opts or {}
    games = []

    def _unquote(value):
        """One layer of YAML quoting: Lutris writes `name: 'Quoted: Title'`."""
        value = (value or "").strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
            return value[1:-1]
        return value

    engines, compat = engine_overrides(opts), steam_compat(opts)
    for yml in sorted(glob.glob(f"{home}/.config/lutris/games/*.yml")):
        text = open(yml, errors="replace").read()
        name = re.search(r"^\s*name:\s*(.+)$", text, re.M)
        slug = re.search(r"^\s*slug:\s*(.+)$", text, re.M)
        slug = (_unquote(slug.group(1)) if slug else os.path.basename(yml)[:-4])
        gid = f"lutris:{slug}"
        if gid in hidden:
            continue
        exe = re.search(r"^\s*exe:\s*(.+)$", text, re.M)
        runner = re.search(r"^\s*runner:\s*(.+)$", text, re.M)
        exe_path = os.path.expanduser(_unquote(exe.group(1))) if exe else ""
        row = {
            "id": gid,
            "name": (_unquote(name.group(1)) if name else slug),
            "source": "lutris",
        }
        if exe_path and os.path.exists(exe_path):
            row["launch"], row["engine"], row["engineChoice"] = engine_row(
                engines, compat, gid, exe_path)
            row["detail"] = "Lutris · " + (_unquote(runner.group(1)) if runner else "lutris")
        else:
            row["detail"] = "lutris:rungame/" + slug
            row["launch"] = ["xdg-open", f"lutris:rungame/{slug}"]
        games.append(row)
    return games


# ── Heroic ───────────────────────────────────────────────────────────────────

def _titles(data, runner):
    """Yield (app_name, title, executable) from Heroic's library files.

    The sideload file is a {"games": [...]} dict (measured on this box); Epic
    and GOG keep an app_name -> config mapping. With no Epic or GOG title
    installed here those two shapes are unverified — hence the defensive walk.
    """
    if isinstance(data, dict) and isinstance(data.get("games"), list):
        entries = data["games"]
    elif isinstance(data, list):
        entries = [e for e in data if isinstance(e, dict)]
    elif isinstance(data, dict) and isinstance(data.get("games"), dict):
        entries = [dict(v, app_name=k) for k, v in data["games"].items() if isinstance(v, dict)]
    elif isinstance(data, dict):
        entries = [dict(v, app_name=k) for k, v in data.items() if isinstance(v, dict)]
    else:
        entries = []
    for e in entries:
        app_name = e.get("app_name") or e.get("appName") or e.get("id")
        title = e.get("title") or e.get("name") or app_name
        install = e.get("install") or {}
        exe = install.get("executable") if isinstance(install, dict) else None
        folder = None
        if isinstance(install, dict):
            for key in ("install_path", "installPath", "path"):
                if install.get(key):
                    folder = os.path.expanduser(str(install[key]))
                    break
        if app_name:
            yield (str(app_name), str(title),
                   (os.path.expanduser(str(exe)) if exe else None),
                   (os.path.realpath(folder) if folder and os.path.isdir(folder) else None))


def scan_heroic(home, hidden):
    games, seen_exe = [], set()
    files = [
        ("sideload", f"{home}/.config/heroic/sideload_apps/library.json"),
        ("legendary", f"{home}/.config/heroic/legendaryConfig/legendary/installed.json"),
        ("gog", f"{home}/.config/heroic/gog_store/installed.json"),
    ]
    for runner, path in files:
        if not os.path.exists(path):
            continue
        try:
            data = json.load(open(path, errors="replace"))
        except ValueError:
            continue
        for app_name, title, exe, folder in _titles(data, runner):
            gid = f"heroic:{app_name}"
            if gid in hidden:
                continue
            # A side-loaded game is a plain executable here, and we already know
            # its path — run it. That also tags the path so the folder scan
            # below does not list the same game twice.
            if exe and os.path.exists(exe):
                launch = [exe]
                seen_exe.add(os.path.dirname(os.path.realpath(exe)))
            else:
                launch = ["xdg-open", f"heroic://launch/{runner}/{app_name}"]
            row = {
                "id": gid,
                "name": title,
                "source": "heroic",
                "detail": runner,
                "launch": launch,
            }
            if folder:
                row["folder"] = folder
            games.append(row)
    return games, seen_exe


# ── Configured folders ───────────────────────────────────────────────────────

def launcher_rank(entry):
    """How good a starter is this file, or None when it is not one at all.

    Native starter first, AppImage next, any other script, then a bare Windows
    executable - which needs Wine and only wins in a folder that has nothing
    better. Rank 5 is not a game at all: it is an installer, and the panel offers
    to run it once instead of launching it.
    """
    name = entry.name
    if name.lower().endswith(".exe"):
        if INSTALLER.search(name) and not re.search(r"unins|redist|crash|dxsetup|vc_redist", name, re.I):
            return 5
        return None if NOT_THE_GAME.search(name) else 4
    if SKIP_FILE.search(name) or not LAUNCHER.search(name):
        return None
    if not (name.endswith((".sh", ".AppImage", ".run")) or os.access(entry.path, os.X_OK)):
        return None
    return 0 if re.match(r"(?i)start\.n", name) else \
           1 if name.endswith(".AppImage") else \
           2 if re.match(r"(?i)start", name) else 3


def norm_title(name):
    """A title reduced to what makes two rows the same game."""
    return re.sub(r"[^a-z0-9]", "", str(name or "").lower())


def games_dir(opts):
    """Where Unpack puts a game, the one folder whose contents are ours to delete."""
    return os.path.realpath(os.environ.get("GAMESHELF_GAMES_DIR")
                            or os.path.join(home_of(opts), "Games"))


def unpacked_titles(opts):
    """The titles already sitting in the games dir, as norm_title strings."""
    try:
        return {norm_title(_f) for _f in os.listdir(games_dir(opts))}
    except OSError:
        return set()


def walk_cache_path(opts):
    return os.path.join(os.path.dirname(state_dir(opts)), "walk.json")


def walk_cache(opts):
    try:
        with open(walk_cache_path(opts)) as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def dir_stamp(path, depth=0):
    """A folder's mtime, deepest within `depth` levels of children.

    A game's files changing moves at least one stamp along the path, and this
    is the price of one scandir per level — milliseconds, not the walk itself.
    `cached_walk` uses depth 1 so a starter added *inside* an existing game
    folder is seen without the root moving; `sizes_pass` keeps depth 0.
    """
    try:
        stamp = os.stat(path).st_mtime_ns
        if depth < 0:
            return stamp
        with os.scandir(path) as it:
            for entry in it:
                try:
                    if entry.is_dir(follow_symlinks=False) and depth > 0:
                        stamp = max(stamp, dir_stamp(entry.path, depth - 1))
                    else:
                        stamp = max(stamp, entry.stat().st_mtime_ns)
                except OSError:
                    pass
        return stamp
    except OSError:
        return None


def cached_walk(root, build, cache):
    """A folder walk, keyed by the root's and each direct child's stamps.

    Cold, the 772 directories this walks cost 7 s; nothing in them changes between
    two panel opens, and any write to a directory changes its mtime, so a cached
    answer cannot outlive the folder it describes. The key is `walk_stamp`:
    the root plus depth-1 children, so a starter dropped into an existing game
    folder is seen on the next scan without the root itself moving. Deeper than
    one level the child's own stamp still moves when its contents change.
    """
    path = os.path.realpath(os.path.expanduser(root))
    key = path + "|" + build.__name__
    stamp = dir_stamp(path, 1)
    if stamp is None:
        return []
    hit = cache.get(key) or {}
    if hit.get("m") == stamp and "w" in hit and ok_shape(build, hit["w"]):
        return hit["w"]
    got = [list(item) if isinstance(item, tuple) else item for item in build(path)]
    cache[key] = {"m": stamp, "w": got}
    return got


def ok_shape(build, rows):
    """Does a cached walk still match what build() yields today?

    A walk cached by an older scanner (two fields where three are read now)
    is a cold walk waiting to happen, not an error: rebuild it once and the
    file rewrites itself.
    """
    if build is walk_launchers:
        return all(len(r) == 3 for r in rows)
    return True


def game_removal(opts, dest):
    """Trash-or-delete argv for a game folder, or None when the folder is not ours.

    Only a folder inside the games dir can be named: it is there because we unpacked
    it, and Remove game must not be able to point anywhere else.
    """
    real = os.path.realpath(str(dest or ""))
    if not real or not os.path.isdir(real):
        return None
    home_dir = games_dir(opts)
    if real == home_dir or not (real + "/").startswith(home_dir + "/"):
        return None
    return {"trash": [GAME_SETUP, "remove", real, "--trash"],
            "delete": [GAME_SETUP, "remove", real, "--delete"]}


def wine_dir(opts):
    """Where game-wine.sh keeps one prefix per installed game.

    Mirrors game-wine.sh's own default so the scanner can name a prefix folder
    it is allowed to measure and (through game-setup.sh) remove.
    """
    env = os.environ.get("GAMESHELF_WINE_DIR")
    if env:
        return os.path.realpath(env)
    return os.path.realpath(os.path.join(home_of(opts), ".local", "share",
                                          "gameshelf", "wine"))


def prefix_removal(opts, prefix):
    """Trash-or-delete argv for an installer's prefix, or None when not ours.

    Only a strict child of the wine dir can be named: the root holds every
    other game's prefix, and deleting it would take them all with it.
    """
    real = os.path.realpath(str(prefix or ""))
    if not real or not os.path.isdir(real):
        return None
    root = wine_dir(opts)
    if real == root or not (real + "/").startswith(root + "/"):
        return None
    return {"trash": [GAME_SETUP, "remove", real, "--trash"],
            "delete": [GAME_SETUP, "remove", real, "--delete"]}


def launched_path(opts):
    return os.path.join(os.path.dirname(state_dir(opts)), "launched.json")


def launched_log(opts):
    """When each game last ran and how long its window was up, as game-watch.sh
    writes it. Read-only here: the panel never invents a number."""
    try:
        with open(launched_path(opts)) as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def sizes_path(opts):
    return os.path.join(os.path.dirname(state_dir(opts)), "sizes.json")


def sizes_cache(opts):
    try:
        with open(sizes_path(opts)) as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def human_bytes(n):
    """'42 GB', '1.5 GB', '850 MB' — a disk size read at a glance, not a byte count."""
    n = max(0, int(n))
    for unit, size in (("GB", 1 << 30), ("MB", 1 << 20), ("KB", 1 << 10)):
        if n >= size:
            return ("%.1f" % (n / float(size))).rstrip("0").rstrip(".") + " " + unit
    return "%d B" % n


def row_game_dir(game, opts):
    """The game's own folder: the first level under the games dir that holds its
    program. One level is a container (an archive, a shared folder), not a game."""
    root = games_dir(opts) + "/"
    for argv in (game.get("launch"), game.get("run")):
        last = (argv or [""])[-1]
        if isinstance(last, str) and last.startswith(root):
            parts = last[len(root):].split("/")
            if len(parts) >= 2:
                return root + parts[0]
    return ""


def game_dirs(games, opts):
    """The folders worth measuring: one row's own folder, never a container that
    several games share — one number for many games is not a size."""
    by_dir = {}
    for g in games:
        folder = row_game_dir(g, opts)
        if folder:
            by_dir.setdefault(folder, set()).add(str(g.get("name")))
    folders = {d for d, names in by_dir.items() if len(names) == 1 and os.path.isdir(d)}
    # A row whose folder lives outside the games dir (a shortcut's exe folder, a
    # Lutris install) is measured the same way: its own folder, once, when no
    # other row shares it. The exe's directory is the game's own — saves and all.
    for g in games:
        folder = g.get("folder")
        if folder and os.path.isdir(folder):
            by_dir.setdefault(folder, set()).add(str(g.get("name")))
    folders |= {d for d, names in by_dir.items() if len(names) == 1 and os.path.isdir(d)}
    # An installer's prefix is a folder like any other for du's purposes: it is
    # where the disk went, and the row only names it through --in.
    for g in games:
        rem = prefix_removal(opts, prefix_of(g))
        if rem:
            folders.add(os.path.realpath(prefix_of(g)))
    return folders


def prefix_of(game):
    """The prefix an installed row runs in: the value after --in, or ""."""
    argv = game.get("launch") or []
    if "--in" in argv:
        at = argv.index("--in")
        if at + 1 < len(argv) and isinstance(argv[at + 1], str):
            return argv[at + 1]
    return ""


def last_exe_of(argv):
    """The executable a launch argv ultimately runs, or "".

    The last absolute path in argv that exists as a file: for a Wine row that
    is the .exe behind the helper flags, for a native row the binary itself.
    xdg-open/gio URIs have no such word and stay folderless.
    """
    for word in reversed(argv or []):
        if isinstance(word, str) and os.path.isabs(word) and os.path.isfile(word):
            return word
    return ""


def sizes_pass(opts):
    """Measure what each game folder takes. Out of band: a cold du over a terabyte is
    minutes of disk, and no row is worth waiting that long for.

    A prefix is measured twice over: the whole folder (`b`, what the row shows)
    and its `pfx` share (`pb`, what Proton itself takes — the number that
    answers "what does the game take?" once saves in drive_c are excluded).
    """
    path = sizes_path(opts)
    cache = sizes_cache(opts)
    for folder in sorted(game_dirs(scan(opts)["games"], opts)):
        stamp = dir_stamp(folder)
        entry = cache.get(folder) or {}
        pfx = os.path.join(folder, "pfx")
        if stamp is not None and entry.get("m") == stamp and entry.get("b") is not None:
            if not os.path.isdir(pfx) or entry.get("pb") is not None:
                continue
        out = subprocess.run(["du", "-sb", "--", folder], capture_output=True, text=True)
        if out.returncode != 0:
            continue
        entry = {"b": int(out.stdout.split("\t")[0]), "m": stamp, "at": time.time()}
        if os.path.isdir(pfx):
            pout = subprocess.run(["du", "-sb", "--", pfx], capture_output=True, text=True)
            if pout.returncode == 0:
                entry["pb"] = int(pout.stdout.split("\t")[0])
        cache[folder] = entry
        # Written as it goes: a pass over a hundred folders must survive an interrupt.
        _write_json(path, cache)
    return len(cache)


def _write_json(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".tmp", "w") as f:
        json.dump(data, f, sort_keys=True)
    os.replace(path + ".tmp", path)


def rank_row(game):
    """Which of two rows for one title is worth keeping: playable, installer, archive."""
    if game.get("launch"):
        return 0
    return 1 if str(game.get("action") or "").startswith("Install") else 2


def merge_titles(games):
    """One row per title: a second copy of a download is not a second game.

    The better row takes the slot — a playable one over an installer over an archive
    — and the row it replaced hands over its button, so nothing is lost but the
    repetition. Two buttons with the same label are the same offer twice: the
    second is dropped (measured: one archive copied into two folders).
    """
    best, order = {}, []
    for game in games:
        key = (game.get("source"), norm_title(game.get("name")))
        if not key[1]:
            order.append(game)
            continue
        first = best.get(key)
        if first is None:
            best[key] = game
            order.append(game)
            continue
        win, lose = ((game, first) if (rank_row(game), len(str(game.get("detail", ""))))
                     < (rank_row(first), len(str(first.get("detail", "")))) else (first, game))
        label = lose.get("action")
        if label and lose.get("run"):
            used = [win.get("action")] + [a.get("label") for a in win.get("extraActions") or []]
            shown = label
            if shown in used:
                # Two installers for one game are two offers, not two games: the
                # second keeps its button and is named by the folder it came from,
                # because two identical "Install X" buttons is what we just removed.
                path = str(lose["run"][-1])
                shown = label + " · " + os.path.basename(os.path.dirname(path))
                if shown in used:
                    shown += " · " + os.path.basename(path)
            win.setdefault("extraActions", []).append({"label": shown, "run": lose["run"]})
        if lose.get("remove") and not win.get("remove"):
            win["remove"] = lose["remove"]
        if lose is first:               # the newcomer won the slot
            order[order.index(first)] = game
            best[key] = game
    return order


def walk_launchers(root, depth=DEPTH):
    """Yield (rank, path, candidates) for the best starter in each folder.

    One row per directory, so a repack that ships both a native and a Wine
    starter (start.n.sh / start.e-w.sh) yields one game, not two. The native
    one wins by rank; the other candidates ride along so the panel can offer
    the folder's own choice (starters.json) instead of guessing.
    """
    root = os.path.expanduser(root)
    if not os.path.isdir(root):
        return
    cands = {}
    stack = [(root, 0)]
    while stack:
        path, level = stack.pop()
        try:
            entries = list(os.scandir(path))
        except OSError:
            continue
        here = []
        for e in entries:
            if e.is_dir(follow_symlinks=False):
                if level + 1 < depth and not e.name.startswith("."):
                    stack.append((e.path, level + 1))
                continue
            rank = launcher_rank(e)
            if rank is not None:
                here.append((rank, e.path))
        if here and os.path.dirname(here[0][1]) != os.path.realpath(root):
            cands[os.path.dirname(here[0][1])] = sorted(here)
    # The .exe a repack keeps under files/game-root is the same game as the
    # start.e-w.sh above it, so a rung only survives when no ancestor folder
    # already has a starter at least as good.
    for d in sorted(cands):
        ranked = cands[d]
        rank, path = ranked[0]
        if any(d != k and d.startswith(k.rstrip("/") + "/") and cands[k][0][0] <= rank
               for k in cands):
            continue
        yield rank, path, [p for _, p in ranked]


def _folder_title(path):
    """Folder name for a game, climbing past the containers a repack puts it in."""
    while True:
        name = os.path.basename(path.rstrip("/"))
        if not GENERIC_DIR.match(name) or path in ("", "/"):
            return name
        path = os.path.dirname(path)


# ── Downloads that are not games yet ─────────────────────────────────────────

def state_dir(opts):
    """Where bin/game-setup.sh leaves one <hash>.state per task it is doing."""
    return (opts.get("stateDir")
            or os.environ.get("GAMESHELF_STATE_DIR")
            or (os.environ.get("XDG_DATA_HOME") or f"{home_of(opts)}/.local/share") + "/gameshelf/tasks")


def read_states(directory):
    """Read the task state files: one key=value line each, `game=` repeatable."""
    states = {}
    try:
        names = os.listdir(directory)
    except OSError:
        return states
    for name in names:
        if not name.endswith(".state"):
            continue
        data = {}
        try:
            lines = open(os.path.join(directory, name), errors="replace").read().splitlines()
        except OSError:
            continue
        for line in lines:
            key, _, value = line.partition("=")
            if key == "game":
                data.setdefault("games", []).append(value)
            elif key:
                data[key] = value
        if data.get("task"):
            states[data["task"]] = data
    return states


def archive_names(path, timeout=ARCHIVE_TIMEOUT):
    """Entry names inside an archive, or None when nothing could tell us.

    ponytail: stdlib zipfile for .zip, unrar for .rar (7z cannot read RAR5), 7z
    for the rest. None means "ask again next scan", never "not a game".
    """
    if path.lower().endswith(".zip"):
        try:
            with zipfile.ZipFile(path) as z:
                return z.namelist()
        except Exception:
            return None
    if path.lower().endswith(".rar"):
        out = run(["unrar", "lb", path], timeout=timeout)
        return out.stdout.splitlines() if out and out.returncode == 0 else None
    out = run(["7z", "l", "-ba", path], timeout=timeout)
    if not (out and out.returncode == 0):
        return None
    # date time attr size packed name -- the name may hold spaces
    return [line.split(None, 5)[5] for line in out.stdout.splitlines() if len(line.split(None, 5)) == 6]


def archive_cache(opts):
    path = os.path.join(os.path.dirname(state_dir(opts)), "archives.json")
    try:
        return path, json.load(open(path))
    except (OSError, ValueError):
        return path, {}


def archive_key(path):
    try:
        # The parent folder's mtime joins the key: a re-download that replaces
        # the file (same size, restored mtime) still moves the folder, and a
        # verdict keyed only on the file itself would survive the swap.
        parent = os.path.dirname(path) or "."
        return "%s|%d|%d|%d" % (path, os.path.getsize(path),
                               int(os.path.getmtime(path)),
                               int(os.path.getmtime(parent)))
    except OSError:
        return None


def cached_answer(path, cache):
    """1 = a game archive, 0 = not one, None = never classified.

    Listing a 16 GB cold rar takes ~20 s, so the scan itself never lists one:
    --classify does that out of band and the panel rescans when it is done.
    """
    key = archive_key(path)
    return cache.get(key) if key else None


def classify_archive(path, cache, timeout=ARCHIVE_TIMEOUT):
    """List one archive and remember the answer. False when nothing could tell."""
    key = archive_key(path)
    names = archive_names(path, timeout=timeout)
    if names is None or key is None:
        return False
    cache[key] = 1 if any(STARTER.search(n) for n in names) else 0
    return True


def folder_list(opts):
    folders = opts.get("folders")
    if folders is None:
        # Only a missing key falls back: an empty list is a choice, and filling it
        # with the defaults would resurrect the folders the panel just removed.
        folders = DEFAULT_FOLDERS
    if isinstance(folders, str):
        folders = folders.split(",")
    home = home_of(opts)   # `home` is the test hook: ~ must not mean the real one
    out = []
    for f in folders:
        f = str(f).strip()
        if not f:
            continue
        if f == "~":
            f = home
        elif f.startswith("~/"):
            f = os.path.join(home, f[2:])
        out.append(os.path.expanduser(f))
    return out


def classify_archives(opts):
    """Fill the archive cache. One archive per new download, so this only costs
    time the first time an archive is seen."""
    cache_path, cache = archive_cache(opts)
    done = 0
    for folder in folder_list(opts):
        for arc in archives_below(folder):
            real = os.path.realpath(arc)
            if cached_answer(real, cache) is not None:
                continue
            if os.path.isdir(ARCHIVE.sub("", real)):
                continue    # unpacked by hand: it gets a folder row, not an archive row
            if classify_archive(real, cache):
                done += 1
    save_cache(cache_path, cache)
    return done


def save_cache(path, cache):
    try:
        json.dump(cache, open(path, "w"))
    except OSError:
        pass


def archives_below(root, depth=DEPTH):
    """Every archive in the folders you configured, to the same depth."""
    stack = [(root, 0)]
    while stack:
        path, level = stack.pop()
        try:
            entries = list(os.scandir(path))
        except OSError:
            continue
        for e in entries:
            if e.is_dir(follow_symlinks=False):
                if level + 1 < depth and not e.name.startswith("."):
                    stack.append((e.path, level + 1))
            elif ARCHIVE.search(e.name):
                yield e.path


def human_size(n):
    for unit in ("B", "kB", "MB", "GB"):
        if n < 1000:
            return "%d %s" % (n, unit)
        n //= 1000
    return "%d TB" % n


STALE_AFTER = 2 * 3600  # a helper killed mid-run leaves state=running behind;
                        # past this the row offers a retry instead of "Installing…"


def state_int(state, key):
    try:
        return int(state.get(key) or 0)
    except ValueError:
        return 0


def elapsed_text(seconds):
    """'45s', '4m 12s', '1h 02m' — how long a row has been working."""
    seconds = max(0, int(seconds))
    if seconds < 60:
        return "%ds" % seconds
    if seconds < 3600:
        return "%dm %ds" % (seconds // 60, seconds % 60)
    return "%dh %02dm" % (seconds // 3600, (seconds % 3600) // 60)


def helper_alive(pid):
    """Does this pid still belong to the helper that wrote the state?

    The cmdline check is what makes a reused pid harmless.
    """
    try:
        with open("/proc/%d/cmdline" % pid, "rb") as f:
            return b"game-setup.sh" in f.read()
    except OSError:
        return False


def is_stale(state):
    """Only a running task can go stale: a finished one carries no timer.

    A task whose helper is still alive is not stale, however long it takes: a
    16 GB unpack on a slow disk outlives any fixed timeout, and offering a retry
    then starts a second extraction into the same folder.
    """
    if state.get("state") != "running":
        return False
    pid = state_int(state, "pid")
    if pid and helper_alive(pid):
        return False
    since = state_int(state, "since")
    # A file from before `since` existed is not evidence of a kill: only a
    # timestamped run that is old is.
    return since > 0 and time.time() - since > STALE_AFTER


def running_status(verb, state):
    """'Unpacking… 4m 12s': a big archive says nothing at all for ten minutes."""
    since = state_int(state, "since")
    return verb + "…" + (" " + elapsed_text(time.time() - since) if since else "")


# ── Which engine starts a Windows game ──────────────────────────────────────
# One override per game id, in a file beside the task states. A launcher-wide
# switch cannot fix the one game that only works the other way round, and a
# per-game list of exceptions is the same data with more UI on top.

def engines_path(opts):
    return os.path.join(os.path.dirname(state_dir(opts)), "engines.json")


def collapsed_path(opts):
    return os.path.join(os.path.dirname(state_dir(opts)), "collapsed.json")


def collapsed_sources(opts):
    """The sections the panel folded away: a list of source keys."""
    try:
        with open(collapsed_path(opts)) as f:
            data = json.load(f)
    except (OSError, ValueError):
        return []
    return [str(s) for s in data] if isinstance(data, list) else []


def set_collapsed(opts, sources):
    path = collapsed_path(opts)
    keep = [s for s in sources if s]
    if not keep:                    # nothing folded is the absence of a file
        if os.path.exists(path):
            os.remove(path)
        return keep
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".tmp", "w") as f:
        json.dump(keep, f)
    os.replace(path + ".tmp", path)
    return keep


def engine_overrides(opts):
    try:
        with open(engines_path(opts)) as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    return {str(k): str(v) for k, v in data.items()} if isinstance(data, dict) else {}


def args_path(opts):
    return os.path.join(os.path.dirname(state_dir(opts)), "args.json")


def args_overrides(opts):
    """Per-game launch arguments, the ones Steam would keep in its own properties."""
    try:
        with open(args_path(opts)) as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    if not isinstance(data, dict):
        return {}
    return {str(k): str(v) for k, v in data.items() if str(v or "").strip()}


def set_args(opts, gid, text):
    path = args_path(opts)
    args = args_overrides(opts)
    words = str(text or "").strip()
    try:
        shlex.split(words)
    except ValueError:
        return None     # unbalanced quotes: refuse the write instead of a broken launch
    if words:
        args[gid] = words
    else:
        args.pop(gid, None)     # absent is "no arguments": no file of empties
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".tmp", "w") as f:
        json.dump(args, f, indent=0, sort_keys=True)
    os.replace(path + ".tmp", path)
    return args


def set_engine(opts, gid, engine):
    path = engines_path(opts)
    engines = engine_overrides(opts)
    if not engine or engine == "auto":
        engines.pop(gid, None)      # absent is the default: no file of leftovers
    else:
        engines[gid] = engine
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".tmp", "w") as f:
        json.dump(engines, f, indent=0, sort_keys=True)
    os.replace(path + ".tmp", path)
    return engines


def starters_path(opts):
    return os.path.join(os.path.dirname(state_dir(opts)), "starters.json")


def starter_overrides(opts):
    """{folder: starter path}: the folder's own pick over the rank's guess."""
    try:
        with open(starters_path(opts)) as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    return {str(k): str(v) for k, v in data.items()} if isinstance(data, dict) else {}


def set_starter(opts, folder, path):
    """One folder's starter, or "" for the rank's guess. Same shape as engines."""
    store = os.path.join(os.path.dirname(state_dir(opts)), "starters.json")
    picks = starter_overrides(opts)
    folder = os.path.realpath(str(folder or ""))
    if not path:
        picks.pop(folder, None)
    else:
        picks[folder] = os.path.realpath(str(path))
    os.makedirs(os.path.dirname(store), exist_ok=True)
    with open(store + ".tmp", "w") as f:
        json.dump(picks, f, indent=0, sort_keys=True)
    os.replace(store + ".tmp", store)
    return picks


def vdf_block(text, key):
    """The inside of `"key" { ... }` in a text VDF file, braces balanced."""
    m = re.search(r'"%s"\s*\{' % re.escape(key), text)
    if not m:
        return ""
    depth, start = 1, m.end()
    for i in range(start, len(text)):
        if text[i] == "{":
            depth += 1
        elif text[i] == "}":
            depth -= 1
            if depth == 0:
                return text[start:i]
    return ""


def version_key(path):
    return [int(n) for n in re.findall(r"\d+", os.path.basename(path))] or [0]


def proton_dir_for(home, tool):
    """Steam's compat-tool name ("proton_9", "proton_experimental") -> build dir."""
    if not tool:
        return ""
    builds = []
    for root in (f"{home}/.local/share/Steam/steamapps/common",
                 f"{home}/.steam/steam/steamapps/common"):
        builds += [p for p in glob.glob(f"{root}/Proton*") if os.path.isdir(p)]
    if not builds:
        return ""
    stem = re.sub(r"^proton_?", "", tool.lower())
    if stem in ("experimental", "hotfix"):
        want = ("Proton - " + stem.capitalize()).lower()
        for build in builds:
            if os.path.basename(build).lower() == want:
                return build
        return ""
    major = re.match(r"(\d+)", stem)
    if major:
        cands = [b for b in builds
                 if os.path.basename(b).startswith("Proton " + major.group(1))]
        return max(cands, key=version_key) if cands else ""
    return ""


def steam_compat(opts):
    """What Steam itself picked for an appid: {appid: build directory}.

    Steam keeps one entry per app under CompatToolMapping in config.vdf, and that
    is the half of "start it the way Steam does" worth copying. The other half —
    SteamLinuxRuntime, the overlay — is not reproduced, and README says so.
    """
    home = home_of(opts)
    tools = {}
    for root in (f"{home}/.local/share/Steam", f"{home}/.steam/steam"):
        try:
            text = open(f"{root}/config/config.vdf", errors="replace").read()
        except OSError:
            continue
        block = vdf_block(text, "CompatToolMapping")
        # Each appid entry holds only plain values, so a brace-free body is safe.
        for appid, body in re.findall(r'"(\d+)"\s*\{([^{}]*)\}', block):
            name = re.search(r'"name"\s+"([^"]*)"', body)
            build = proton_dir_for(home, name.group(1) if name else "")
            if build:
                tools[appid] = build
    return tools


def engine_row(engines, compat, gid, exe, default="proton", extra=(), prefix=""):
    """The start argv, the engine it ended up as, and what the user picked.

    auto keeps what the row would do anyway: a bare .exe from a folder runs under
    Proton (its own prefix; system Wine when no Proton build is installed), as does
    anything this plugin produced. steam asks Steam's own mapping for a shortcut's
    appid and falls back to Proton when it has nothing — which is where a
    shortcut's default lands.

    prefix is a game-wine.sh flag (--in <dir>) and belongs in front of the
    executable; extra is the game's own arguments — a shortcut's
    LaunchOptions — and belongs behind it, because game-wine.sh reads
    anything before the executable as its own flag.
    """
    choice = (engines.get(gid) or "auto").lower()
    engine = default if choice == "auto" else choice
    build = ""
    if engine == "steam":
        build = compat.get(gid.split(":", 1)[1]) if gid.startswith("shortcut:") else ""
        if not build:
            engine = "proton"       # Steam has no answer for this one
    pre = ("--in", prefix) if prefix else ()
    if engine == "wine":
        argv = [WINE_RUN, *pre, exe, *extra]
    elif engine == "steam":
        # The env prefix is a cheap way to say "this build, not the newest one";
        # game-wine.sh already honours GAMESHELF_PROTON.
        argv = ["env", "GAMESHELF_PROTON=" + build, WINE_RUN, "--proton", *pre, exe, *extra]
    else:
        argv = [WINE_RUN, "--proton", *pre, exe, *extra]
    return argv, engine, choice


def failure_status(state, what):
    """'Install failed: <what the installer wrote>' when it said anything."""
    error = (state.get("error") or "").strip()
    if error:
        return what + " failed: " + error[:90]
    return what + " failed — press " + what + " to retry"


def clean_title(name):
    """'Borderlands.4.v1.11.REPACK-KaOs' -> 'Borderlands 4'. A scene tag or a
    version is not part of the title, and 'Install Borderlands.4.v1.11.REPACK-KaOs'
    reads like a file listing instead of a game."""
    s = re.sub(r"\[[^\]]*\]|\([^)]*\)", " ", name)                     # [FitGirl Repack], (x64)
    s = re.sub(r"(?i)[._ -]v\d[\d.]*", " ", s)                         # .v1.11, .v20260901
    s = re.sub(r"\b\d+(\.\d+)+", " ", s)                               # 12.4.5, 1.11
    # A tag only counts next to a separator: a game may be called Rune Factory.
    s = re.sub(r"(?i)[._ -](repack|fitgirl|kaos|vanya|dodi|elamigos|tenoke"
               r"|rune|codex|plaza|skidrow|jc141)\b", " ", s)
    return re.sub(r"[._-]+", " ", s).strip()


def first_game(root):
    """The starter the folder walk likes best under root, as (path, candidates).

    Resolved like every other path this module reports: ids, known_dirs and the
    folder rows all use realpath, so a symlinked temp or game folder cannot give
    the same file two names.
    """
    for rank, path, cands in walk_launchers(root, depth=DEPTH + 2):
        if rank < 5:
            return os.path.realpath(path), [os.path.realpath(c) for c in cands]
    return None, []


def launcher_rank_picked(picked, cands, default):
    """The rank of the folder's chosen starter, or the rank it replaced."""
    base = os.path.basename(picked)
    for c in cands:
        if os.path.basename(c) == base:
            return launcher_rank_from_name(base)
    return default


def launcher_rank_from_name(name):
    """launcher_rank() for a bare name (no DirEntry to ask)."""
    lower = name.lower()
    if lower.endswith(".exe"):
        if INSTALLER.search(name) and not re.search(r"unins|redist|crash|dxsetup|vc_redist", name, re.I):
            return 5
        return None if NOT_THE_GAME.search(name) else 4
    if SKIP_FILE.search(name) or not LAUNCHER.search(name):
        return None
    return 0 if re.match(r"(?i)start\.n", name) else \
           1 if name.endswith(".AppImage") else \
           2 if re.match(r"(?i)start", name) else 3


def scan_folders(opts, hidden, known_dirs, states, cache, walk=None):
    """Rows for the folders you pointed at: games that are ready, and downloads
    that are not - an archive to unpack, an installer to run."""
    games, pending = [], {}   # pending: extension -> how many could not be listed
    home = home_of(opts)
    walk = {} if walk is None else walk
    unpacked = unpacked_titles(opts)
    # Read once per scan, not once per row: a hundred rows must not re-parse
    # Steam's config a hundred times.
    engines, compat = engine_overrides(opts), steam_compat(opts)
    starters = starter_overrides(opts)
    for folder in folder_list(opts):

        # A download keeps a row of its own: before unpacking it is all that
        # exists, and afterwards that row owns the game it produced (so the walk
        # below does not list the same game twice) with Remove archive as its
        # button.
        for arc in sorted(cached_walk(folder, archives_below, walk)):
            real = os.path.realpath(str(arc))
            gid = "file:" + real
            if gid in hidden:
                continue
            state = states.get(real) or {}
            if not state and os.path.isdir(ARCHIVE.sub("", real)):
                continue  # unpacked by hand already: the folder row has it
            if not state and norm_title(clean_title(os.path.basename(ARCHIVE.sub("", real)))) in unpacked:
                # Unpacked already, with the archive moved aside (measured: the
                # same game showed up as Unpack beside its own playable row).
                continue
            if not state:
                answer = cached_answer(real, cache)
                if answer is None:
                    ext = os.path.splitext(real)[1].lower()
                    pending[ext] = pending.get(ext, 0) + 1   # --classify answers; the panel rescans then
                    continue
                if answer == 0:
                    continue
            row = {
                "id": gid,
                "name": clean_title(os.path.basename(ARCHIVE.sub("", real))),
                "source": "folders",
                "detail": "Archive · " + human_size(os.path.getsize(real)) + " · " + real.replace(home, "~"),
                "launch": [],
                "action": "Unpack",
                "run": [GAME_SETUP, "unpack", real],
            }
            if state.get("state") == "running" and not is_stale(state):
                row["state"] = "running"
                row["status"] = running_status("Unpacking", state)
            elif state.get("state") == "failed" or is_stale(state):
                row["state"] = "failed"
                row["status"] = (failure_status(state, "Unpack") if state.get("error")
                                 else "Unpack was interrupted — press Unpack to retry")
            elif state.get("state") == "ready":
                starter, starter_cands = first_game(state.get("dest") or "")
                row["action"] = "Remove archive"
                del row["run"]
                # Remove archive asks the panel for trash-or-delete, so the row
                # only carries those once there is nothing left to unpack.
                row["remove"] = {"trash": [GAME_SETUP, "remove", real, "--trash"],
                                 "delete": [GAME_SETUP, "remove", real, "--delete"]}
                # The game's own folder can earn the same question only when
                # unpack() created it: `created=yes` in the state is the proof.
                # A ready state without it names a pre-existing folder, and
                # Remove game must never be offered for one (#18034) — the
                # folder scan's own row still shows the game without it.
                if state.get("created") == "yes":
                    rem = game_removal(opts, state.get("dest"))
                    if rem:
                        row["removeGame"] = rem
                if starter:
                    known_dirs.add(os.path.dirname(starter))
                    # What we unpacked runs under Proton unless the game is told
                    # otherwise; a bare .exe from a folder is a different row.
                    row["launch"], row["engine"], row["engineChoice"] = engine_row(
                        engines, compat, row["id"], starter)
                    row["detail"] = "Unpacked · " + starter.replace(home, "~")
                    if len(starter_cands) > 1:
                        row["starters"] = starter_cands
                        row["starterFolder"] = os.path.dirname(starter)
            games.append(row)

        for rank, starter, cands in cached_walk(folder, walk_launchers, walk):
            # The folder's own pick wins over the rank, when it still exists:
            # a deleted override target is a stale guess, not an instruction.
            folder_dir = os.path.dirname(os.path.realpath(starter))
            picked = starters.get(folder_dir)
            if picked and os.path.basename(picked) in [os.path.basename(c) for c in cands]:
                starter = picked
                rank = launcher_rank_picked(starter, cands, rank)
            real = os.path.realpath(starter)
            gid = "file:" + real
            if gid in hidden:
                continue
            state = states.get(real) or {}
            if rank == 5:
                # An installer: run it once, then the games it left in the prefix
                # get rows of their own - they sit inside the prefix, where this
                # walk cannot reach them.
                title = clean_title(_folder_title(os.path.dirname(real)))
                known_dirs.add(os.path.dirname(real))
                if state.get("state") == "running" and not is_stale(state):
                    games.append({
                        "id": gid, "name": title, "source": "folders",
                        "detail": "Installing · " + real.replace(home, "~"),
                        "launch": [], "action": "Install " + title,
                        "run": [GAME_SETUP, "install", real],
                        "state": "running", "status": running_status("Installing", state),
                    })
                elif state.get("games"):
                    # The state carries the paths the helper found, unresolved;
                    # every id here is a realpath, so a symlinked prefix or game
                    # folder cannot give one file two ids.
                    prefix = state.get("prefix") or ""
                    prefix = os.path.realpath(prefix) if prefix else ""
                    for exe in state["games"]:
                        exe = os.path.realpath(exe)
                        gid = "file:" + exe
                        row = {
                            "id": gid,
                            "name": title,
                            "source": "folders",
                            "detail": "Installed · " + exe.replace(home, "~"),
                        }
                        row["launch"], row["engine"], row["engineChoice"] = engine_row(
                            engines, compat, gid, exe, prefix=prefix)
                        games.append(row)
                else:
                    row = {
                        "id": gid, "name": title, "source": "folders",
                        "detail": "Installer · " + human_size(os.path.getsize(real)) + " · " + real.replace(home, "~"),
                        "launch": [], "action": "Install " + title,
                        "run": [GAME_SETUP, "install", real],
                    }
                    if state.get("state") == "failed" or is_stale(state):
                        row["state"] = "failed"
                        row["status"] = (failure_status(state, "Install") if state.get("error")
                                         else "Install was interrupted — press Install to retry")
                        if state.get("needs"):
                            # The log said what was missing, so one press does it:
                            # the verbs into the prefix, then the installer again.
                            row["action"] = "Prepare .NET"
                            row["run"] = [GAME_SETUP, "install", "--verbs", state["needs"], real]
                    games.append(row)
                continue
            if os.path.dirname(real) in known_dirs:
                continue  # a launcher already lists this folder
            known_dirs.add(os.path.dirname(real))
            name = re.sub(r"[._-]+", " ", _folder_title(os.path.dirname(real))).strip()
            if real.lower().endswith(".exe"):
                # A bare Windows game starts under Proton when a build is
                # installed: DXVK and vkd3d-proton are what a modern Unity/Unreal
                # title needs. Measured on SCRAPSCRAP (Unity 6, GPU-driven
                # instancing): through wined3d the D3D11 device came up and the
                # menu drew, but the world stayed black behind the HUD; the same
                # .exe under Proton renders it. game-wine.sh falls back to system
                # Wine when no Proton build is there, which is why this default
                # needs no check here.
                row = {
                    "id": gid,
                    "name": name or os.path.basename(real),
                    "source": "folders",
                    "detail": real.replace(home, "~"),
                }
                row["launch"], row["engine"], row["engineChoice"] = engine_row(
                    engines, compat, gid, real)
                row["detail"] = row["engine"].capitalize() + " · " + row["detail"]
                if len(cands) > 1:
                    row["starters"] = [os.path.realpath(c) for c in cands]
                    row["starterFolder"] = folder_dir
                games.append(row)
                continue
            # A repack that lost its exec bits in the unpack still starts: a
            # script without +x is given to bash, because the kernel's EACCES is
            # silent in the panel (nothing happens, no error anywhere).
            launch = [real]
            if real.endswith((".sh", ".run")) and not os.access(real, os.X_OK):
                launch = ["bash", real]
            row = {
                "id": gid,
                "name": name or real,
                "source": "folders",
                "detail": real.replace(home, "~"),
                "launch": launch,
            }
            if len(cands) > 1:
                row["starters"] = [os.path.realpath(c) for c in cands]
                row["starterFolder"] = folder_dir
            games.append(row)
    return games, pending


# ── Assembly ─────────────────────────────────────────────────────────────────

# ── Covers for rows that came from a folder ─────────────────────────────────
#
# A repack on disk carries no picture, so the name is looked up once in Steam's
# store search (no API key) and its header art is cached. Nothing is guessed: a
# name that does not match exactly gets no cover rather than the wrong one, and
# a miss is remembered so it is never asked again.

STEAM_SEARCH = "https://store.steampowered.com/api/storesearch/?cc=se&l=en&term="
STEAM_DETAILS = "https://store.steampowered.com/api/appdetails?l=en&appids="
COVER_TIMEOUT = 15
COVER_QUERY = 2   # bump when the query changes: a cached miss is then retried
RECENT_MAX = 10   # how many rows the Recent section repeats


def cover_key(name, source=""):
    """'Tidy.Up.the.Royal.Armory.v1.2' and 'Tidy Up the Royal Armory' are one.

    A colon becomes a space, so runs of spaces are collapsed too — otherwise
    'ReStory …' and 'Restory: …' would never meet.

    The cache key carries the source too: two games sharing a title across
    sources (a Steam row and a folder row) must not share one miss or one
    cover — one's answer is not the other's. The search term stays the bare
    name; `fetch_cover` keys its file by name alone.
    """
    key = " ".join(re.sub(r"[^a-z0-9 ]+", " ", clean_title(name).lower()).split())
    return f"{source}:{key}" if source else key


def cover_cache(opts):
    path = os.path.join(os.path.dirname(state_dir(opts)), "covers.json")
    try:
        return path, json.load(open(path))
    except (OSError, ValueError):
        return path, {}


def match_cover(items, query):
    """The appid whose name is this game, or None.

    Exact after normalising, else the shortest result the query prefixes — Steam
    puts an artbook or a DLC above the game itself ('ReStory … - Digital
    Artbook' before 'ReStory …').
    """
    want = cover_key(query)
    if not want:
        return None
    exact, prefixed = [], []
    for item in items or []:
        got = cover_key(str(item.get("name") or ""))
        if not got or not item.get("id"):
            continue
        if got == want:
            exact.append(item)
        elif got.startswith(want + " ") or want.startswith(got + " "):
            prefixed.append(item)
    for bucket in (exact, sorted(prefixed, key=lambda i: len(str(i.get("name"))))):
        if bucket:
            return str(bucket[0]["id"])
    return None


def http_json(url, timeout=COVER_TIMEOUT):
    try:
        import urllib.request
        with urllib.request.urlopen(url, timeout=timeout) as r:
            return json.loads(r.read().decode("utf-8", "replace"))
    except Exception:
        return None


def http_file(url, dest, timeout=COVER_TIMEOUT):
    limit = 8 << 20        # Valve's header art is a few hundred kB; cap the read
    try:
        import urllib.request
        with urllib.request.urlopen(url, timeout=timeout) as r:
            data = r.read(limit + 1)
        if len(data) < 1024 or len(data) > limit:   # a placeholder, an error page or a wrong URL
            return False
        tmp = dest + ".part"
        with open(tmp, "wb") as f:
            f.write(data)
        os.replace(tmp, dest)
        return True
    except Exception:
        return False


def fetch_cover(name, cache_dir):
    """Download one cover. Returns a cache entry: {file}, {miss}, or {}.

    The *normalised* name is the query: Steam finds nothing for 'DOOM + DOOM II'
    (the plus arrives as %2B) but finds appid 2280 for 'DOOM DOOM II'.

    {} means nothing answered (the network failed): the caller must not
    remember it as a miss, or one blip hides the cover forever.
    """
    found = http_json(STEAM_SEARCH + urllib_quote(cover_key(name)))
    if found is None:
        return {}
    appid = match_cover((found or {}).get("items"), name)
    if not appid:
        return {"miss": 1, "q": COVER_QUERY}
    detail = http_json(STEAM_DETAILS + appid)
    if detail is None:
        return {}
    data = ((detail or {}).get(appid) or {}).get("data") or {}
    url = data.get("header_image") or ""
    if not url:
        return {"miss": 1, "q": COVER_QUERY}
    dest = os.path.join(cache_dir, hashlib.md5(cover_key(name).encode()).hexdigest() + ".jpg")
    if not http_file(url, dest):
        return {}
    return {"appid": appid, "name": data.get("name") or name, "file": dest}


def urllib_quote(text):
    import urllib.parse
    return urllib.parse.quote(text)


COMPAT_TTL = 7 * 24 * 3600      # ProtonDB tiers move slowly; a week is plenty


def protondb_json(appid, timeout=COVER_TIMEOUT):
    """ProtonDB's summary for one Steam app, {} when it has no reports at all.

    The difference between the two failures matters: "nobody has reported this" is
    an answer worth remembering, "the network was down" is not.
    """
    import urllib.error
    import urllib.request
    try:
        request = urllib.request.Request(
            f"https://www.protondb.com/api/v1/reports/summaries/{appid}.json",
            headers={"User-Agent": "GameShelf/1.5"})
        with urllib.request.urlopen(request, timeout=timeout) as r:
            return json.loads(r.read(1 << 20))
    except urllib.error.HTTPError as e:
        return {} if e.code == 404 else None
    except Exception:
        return None


def compat_cache(opts):
    """{appid: {tier, score, total, at}} beside the task states."""
    path = os.path.join(os.path.dirname(state_dir(opts)), "protondb.json")
    try:
        with open(path) as f:
            data = json.load(f)
    except (OSError, ValueError):
        data = {}
    return path, (data if isinstance(data, dict) else {})


def compat_pass(opts):
    """ProtonDB's verdict per Steam appid: one request per game, a week apart.

    Out of band, like the covers: opening the panel must never wait on the net.
    ProtonDB is a volunteer service, so the pass is sequential and the answer is
    kept — an appid with no reports is remembered too, or it would be asked again
    on every open.
    """
    if os.environ.get("GAMESHELF_COMPAT") == "0":
        return 0
    path, cache = compat_cache(opts)
    now, fetched = time.time(), 0
    appids = []
    for row in scan_steam(home_of(opts), HiddenIds()):
        appids.append(row["id"].split(":", 1)[1])
    # A shortcut's appid is a real Steam appid too (Steam mapped it when the
    # shortcut was created): ask for it in the same pass, or its row only
    # colours when something else happened to cache the tier.
    try:
        sc_rows, _ = scan_shortcuts(opts, home_of(opts), HiddenIds())
        for row in sc_rows:
            appids.append(row["id"].split(":", 1)[1])
    except Exception:
        pass
    for appid in dict.fromkeys(appids):
        entry = cache.get(appid) or {}
        if now - float(entry.get("at") or 0) < COMPAT_TTL:
            continue
        got = protondb_json(appid)
        if got is None:
            continue            # the network failed: do not remember that as an answer
        cache[appid] = {"tier": str(got.get("tier") or ""),
                        "score": got.get("score") or 0,
                        "total": got.get("total") or 0,
                        "at": now}
        fetched += 1
        time.sleep(1)           # a volunteer API; a hundred games should not hammer it
    if fetched:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path + ".tmp", "w") as f:
            json.dump(cache, f, indent=0, sort_keys=True)
        os.replace(path + ".tmp", path)
    return fetched


def covers_pass(opts):
    """Answer every row that has no picture. Runs out of band, one at a time."""
    if os.environ.get("GAMESHELF_COVERS") == "0":
        return 0
    path, cache = cover_cache(opts)
    cache_dir = os.path.join(os.path.dirname(path), "covers")
    games = scan(opts)["games"]
    done = 0
    for game in games:
        if game.get("iconFile") or game.get("iconName") or game.get("state"):
            continue                       # it has art, or it is a download row
        key = cover_key(game.get("name") or "", game.get("source") or "")
        if not key or (key in cache and cache[key].get("miss") is None):
            continue
        if cache.get(key, {}).get("q") == COVER_QUERY:
            continue                      # this exact question was already asked
        os.makedirs(cache_dir, exist_ok=True)
        got = fetch_cover(game.get("name") or "", cache_dir)
        if not got:
            continue                      # nothing answered: not a miss, retry next pass
        cache[key] = got
        save_cache(path, cache)            # one at a time: a kill keeps the rest
        done += 1
        time.sleep(0.2)                    # be a good guest at Valve's door
    return done


class HiddenIds(set):
    """The ids a run was told to hide, remembering which of them matched.

    An id that hides nothing is a typo, and silence makes it look like the
    setting worked. Every `gid in hidden` site needs no change for this.
    """

    def __init__(self, ids=()):
        set.__init__(self, ids)
        self.matched = set()

    def __contains__(self, item):
        if set.__contains__(self, item):
            self.matched.add(item)
            return True
        return False


def scan(opts):
    home = home_of(opts)
    sources = opts.get("sources") or list(SOURCE_LABELS)
    if isinstance(sources, str):
        sources = [s.strip() for s in sources.split(",")]
    hidden = HiddenIds(opts.get("hidden") or [])
    errors, games = [], []

    if "steam" in sources:
        try:
            games += scan_steam(home, hidden)
        except Exception as e:
            errors.append(f"steam: {e}")
    if "shortcuts" in sources:
        try:
            found, gone = scan_shortcuts(opts, home, hidden)
            games += found
            if gone:
                shown = ", ".join(sorted(gone)[:3]) + ("…" if len(gone) > 3 else "")
                errors.append("%d shortcut%s point at files that are gone: %s — fix them in Steam"
                              % (len(gone), "" if len(gone) == 1 else "s", shown))
        except Exception as e:
            errors.append(f"shortcuts: {e}")
    if "lutris" in sources:
        try:
            games += scan_lutris(home, hidden, opts)
        except Exception as e:
            errors.append(f"lutris: {e}")

    used_exe = set()
    if "heroic" in sources:
        try:
            heroic, used_exe = scan_heroic(home, hidden)
            games += heroic
        except Exception as e:
            errors.append(f"heroic: {e}")
    if "desktop" in sources:
        try:
            games += scan_desktop(opts, hidden)
        except Exception as e:
            errors.append(f"desktop: {e}")
    pending_archives = {}
    if "folders" in sources:
        try:
            _, cache = archive_cache(opts)
            walk = walk_cache(opts)
            found, pending_archives = scan_folders(opts, hidden, used_exe,
                                                   read_states(state_dir(opts)), cache, walk)
            games += found
            # Written only when a walk actually changed: a second scan of the same
            # folders must not touch the disk.
            if walk != walk_cache(opts):
                _write_json(walk_cache_path(opts), walk)
        except Exception as e:
            errors.append(f"folders: {e}")

    # An archive no reader can open stays unanswered for good, and the panel says
    # nothing about a row it never made: name the missing tool instead of going
    # quiet (measured on this box: 27 .rar rows vanished without a word).
    reader = {".rar": "unrar", ".7z": "7z"}   # .zip needs none: stdlib zipfile
    gone = sorted({t for e in pending_archives
                   if (t := reader.get(e, "7z")) and not shutil.which(t)})
    if gone:
        n = sum(pending_archives.values())
        errors.append("%d download%s cannot be listed: no %s"
                      % (n, "" if n == 1 else "s", " and no ".join(gone)))

    # One row per title, after every source has had its say.
    games = merge_titles(games)

    # A row whose own binary is gone after the scan must say so: the panel
    # greys it instead of offering a launch that does nothing. `launch[0]`
    # absolute is the executable for native and helper rows alike; `gio` /
    # `xdg-open` URIs have no such word and are never marked.
    for g in games:
        argv = g.get("launch") or g.get("run") or []
        head = argv[0] if argv else ""
        if isinstance(head, str) and os.path.isabs(head) and not os.path.exists(head) \
                and not g.get("state"):
            g["state"] = "gone"
            g["status"] = "Its file is gone — reinstall or remove the entry"

    for g in games:
        g.setdefault("detail", "")
    covers_on = os.environ.get("GAMESHELF_COVERS") != "0"
    _, covers = cover_cache(opts) if covers_on else (None, {})
    missing = set()
    for g in games:
        if g.get("iconFile") or g.get("iconName") or g.get("state"):
            continue
        entry = covers.get(cover_key(g.get("name") or "", g.get("source") or "")) or {}
        if entry.get("file") and os.path.exists(entry["file"]):
            g["iconFile"] = entry["file"]
        elif covers_on and entry.get("q") != COVER_QUERY:
            # Only a question that was never asked counts: a remembered miss is
            # an answer, and asking again would open a process on every panel.
            missing.add(cover_key(g.get("name") or "", g.get("source") or ""))
    games.sort(key=lambda g: (g["source"], str(g["name"]).lower()))
    # The launch log game-watch.sh keeps: when a game last ran, and how long its
    # window was up. A minute is the first length worth printing.
    log = launched_log(opts)
    for g in games:
        entry = log.get(g.get("id")) or {}
        if entry.get("at"):
            g["lastPlayed"] = int(entry["at"])
        if float(entry.get("played") or 0) >= 60:
            g["played"] = int(entry["played"])
            g["detail"] = (g["detail"] + " · " if g["detail"] else "") + \
                "played " + elapsed_text(g["played"])
    # What each game folder takes on disk: measured out of band by --sizes and
    # remembered by folder mtime, so no row waits for a terabyte of du.
    sizes = sizes_cache(opts)
    for g in games:
        entry = sizes.get(row_game_dir(g, opts)) or {}
        if entry.get("b") is None and g.get("folder"):
            entry = sizes.get(g["folder"]) or entry
        if entry.get("b") is None and prefix_of(g):
            entry = sizes.get(os.path.realpath(prefix_of(g))) or entry
        if entry.get("b") is None:
            continue
        g["bytes"] = int(entry["b"])
        if entry.get("pb") is not None:
            g["prefixBytes"] = int(entry["pb"])
        # A download already prints the size the classifier measured; two numbers for
        # one file is how you stop trusting both.
        # The size is its own column in the panel now, so it is not repeated in the
        # detail line: one number, in the place you scan for it.
        if not str(g.get("action") or "").startswith(("Unpack", "Install")):
            g["size"] = human_bytes(g["bytes"])
    # A download's size is its file's, and it costs one stat: the rows that point at
    # an archive carry the number the filter needs.
    for g in games:
        if g.get("bytes"):
            continue
        last = (g.get("run") or [""])[-1]
        if isinstance(last, str) and os.path.isfile(last):
            try:
                g["bytes"] = os.stat(last).st_size
            except OSError:
                pass
    size_stale = sum(1 for d in game_dirs(games, opts) if (sizes.get(d) or {}).get("b") is None)
    # Where the game lives, for the panel's Open folder: its own folder, or the
    # prefix an installer made — saves sit in one of those two.
    shared = {}
    for g in games:
        d = row_game_dir(g, opts)
        if d:
            shared.setdefault(d, set()).add(str(g.get("name")))
    for g in games:
        folder = row_game_dir(g, opts)
        # A folder several games share is a container, not a game: opening it would
        # open the pile instead of the game.
        if len(shared.get(folder, ())) > 1:
            folder = ""
        argv = g.get("launch") or []
        if not (folder and os.path.isdir(folder)) and "--in" in argv:
            at = argv.index("--in")
            if at + 1 < len(argv) and os.path.isdir(argv[at + 1]):
                folder = argv[at + 1]
        # Outside the games dir a folder row still knows where its exe lives:
        # that directory is the game's own, saves and all.
        if not folder:
            exe = last_exe_of(argv)
            if exe:
                folder = os.path.dirname(os.path.realpath(exe))
        if folder and os.path.isdir(folder):
            g["folder"] = folder
        # The prefix behind an installed row is deletable the same way an
        # unpacked folder is: it is ours, a strict child of the wine dir, and
        # the row says so only when the guard agrees.
        rem = prefix_removal(opts, prefix_of(g))
        if rem:
            g["removePrefix"] = rem
    # Launch arguments per game, appended to the row's own argv. A launcher row
    # (steam://, xdg-open, gtk-launch) takes none of ours: Steam owns that one.
    overrides = args_overrides(opts)
    for g in games:
        text = overrides.get(g["id"])
        argv = g.get("launch") or []
        if not text or not argv or not os.path.isabs(str(argv[0])):
            continue
        try:
            words = shlex.split(text)
        except ValueError:
            continue    # a bad entry must never break a scan
        g["launch"] = list(argv) + words
        g["args"] = text
        g["detail"] = (g["detail"] + " · " if g["detail"] else "") + text
    # A Recent section on top: the same rows again, newest first, so the ten you
    # actually play are not a hundred rows down. The bar count skips them.
    recent = sorted((g for g in games if g.get("lastPlayed")),
                    key=lambda g: -g["lastPlayed"])[:RECENT_MAX]
    for g in reversed(recent):
        row = dict(g, source="recent", dupeOf=g["id"])
        games.insert(0, row)
    counts = {}
    for g in games:
        counts[g["source"]] = counts.get(g["source"], 0) + 1
    for gid in sorted(set(hidden) - hidden.matched):
        errors.append("hidden id matched nothing: " + gid)
    # ProtonDB's word travels with the row, so the panel can colour it without
    # touching the network. Counted separately: the pass runs out of band.
    _, compat = compat_cache(opts) if os.environ.get("GAMESHELF_COMPAT") != "0" else (None, {})
    compat_stale, now = 0, time.time()
    for g in games:
        if g.get("source") not in ("steam", "shortcuts"):
            continue                # ProtonDB is keyed by Steam appid, nothing else
        entry = compat.get(g["id"].split(":", 1)[1]) or {}
        if entry.get("tier"):
            g["compat"] = {"tier": entry["tier"], "total": entry.get("total") or 0}
        if now - float(entry.get("at") or 0) >= COMPAT_TTL:
            compat_stale += 1
    return {"schema": SCHEMA, "games": games, "counts": counts, "errors": errors,
            "folders": folder_list(opts),
            "pendingClassification": sum(pending_archives.values()), "pendingCovers": len(missing),
            "sizeStale": size_stale,
            "compatStale": compat_stale, "collapsed": collapsed_sources(opts)}


# ── Self-check ───────────────────────────────────────────────────────────────

def selftest():
    """Fixture tree: every source must find its game and skip the noise."""
    tmp = tempfile.mkdtemp(prefix="gameshelf-")
    # The fixture is the only home this run may see. A test that inherits the
    # caller's TMPDIR/HOME fails on the caller, not on the code.
    os.environ["HOME"] = tmp
    os.environ["XDG_DATA_HOME"] = os.path.join(tmp, "xdg")
    # Mirror the real layout: the default library is listed in the vdf, and the
    # appmanifests live in <library>/steamapps/.
    os.makedirs(f"{tmp}/.steam/steam/steamapps")
    os.makedirs(f"{tmp}/steam/steamapps/common/Test Game")
    os.makedirs(f"{tmp}/lib2/steamapps/common/Test Game")
    open(f"{tmp}/.steam/steam/steamapps/libraryfolders.vdf", "w").write(
        '"libraryfolders"\n{\n\t"0"\n\t{\n\t\t"path"\t\t"%s/steam"\n\t}\n\t"1"\n\t{\n\t\t"path"\t\t"%s/lib2"\n\t}\n}\n' % (tmp, tmp))
    open(f"{tmp}/steam/steamapps/appmanifest_123.acf", "w").write(
        '"AppState"\n{\n\t"appid"\t\t"123"\n\t"name"\t\t"Test Game"\n\t"installdir"\t\t"Test Game"\n\t"SizeOnDisk"\t\t"10737418240"\n}\n')
    # The same appid in a second library: one row, not two.
    open(f"{tmp}/lib2/steamapps/appmanifest_123.acf", "w").write(
        '"AppState"\n{\n\t"appid"\t\t"123"\n\t"name"\t\t"Test Game"\n\t"installdir"\t\t"Test Game"\n\t"SizeOnDisk"\t\t"10737418240"\n}\n')
    open(f"{tmp}/steam/steamapps/appmanifest_9.acf", "w").write(
        '"AppState"\n{\n\t"appid"\t\t"9"\n\t"name"\t\t"Proton Experimental"\n\t"installdir"\t\t"Proton - Experimental"\n}\n')
    # A runtime and a redistributable: judged by slug, never rows.
    for appid, slug, nm in (("228980", "SteamLinuxRuntime_sniper", "Steam Linux Runtime"),
                            ("100650", "Some_Redistributable", "DirectX Redistributable")):
        open(f"{tmp}/steam/steamapps/appmanifest_{appid}.acf", "w").write(
            '"AppState"\n{\n\t"appid"\t\t"%s"\n\t"name"\t\t"%s"\n\t"installdir"\t\t"%s"\n}\n'
            % (appid, nm, slug))
    # A game merely *named* like a tool still shows: the slug is what judges.
    open(f"{tmp}/steam/steamapps/appmanifest_4242.acf", "w").write(
        '"AppState"\n{\n\t"appid"\t\t"4242"\n\t"name"\t\t"Proton Racing Club"\n\t"installdir"\t\t"Proton Racing Club"\n}\n')
    # #8: with no installdir slug the name fallback refuses only tool-shaped
    # names — "Proton Racing Club" (no slug) is still a game.
    open(f"{tmp}/steam/steamapps/appmanifest_5151.acf", "w").write(
        '"AppState"\n{\n\t"appid"\t\t"5151"\n\t"name"\t\t"Proton Racing Club 2"\n}\n')
    open(f"{tmp}/steam/steamapps/appmanifest_6161.acf", "w").write(
        '"AppState"\n{\n\t"appid"\t\t"6161"\n\t"name"\t\t"Proton - Experimental"\n}\n')
    os.makedirs(f"{tmp}/.config/lutris/games")
    lutris_exe = f"{tmp}/lutris-games/DemoGame.exe"
    os.makedirs(os.path.dirname(lutris_exe))
    open(lutris_exe, "w").write("MZ")
    open(f"{tmp}/.config/lutris/games/demo.yml", "w").write(
        "name: Lutris Demo\nslug: lutris-demo\nrunner: wine\n"
        "game:\n  exe: %s\n" % lutris_exe)
    open(f"{tmp}/.config/lutris/games/uri-only.yml", "w").write(
        "name: URI Game\nslug: uri-only\n")
    # #3: Lutris quotes values that contain a colon; the quotes are not the name.
    quoted_exe = f"{tmp}/lutris-games/Quoted Game.exe"
    open(quoted_exe, "w").write("MZ")
    open(f"{tmp}/.config/lutris/games/quoted.yml", "w").write(
        "name: 'Quoted: Title'\nslug: quoted-game\nrunner: 'wine'\n"
        "game:\n  exe: '%s'\n" % quoted_exe)
    os.makedirs(f"{tmp}/.config/heroic/sideload_apps")
    os.makedirs(f"{tmp}/games/vc")
    open(f"{tmp}/games/vc/start.sh", "w").write("#!/bin/sh\n")
    os.chmod(f"{tmp}/games/vc/start.sh", 0o755)
    # A folder whose only starter is a bare Windows executable, with the crash
    # handler that ships beside it (which is not a second game).
    os.makedirs(f"{tmp}/games/Toys.Shop.Tidy.Up/game")
    for exe in ("ToyShopTidyUp.exe", "UnityCrashHandler64.exe"):
        open(f"{tmp}/games/Toys.Shop.Tidy.Up/game/{exe}", "w").write("MZ")
    # A repack with a native starter and a Windows exe deeper down: one row.
    os.makedirs(f"{tmp}/games/OldPack")
    open(f"{tmp}/games/OldPack/start.sh", "w").write("#!/bin/sh\n")   # mode 0644 on purpose
    os.makedirs(f"{tmp}/games/Guacamelee/files/game-root")
    open(f"{tmp}/games/Guacamelee/files/game-root/Guacamelee.exe", "w").write("MZ")
    open(f"{tmp}/games/Guacamelee/start.n.sh", "w").write("#!/bin/sh\n")
    os.chmod(f"{tmp}/games/Guacamelee/start.n.sh", 0o755)
    # A checksum receipt beside the game is not a second game, even when the
    # unpack gives it the exec bit (repacks ship .md5/.sfv next to the files).
    os.makedirs(f"{tmp}/games/Md5Pack")
    open(f"{tmp}/games/Md5Pack/start.md5", "w").write("d41d8cd98f00b204e9800998ecf8427e  game.exe\n")
    os.chmod(f"{tmp}/games/Md5Pack/start.md5", 0o755)
    # A repack ships its own checksum tool too: an .exe, so only its name says it
    # is not the game you came for.
    os.makedirs(f"{tmp}/games/Md5Pack/MD5")
    open(f"{tmp}/games/Md5Pack/MD5/QuickSFV.EXE", "w").write("MZ")
    json.dump({"games": [{"app_name": "abc", "title": "Vampire Crawler", "runner": "sideload",
                          "install": {"executable": f"{tmp}/games/vc/start.sh",
                                       "install_path": f"{tmp}/games/vc"}}]},
              open(f"{tmp}/.config/heroic/sideload_apps/library.json", "w"))
    # #4: Epic's installed.json as a bare list of entries, not a dict.
    os.makedirs(f"{tmp}/.config/heroic/legendaryConfig/legendary")
    json.dump([{"app_name": "epic1", "title": "Epic List Game", "runner": "legendary",
                "install": {"executable": f"{tmp}/games/vc/start.sh"}}],
              open(f"{tmp}/.config/heroic/legendaryConfig/legendary/installed.json", "w"))

    # Non-Steam shortcuts: the binary KeyValues Steam writes them in.
    def bin_vdf(entries):
        blob = b"\x00shortcuts\x00"
        for index, entry in enumerate(entries):
            blob += b"\x00" + str(index).encode() + b"\x00"
            blob += b"\x01AppName\x00" + entry["name"].encode() + b"\x00"
            if "exe" in entry:
                blob += b"\x01Exe\x00" + entry["exe"].encode() + b"\x00"
            if "appid" in entry:
                blob += b"\x02appid\x00" + entry["appid"].to_bytes(4, "little")
            if "opts" in entry:
                blob += b"\x01LaunchOptions\x00" + entry["opts"].encode() + b"\x00"
            blob += b"\x08"
        return blob + b"\x08"

    shortcuts_dir = f"{tmp}/.steam/steam/userdata/0/config"
    os.makedirs(shortcuts_dir)
    # Outside every scanned folder, so the exe itself never becomes a folder row.
    os.makedirs(f"{tmp}/shortcut-exes")
    tiny = f"{tmp}/shortcut-exes/TinyBubbles.exe"
    nomap = f"{tmp}/shortcut-exes/NoMap.exe"
    open(tiny, "w").write("MZ")
    open(nomap, "w").write("MZ")
    open(f"{shortcuts_dir}/shortcuts.vdf", "wb").write(bin_vdf([
        {"name": "Tiny Bubbles.exe", "exe": tiny, "appid": 987654, "opts": "-windowed -dx11"},
        {"name": "No appid at all"},   # nothing to launch with: must be skipped
        # A shortcut outlives its file: this one must not become a dead row.
        {"name": "Gone Game.exe", "exe": f"{tmp}/shortcut-exes/Nowhere.exe", "appid": 111222},
        # One that Steam has no mapping for: the .exe falls back to Proton.
        {"name": "No Map.exe", "exe": nomap, "appid": 555666},
    ]))

    # Steam's own compat answer, which a shortcut's default follows. config.vdf is
    # a text VDF, unlike shortcuts.vdf, so it is read as text.
    common = f"{tmp}/.steam/steam/steamapps/common"
    os.makedirs(f"{tmp}/.steam/steam/config")
    os.makedirs(f"{common}/Proton - Experimental")
    os.makedirs(f"{common}/Proton 10.0")   # a newer build must not win over the map
    open(f"{tmp}/.steam/steam/config/config.vdf", "w").write(
        '"InstallConfigStore"\n{\n\t"Software"\n\t{\n\t\t"Valve"\n\t\t{\n\t\t\t"Steam"\n\t\t\t{\n'
        '\t\t\t\t"CompatToolMapping"\n\t\t\t\t{\n\t\t\t\t\t"987654"\n\t\t\t\t\t{\n'
        '\t\t\t\t\t\t"name"\t\t"proton_experimental"\n\t\t\t\t\t\t"config"\t\t""\n'
        '\t\t\t\t\t\t"priority"\t\t"250"\n\t\t\t\t\t}\n\t\t\t\t}\n\t\t\t}\n\t\t}\n\t}\n}\n')

    # ProtonDB's verdicts, cached the way the out-of-band pass leaves them: the
    # panel only ever reads this file, it never asks the network itself.
    os.makedirs(f"{tmp}/xdg/gameshelf", exist_ok=True)
    open(f"{tmp}/xdg/gameshelf/protondb.json", "w").write(json.dumps(
        {"123": {"tier": "gold", "score": 0.87, "total": 42, "at": time.time()},
         "987654": {"tier": "gold", "score": 0.87, "total": 42, "at": time.time()}}))

    # Desktop entries: a game, a launcher, a Steam shortcut and a hidden one.
    apps = f"{tmp}/.local/share/applications"
    os.makedirs(apps)

    def desktop(stem, name, command, extra=""):
        open(f"{apps}/{stem}.desktop", "w").write(
            f"[Desktop Entry]\nType=Application\nName={name}\nExec={command}\n"
            f"Categories=Game;\n{extra}")

    desktop("tiny-game", "Tiny Desktop Game", "tiny-game --play", extra="Icon=/usr/share/pixmaps/tiny.png\n")
    # #2: Path= is the entry's working directory — the row's folder.
    desktop("path-game", "Path Game", "true", extra=f"Path={tmp}/games/vc\n")
    desktop("pic-game", "Pic Game", "pic-game", extra="Icon=pic-game\n")
    desktop("steam", "Steam", "/usr/bin/steam %U")
    desktop("net.lutris.Lutris", "Lutris", "lutris %U")
    desktop("valheim", "Valheim", "steam steam://rungameid/892970")
    desktop("nodisplay", "Secret Game", "secret", extra="NoDisplay=true\n")

    opts = {"home": tmp, "sources": ["steam", "shortcuts", "lutris", "heroic", "desktop", "folders"],
            "folders": [f"{tmp}/games"], "desktopDirs": [apps]}
    out = scan(opts)
    ids = {g["id"]: g for g in out["games"]}
    # An entry's own Icon= is a path or a theme name, and nothing else gets one.
    assert ids["desktop:tiny-game"].get("iconFile") == "/usr/share/pixmaps/tiny.png", \
        ids["desktop:tiny-game"]
    assert ids["desktop:pic-game"].get("iconName") == "pic-game", ids["desktop:pic-game"]
    assert "desktop:nodisplay" not in ids, "a NoDisplay entry is never a row"
    # #2/#3/#4/#8 rows ride on the same scan.
    assert ids["desktop:path-game"].get("folder") == os.path.realpath(f"{tmp}/games/vc"), \
        ids["desktop:path-game"]
    assert ids["lutris:quoted-game"]["name"] == "Quoted: Title", ids["lutris:quoted-game"]
    assert ids["heroic:epic1"]["name"] == "Epic List Game", ids["heroic:epic1"]
    assert "steam:5151" in ids and "steam:6161" not in ids, sorted(ids)
    assert "steam:123" in ids, ids
    # ProtonDB's word rides along, and only for a Steam appid: a folder game has
    # no page to ask about.
    assert ids["steam:123"].get("compat") == {"tier": "gold", "total": 42}, ids["steam:123"]
    # A shortcut's appid resolves through the same cache when Steam mapped it:
    # 987654 is this fixture's mapped build, so its row wears the tier too.
    assert ids["shortcut:987654"].get("compat") == {"tier": "gold", "total": 42}, \
        ids["shortcut:987654"]
    assert "compat" not in ids["desktop:pic-game"], ids["desktop:pic-game"]
    assert out["compatStale"] == 3, out["compatStale"]  # 555666 + 4242 + 5151 unasked
    assert "steam:9" not in ids, "Proton is not a game"
    assert ids["heroic:abc"]["launch"] == [f"{tmp}/games/vc/start.sh"], ids["heroic:abc"]
    assert "lutris:lutris-demo" in ids, ids
    # #1: one row for appid 123 across both libraries, with its folder + size.
    steam_rows = [g for g in out["games"] if g["id"] == "steam:123"]
    assert len(steam_rows) == 1, steam_rows
    assert steam_rows[0].get("folder") in (
        f"{tmp}/steam/steamapps/common/Test Game",
        f"{tmp}/lib2/steamapps/common/Test Game"), steam_rows[0]
    assert steam_rows[0].get("bytes") == 10737418240, steam_rows[0]
    assert steam_rows[0].get("size") == "10 GB", steam_rows[0]
    # #1/#10: runtimes/redistributables are not rows; a merely-named game is
    # one; with two libraries the detail names the one kept.
    assert "steam:228980" not in ids and "steam:100650" not in ids, ids
    assert "steam:4242" in ids, ids
    assert " · " in steam_rows[0].get("detail", ""), steam_rows[0]
    assert "steam" in steam_rows[0]["detail"] or "lib2" in steam_rows[0]["detail"], \
        steam_rows[0]
    # #3: an installed Lutris exe runs directly; a URI-only entry keeps its URI.
    assert ids["lutris:lutris-demo"]["launch"][-1] == lutris_exe, ids["lutris:lutris-demo"]
    assert ids["lutris:uri-only"]["launch"] == ["xdg-open", "lutris:rungame/uri-only"], \
        ids["lutris:uri-only"]
    # #2: a Heroic row whose install record names its folder carries it.
    assert ids["heroic:abc"].get("folder", "").endswith("/games/vc"), ids["heroic:abc"]
    # #6/#7 (pass behaviour) are covered at the end of the selftest, where the
    # network functions can be stubbed.
    folders = [g for g in out["games"] if g["source"] == "folders"]
    assert sorted(g["name"] for g in folders) == ["Guacamelee", "OldPack", "Toys Shop Tidy Up"], folders
    # Only a game inside the games dir has a folder to open: a download has none,
    # and neither does a game kept outside it — except its exe's own folder (#9).
    # #9: a folder row outside the games dir still knows its exe's own folder.
    exe_rows = [g for g in folders if g.get("launch")]
    for g in exe_rows:
        if g["source"] == "folders" and not g.get("folder"):
            raise AssertionError("folder row without folder: %r" % g)
    # Launch arguments: appended to a row that starts a real argv, and never to a
    # launcher row (steam://, xdg-open) that owns its own command line.
    guac_id = [g["id"] for g in folders if g["name"] == "Guacamelee"][0]
    assert set_args(opts, guac_id, "-windowed -dx11") is not None
    row = [g for g in scan(opts)["games"] if g["id"] == guac_id][0]
    assert row["launch"][-2:] == ["-windowed", "-dx11"], row["launch"]
    assert row.get("args") == "-windowed -dx11" and "-windowed -dx11" in row["detail"], row
    team_id = [g["id"] for g in scan(opts)["games"] if g["source"] == "steam"][0]
    before = [g for g in scan(opts)["games"] if g["id"] == team_id][0]["launch"]
    set_args(opts, team_id, "-nope")
    after = [g for g in scan(opts)["games"] if g["id"] == team_id][0]
    assert after["launch"] == before and "args" not in after, "a launcher row takes no arguments"
    assert set_args(opts, guac_id, "-a \"b") is None, "unbalanced quotes are refused"
    assert args_overrides(opts)[guac_id] == "-windowed -dx11", "a refused write changes nothing"
    set_args(opts, guac_id, "")
    assert guac_id not in args_overrides(opts), "empty arguments leave no entry"
    assert [g for g in scan(opts)["games"] if g["id"] == guac_id][0]["launch"][-1] != "-dx11", \
        "cleared arguments are gone from the command line"
    assert not [g for g in folders if "md5" in g["id"].lower()], "a checksum file is not a game"
    # QuickSFV.EXE is an .exe, so the extension cannot say it: the name has to.
    assert not [g for g in folders if g["name"] == "MD5"], "the repack's checksum tool is not a game"
    # realpath: TMPDIR is a symlinked path on this box and the ids are real paths.
    old = os.path.realpath(f"{tmp}/games/OldPack/start.sh")
    assert ids["file:" + old]["launch"] == ["bash", old], \
        "a starter without the exec bit goes through bash, not EACCES"
    toy = os.path.realpath(f"{tmp}/games/Toys.Shop.Tidy.Up/game/ToyShopTidyUp.exe")
    assert ids["file:" + toy]["launch"] == [WINE_RUN, "--proton", toy], folders
    assert ids["file:" + toy]["engine"] == "proton", \
        "a bare .exe from a folder is Proton by default (DXVK, vkd3d)"
    guac = os.path.realpath(f"{tmp}/games/Guacamelee/start.n.sh")
    assert ids["file:" + guac]["launch"] == [guac], \
        "the native starter wins over the .exe deeper in the same repack"
    # The prefix a game gets climbs past the same container folder the row's
    # title does, and the two lists live in different languages: assert they
    # still name the same thing.
    prefix = subprocess.run(["bash", WINE_RUN, "--prefix", toy], capture_output=True, text=True,
                            env=dict(os.environ, GAMESHELF_WINE_DIR=f"{tmp}/wine")).stdout.strip()
    assert os.path.basename(prefix).startswith("Toys.Shop.Tidy.Up-"), prefix
    assert out["counts"]["shortcuts"] == 2, "the entry without an appid is not launchable"
    assert ids["shortcut:987654"]["name"] == "Tiny Bubbles", ids["shortcut:987654"]
    # The shortcut's default is Steam's own pick (proton_experimental, mapped in
    # config.vdf), run by this repo's Proton because Steam cannot launch the id.
    experimental = f"{common}/Proton - Experimental"
    assert ids["shortcut:987654"]["launch"] == ["env", "GAMESHELF_PROTON=" + experimental,
                                                WINE_RUN, "--proton", tiny, "-windowed", "-dx11"], ids["shortcut:987654"]
    assert ids["shortcut:987654"]["engine"] == "steam", ids["shortcut:987654"]
    # Nothing mapped: a Windows shortcut falls back to the newest Proton build.
    assert ids["shortcut:555666"]["launch"] == [WINE_RUN, "--proton", nomap], ids["shortcut:555666"]
    assert ids["shortcut:555666"]["engine"] == "proton", ids["shortcut:555666"]
    assert "shortcut:111222" not in ids, "a shortcut pointing at a missing file is not a row"
    assert any("gone" in e and "Gone Game" in e for e in out["errors"]), out["errors"]
    assert ids["desktop:tiny-game"]["launch"][:2] == ["gio", "launch"], ids["desktop:tiny-game"]
    assert not [i for i in ("desktop:steam", "desktop:net.lutris.Lutris", "desktop:valheim",
                            "desktop:nodisplay") if i in ids], \
        "a launcher, a reverse-DNS launcher, a Steam shortcut and a NoDisplay entry are not games"
    # ── LaunchOptions on a native shortcut; quoted words stay one word ──────
    native = f"{tmp}/shortcut-exes/native-game"
    open(native, "w").write("#!/bin/sh\n")
    os.chmod(native, 0o755)
    open(f"{shortcuts_dir}/shortcuts.vdf", "wb").write(bin_vdf([
        {"name": "Native Opts", "exe": native, "appid": 777001,
         "opts": '-title "My Game" --fullscreen'},
    ]))
    native_row = [g for g in scan(opts)["games"] if g["id"] == "shortcut:777001"][0]
    assert native_row["launch"] == [native, "-title", "My Game", "--fullscreen"], native_row
    assert '-title "My Game"' in native_row["detail"], native_row
    # Broken quotes drop the options, not the row.
    open(f"{shortcuts_dir}/shortcuts.vdf", "wb").write(bin_vdf([
        {"name": "Native Opts", "exe": native, "appid": 777001, "opts": '-title "oops'},
    ]))
    broken_row = [g for g in scan(opts)["games"] if g["id"] == "shortcut:777001"][0]
    assert broken_row["launch"] == [native], broken_row
    open(f"{shortcuts_dir}/shortcuts.vdf", "wb").write(bin_vdf([
        {"name": "Tiny Bubbles.exe", "exe": tiny, "appid": 987654, "opts": "-windowed -dx11"},
        {"name": "No appid at all"},
        {"name": "Gone Game.exe", "exe": f"{tmp}/shortcut-exes/Nowhere.exe", "appid": 111222},
        {"name": "No Map.exe", "exe": nomap, "appid": 555666},
    ]))
    ids = {g["id"]: g for g in scan(opts)["games"]}

    # ── Desktop Exec: quotes, env, field codes, TryExec ─────────────────────
    os.makedirs(f"{tmp}/opt/My Game", exist_ok=True)
    runbin = f"{tmp}/opt/My Game/run"
    open(runbin, "w").write("#!/bin/sh\n")
    os.chmod(runbin, 0o755)
    desktop("quoted", "Quoted Game",
            f'env FOO=1 "{runbin}" --fullscreen %U')
    desktop("deadtry", "Dead Try Game", "whatever --play",
            extra=f"TryExec={tmp}/nowhere/binary\n")
    desktop("pathtry", "Path Try Game", "true",
            extra="TryExec=sh\n")
    ids = {g["id"]: g for g in scan(opts)["games"]}
    assert ids["desktop:quoted"]["launch"] == ["env", "FOO=1", runbin, "--fullscreen"], \
        ids["desktop:quoted"]
    assert "desktop:deadtry" not in ids, "a TryExec that names nothing is not a row"
    assert "desktop:pathtry" in ids, ids["desktop:pathtry"]
    assert ids["desktop:pathtry"]["launch"] == ["true"], ids["desktop:pathtry"]
    # ── Downloads that are not games yet ────────────────────────────────
    dl = f"{tmp}/dl"
    os.makedirs(dl)

    def zip_of(path, entries):
        with zipfile.ZipFile(path, "w") as z:
            for name in entries:
                z.writestr(name, "MZ")

    zip_of(f"{dl}/Ball.Game.zip", ["Ball.Game/game/Ball.exe"])
    zip_of(f"{dl}/Hand.Game.zip", ["Hand.Game/game/Hand.exe"])
    zip_of(f"{dl}/Fresh.Game.zip", ["Fresh.Game/game/Fresh.exe"])
    zip_of(f"{dl}/Texture.Pack.zip", ["Texture.Pack/wood.png"])
    zip_of(f"{dl}/Has.Twin.zip", ["Has.Twin/game/Has.Twin.exe"])
    os.makedirs(f"{dl}/Has.Twin")
    open(f"{dl}/Has.Twin/start.sh", "w").write("#!/bin/sh\n")
    os.chmod(f"{dl}/Has.Twin/start.sh", 0o755)
    os.makedirs(f"{dl}/Teardown [FitGirl Repack]")
    open(f"{dl}/Teardown [FitGirl Repack]/Setup.exe", "w").write("MZ")

    states_dir = f"{tmp}/state"
    os.makedirs(states_dir)

    def state_of(path, *lines):
        real = os.path.realpath(path)
        name = hashlib.md5(real.encode()).hexdigest()[:16] + ".state"
        open(f"{states_dir}/{name}", "w").write("\n".join([f"task={real}"] + list(lines)) + "\n")

    # Unpacked by GameShelf: the same row now offers Remove archive and the game.
    # created=yes is the proof removeGame needs; a ready state without it names
    # a pre-existing folder and earns no Remove game (#18034).
    os.makedirs(f"{tmp}/Games/Ball.Game/game")
    open(f"{tmp}/Games/Ball.Game/game/Ball.exe", "w").write("MZ")
    state_of(f"{dl}/Ball.Game.zip", "state=ready", "kind=unpack", f"dest={tmp}/Games/Ball.Game", "created=yes")
    os.makedirs(f"{tmp}/Games/Hand.Game/game")
    open(f"{tmp}/Games/Hand.Game/game/Hand.exe", "w").write("MZ")
    state_of(f"{dl}/Hand.Game.zip", "state=ready", "kind=unpack", f"dest={tmp}/Games/Hand.Game")
    # An archive kept in another folder while the game it holds is already unpacked:
    # the download is not a second offer, and its row would say Unpack forever.
    os.makedirs(f"{tmp}/Games/Shelf.Game/game")
    open(f"{tmp}/Games/Shelf.Game/game/Shelf.exe", "w").write("MZ")
    zip_of(f"{dl}/Shelf.Game.zip", ["Shelf.Game/game/Shelf.exe"])
    # Being unpacked right now.
    open(f"{dl}/Town.to.City.rar", "w").write("Rar!")
    state_of(f"{dl}/Town.to.City.rar", "state=running", "kind=unpack", f"dest={tmp}/Games")
    # An installer that left a game inside its prefix.
    os.makedirs(f"{tmp}/pfx/drive_c/Games/Borderlands/game")
    open(f"{tmp}/pfx/drive_c/Games/Borderlands/game/Borderlands4.exe", "w").write("MZ")
    os.makedirs(f"{dl}/Borderlands.4.v1.11.REPACK-KaOs")
    open(f"{dl}/Borderlands.4.v1.11.REPACK-KaOs/Install.exe", "w").write("MZ")
    state_of(f"{dl}/Borderlands.4.v1.11.REPACK-KaOs/Install.exe", "state=ready", "kind=install",
             f"prefix={tmp}/pfx", f"game={tmp}/pfx/drive_c/Games/Borderlands/game/Borderlands4.exe")
    # A failed install has to say what the installer wrote, not just "failed".
    os.makedirs(f"{dl}/Broken.Game")
    open(f"{dl}/Broken.Game/setup.exe", "w").write("MZ")
    state_of(f"{dl}/Broken.Game/setup.exe", "state=failed", "kind=install",
             f"prefix={tmp}/pfx2", "error=Setup needs .NET Framework 4.8", "needs=dotnet48")
    # A helper killed mid-run leaves state=running; the row must not sit on
    # "Installing…" for ever, but a fresh run must still say it is working.
    os.makedirs(f"{dl}/Stuck.Install")
    open(f"{dl}/Stuck.Install/setup.exe", "w").write("MZ")
    state_of(f"{dl}/Stuck.Install/setup.exe", "state=running", "kind=install",
             f"prefix={tmp}/pfx3", "since=1")
    os.makedirs(f"{dl}/Fresh.Install")
    open(f"{dl}/Fresh.Install/setup.exe", "w").write("MZ")
    state_of(f"{dl}/Fresh.Install/setup.exe", "state=running", "kind=install",
             f"prefix={tmp}/pfx4", "since=%d" % time.time())

    # The scan never lists an archive itself — that would hold the panel for a
    # minute on a cold 16 GB rar — it only reports how many are unanswered.
    opts3 = {"home": tmp, "sources": ["folders"], "stateDir": states_dir,
             "folders": [dl, f"{tmp}/Games"]}
    warm = scan(opts3)
    assert warm["pendingClassification"] == 2, warm["pendingClassification"]
    assert not [g for g in warm["games"] if "Fresh.Game.zip" in g["id"]], \
        "an unclassified archive gets no row yet"
    classify_archives(opts3)

    out3 = scan(opts3)
    assert out3["pendingClassification"] == 0, out3["pendingClassification"]

    # An archive nothing can read must say why it is not there (measured on this
    # box: 27 .rar rows vanished and the panel said nothing at all).
    os.makedirs(f"{tmp}/raronly")
    open(f"{tmp}/raronly/Some.Game.rar", "w").write("Rar!")
    quiet_opts = {"home": tmp, "sources": ["folders"], "stateDir": f"{tmp}/quiet-tasks",
                  "folders": [f"{tmp}/raronly"]}
    os.makedirs(f"{tmp}/no-readers", exist_ok=True)
    saved_path = os.environ.get("PATH", "")
    os.environ["PATH"] = f"{tmp}/no-readers"   # what this box looked like: no unrar
    try:
        quiet = scan(quiet_opts)
    finally:
        os.environ["PATH"] = saved_path
    assert quiet["pendingClassification"] == 1, quiet["pendingClassification"]
    assert any("no unrar" in e for e in quiet["errors"]), quiet["errors"]

    # A cover the pass cached lands on the folder row; the lookup itself is
    # conservative, so an artbook above the game never becomes its picture.
    cover = f"{tmp}/covers/toys.jpg"
    os.makedirs(f"{tmp}/covers", exist_ok=True)
    open(cover, "wb").write(b"\xff\xd8" + b"0" * 4096)
    toys = next(g for g in out3["games"]
                if g["source"] == "folders" and not g.get("state"))
    # #7: the cover cache key carries the source, so the folder row's picture
    # is filed under folders:<name>, never under the bare name.
    json.dump({cover_key(toys["name"], toys["source"]): {"appid": "1", "file": cover}},
              open(f"{tmp}/covers.json", "w"))
    covered = {g["id"]: g for g in scan(opts3)["games"]}
    assert covered[toys["id"]].get("iconFile") == cover, covered[toys["id"]]
    assert match_cover([{"id": "5034500", "name": "Restory: Chill Electronics Repairs - Digital Artbook"},
                        {"id": "3812600", "name": "ReStory: Chill Electronics Repairs"}],
                       "ReStory Chill Electronics Repairs") == "3812600"
    assert match_cover([{"id": "1", "name": "Tale Sweeper"}], "Tidy Up") is None

    ids3 = {g["id"]: g for g in out3["games"]}
    fresh = ids3["file:" + os.path.realpath(f"{dl}/Fresh.Game.zip")]
    assert fresh["action"] == "Unpack" and fresh["name"] == "Fresh Game", fresh
    assert fresh["launch"] == [] and fresh["run"][-1] == os.path.realpath(f"{dl}/Fresh.Game.zip"), fresh
    ball = ids3["file:" + os.path.realpath(f"{dl}/Ball.Game.zip")]
    assert ball["action"] == "Remove archive", ball
    assert ball["launch"] == [WINE_RUN, "--proton",
                              os.path.realpath(f"{tmp}/Games/Ball.Game/game/Ball.exe")], ball
    assert ball["remove"]["trash"][-1] == "--trash" and ball["remove"]["delete"][-1] == "--delete", ball
    assert "file:" + os.path.realpath(f"{tmp}/Games/Ball.Game/game/Ball.exe") not in ids3, \
        "the archive row owns its unpacked game, so it is not listed twice"
    town = ids3["file:" + os.path.realpath(f"{dl}/Town.to.City.rar")]
    assert town["state"] == "running" and town["status"] == "Unpacking…", town
    assert town["launch"] == [] and town["action"] == "Unpack", town
    # Remove game names the folder we unpacked into, never the download — and
    # only when the state proves we created it. Hand.Game's ready state names a
    # pre-existing folder: no removeGame, and its game is not listed twice.
    assert ball["removeGame"]["trash"][-2:] == [os.path.realpath(f"{tmp}/Games/Ball.Game"), "--trash"], ball
    hand = ids3["file:" + os.path.realpath(f"{dl}/Hand.Game.zip")]
    assert "removeGame" not in hand, hand
    assert hand["launch"] == [WINE_RUN, "--proton",
                              os.path.realpath(f"{tmp}/Games/Hand.Game/game/Hand.exe")], hand
    assert "file:" + os.path.realpath(f"{dl}/Shelf.Game.zip") not in ids3, \
        "an archive whose game is already unpacked is not a row"
    fit = ids3["file:" + os.path.realpath(f"{dl}/Teardown [FitGirl Repack]/Setup.exe")]
    assert fit["action"] == "Install Teardown" and fit["name"] == "Teardown", fit
    broken = ids3["file:" + os.path.realpath(f"{dl}/Broken.Game/setup.exe")]
    assert broken["state"] == "failed" and ".NET Framework" in broken["status"], broken
    # A failure the log blamed on .NET turns the row's one button into the fix:
    # the verbs go into the prefix and the installer runs again, in one press.
    assert broken["action"] == "Prepare .NET", broken
    assert broken["run"] == [GAME_SETUP, "install", "--verbs", "dotnet48",
                             os.path.realpath(f"{dl}/Broken.Game/setup.exe")], broken
    stuck = ids3["file:" + os.path.realpath(f"{dl}/Stuck.Install/setup.exe")]
    assert stuck["state"] == "failed" and "interrupted" in stuck["status"], stuck
    fresh = ids3["file:" + os.path.realpath(f"{dl}/Fresh.Install/setup.exe")]
    assert fresh["state"] == "running" and fresh["status"].startswith("Installing…"), fresh
    border = ids3["file:" + os.path.realpath(f"{tmp}/pfx/drive_c/Games/Borderlands/game/Borderlands4.exe")]
    assert border["name"] == "Borderlands 4", border
    assert border["launch"] == [WINE_RUN, "--proton", "--in", os.path.realpath(f"{tmp}/pfx"),
                                os.path.realpath(f"{tmp}/pfx/drive_c/Games/Borderlands/game/Borderlands4.exe")], border
    assert "file:" + os.path.realpath(f"{dl}/Borderlands.4.v1.11.REPACK-KaOs/Install.exe") not in ids3, \
        "an installed installer is not offered again"
    assert not [i for i in ids3 if "Texture.Pack.zip" in i], "a texture pack is not an unpackable game"
    assert not [i for i in ids3 if "Has.Twin.zip" in i], \
        "an archive with an unpacked twin next to it is not offered again"
    assert ids3["file:" + os.path.realpath(f"{dl}/Has.Twin/start.sh")]["launch"] != [], \
        "the folder row still lists the unpacked twin"

    # ── Native Linux starters without a .sh ─────────────────────────────────
    zip_of(f"{dl}/Native.Game.zip", ["Native.Game/Native.Game.x86_64"])
    zip_of(f"{dl}/Libs.Pack.zip", ["Libs.Pack/libfoo.so", "Libs.Pack/readme.txt"])
    classify_archives(opts3)
    ids3 = {g["id"]: g for g in scan(opts3)["games"]}
    assert "file:" + os.path.realpath(f"{dl}/Native.Game.zip") in ids3, \
        "a zip holding only a .x86_64 binary is a game"
    assert "file:" + os.path.realpath(f"{dl}/Libs.Pack.zip") not in ids3, \
        "a .so-only pack is not a game"

    # ── Cache must not survive a same-size swap ─────────────────────────────
    # A restored backup of Texture.Pack.zip replaced by a game zip with the
    # same size and the file's own mtime restored: the parent folder's mtime
    # is what moves, and the verdict must follow it.
    swap_path = f"{dl}/Swap.Game.zip"
    zip_of(swap_path, ["Swap.Game/game/Swap.exe"])
    classify_archives(opts3)
    before = cached_answer(os.path.realpath(swap_path), archive_cache(opts3)[1])
    assert before == 1, before
    st = os.stat(swap_path)
    with zipfile.ZipFile(swap_path, "w") as z:
        z.writestr("Swap.Game/wood.png", "MZ" * 64)
    os.utime(swap_path, (st.st_atime, st.st_mtime))
    classify_archives(opts3)
    after = cached_answer(os.path.realpath(swap_path), archive_cache(opts3)[1])
    assert after == 0, after
    ids3 = {g["id"]: g for g in scan(opts3)["games"]}
    assert "file:" + os.path.realpath(swap_path) not in ids3, "the swapped archive is not a game anymore"

    # ── Starter choice per folder ───────────────────────────────────────────
    # A folder with two starters: the native ranker wins by default, the
    # folder's own pick (starters.json) wins over the rank.
    os.makedirs(f"{dl}/Twin.Starters", exist_ok=True)
    for starter_name in ("start.n.sh", "start.e-w.sh"):
        open(f"{dl}/Twin.Starters/{starter_name}", "w").write("#!/bin/sh\n")
        os.chmod(f"{dl}/Twin.Starters/{starter_name}", 0o755)
    classify_archives(opts3)
    ids3 = {g["id"]: g for g in scan(opts3)["games"]}
    native_id = "file:" + os.path.realpath(f"{dl}/Twin.Starters/start.n.sh")
    wine_id = "file:" + os.path.realpath(f"{dl}/Twin.Starters/start.e-w.sh")
    twin = ids3.get(native_id) or ids3.get(wine_id)
    assert twin, ids3
    assert twin.get("starters") and len(twin["starters"]) == 2, twin
    assert twin["id"] == native_id, "the native starter wins by rank: %s" % twin["id"]
    twin_dir = os.path.dirname(os.path.realpath(f"{dl}/Twin.Starters/start.n.sh"))
    set_starter(opts3, twin_dir, f"{twin_dir}/start.e-w.sh")
    again = {g["id"]: g for g in scan(opts3)["games"]}
    assert wine_id in again and again[wine_id]["launch"] != [], again
    assert native_id not in again, "the picked starter replaces the rank's"
    # A deleted override target falls back to auto, not to a dead row.
    set_starter(opts3, twin_dir, f"{twin_dir}/gone.sh")
    again = {g["id"]: g for g in scan(opts3)["games"]}
    assert native_id in again and again[native_id]["launch"] != [], again
    set_starter(opts3, twin_dir, "")

    # ── Installed prefix: measured and removable, only as a wine child ──────
    wine_home = f"{tmp}/winehome"
    os.makedirs(f"{wine_home}/.local/share/gameshelf/wine/GameX-ab12/pfx/drive_c", exist_ok=True)
    open(f"{wine_home}/.local/share/gameshelf/wine/GameX-ab12/pfx/drive_c/x.dll", "w").write("MZ")
    pfx_opts = {"home": wine_home, "sources": ["folders"], "stateDir": states_dir,
                "folders": [dl]}
    os.environ["GAMESHELF_WINE_DIR"] = f"{wine_home}/.local/share/gameshelf/wine"
    try:
        # A state whose prefix sits under the wine dir earns removePrefix; the
        # wine root itself never does.
        pfx_dir = f"{wine_home}/.local/share/gameshelf/wine/GameX-ab12"
        assert prefix_removal(pfx_opts, pfx_dir) is not None, "a prefix child is removable"
        assert prefix_removal(pfx_opts, f"{wine_home}/.local/share/gameshelf/wine") is None, \
            "the wine root is not removable"
        assert pfx_dir in game_dirs(
            [{"id": "file:/x/GameX.exe", "name": "GameX",
              "launch": [WINE_RUN, "--in", pfx_dir, "/x/GameX.exe"]}], pfx_opts), \
            "an installed prefix is measured like a game folder"
        # ...and its bytes land on the row, for size: and the size column.
        only = {"home": wine_home, "sources": ["folders"], "stateDir": states_dir,
                "folders": [dl]}
        rows = scan(only)["games"]
        border_row = [g for g in rows if g.get("launch") and "--in" in g["launch"]]
        for r in border_row:
            assert "removePrefix" in r or os.path.realpath(pfx_dir) not in \
                str(r.get("launch")), r
    finally:
        del os.environ["GAMESHELF_WINE_DIR"]

    out2 = scan({"home": tmp, "sources": ["steam"], "folders": [f"{tmp}/games"],
                 "hidden": ["steam:123", "steam:999999"]})
    assert not [g for g in out2["games"] if g["id"] == "steam:123"], out2
    assert [g["id"] for g in out2["games"]] == ["steam:4242", "steam:5151"], out2
    # An id that hides nothing is a typo: saying so is the only way a hidden
    # setting stops looking like it worked.
    assert any("steam:999999" in e for e in out2["errors"]), out2["errors"]
    assert not any("steam:123" in e for e in out2["errors"]), out2["errors"]
    # The default folder list answers only a scan that carries no `folders` at
    # all: a list the panel emptied is a choice and must stay empty.
    assert folder_list({}) == [os.path.expanduser(f) for f in DEFAULT_FOLDERS], folder_list({})
    assert folder_list({"folders": []}) == [] and folder_list({"folders": ""}) == [], "an emptied list is not replaced"
    # ~ must follow the caller's home, not the process's: otherwise the `home`
    # test hook lies and any embedding scans the real home folder.
    assert folder_list({"home": tmp, "folders": ["~/Games", "~"]}) == [f"{tmp}/Games", tmp], \
        folder_list({"home": tmp, "folders": ["~/Games", "~"]})
    assert out3["folders"] == [dl, f"{tmp}/Games"], out3["folders"]
    assert out3["schema"] == SCHEMA, out3["schema"]

    # ── Per-game engine ──────────────────────────────────────────────────
    # One game at a time: a launcher-wide switch cannot fix the one title that
    # only works the other way round.
    eng = {"home": tmp, "sources": ["shortcuts", "folders"], "folders": [f"{tmp}/games"],
           "stateDir": f"{tmp}/eng-test"}

    def eng_get(gid):
        return {g["id"]: g for g in scan(eng)["games"]}[gid]

    assert eng_get("shortcut:987654")["engineChoice"] == "auto", eng_get("shortcut:987654")
    set_engine(eng, "shortcut:987654", "wine")
    got = eng_get("shortcut:987654")
    assert got["launch"] == [WINE_RUN, tiny, "-windowed", "-dx11"] and got["engine"] == "wine", got
    # A bare .exe: Proton by default, Wine when asked — the row that only renders
    # under DXVK keeps working, and the one that wants bare Wine still can.
    assert eng_get("file:" + toy)["launch"] == [WINE_RUN, "--proton", toy], eng_get("file:" + toy)
    set_engine(eng, "file:" + toy, "wine")
    got = eng_get("file:" + toy)
    assert got["launch"] == [WINE_RUN, toy] and got["engine"] == "wine", got
    set_engine(eng, "file:" + toy, "proton")
    got = eng_get("file:" + toy)
    assert got["launch"] == [WINE_RUN, "--proton", toy] and got["engine"] == "proton", got
    # auto is the absence of an entry, not a stored value.
    set_engine(eng, "shortcut:987654", "auto")
    assert engine_overrides(eng) == {"file:" + toy: "proton"}, engine_overrides(eng)
    assert eng_get("shortcut:987654")["engine"] == "steam", "auto is Steam's answer again"

    # A folded section is a line in a file, not panel memory: it survives a reopen,
    # and folding nothing leaves no file behind.
    assert out["collapsed"] == [], out["collapsed"]
    set_collapsed(eng, ["steam", "heroic"])
    assert collapsed_sources(eng) == ["steam", "heroic"], collapsed_sources(eng)
    set_collapsed(eng, [])
    assert not os.path.exists(collapsed_path(eng)), "nothing folded leaves no file"

    # An old verdict still colours the row; the count is what makes the panel's
    # out-of-band pass ask again.
    open(f"{tmp}/xdg/gameshelf/protondb.json", "w").write(json.dumps(
        {"123": {"tier": "gold", "total": 42, "at": 0}}))
    old = scan({"home": tmp, "sources": ["steam"]})
    assert old["compatStale"] == 3, old["compatStale"]  # 123 stale + 4242 + 5151 unasked
    old123 = [g for g in old["games"] if g["id"] == "steam:123"][0]
    assert old123["compat"]["tier"] == "gold", old123

    # The launch log: a game that ran is repeated in Recent, newest first, and the
    # time it was up is part of the row it repeats.
    open(f"{tmp}/xdg/gameshelf/launched.json", "w").write(json.dumps(
        {"steam:123": {"at": 1700000000, "played": 3700, "name": "Tiny"}}))
    withlog = scan({"home": tmp, "sources": ["steam"]})
    assert withlog["counts"].get("recent") == 1, withlog["counts"]
    recent_row = withlog["games"][0]
    assert recent_row["source"] == "recent" and recent_row["dupeOf"] == "steam:123", recent_row
    assert "played 1h 01m" in recent_row["detail"], recent_row["detail"]
    # A minute is the first length worth printing: a quick test launch says nothing.
    open(f"{tmp}/xdg/gameshelf/launched.json", "w").write(json.dumps(
        {"steam:123": {"at": 1700000000, "played": 40}}))
    assert "played" not in scan({"home": tmp, "sources": ["steam"]})["games"][0]["detail"], \
        "a 40-second launch is not a played time"
    os.remove(f"{tmp}/xdg/gameshelf/launched.json")

    # How long a row has been working, and whether it is still working at all.
    assert elapsed_text(45) == "45s" and elapsed_text(125) == "2m 5s" \
        and elapsed_text(3725) == "1h 02m", "elapsed text"
    # A script run by its shebang, exactly like the real helper: `/bin/sh
    # <path>/game-setup.sh unpack` keeps the name in cmdline. (A `sh -c` stub does
    # not — dash execs a single command and the name disappears, measured.)
    fake_helper = os.path.join(tmp, "bin", "game-setup.sh")
    os.makedirs(os.path.dirname(fake_helper), exist_ok=True)
    open(fake_helper, "w").write("#!/bin/sh\nsleep 30\n")
    os.chmod(fake_helper, 0o755)
    helper = subprocess.Popen([fake_helper, "unpack"])
    try:
        # The child is between fork and exec for a moment; wait for its cmdline.
        for _ in range(50):
            if helper_alive(helper.pid):
                break
            time.sleep(0.02)
        # A live helper is not stale however old the timestamp is; a retry there
        # would extract the same archive a second time.
        assert not is_stale({"state": "running", "since": 1, "pid": helper.pid}), \
            "a live helper is not stale"
    finally:
        helper.kill()
        helper.wait()
    assert is_stale({"state": "running", "since": 1, "pid": helper.pid}), \
        "a dead helper goes stale"
    assert is_stale({"state": "running", "since": 1}), \
        "a task with no pid falls back to the age rule: old means stale"
    assert not is_stale({"state": "running", "since": time.time()}), \
        "a task that just started is not stale"
    # Two rows for one title are one game: the playable one keeps the slot and the
    # other hands over its button, named by its folder where the labels collide.
    merged = merge_titles([
        {"source": "folders", "name": "Teardown", "action": "Install Teardown",
         "run": ["/x/repack-a/Setup.exe"]},
        {"source": "folders", "name": "Teardown", "action": "Install Teardown",
         "run": ["/x/repack-b/Install.exe"]},
        {"source": "folders", "name": "Reshine", "action": "Install Reshine",
         "run": ["/x/Reshine/Setup.exe"]},
        {"source": "folders", "name": "Reshine", "action": "Unpack",
         "run": ["/x/Reshine.rar"]},
        {"source": "folders", "name": "Playable", "launch": ["wine", "g.exe"]},
        {"source": "folders", "name": "Playable", "action": "Unpack", "run": ["/x/p.rar"]},
        {"source": "steam", "name": "Teardown", "launch": ["steam", "-applaunch", "1"]},
    ])
    assert len(merged) == 4, [g["name"] for g in merged]
    folder_rows = [g for g in merged if g["source"] == "folders"]
    td = [g for g in folder_rows if g["name"] == "Teardown"][0]
    assert td["action"] == "Install Teardown", td
    assert td["extraActions"][0]["label"] == "Install Teardown · repack-b", td["extraActions"]
    rs = [g for g in folder_rows if g["name"] == "Reshine"][0]
    assert rs["extraActions"][0]["label"] == "Unpack", rs   # a different verb needs no folder
    pl = [g for g in folder_rows if g["name"] == "Playable"][0]
    assert pl.get("launch") and pl["extraActions"][0]["label"] == "Unpack", pl
    # The same title in two sources is two games: Steam's copy and the folder's.
    assert len([g for g in merged if g["name"] == "Teardown"]) == 2, merged

    # A folder walk answers from the cache until the folder itself changes: content
    # in a file does not move a directory's mtime, adding or removing one does.
    walked = os.path.join(tmp, "walked")
    os.makedirs(os.path.join(walked, "Some Game"))
    exe = os.path.join(walked, "Some Game", "game.exe")
    open(exe, "w").write("")
    walk_c = {}
    first_walk = cached_walk(walked, walk_launchers, walk_c)
    assert first_walk, first_walk
    open(exe, "w").write("xx")
    assert cached_walk(walked, walk_launchers, walk_c) == first_walk, "cache hit"
    os.remove(exe)
    # Removing the file moves the folder's stamp only if the clock has ticked
    # since the first walk; on a fast filesystem both writes land in the same
    # nanosecond and the cached answer (correctly) still hits. Touch the
    # folder explicitly so the rewalk is decided by the stamp, not the clock.
    os.utime(os.path.join(walked, "Some Game"), None)
    assert cached_walk(walked, walk_launchers, walk_c) == [], "rewalked"

    # A game folder is only removable inside the games dir, never the dir itself.
    os.makedirs(os.path.join(tmp, "Games", "Ours", "game"))
    os.makedirs(os.path.join(tmp, "elsewhere"))
    assert game_removal({"home": tmp}, os.path.join(tmp, "Games", "Ours")), "ours is removable"
    assert not game_removal({"home": tmp}, os.path.join(tmp, "elsewhere")), "outside is not ours"
    assert not game_removal({"home": tmp}, os.path.join(tmp, "Games")), "the dir itself is not a game"
    assert not game_removal({"home": tmp}, ""), "nothing names nothing"

    # What a game folder takes: read from the folder, remembered by its mtime, and
    # printed on the row it belongs to. Bytes are read at a glance, not counted.
    assert human_bytes(1536) == "1.5 KB" and human_bytes(850 * (1 << 20)) == "850 MB" \
        and human_bytes(42 * (1 << 30)) == "42 GB" and human_bytes(0) == "0 B", "human bytes"
    os.makedirs(f"{tmp}/Games/Sized Game/game")
    with open(f"{tmp}/Games/Sized Game/game/s.exe", "wb") as fh:
        fh.write(b"MZ" + b"x" * 4096)   # a starter, or the row does not exist
    sized_opts = {"home": tmp, "sources": ["folders"], "folders": [f"{tmp}/Games"]}
    assert scan(sized_opts)["sizeStale"] >= 1, "a game folder with no size is stale"
    sizes_pass(sized_opts)
    key = os.path.realpath(f"{tmp}/Games/Sized Game")
    assert (sizes_cache(sized_opts).get(key) or {}).get("b", 0) >= 4096, sizes_cache(sized_opts)
    sized = [g for g in scan(sized_opts)["games"] if g["name"] == "Sized Game"]
    assert sized[0].get("folder", "").endswith("/Games/Sized Game"), sized[0].get("folder")
    assert sized and sized[0].get("size"), sized
    assert scan(sized_opts)["sizeStale"] == 0, "measured folders are not stale"
    # #8: a prefix folder's pfx share is measured beside the whole.
    pfx_game = f"{tmp}/Games/Sized Game/pfx"
    os.makedirs(pfx_game, exist_ok=True)
    with open(f"{pfx_game}/p.dll", "wb") as fh:
        fh.write(b"x" * 2048)
    sizes_pass(sized_opts)
    sized2 = [g for g in scan(sized_opts)["games"] if g["name"] == "Sized Game"]
    assert sized2 and sized2[0].get("prefixBytes", 0) >= 2048, sized2
    assert sized2[0]["bytes"] > sized2[0]["prefixBytes"], sized2

    # ── #8: a truncated shortcuts.vdf keeps the entries before the cut ──────
    full_blob = bin_vdf([
        {"name": "Tiny Bubbles.exe", "exe": tiny, "appid": 987654, "opts": "-windowed -dx11"},
    ])
    cut_blob = full_blob[:len(full_blob) // 2]
    read_root = read_vdf(cut_blob)[0]
    assert (read_root.get("shortcuts") or {}).get("0"), (read_root, cut_blob)
    # ...and the scan of a file cut mid-second-entry still yields the first.
    open(f"{shortcuts_dir}/shortcuts.vdf", "wb").write(bin_vdf([
        {"name": "Tiny Bubbles.exe", "exe": tiny, "appid": 987654, "opts": "-windowed -dx11"},
        {"name": "No Map.exe", "exe": nomap, "appid": 555666},
    ])[:-6])
    cut_ids = {g["id"]: g for g in scan(opts)["games"]}
    assert "shortcut:987654" in cut_ids, cut_ids
    open(f"{shortcuts_dir}/shortcuts.vdf", "wb").write(bin_vdf([
        {"name": "Tiny Bubbles.exe", "exe": tiny, "appid": 987654, "opts": "-windowed -dx11"},
        {"name": "No appid at all"},
        {"name": "Gone Game.exe", "exe": f"{tmp}/shortcut-exes/Nowhere.exe", "appid": 111222},
        {"name": "No Map.exe", "exe": nomap, "appid": 555666},
    ]))
    ids = {g["id"]: g for g in scan(opts)["games"]}

    # ── #6/#7: the passes ask for shortcuts, and a cover error is not a miss ──
    asked = []
    real_protondb = protondb_json
    globals()["protondb_json"] = lambda appid, timeout=COVER_TIMEOUT: (
        asked.append(appid), {"tier": "gold", "total": 1, "score": 0.9})[1]
    try:
        compat_pass({"home": tmp, "stateDir": states_dir})
    finally:
        globals()["protondb_json"] = real_protondb
    assert "987654" in asked and "123" in asked, asked
    # A cover fetch that answers nothing leaves no remembered miss behind.
    cover_path, cover_cache_now = cover_cache({"home": tmp, "stateDir": states_dir})
    real_fetch = fetch_cover
    globals()["fetch_cover"] = lambda name, cache_dir: {}
    try:
        covers_pass({"home": tmp, "stateDir": states_dir})
    finally:
        globals()["fetch_cover"] = real_fetch
    _, after = cover_cache({"home": tmp, "stateDir": states_dir})
    assert not [k for k, v in after.items() if v.get("miss") and k not in cover_cache_now], after

    # ── #1: a starter added inside an already-cached folder is seen ────────
    # cached_walk keyed the root's own stamp only, so a game folder gaining a
    # start.sh stayed invisible until the root moved. Depth 1 catches it.
    deep_root = f"{tmp}/deep"
    os.makedirs(f"{deep_root}/NewGame")
    cache = {}
    assert cached_walk(deep_root, walk_launchers, cache) == []
    open(f"{deep_root}/NewGame/start.sh", "w").write("#!/bin/sh\n")
    os.chmod(f"{deep_root}/NewGame/start.sh", 0o755)
    got = cached_walk(deep_root, walk_launchers, cache)
    assert [r[1] for r in got] == [f"{deep_root}/NewGame/start.sh"], got
    # ...and an unchanged tree still hits the cache (no second walk needed).
    assert cached_walk(deep_root, walk_launchers, cache) == got

    # ── #2: a row's own folder outside the games dir is measured ───────────
    os.makedirs(f"{tmp}/outside-game", exist_ok=True)
    measured = game_dirs([{"name": "Out Game", "folder": f"{tmp}/outside-game"}], opts)
    assert f"{tmp}/outside-game" in {os.path.realpath(d) for d in measured}, measured
    # Two rows sharing one folder: a container, measured for neither.
    shared = game_dirs([{"name": "A", "folder": f"{tmp}/outside-game"},
                        {"name": "B", "folder": f"{tmp}/outside-game"}], opts)
    assert f"{tmp}/outside-game" not in {os.path.realpath(d) for d in shared}, shared

    # ── #7: same title, two sources, two cache entries ─────────────────────
    assert cover_key("Same Name", "steam") != cover_key("Same Name", "folders")
    assert cover_key("Same Name", "steam") == "steam:same name"

    # ── #5: the same appid under both Steam roots is one row ───────────────
    other_root = f"{tmp}/.local/share/Steam/userdata/0/config"
    os.makedirs(other_root)
    open(f"{other_root}/shortcuts.vdf", "wb").write(bin_vdf([
        {"name": "Tiny Bubbles.exe", "exe": tiny, "appid": 987654, "opts": "-windowed -dx11"},
    ]))
    deduped = {g["id"]: g for g in scan(opts)["games"]}
    assert [i for i in deduped if i == "shortcut:987654"], deduped
    assert deduped["shortcut:987654"]["name"] == "Tiny Bubbles", deduped["shortcut:987654"]

    # ── #1: a row's own folder outside the games dir shows its measured size ──
    sized_home = {"home": tmp, "stateDir": states_dir}
    sized_path = sizes_path(sized_home)
    os.makedirs(os.path.dirname(sized_path), exist_ok=True)
    json.dump({os.path.realpath(f"{tmp}/games/vc"): {"b": 42424242, "m": dir_stamp(f"{tmp}/games/vc")}},
              open(sized_path, "w"))
    sized = {g["id"]: g for g in scan(sized_home)["games"]}
    assert sized["desktop:path-game"].get("bytes") == 42424242, sized["desktop:path-game"]

    # ── #10: a row whose absolute binary does not exist says so ────────────
    # A desktop entry installed with an absolute Exec whose binary was later
    # removed: the scanner builds the row (the entry exists) but marks it
    # gone instead of offering a launch that does nothing.
    desktop("gone-game", "Gone Game", f"{tmp}/no-such-dir/GoneGame.bin --play")
    gone_rows = [g for g in scan({**opts, "sources": ["desktop"]})["games"]
                 if g["id"] == "desktop:gone-game"]
    assert gone_rows and gone_rows[0].get("state") == "gone", gone_rows
    assert "gone" in (gone_rows[0].get("status") or ""), gone_rows

    # ── #9: Heroic detail names the row's own runner, whatever else is present ──
    assert ids["heroic:epic1"].get("detail") == "legendary", ids["heroic:epic1"]
    assert ids["heroic:abc"].get("detail") == "sideload", ids["heroic:abc"]

    # ── #3: the same desktop stem in two dirs is one row ───────────────────
    dup_dir = f"{tmp}/dupapps"
    os.makedirs(dup_dir)
    open(f"{dup_dir}/path-game.desktop", "w").write(
        "[Desktop Entry]\nType=Application\nName=Path Game Copy\nExec=true\nCategories=Game;\n")
    dup_scan = scan({**opts, "desktopDirs": [apps, dup_dir]})
    path_rows = [g for g in dup_scan["games"] if g["id"] == "desktop:path-game"]
    assert len(path_rows) == 1 and path_rows[0]["name"] == "Path Game", path_rows

    # ── #2 (VDF): a uint64 entry between shortcuts drops none of them ──────
    blob = bin_vdf([
        {"name": "First.exe", "exe": tiny, "appid": 111},
    ])
    # splice a uint64 key "zz" before the end marker of the shortcuts object:
    # rebuild manually — object{ shortcuts{ 0{...} 1{...} } } with a 0x07 entry
    def _vdf_obj(pairs):
        out = b""
        for kind, key, val in pairs:
            out += bytes([kind]) + key.encode() + b"\x00"
            if kind == 0x00:
                out += val
            elif kind == 0x01:
                out += val.encode() + b"\x00"
            elif kind == 0x02:
                out += int(val).to_bytes(4, "little")
            elif kind == 0x07:
                out += int(val).to_bytes(8, "little")
        return out + b"\x08"
    entry0 = _vdf_obj([(0x01, "AppName", "First.exe"), (0x01, "Exe", tiny), (0x02, "appid", 111)])
    entry1 = _vdf_obj([(0x01, "AppName", "Second.exe"), (0x01, "Exe", nomap), (0x02, "appid", 222)])
    blob2 = _vdf_obj([(0x00, "shortcuts", _vdf_obj([
        (0x00, "0", entry0),
        (0x07, "zz", 12345678901234),
        (0x00, "1", entry1),
    ]))])
    parsed = read_vdf(blob2)[0].get("shortcuts") or {}
    assert parsed["0"].get("AppName") == "First.exe", parsed
    assert parsed["zz"] is None, parsed
    assert parsed["1"].get("AppName") == "Second.exe", parsed

    print("selftest ok:", sorted(ids), "| counts", out["counts"])


HELP = """scan-games.py — GameShelf's scanner and rememberer.

Usage:
  scan-games.py [opts-json]                 print the scan as one line of JSON
  scan-games.py --selftest                  run the fixture self-checks
  scan-games.py --help                      this text

Background passes (the panel and the bar run these out of band):
  --classify                              list archives, fill the cache
  --sizes                                 measure game folders and prefixes
  --covers                                look up covers for folder games
  --compat                                ask ProtonDB, one appid at a time

Per-game rememberers (what the panel's buttons write):
  --engine '<id> <auto|wine|proton|steam>'
  --args   '{"id": "<id>", "args": "-windowed -dx11"}'
  --starter '{"folder": "<dir>", "path": "<starter>"}'
  --collapse "steam,desktop"              sections to keep folded

opts keys (inside the JSON object): home, sources, folders, hidden,
stateDir, desktopDirs, gamesDir. `sources` is a list of steam, shortcuts,
lutris, heroic, desktop, folders; an absent key means the default.

Environment:
  GAMESHELF_STATE_DIR   where task states and rememberers live
  GAMESHELF_GAMES_DIR   where Unpack puts games (default ~/Games)
  GAMESHELF_WINE_DIR    where game-wine.sh keeps prefixes
  GAMESHELF_PROTON      pin one Proton build
  GAMESHELF_COVERS=0    skip cover lookups
  GAMESHELF_COMPAT=0    skip ProtonDB lookups
"""


def main():
    if "--help" in sys.argv or "-h" in sys.argv:
        print(HELP)
        return 0
    if "--selftest" in sys.argv:
        return selftest()
    opts = {}
    for arg in sys.argv[1:]:
        if arg.startswith("{"):
            try:
                opts = json.loads(arg)
            except ValueError:
                pass
    # --classify: the background pass that lists the archives once, so a panel
    # open never waits for a 16 GB rar.
    # --covers: the out-of-band pass that finds pictures for rows that came from
    # a folder, so a panel open never waits for Steam.
    if "--engine" in sys.argv:
        # One game's engine, for the panel's button and for a shell over ssh:
        #   scan-games.py --engine 'steam:123' wine|proton|steam|auto
        at = sys.argv.index("--engine")
        if len(sys.argv) < at + 3:
            print("usage: --engine <game id> <auto|wine|proton|steam>", file=sys.stderr)
            return 2
        print(json.dumps(set_engine(opts, sys.argv[at + 1], sys.argv[at + 2]), sort_keys=True))
        return 0
    if "--args" in sys.argv:
        # One game's launch arguments, as the panel's dialog leaves them:
        #   scan-games.py --args '{"id": "file:/…/x.exe", "args": "-windowed"}'
        at = sys.argv.index("--args")
        try:
            data = json.loads(sys.argv[at + 1])
        except (IndexError, ValueError):
            print('usage: --args \'{"id": <game id>, "args": "<words>"}\'', file=sys.stderr)
            return 2
        kept = set_args(opts, str(data.get("id") or ""), str(data.get("args") or ""))
        if kept is None:
            print("unbalanced quotes in arguments", file=sys.stderr)
            return 2
        print(json.dumps(kept, sort_keys=True))
        return 0
    if "--starter" in sys.argv:
        # One folder's starter, as the panel's cycle button leaves it:
        #   scan-games.py --starter '{"folder": "/…/Game", "path": "/…/start.e-w.sh"}'
        at = sys.argv.index("--starter")
        try:
            data = json.loads(sys.argv[at + 1])
        except (IndexError, ValueError):
            print('usage: --starter \'{"folder": "<dir>", "path": "<starter>"}\'', file=sys.stderr)
            return 2
        print(json.dumps(set_starter(opts, str(data.get("folder") or ""),
                                       str(data.get("path") or "")), sort_keys=True))
        return 0
    if "--collapse" in sys.argv:
        # Which sections are folded, as the panel's header clicks leave it:
        #   scan-games.py --collapse "steam,heroic"     ("" folds nothing)
        at = sys.argv.index("--collapse")
        value = sys.argv[at + 1] if len(sys.argv) > at + 1 else ""
        print(json.dumps(set_collapsed(opts, [s.strip() for s in value.split(",")])))
        return 0
    # The background passes, one at a time across panel and bar alike: both
    # launch them, and two of the same pass only redo the same du/listing.
    # flock is stdlib; a pass that cannot take the lock is already running.
    import fcntl
    pass_flag = next((a for a in ("--compat", "--covers", "--sizes", "--classify")
                      if a in sys.argv), None)
    if pass_flag:
        try:
            lock_dir = os.path.dirname(state_dir(opts))
            os.makedirs(lock_dir, exist_ok=True)
            lock_f = open(os.path.join(lock_dir, "passes.lock"), "w")
            fcntl.flock(lock_f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except (OSError, BlockingIOError):
            return 0
        try:
            if pass_flag == "--compat":
                print(compat_pass(opts))
            elif pass_flag == "--covers":
                covers_pass(opts)
            elif pass_flag == "--sizes":
                print("sizes:", sizes_pass(opts))
            else:
                classify_archives(opts)
        finally:
            fcntl.flock(lock_f, fcntl.LOCK_UN)
            lock_f.close()
        return 0
    print(json.dumps(scan(opts)))


if __name__ == "__main__":
    main()
