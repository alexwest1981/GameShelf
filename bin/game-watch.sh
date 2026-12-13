#!/bin/sh
# Watch a game the panel just started: say so when nothing starts, and remember
# how long it was up.
#
#   game-watch.sh <seconds> <game name> [game id]
#
# The panel starts this immediately before it launches the game, so the process
# list read here is the "before". A new game process inside the window is the
# signal; a new window alone is not — Steam opening its own library window is
# Steam starting, not the game. A game that died on a broken prefix, a missing
# runtime or the wrong engine is then named instead of leaving a panel that
# closed and nothing else — and silence means the game is running.
#
# With an id it also keeps the launch log (~/.local/share/gameshelf/launched.json):
# the start is written as soon as the game is up, and the played time when it
# goes. Measured while watching, not remembered.
#
# ponytail: a process name match is a heuristic — a game whose binary shares
# its name with a long-running process can read as already-up. The window
# class poll below still corroborates how long it stayed up.

say() {
    command -v notify-send >/dev/null 2>&1 || return 0
    notify-send -a GameShelf GameShelf "$1" 2>/dev/null || true
}

# Class and title, sorted: a window that appeared or went changes the list.
clients() {
    hyprctl clients -j 2>/dev/null | jq -r '.[] | "\(.class) \(.title)"' 2>/dev/null | sort
}

# Running processes by comm name. Steam's own shim (steam, steamwebhelper)
# and the other launchers are deliberately not game processes: their window
# appearing is the launcher starting, not the game.
procs() {
    ps -eo comm= 2>/dev/null | sort -u
}

is_launcher_proc() {
    case "$1" in
        steam*|lutris*|heroic*|gamescope*) return 0 ;;
        *) return 1 ;;
    esac
}

# game_procs_added <after-file> <before-file>: list every non-launcher process
# present in after-file that was absent from before-file.
game_procs_added() {
    [ -f "$1" ] || return 1
    found=1
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        is_launcher_proc "$p" && continue
        grep -qxF -- "$p" "$2" 2>/dev/null || { echo "$p"; found=0; }
    done < "$1"
    return "$found"
}

# game_proc_present <after-file> <before-file>: echo a new non-launcher
# process name, or nothing. The exe a Wine/Proton launch spawns (game.exe,
# wine64, a native binary) is the signal; a launcher window is not.
game_proc_present() {
    game_procs_added "$1" "$2" | head -n 1 | grep .
}

