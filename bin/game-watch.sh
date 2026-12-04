#!/bin/sh
# Say so when a game that was started never opened a window.
#
#   game-watch.sh <seconds> <game name>
#
# The panel starts this immediately before it launches the game, so the window list
# read here is the "before": one read after the wait, and a game that died on a
# broken prefix, a missing runtime or the wrong engine is named instead of leaving a
# panel that closed and nothing else. Silence means a window appeared. Nothing here
# can block or delay a launch — it is detached and only notifies on failure.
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

selftest() {
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    mkdir -p "$tmp/bin"
    # Answers with the next file in the sequence: the first call is the "before",
    # the second the "after".
    printf '#!/bin/sh\nn=$(cat "$COUNT" 2>/dev/null || echo 0)\necho 1 > "$COUNT"\ncat "$SCENARIO.$n" 2>/dev/null\n' \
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

    # A window appeared between the two reads: quiet.
    : > "$tmp/notes"
    cp "$tmp/one.json" "$tmp/seq.json.0"
    cp "$tmp/two.json" "$tmp/seq.json.1"
    SCENARIO="$tmp/seq.json" COUNT="$tmp/c2" NOTES="$tmp/notes" PATH="$tmp/bin:$PATH" \
        sh "$0" 0 "Some Game" \
        || { echo "selftest FAILED: a new window has to pass" >&2; exit 1; }
    [ -s "$tmp/notes" ] && { echo "selftest FAILED: a working game was reported" >&2; exit 1; }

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

    echo "selftest ok: no-window names it, a new window stays quiet, an unreadable list guesses nothing"
}

[ "${1:-}" = "--selftest" ] && { selftest; exit $?; }

seconds=${1:-60}
name=${2:-the game}

command -v hyprctl >/dev/null 2>&1 || exit 0
command -v jq >/dev/null 2>&1 || exit 0
before=$(clients)
[ -n "$before" ] || exit 0
sleep "$seconds"
[ "$before" = "$(clients)" ] || exit 0
say "$name has no window after ${seconds}s — it may have failed to start"
exit 1
