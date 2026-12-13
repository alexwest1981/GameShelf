#!/bin/sh
# Start a Windows game with system Wine, or with the Proton build installed on
# this machine, in a prefix of its own.
#
#   game-wine.sh /path/to/Game.exe [game args...]        start the game
#   game-wine.sh --proton /path/Game.exe [args...]       same, through Proton
#   game-wine.sh --prefix /path/to/Game.exe              print its prefix path
#   game-wine.sh --setup /path/to/Game.exe vcrun2022     winetricks into it (Wine)
#   game-wine.sh --in /some/prefix /path/Game.exe        use a prefix given to you
#   game-wine.sh --list                                  print every Proton build, chosen marked
#
# One prefix per game folder, under ~/.local/share/gameshelf/wine/<folder>-<hash>,
# so a winetricks tweak (or a 32-bit game) in one prefix cannot break the next.
# Nothing is written into the game folder, and no launcher owns the game: the
# prefix is deletable on its own.
#
# --proton is there because some installers and newer titles want DXVK and
# Proton's own runtime; it falls back to system Wine when no build is installed.
# Proton keeps its prefix inside the same directory ($data/pfx), so both runtimes
# take the same "prefix dir" and --in works for either.
#
# The prefix starts bare. A game whose launcher stub wants a runtime says so in a
# dialog; give it one with --setup, once.
#
# Set GAMESHELF_WINE_DIR to put the prefixes somewhere else, GAMESHELF_PROTON to
# point at one specific Proton build.
set -eu

mode=run
proton=0
given_prefix=
while [ $# -gt 0 ]; do
    case "$1" in
        --prefix)   mode=prefix; shift ;;
        --setup)    mode=setup;  shift ;;
        --selftest) mode=selftest; shift ;;
        --list)     mode=list; shift ;;
        --proton)   proton=1; shift ;;
        --in)       given_prefix=$2; shift 2 ;;
        --)         shift; break ;;
        *)          break ;;
    esac
done