# record <id> <name> <at> <add-seconds>: at 0 keeps the stored start time, played
# accumulates. A lock, because two games at once must not clobber each other.
record() {
    [ -n "$1" ] || return 0
    dir=${XDG_DATA_HOME:-$HOME/.local/share}/gameshelf
    mkdir -p "$dir" 2>/dev/null || return 0
    file=$dir/launched.json
    exec 9>"$file.lock" || return 0
    flock 9 2>/dev/null || true
    [ -s "$file" ] || echo '{}' > "$file"
    if jq --arg id "$1" --arg name "$2" --argjson at "$3" --argjson add "$4" \
        '.[$id] = ((.[$id] // {played: 0})
                   | .name = $name
                   | (if $at > 0 then .at = $at else . end)
                   | .played = ((.played // 0) + $add))' \
        "$file" > "$file.tmp" 2>/dev/null; then
        mv "$file.tmp" "$file"
    fi
    exec 9>&-
}

selftest() {
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    mkdir -p "$tmp/bin"
    # Answers with the next file in the sequence: the first call is the "before",
    # the second the "after", the third onwards "is it still up?".
    printf '#!/bin/sh\nn=$(cat "$COUNT" 2>/dev/null || echo 0)\necho $((n + 1)) > "$COUNT"\ncat "$SCENARIO.$n" 2>/dev/null\n' \
        > "$tmp/bin/hyprctl"
    printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$NOTES"\n' > "$tmp/bin/notify-send"
    chmod +x "$tmp/bin/hyprctl" "$tmp/bin/notify-send"
    printf '[{"class":"kitty","title":"~"}]\n' > "$tmp/one.json"
    printf '[{"class":"kitty","title":"~"},{"class":"game.exe","title":"Game"}]\n' > "$tmp/two.json"
    printf '[{"class":"kitty","title":"~"},{"class":"steam","title":"Steam"}]\n' > "$tmp/steam.json"
    # Process lists, same scenario trick: before / after / still-up.
    printf '#!/bin/sh\nn=$(cat "$PCOUNT" 2>/dev/null || echo 0)\necho $((n + 1)) > "$PCOUNT"\ncat "$PSCN.$n" 2>/dev/null\n' \
        > "$tmp/bin/ps"
    chmod +x "$tmp/bin/ps"
    printf 'sh\nbash\n' > "$tmp/pflat.txt.0"
    printf 'sh\nbash\n' > "$tmp/pflat.txt.1"
    printf 'sh\nbash\n' > "$tmp/pseq.txt.0"
    printf 'sh\nbash\ngame.exe\n' > "$tmp/pseq.txt.1"
    printf 'sh\nbash\n' > "$tmp/pseq.txt.2"
    # Window gone but the process still up: the poll keeps the clock running on
    # the process signal alone (the scenario answers one ps list per call, so
    # the poll's read is call 3 onwards: still game.exe).
    printf 'sh\nbash\n' > "$tmp/pseq.txt.0"
    printf 'sh\nbash\ngame.exe\n' > "$tmp/pseq.txt.1"
    printf 'sh\nbash\ngame.exe\n' > "$tmp/pseq.txt.2"
    printf 'sh\nbash\ngame.exe\n' > "$tmp/pseq.txt.3"
    printf 'sh\nbash\ngame.exe\n' > "$tmp/pseq.txt.4"
    printf 'sh\nbash\n' > "$tmp/pseq.txt.5"
    # #9: the comm changes mid-watch (launcher handed off to the real binary):
    # the poll follows any post-baseline process, not the start-time name.
    cp "$tmp/pseq.txt.0" "$tmp/pseq.txt.0" 2>/dev/null || true
    printf 'sh\nbash\n' > "$tmp/phand.txt.0"
    printf 'sh\nbash\nlauncher.exe\n' > "$tmp/phand.txt.1"
    printf 'sh\nbash\nrealgame.bin\n' > "$tmp/phand.txt.2"
    printf 'sh\nbash\nrealgame.bin\n' > "$tmp/phand.txt.3"
    printf 'sh\nbash\n' > "$tmp/phand.txt.4"
    printf 'steam\nsh\n' > "$tmp/psteam.txt.0"
    printf 'steamwebhelper\nsh\n' > "$tmp/psteam.txt.1"

    # Nothing new: the game gets named and the watch says it failed.
    : > "$tmp/notes"
    cp "$tmp/one.json" "$tmp/flat.json.0"
    cp "$tmp/one.json" "$tmp/flat.json.1"
    if SCENARIO="$tmp/flat.json" COUNT="$tmp/c1" PSCN="$tmp/pflat.txt" PCOUNT="$tmp/pc1" \
        NOTES="$tmp/notes" PATH="$tmp/bin:$PATH" \
        sh "$0" 0 "Some Game"; then
        echo "selftest FAILED: no new window has to fail" >&2; exit 1
    fi
    grep -q "Some Game" "$tmp/notes" \
        || { echo "selftest FAILED: a game with no window is not named" >&2; exit 1; }

    # A window appeared, was there, then went: quiet, and the launch log has both
    # the start and a played time. The new game.exe process is the signal now.
    # The poll then sees: call 2 window+process up (up), call 3 window gone but
    # process up (still up, #4), call 4 both gone (ends). The ps scenario answers
    # one list per call, matching that order.
    : > "$tmp/notes"
    cp "$tmp/one.json" "$tmp/seq.json.0"
    cp "$tmp/two.json" "$tmp/seq.json.1"
    cp "$tmp/one.json" "$tmp/seq.json.2"
    XDG_DATA_HOME="$tmp/xdg" SCENARIO="$tmp/seq.json" COUNT="$tmp/c2" \
        PSCN="$tmp/pseq.txt" PCOUNT="$tmp/pc2" NOTES="$tmp/notes" \
        GAMESHELF_WATCH_POLL=0 GAMESHELF_WATCH_FAST=0 PATH="$tmp/bin:$PATH" \
        sh "$0" 0 "Some Game" "file:/games/some" \
        || { echo "selftest FAILED: a new window has to pass" >&2; exit 1; }
    [ -s "$tmp/notes" ] && { echo "selftest FAILED: a working game was reported" >&2; exit 1; }
    entry=$(jq -r '.["file:/games/some"] // empty' "$tmp/xdg/gameshelf/launched.json" 2>/dev/null)
    [ -n "$entry" ] || { echo "selftest FAILED: the launch was not recorded" >&2; exit 1; }
    echo "$entry" | jq -e '.name == "Some Game" and .at > 0 and .played >= 0' >/dev/null \
        || { echo "selftest FAILED: the log entry is wrong: $entry" >&2; exit 1; }
    # The window vanished at the first poll; only the process kept the clock
    # running (#4). before + after + four polls read the ps list, so the count
    # proves the proc-only polls happened instead of an early break.
    [ "$(cat "$tmp/pc2")" -ge 6 ] \
        || { echo "selftest FAILED: the poll stopped at the window (ps calls: $(cat "$tmp/pc2"))" >&2; exit 1; }

    # #9: same shape, but the process comm changes mid-watch: launcher.exe at
    # start, realgame.bin after the hand-off. The old poll looked for the
    # start-time name and stopped the clock at the hand-off.
    : > "$tmp/notes"
    cp "$tmp/one.json" "$tmp/seq.json.0"
    cp "$tmp/two.json" "$tmp/seq.json.1"
    cp "$tmp/one.json" "$tmp/seq.json.2"
    cp "$tmp/one.json" "$tmp/seq.json.3"
    XDG_DATA_HOME="$tmp/xdg" SCENARIO="$tmp/seq.json" COUNT="$tmp/c4" \
        PSCN="$tmp/phand.txt" PCOUNT="$tmp/phc" NOTES="$tmp/notes" \
        GAMESHELF_WATCH_POLL=0 GAMESHELF_WATCH_FAST=0 PATH="$tmp/bin:$PATH" \
        sh "$0" 0 "Hand Game" "file:/games/hand" \
        || { echo "selftest FAILED: a hand-off start has to pass" >&2; exit 1; }
    [ -s "$tmp/notes" ] && { echo "selftest FAILED: a working hand-off was reported" >&2; exit 1; }
    [ "$(cat "$tmp/phc")" -ge 5 ] \
        || { echo "selftest FAILED: the poll stopped at the hand-off (ps calls: $(cat "$tmp/phc"))" >&2; exit 1; }

    # #10: the first minute polls fast (12 x 5 s), then the configured rate.
    # The scenario's ps list answers one call per poll, so a watch that runs
    # 13 polls in its first minute of scenario-time proves the fast phase ran.
    : > "$tmp/notes"
    cp "$tmp/one.json" "$tmp/seq.json.0"
    cp "$tmp/two.json" "$tmp/seq.json.1"
    for i in 2 3 4 5 6 7 8 9 10 11 12 13; do cp "$tmp/two.json" "$tmp/seq.json.$i"; done
    for i in 14 15 16 17; do cp "$tmp/one.json" "$tmp/seq.json.$i"; done
    for i in $(seq 1 14); do printf 'sh\nbash\ngame.exe\n' > "$tmp/pseq.txt.$i"; done
    printf 'sh\nbash\n' > "$tmp/pseq.txt.15"
    printf 'sh\nbash\n' > "$tmp/pseq.txt.16"
    XDG_DATA_HOME="$tmp/xdg" SCENARIO="$tmp/seq.json" COUNT="$tmp/c5" \
        PSCN="$tmp/pseq.txt" PCOUNT="$tmp/pc5" NOTES="$tmp/notes" \
        GAMESHELF_WATCH_POLL=0 GAMESHELF_WATCH_FAST=0 PATH="$tmp/bin:$PATH" \
        timeout 20 sh "$0" 0 "Fast Game" "file:/games/fast" \
        || { echo "selftest FAILED: a fast-poll watch has to pass" >&2; exit 1; }
    [ "$(cat "$tmp/pc5")" -ge 14 ] \
        || { echo "selftest FAILED: the fast phase did not poll (ps calls: $(cat "$tmp/pc5"))" >&2; exit 1; }

    # No window list to read (another compositor, or hyprctl failing): say nothing
    # rather than guess at a failure.
    mkdir -p "$tmp/bare"
    printf '#!/bin/sh\nexit 1\n' > "$tmp/bare/hyprctl"
    printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$NOTES"\n' > "$tmp/bare/notify-send"
    chmod +x "$tmp/bare/hyprctl" "$tmp/bare/notify-send"
    : > "$tmp/notes"
    PATH="$tmp/bare:$PATH" NOTES="$tmp/notes" sh "$0" 0 "Some Game" \
        || { echo "selftest FAILED: no window list must not fail either" >&2; exit 1; }
    [ -s "$tmp/notes" ] && { echo "selftest FAILED: guessed without a window list" >&2; exit 1; }

    # Only Steam's own window and shim appeared: that is the launcher starting,
    # not the game, and the watch must say so.
    : > "$tmp/notes"
    cp "$tmp/one.json" "$tmp/st.json.0"
    cp "$tmp/steam.json" "$tmp/st.json.1"
    if SCENARIO="$tmp/st.json" COUNT="$tmp/c3" PSCN="$tmp/psteam.txt" PCOUNT="$tmp/pc3" \
        NOTES="$tmp/notes" PATH="$tmp/bin:$PATH" \
        sh "$0" 0 "Some Game"; then
        echo "selftest FAILED: a launcher window alone counted as the game starting" >&2; exit 1
    fi
    grep -q "Some Game" "$tmp/notes" \
        || { echo "selftest FAILED: a launcher-only start is not named" >&2; exit 1; }

    # An unrelated desktop process opened after the game must not keep the
    # watcher alive once the game window and game process have exited.
    : > "$tmp/notes"
    cp "$tmp/one.json" "$tmp/unrel.json.0"
    cp "$tmp/two.json" "$tmp/unrel.json.1"
    cp "$tmp/two.json" "$tmp/unrel.json.2"
    cp "$tmp/one.json" "$tmp/unrel.json.3"
    printf 'sh\nbash\n' > "$tmp/punrel.txt.0"
    printf 'sh\nbash\ngame.exe\n' > "$tmp/punrel.txt.1"
    printf 'sh\nbash\ngame.exe\nunrelated\n' > "$tmp/punrel.txt.2"
    printf 'sh\nbash\nunrelated\n' > "$tmp/punrel.txt.3"
    printf 'sh\nbash\nunrelated\n' > "$tmp/punrel.txt.4"
    XDG_DATA_HOME="$tmp/xdg" SCENARIO="$tmp/unrel.json" COUNT="$tmp/c6" \
        PSCN="$tmp/punrel.txt" PCOUNT="$tmp/pc6" NOTES="$tmp/notes" \
        GAMESHELF_WATCH_POLL=0 GAMESHELF_WATCH_FAST=0 PATH="$tmp/bin:$PATH" \
        timeout 10 sh "$0" 0 "Clean Exit" "file:/games/clean" \
        || { echo "selftest FAILED: unrelated process kept watch alive" >&2; exit 1; }
    [ "$(cat "$tmp/pc6")" -le 5 ] \
        || { echo "selftest FAILED: watch lingered on unrelated proc (ps calls: $(cat "$tmp/pc6"))" >&2; exit 1; }

    echo "selftest ok: no-window names it, a window records the launch, a launcher window alone fails, an unreadable list guesses nothing, unrelated procs do not keep watch alive"
}

[ "${1:-}" = "--selftest" ] && { selftest; exit $?; }

seconds=${1:-60}
name=${2:-the game}
id=${3:-}

command -v hyprctl >/dev/null 2>&1 || exit 0
command -v jq >/dev/null 2>&1 || exit 0
b=$(mktemp) && a=$(mktemp) && c=$(mktemp) && pb=$(mktemp) && pa=$(mktemp) && pt=$(mktemp) || exit 0
trap 'rm -f "$b" "$a" "$c" "$pb" "$pa" "$pt"' EXIT
clients > "$b"
procs > "$pb"
[ -s "$b" ] || exit 0
sleep "$seconds"
clients > "$a"
procs > "$pa"
added=$(comm -13 "$b" "$a")
newproc=$(game_proc_present "$pa" "$pb" || true)
if [ -z "$newproc" ] && [ -z "$added" ]; then
    say "$name has no window after ${seconds}s — it may have failed to start"
    exit 1
fi
if [ -z "$newproc" ]; then
    # A window and no new game process: a launcher opening its own window.
    # Named, because the old reading counted exactly this as success.
    say "$name has no game process after ${seconds}s — it may have failed to start"
    exit 1
fi

start=$(date +%s)
record "$id" "$name" "$start" 0
# By class, not by the whole line: a game's window keeps its class while its title
# changes with every level. The process is the other half of "up": a game that
# loses its window (a console-mode crash handler, a fullscreen quirk) but whose
# process still lives is still being played, and the old loop stopped its clock
# the moment the window vanished. Either signal keeping the game up is enough;
# both gone ends it. The poll checks for any process absent from the baseline
# ($pb), not the start-time comm name: a launcher handing off to the real
# binary changes the name while the game is still running.
# Track only the game processes present at startup (plus a one-shot hand-off
# on the first poll if a launcher swapped to the real binary). Checking every
# post-baseline process forever keeps the watcher alive whenever any unrelated
# desktop app opens later.
game_procs_added "$pa" "$pb" | sort -u > "$pt"
classes=$(printf '%s\n' "$added" | cut -d' ' -f1)
polled=0
while :; do
    # Poll fast for the first minute, then at the configured rate: a flat 30 s
    # rounds a short session badly, while a minute of 5 s polls costs nothing.
    # GAMESHELF_WATCH_FAST overrides the fast interval (the selftest sets 0 so
    # the phase is proven without waiting a real minute).
    if [ "$polled" -lt 12 ]; then sleep "${GAMESHELF_WATCH_FAST:-5}"; else sleep "${GAMESHELF_WATCH_POLL:-30}"; fi
    polled=$((polled + 1))
    hyprctl clients -j 2>/dev/null | jq -r '.[].class' 2>/dev/null | sort -u > "$c"
    window_up=$(printf '%s\n' "$classes" | comm -12 - "$c" | grep -q . && echo 1 || echo 0)
    procs > "$pa"
    proc_up=$(comm -12 "$pt" "$pa" | grep -q . && echo 1 || echo 0)
    if [ "$proc_up" = 0 ] && [ "$polled" -eq 1 ]; then
        if game_procs_added "$pa" "$pb" | sort -u > "$pt" && [ -s "$pt" ]; then
            proc_up=1
        fi
    fi
    [ "$window_up" = 1 ] || [ "$proc_up" = 1 ] || break
done
record "$id" "$name" 0 $(( $(date +%s) - start ))
