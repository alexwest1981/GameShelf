#!/bin/sh
# Watch a game the panel just started: say so when no window appears, and remember
# how long it was up.
#
#   game-watch.sh <seconds> <game name> [game id]
#
# The panel starts this immediately before it launches the game, so the window list
# read here is the "before". A game that died on a broken prefix, a missing runtime
# or the wrong engine is then named instead of leaving a panel that closed and
# nothing else — and silence means a window appeared.
#
# With an id it also keeps the launch log (~/.local/share/gameshelf/launched.json):
# the start is written as soon as a window is up, and the played time when those
# windows are gone. Measured from the window, not remembered.
#
# shortcut: Steam opening its own library window counts as the game starting;
# compare process names instead if that ever lies.

say() {
    command -v notify-send >/dev/null 2>&1 || return 0
    notify-send -a GameShelf GameShelf "$1" 2>/dev/null || true
}

# Class and title, sorted: a window that appeared or went changes the list.
clients() {
    hyprctl clients -j 2>/dev/null | jq -r '.[] | "\(.class) \(.title)"' 2>/dev/null | sort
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

    # Nothing new: the game gets named and the watch says it failed.
    : > "$tmp/notes"
    cp "$tmp/one.json" "$tmp/flat.json.0"
    cp "$tmp/one.json" "$tmp/flat.json.1"
    if SCENARIO="$tmp/flat.json" COUNT="$tmp/c1" NOTES="$tmp/notes" PATH="$tmp/bin:$PATH" \
        sh "$0" 0 "Some Game"; then
        echo "selftest FAILED: no new window has to fail" >&2; exit 1
    fi
    grep -q "Some Game" "$tmp/notes" \
        || { echo "selftest FAILED: a game with no window is not named" >&2; exit 1; }

    # A window appeared, was there, then went: quiet, and the launch log has both
    # the start and a played time.
    : > "$tmp/notes"
    cp "$tmp/one.json" "$tmp/seq.json.0"
    cp "$tmp/two.json" "$tmp/seq.json.1"
    cp "$tmp/one.json" "$tmp/seq.json.2"
    XDG_DATA_HOME="$tmp/xdg" SCENARIO="$tmp/seq.json" COUNT="$tmp/c2" NOTES="$tmp/notes" \
        GAMESHELF_WATCH_POLL=0 PATH="$tmp/bin:$PATH" \
        sh "$0" 0 "Some Game" "file:/games/some" \
        || { echo "selftest FAILED: a new window has to pass" >&2; exit 1; }
    [ -s "$tmp/notes" ] && { echo "selftest FAILED: a working game was reported" >&2; exit 1; }
    entry=$(jq -r '.["file:/games/some"] // empty' "$tmp/xdg/gameshelf/launched.json" 2>/dev/null)
    [ -n "$entry" ] || { echo "selftest FAILED: the launch was not recorded" >&2; exit 1; }
    echo "$entry" | jq -e '.name == "Some Game" and .at > 0 and .played >= 0' >/dev/null \
        || { echo "selftest FAILED: the log entry is wrong: $entry" >&2; exit 1; }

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

    echo "selftest ok: no-window names it, a window records the launch, an unreadable list guesses nothing"
}

[ "${1:-}" = "--selftest" ] && { selftest; exit $?; }

seconds=${1:-60}
name=${2:-the game}
id=${3:-}

command -v hyprctl >/dev/null 2>&1 || exit 0
command -v jq >/dev/null 2>&1 || exit 0
b=$(mktemp) && a=$(mktemp) && c=$(mktemp) || exit 0
trap 'rm -f "$b" "$a" "$c"' EXIT
clients > "$b"
[ -s "$b" ] || exit 0
sleep "$seconds"
clients > "$a"
added=$(comm -13 "$b" "$a")
if [ -z "$added" ]; then
    say "$name has no window after ${seconds}s — it may have failed to start"
    exit 1
fi

start=$(date +%s)
record "$id" "$name" "$start" 0
# By class, not by the whole line: a game's window keeps its class while its title
# changes with every level.
classes=$(printf '%s\n' "$added" | cut -d' ' -f1)
while :; do
    sleep "${GAMESHELF_WATCH_POLL:-30}"
    hyprctl clients -j 2>/dev/null | jq -r '.[].class' 2>/dev/null | sort -u > "$c"
    printf '%s\n' "$classes" | comm -12 - "$c" | grep -q . || break
done
record "$id" "$name" 0 $(( $(date +%s) - start ))