if [ "$mode" = selftest ]; then
    # The one thing that broke silently in the live run: wine does not create the
    # folder above the prefix, so it has to exist before the game is started.
    tmp=$(mktemp -d)
    mkdir -p "$tmp/dir"          # readlink -f needs every parent to exist
    p=$(GAMESHELF_WINE_DIR="$tmp/wine" "$0" --prefix "$tmp/dir/Game.exe")
    case "$p" in
        "$tmp/wine"/*) ok="prefix is under the configured dir" ;;
        *) ok="" ;;
    esac
    # A prefix handed in wins over the computed one (a game an installer made).
    p2=$(GAMESHELF_WINE_DIR="$tmp/wine" "$0" --in "$tmp/explicit" --prefix "$tmp/dir/Game.exe")
    [ "$p2" = "$tmp/explicit" ] || ok=""
    # --setup on a Proton prefix must land in $data/pfx (and use system wine:
    # Proton's own wine cannot run the .NET installer, measured).
    mkdir -p "$tmp/stub"
    printf '#!/bin/sh\necho "$WINEPREFIX|$WINE"\n' > "$tmp/stub/winetricks"
    chmod +x "$tmp/stub/winetricks"
    setup_out=$(PATH="$tmp/stub:$PATH" GAMESHELF_PROTON="$tmp/build" \
        "$0" --proton --setup --in "$tmp/pdata" "$tmp/dir/Game.exe" dotnet48 2>&1)
    [ "$setup_out" = "$tmp/pdata/pfx|" ] || ok=""
    # A numbered build beats "Proton - Experimental": name order would pick
    # Experimental, the one that breaks first when an old game stops starting.
    common="$tmp/home/.local/share/Steam/steamapps/common"
    for b in "Proton - Experimental" "Proton 9.0" "Proton 10.0"; do
        mkdir -p "$common/$b/files/bin"
        printf '#!/bin/sh\necho "%s|$*"\n' "$b" > "$common/$b/proton"
        printf '#!/bin/sh\necho "$WINEPREFIX|$*" >> "%s/ws.log"\n' "$tmp" > "$common/$b/files/bin/wineserver"
        chmod +x "$common/$b/proton" "$common/$b/files/bin/wineserver"
    done
    printf '%s\n\n%s\n' '-force-d3d11' '-windowed' > "$p/args"
    pick=$(HOME="$tmp/home" GAMESHELF_WINE_DIR="$tmp/wine" "$0" --proton "$tmp/dir/Game.exe" 2>&1)
    case "$pick" in
        "Proton 10.0|waitforexitandrun "*"/Game.exe -force-d3d11 -windowed") ;;
        *) ok="" ;;
    esac
    grep -q "$p/pfx|-k" "$tmp/ws.log" 2>/dev/null || ok=""
    # --list names every candidate and marks the chosen one; a pin wins.
    listed=$(HOME="$tmp/home" GAMESHELF_WINE_DIR="$tmp/wine" "$0" --list 2>&1)
    case "$listed" in
        *"Proton 9.0"*"Proton 10.0  <- chosen"*"Proton - Experimental"*) ;;
        *) ok="" ;;
    esac
    pinned=$(HOME="$tmp/home" GAMESHELF_PROTON="$common/Proton 9.0" "$0" --list 2>&1) \
        || { echo "selftest FAILED: a pin on disk must list clean" >&2; ok=""; }
    case "$pinned" in
        *"$common/Proton 9.0"*"chosen (GAMESHELF_PROTON)"*) ;;
        *) ok="" ;;
    esac
    # A pin naming a build that is not on disk: warned, and the run fails.
    if HOME="$tmp/home" GAMESHELF_PROTON="Proton 7.0" "$0" --list >/dev/null 2>"$tmp/pin.err"; then
        echo "selftest FAILED: a missing pin must not list clean" >&2; ok=""
    fi
    grep -q "has no proton binary" "$tmp/pin.err" || ok=""
    if [ -n "$ok" ] && [ -d "$(dirname "$p")" ]; then
        echo "selftest ok: $p | --in $p2 | --setup $setup_out | proton $pick"
    else
        echo "selftest FAILED: prefix resolution is wrong (got '$p' / '$p2')" >&2
        rm -rf "$tmp"
        exit 1
    fi
    rm -rf "$tmp"
    exit 0
fi

# --list needs no executable: it answers "which Proton would run?", a question
# about the builds on disk, not about a game.
proton_candidates() {  # every build Proton would consider, one per line
    for candidate in "$HOME/.local/share/Steam/steamapps/common/Proton"* \
                     "$HOME/.steam/steam/steamapps/common/Proton"*; do
        [ -x "$candidate/proton" ] && printf '%s\n' "$candidate"
    done
}

proton_build() {  # the build --proton would run, or nothing
    if [ -n "${GAMESHELF_PROTON:-}" ]; then
        printf '%s\n' "$GAMESHELF_PROTON"
        return 0
    fi
    # A numbered build wins over Experimental/Latest: those track Steam's daily
    # changes and are the usual suspect when an older game stops starting. Name
    # order alone would pick "Proton - Experimental" over "Proton 9.0".
    numbered=
    for candidate in "$HOME/.local/share/Steam/steamapps/common/Proton "[0-9]* \
                     "$HOME/.steam/steam/steamapps/common/Proton "[0-9]*; do
        [ -x "$candidate/proton" ] && numbered="$numbered$candidate
"
    done
    if [ -n "$numbered" ]; then
        printf '%s\n' "$numbered" | sort -V | tail -1
        return 0
    fi
    # Nothing numbered: any installed build will do, Experimental first.
    for candidate in "$HOME/.local/share/Steam/steamapps/common/Proton"* \
                     "$HOME/.steam/steam/steamapps/common/Proton"*; do
        [ -x "$candidate/proton" ] && { printf '%s\n' "$candidate"; return 0; }
    done
    return 1
}

if [ "$mode" = list ]; then
    # A pin that names a build not on disk is chosen by proton_build() but runs
    # nothing: --proton launches then fail in silence. Say so, and say it on
    # stderr with a non-zero exit, so a human checking the pin sees it.
    missing_pin=
    if [ -n "${GAMESHELF_PROTON:-}" ] && [ ! -x "${GAMESHELF_PROTON}/proton" ]; then
        printf 'game-wine.sh --list: GAMESHELF_PROTON=%s has no proton binary there\n' "$GAMESHELF_PROTON" >&2
        missing_pin=1
    fi
    chosen=$(proton_build 2>/dev/null || true)
    if [ -n "${GAMESHELF_PROTON:-}" ]; then
        printf '%s\n' "$GAMESHELF_PROTON"
        [ "$chosen" = "$GAMESHELF_PROTON" ] && printf '  <- chosen (GAMESHELF_PROTON)\n'
    fi
    proton_candidates | sort -V | while IFS= read -r c; do
        if [ "$c" = "$chosen" ] && [ -z "$missing_pin" ]; then
            printf '%s  <- chosen\n' "$c"
        else
            printf '%s\n' "$c"
        fi
    done
    [ -z "$missing_pin" ] || exit 1
    exit 0
fi

[ -n "${1:-}" ] || { echo "game-wine.sh: no executable given" >&2; exit 2; }
exe=$(readlink -f "$1")
shift
dir=$(dirname "$exe")

command -v md5sum >/dev/null 2>&1 || { echo "game-wine.sh: md5sum is not installed" >&2; exit 1; }

# A repack drops the game into a container folder; name the prefix after the
# game, not after "game".
name=$(basename "$dir")
case "$name" in
    game|games|bin|x64|x86|win64|win32|data|files|dist|release)
        name=$(basename "$(dirname "$dir")") ;;
esac

if [ -n "$given_prefix" ]; then
    data=$given_prefix
else
    key=$(printf '%s' "$dir" | md5sum | cut -c1-8)
    slug=$(printf '%s' "$name" | tr -cs 'A-Za-z0-9._-' '-' | cut -c1-40)
    data="${GAMESHELF_WINE_DIR:-$HOME/.local/share/gameshelf/wine}/$slug-$key"
fi
# Wine makes the prefix but not the folder above it, and a missing parent is a
# silent no-launch ("wine: chdir to <prefix>: No such file or directory").
mkdir -p "$(dirname "$data")" "$data"


proton_candidates() {  # every build Proton would consider, one per line
    for candidate in "$HOME/.local/share/Steam/steamapps/common/Proton"* \
                     "$HOME/.steam/steam/steamapps/common/Proton"*; do
        [ -x "$candidate/proton" ] && printf '%s\n' "$candidate"
    done
}


if [ "$mode" = prefix ]; then
    printf '%s\n' "$data"
    exit 0
fi

# From here a runtime is needed, but which one depends on the branch: a Proton
# launch does not need system wine, so each fallback says what is missing itself.
if [ "$mode" = setup ]; then
    command -v winetricks >/dev/null 2>&1 || { echo "game-wine.sh: winetricks is not installed" >&2; exit 1; }
    if [ "$proton" = 1 ]; then
        # Let Proton create its own prefix first: a Wine-made prefix in Proton's
        # slot works, but Proton then has to adopt it, and the button path would
        # hit exactly that on a fresh game.
        if [ ! -d "$data/pfx" ] && build=$(proton_build) && [ -x "$build/proton" ]; then
            STEAM_COMPAT_CLIENT_INSTALL_PATH="${STEAM_COMPAT_CLIENT_INSTALL_PATH:-$HOME/.local/share/Steam}" \
            STEAM_COMPAT_DATA_PATH="$data" "$build/proton" run wineboot.exe >/dev/null 2>&1 || true
            # Proton's wineserver outlives that run; system wine then sees a busy
            # prefix and winetricks gives up in seconds (measured). Shut it down
            # with Proton's own wineserver so the protocols match, then wait.
            WINEPREFIX="$data/pfx" "$build/files/bin/wineserver" -k >/dev/null 2>&1 || true
            sleep 1
        fi
        # Proton keeps its prefix in $data/pfx. Proton's own wine cannot run the
        # .NET installer (measured: dotNetFx40 ends status 67, no v4 key at all,
        # mscoree=d changes nothing); system wine installs into the same prefix
        # and Proton reads the result (Release 528049). The game still starts
        # under Proton, so DXVK is intact.
        # shortcut: two 11.x wines share one prefix; if a verb ever half-applies,
        # use a bare-Wine prefix (no --proton) for that game instead.
        export WINEPREFIX="$data/pfx"
    else
        command -v wine >/dev/null 2>&1 || { echo "game-wine.sh: wine is not installed" >&2; exit 1; }
        export WINEPREFIX=$data
        [ -d "$WINEPREFIX" ] || wineboot -i >/dev/null 2>&1 || true   # a fresh prefix first
    fi
    exec winetricks -q "$@"
fi

export WINEDEBUG="${WINEDEBUG:--all}"

# Per-prefix launch arguments, one per line ($data/args), so a game launched
# from GameShelf can carry flags like -force-d3d11 without panel changes.
if [ -r "$data/args" ]; then
    while IFS= read -r a; do
        [ -n "$a" ] && set -- "$@" "$a"
    done < "$data/args"
fi

# Games read their data files relative to their own folder.
cd "$dir"

if [ "$proton" = 1 ]; then
    if build=$(proton_build) && [ -x "$build/proton" ]; then
        export STEAM_COMPAT_CLIENT_INSTALL_PATH="${STEAM_COMPAT_CLIENT_INSTALL_PATH:-$HOME/.local/share/Steam}"
        export STEAM_COMPAT_DATA_PATH=$data
        # A game that hangs gives no hint by itself. GAMESHELF_PROTON_LOG=1 keeps
        # Proton's own log next to the prefixes, so the next one can be read.
        # Proton's setup_logging() bails out unless SteamGameId is set — that is
        # the whole reason an earlier attempt wrote no log at all.
        if [ -n "${GAMESHELF_PROTON_LOG:-}" ]; then
            export PROTON_LOG=1
            export PROTON_LOG_DIR="${GAMESHELF_PROTON_LOG_DIR:-$HOME/.local/share/gameshelf/proton-logs}"
            export SteamGameId="${GAMESHELF_STEAM_APP_ID:-0}"
            mkdir -p "$PROTON_LOG_DIR"
        fi
        # Wait for any stale wineserver before starting, and tear down the
        # prefix's wineserver on exit so background Wine daemons cannot
        # outlive the game across runs.
        cleanup_proton() {
            for ws in "$build/files/bin/wineserver" "$build/dist/bin/wineserver"; do
                [ -x "$ws" ] || continue
                WINEPREFIX="$data/pfx" "$ws" -k >/dev/null 2>&1 || true
                break
            done
        }
        trap cleanup_proton EXIT
        rc=0
        "$build/proton" waitforexitandrun "$exe" "$@" || rc=$?
        exit "$rc"
    fi
    echo "game-wine.sh: no Proton build found, falling back to wine" >&2
fi

export WINEPREFIX=$data
command -v wine >/dev/null 2>&1 || { echo "game-wine.sh: wine is not installed" >&2; exit 1; }
exec wine "$exe" "$@"
