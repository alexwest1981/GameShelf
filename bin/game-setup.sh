#!/bin/sh
# Turn a download into a game: unpack a repack, or run a game installer.
#
#   game-setup.sh unpack  <archive>              .rar/.zip/.7z -> ~/Games
#   game-setup.sh install <installer.exe>        Proton (or wine) in a prefix of its own
#   game-setup.sh install --verbs dotnet48 <installer.exe>   same, with .NET first
#   game-setup.sh remove  <archive> --trash|--delete
#   game-setup.sh --selftest
#
# Progress and results go to one state file per task in
# $GAMESHELF_STATE_DIR (default ~/.local/share/gameshelf/tasks), which
# scan-games.py reads to show status and to enable Launch. Key/value lines, not
# JSON: that keeps this script dependency-free and the scanner already parses
# text. The file lives and dies with the task, so it also survives closing the
# panel mid-unpack (a 16 GB archive takes minutes).
#
# Set GAMESHELF_GAMES_DIR to unpack somewhere else than ~/Games.
set -eu

HERE=$(dirname "$(readlink -f "$0")")
WINE_RUN="$HERE/game-wine.sh"
GAMES_DIR=${GAMESHELF_GAMES_DIR:-$HOME/Games}
STATE_DIR=${GAMESHELF_STATE_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/gameshelf/tasks}

say() {  # say <message>: a desktop notification, if this box has one
    if [ -n "${GAMESHELF_QUIET:-}" ]; then return 0; fi
    command -v notify-send >/dev/null 2>&1 || return 0
    notify-send -a GameShelf GameShelf "$1" 2>/dev/null || true
}

write_state() {  # write_state <state> <kind> <title> [extra key=value...]
    state=$1; kind=$2; title=$3; shift 3
    mkdir -p "$STATE_DIR"
    {
        # `pid` lets the panel tell a long run from a killed one: a 16 GB unpack
        # outlives any fixed timeout, and a retry offered too early unpacks a
        # second copy into the same folder.
        printf 'state=%s\nkind=%s\ntitle=%s\ntask=%s\nsince=%s\npid=%s\n' \
            "$state" "$kind" "$title" "$task" "$(date +%s)" "$$"
        for line in "$@"; do printf '%s\n' "$line"; done
    } > "$state_file.tmp"
    mv "$state_file.tmp" "$state_file"
}

archive_names() {  # archive_names <archive>: entry names, one per line
    case "$1" in
        *.rar) unrar lb "$1" 2>/dev/null ;;
        *)     7z l -ba "$1" 2>/dev/null | awk 'NF == 6 { print $6 }' ;;
    esac
}

# A name that would land outside the staging folder: absolute, or a ".."
# component anywhere in it. 7z/unrar already refuse most of these; refusing
# them here keeps the answer the same in the state file either way.
unsafe_names() {  # unsafe_names <archive>: the offending entries, if any
    archive_names "$1" | awk '
        /^\/|^[A-Za-z]:[\\/]/ { print; next }
        { n = split($0, p, "/"); for (i = 1; i <= n; i++) if (p[i] == "..") { print; break } }
    '
}

unpack_into() {  # unpack_into <archive> <dir>
    if [ -n "$(unsafe_names "$1")" ]; then
        echo "archive contains entries outside its folder" >&2
        return 1
    fi
    case "$1" in
        *.rar) unrar x -o+ -idq "$1" "$2/" ;;   # 7z cannot read RAR5, unrar can
        *)     7z x -y -o"$2" "$1" >/dev/null ;;
    esac
}

unpack() {
    title=$(basename "$archive"); title=${title%.*}
    mkdir -p "$GAMES_DIR"
    stage="$GAMES_DIR/.gameshelf-unpack.$$"    # not $tmp: the selftest owns that
    rm -rf "$stage"; mkdir -p "$stage"
    write_state running unpack "$title" "dest=$GAMES_DIR"
    say "Unpacking $title…"
    if ! unpack_into "$archive" "$stage"; then
        rm -rf "$stage"                      # the archive is untouched: nothing lost
        write_state failed unpack "$title" "dest=$GAMES_DIR" "error=extract failed"
        say "Could not unpack $title"
        exit 1
    fi
    # A repack carries one top folder; keep its name, so ~/Games looks exactly
    # like a repack unpacked by hand. Anything else moves in as the stem.
    #
    # The destination is claimed atomically with mkdir — never check-then-move
    # (marketplace #18034, second round): a folder another process creates
    # between the check and the mv would otherwise receive the content and be
    # recorded ours, and recursive removal could then delete files GameShelf
    # did not make. Only "name taken" (EEXIST) retries with the next name;
    # every other mkdir failure — disk full, permission, read-only fs — is
    # reported at once and the stage is cleaned up, never looped on
    # (marketplace #18034, third round). created=yes is written only after
    # the content has moved into the folder we ourselves created.
    top=
    [ "$(ls -A "$stage" | wc -l)" -eq 1 ] && top=$(ls -A "$stage") && [ -d "$stage/$top" ] || top=
    if [ -n "$top" ]; then
        src="$stage/$top"
        stem="$top"
    else
        src="$stage"
        stem="$title"
    fi
    target=
    n=1
    while :; do
        cand="$GAMES_DIR/$stem"
        [ "$n" -gt 1 ] && cand="$GAMES_DIR/$stem ($n)"
        err=$(mkdir "$cand" 2>&1 >/dev/null) && { target="$cand"; break; }
        case "$err" in
            *"File exists"*) ;;
            *)
                rm -rf "$stage"
                write_state failed unpack "$title" "dest=$GAMES_DIR" "error=could not create the game folder"
                say "Could not unpack $title"; exit 1
                ;;
        esac
        n=$((n + 1))
        if [ "$n" -gt 1000 ]; then
            rm -rf "$stage"
            write_state failed unpack "$title" "dest=$GAMES_DIR" "error=no free game folder name"
            say "Could not unpack $title"; exit 1
        fi
    done
    if [ "$src" = "$stage" ]; then
        # The stage itself becomes the game: move its contents into the
        # claimed folder, then drop the empty stage.
        fail=
        for c in "$stage"/* "$stage"/.[^.]*; do
            [ -e "$c" ] || continue
            mv "$c" "$target/" || fail=1
        done
        if [ -n "$fail" ]; then
            rm -rf "$target" "$stage"
            write_state failed unpack "$title" "dest=$GAMES_DIR" "error=could not move the unpacked folder"
            say "Could not unpack $title"; exit 1
        fi
        rmdir "$stage" 2>/dev/null || true
    else
        # src is the archive's one top folder; its contents become the game,
        # so they move into the claimed folder (mv src target/ would nest a
        # second copy of the name inside it).
        fail=
        for c in "$src"/* "$src"/.[^.]*; do
            [ -e "$c" ] || continue
            mv "$c" "$target/" || fail=1
        done
        if [ -n "$fail" ]; then
            rm -rf "$target" "$stage"
            write_state failed unpack "$title" "dest=$GAMES_DIR" "error=could not move the unpacked folder"
            say "Could not unpack $title"; exit 1
        fi
        rmdir "$src" "$stage" 2>/dev/null || true
    fi
    {
        printf 'state=ready\nkind=unpack\ntitle=%s\ntask=%s\ndest=%s\ncreated=yes\nsince=%s\n' \
            "$title" "$task" "$target" "$(date +%s)"
    } > "$state_file.tmp"
    mv "$state_file.tmp" "$state_file"
    say "$title is ready"
}

find_games() {  # find_games <prefix dir>: likely game executables, biggest first
    find "$1" -maxdepth 7 -type f -iname '*.exe' 2>/dev/null \
        | grep -viE '/(windows|windows\.old|ProgramData|users/[^/]+/(AppData|Desktop|Documents|Downloads|Saved Games))' \
        | grep -viE '/(Steam|Internet Explorer|Windows Media Player|Common Files)/' \
        | awk -F/ '{ base = tolower($NF)
                     if (base ~ /(unins|redist|vcrun|dxsetup|dxwebsetup|oalinst|dotnet|crashhandler|crashreport|errorreport|updater|notification_helper|steamclient_loader|quicksfv|install|setup)/) next
                     if (base ~ /^(steam|steamwebhelper|gameoverlayui|iexplore|wmplayer|wineboot|explorer|cmd|regedit|notepad|wordpad|winhlp32)\.exe$/) next
                     print }' \
        | while IFS= read -r exe; do printf '%s\t%s\n' "$(stat -c %s "$exe")" "$exe"; done \
        | sort -rn | head -3 | cut -f2-
}

install() {
    # Name the game after its folder, not after setup.exe: the row says
    # "Installing DOOM + DOOM II…", and the target folder is readable.
    title=$(basename "$(dirname "$archive")" | sed 's/ *\[[^]]*\] *//g; s/ *(.*)//g' | sed 's/^ *//; s/ *$//')
    [ -n "$title" ] || { title=$(basename "$archive"); title=${title%.*}; }
    prefix=$("$WINE_RUN" --proton --prefix "$archive")
    mkdir -p "$STATE_DIR"
    # A prefix that already holds a game — a run that ended non-zero after a
    # successful extract — is adopted instead of installing all of it again.
    games=$(find_games "$prefix") || games=
    if [ -n "$games" ]; then
        write_ready
        say "$title is ready"
        return 0
    fi
    # A game whose installer (or the game itself) wants a runtime: name the
    # winetricks verbs in GAMESHELF_VERBS and they land in this same prefix
    # before the installer runs — unquoted on purpose, verbs are space-separated.
    if [ -n "${GAMESHELF_VERBS:-}" ]; then
        write_state running install "$title" "prefix=$prefix"
        say "Preparing $title…"
        # shellcheck disable=SC2086
        if ! setup_log=$("$WINE_RUN" --proton --setup --in "$prefix" "$archive" $GAMESHELF_VERBS 2>&1); then
            # Say what winetricks said: a busy prefix and a verb that does not
            # apply here look identical otherwise (measured: two runs in one
            # prefix fail in 10 s with nothing to show for it).
            error=$(printf '%s\n' "$setup_log" | tr -d '\r' | grep -v '^[[:space:]]*$' \
                | grep -vE '^-+$' | tail -1 | cut -c1-160)
            [ -n "$error" ] || error="could not add $GAMESHELF_VERBS to the prefix"
            write_state failed install "$title" "prefix=$prefix" "error=$error"
            say "Could not prepare $title"
            exit 1
        fi
    fi
    # Inno Setup writes a real log here; an installer that does not know /LOG
    # ignores the argument.
    inno_log="$STATE_DIR/$(basename "$state_file" .state)-install.log"
    # A repack's default target is beside the setup file — and that file is on
    # Z:, so "{sd}\Games" means the root of the filesystem and Inno dies with
    # "Access denied". Point it inside the prefix instead (measured on FitGirl's
    # DOOM + DOOM II: /DIR is the difference between failure and a game).
    win_dir="C:\\Games\\$(printf '%s' "$title" | tr -d '\\/:*?"<>|')"
    write_state running install "$title" "prefix=$prefix" "dest=$win_dir"
    say "Installing $title…"
    rc=0
    "$WINE_RUN" --proton --in "$prefix" "$archive" "/LOG=Z:$inno_log" "/DIR=$win_dir" >/dev/null 2>&1 || rc=$?
    # The exit code is not the answer: a repack often ends non-zero after a
    # successful extract (its last page starts the game, and that child dies).
    # What counts is whether a game is in the prefix - measured on this box:
    # ReStory/Vanya installed fine and still exited non-zero.
    games=$(find_games "$prefix") || games=
    if [ -z "$games" ]; then
        error=$(log_tail "$inno_log")
        # Inno can log "Installation process succeeded." and still exit non-zero:
        # a repack's own extraction stage runs after it and dies (measured on
        # DOOM + DOOM II: exit 253, seven files, no game). Then the exit code is
        # the honest part, not the log's cheerful last line.
        case "$(printf '%s' "$error" | tr 'A-Z' 'a-z')" in
            *succeeded* | *"installation complete"*) error= ;;
        esac
        [ -n "$error" ] || error="installer exited $rc and left no game in the prefix"
        if needs=$(log_hint "$inno_log") && [ -n "$needs" ]; then
            write_state failed install "$title" "prefix=$prefix" "error=$error" "needs=$needs"
        else
            write_state failed install "$title" "prefix=$prefix" "error=$error"
        fi
        say "Installer for $title failed"
        exit 1
    fi
    write_ready
    say "$title is ready"
}

write_ready() {
    {
        printf 'state=ready\nkind=install\ntitle=%s\ntask=%s\nprefix=%s\nsince=%s\n' \
            "$title" "$task" "$prefix" "$(date +%s)"
        printf '%s\n' "$games" | sed 's/^/game=/'
    } > "$state_file.tmp"
    mv "$state_file.tmp" "$state_file"
}

# The line an installer actually wrote that explains a failure, so the row says
# something useful: Inno's "Log closed." is the *last* line and means nothing.
log_tail() {
    [ -f "$1" ] || return 0
    tr -d '\r' < "$1" \
        | grep -v '^[[:space:]]*$' \
        | grep -vE '^-+$' \
        | grep -viE 'Log (opened|closed)|Deinitializing Setup|Rolling back|Starting the (un)?installation|User chose|Initializing Setup' \
        | sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:.]+[[:space:]]+//' \
        | awk 'tolower($0) ~ /unable to|cannot|missing|not found|requires|denied|error [0-9]/ { print; done = 1; exit }
               want { print; done = 1; exit }
               tolower($0) ~ /fatal|error/ { want = 1; next }
               { last = $0 }
               END { if (!done && last != "") print last }' \
        | cut -c1-200
}

# What the log says the game is missing, as winetricks verbs — the one thing
# worth a button on the row. Only the framework is detected: it is what fails
# here in practice (measured: Wine-Mono is not enough for a repack's setup.exe).
log_hint() {
    [ -f "$1" ] || return 0
    if tr -d '\r' < "$1" | grep -qiE '\.net framework|dotnet|clr error|netfx'; then
        printf '%s\n' dotnet48
    fi
}

remove() {
    # A folder is only ours to delete because we made it: an unpacked game under
    # GAMES_DIR, or an installer's prefix under the wine dir. Anything else is
    # refused, and --delete on a directory is rm -r, the most destructive line
    # in this repo. The target must be a strict descendant of one of the two
    # roots: the pattern ends in /*/ so it needs at least one path component
    # after the root — the root itself (Games/, wine/), an outside folder and a
    # sibling prefix (Games2/) are all refused, however they are spelled.
    #
    # Refused too: a folder a live task is still writing. The state files say
    # dest=<folder> while unpacking and pid=<n> while it runs; deleting under
    # a running unpack loses the game and the state at once. A dead pid frees
    # the remove again — the state file alone proves nothing.
    if [ -d "$archive" ]; then
        target=$(realpath -- "$archive")/
        wine_root=${GAMESHELF_WINE_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/gameshelf/wine}
        # realpath of a root that does not exist yet prints nothing, and an
        # empty prefix turns the pattern into /*/ — which matches everything.
        # Both roots are made first, so the guard can never go that soft.
        mkdir -p "$GAMES_DIR" "$wine_root"
        case "$target" in
            "$(realpath -- "$GAMES_DIR")"/*/|"$(realpath -- "$wine_root")"/*/) ;;
            *) echo "game-setup.sh remove: refusing to delete a folder outside $GAMES_DIR and $wine_root: $archive" >&2; exit 2 ;;
        esac
        for st in "$STATE_DIR"/*.state; do
            [ -e "$st" ] || continue
            dest=$(sed -n 's/^dest=//p' "$st" | head -1)
            [ -n "$dest" ] || continue
            [ "$(realpath -- "$dest" 2>/dev/null)/" = "$target" ] || continue
            pid=$(sed -n 's/^pid=//p' "$st" | head -1)
            if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
                echo "game-setup.sh remove: $archive is being unpacked right now (pid $pid) — remove it when the task finishes" >&2
                exit 2
            fi
        done
        # Recursive removal is only for folders GameShelf itself made: a
        # state that names this folder with created=yes (unpack() writes it),
        # or a prefix under the wine root (install() makes those, and their
        # state may be gone after a crash). Anything else — a pre-existing
        # games-dir folder, a state without the marker — is refused. The
        # live-pid check above runs first: busy is refused whatever the marker.
        created_any=
        for st in "$STATE_DIR"/*.state; do
            [ -e "$st" ] || continue
            dest=$(sed -n 's/^dest=//p' "$st" | head -1)
            [ "$(realpath -- "$dest" 2>/dev/null)/" = "$target" ] || continue
            [ "$(sed -n 's/^created=//p' "$st" | head -1)" = yes ] && created_any=1
        done
        case "$target" in
            "$(realpath -- "$wine_root")"/*/) created_any=1 ;;
        esac
        if [ -z "$created_any" ]; then
            echo "game-setup.sh remove: refusing to delete $archive recursively: no record that GameShelf created it" >&2
            exit 2
        fi
    fi
    case "${1:-}" in
        --trash)  gio trash -- "$archive" ;;
        --delete) if [ -d "$archive" ]; then rm -rf -- "$archive"; else rm -f -- "$archive"; fi ;;
        *) echo "game-setup.sh remove: say --trash or --delete" >&2; exit 2 ;;
    esac
    rm -f "$state_file"
    say "Removed $(basename "$archive")"
}

selftest() {
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    # The paths are already expanded at load time, so override the variables.
    GAMES_DIR="$tmp/Games"
    STATE_DIR="$tmp/state"
    GAMESHELF_QUIET=1
    XDG_DATA_HOME="$tmp/xdg"          # gio trash writes here, not in the real home
    export GAMESHELF_QUIET XDG_DATA_HOME

    # A running task names the helper working on it: the panel tells a slow
    # unpack from a killed one by that pid instead of offering a second
    # extraction into the same folder.
    task=$tmp/Pid.Probe.rar; state_file="$STATE_DIR/$(printf '%s' "$task" | md5sum | cut -c1-16).state"
    write_state running unpack "Pid Probe" "dest=$tmp/Games"
    grep -qx "pid=$$" "$state_file" || { echo "selftest FAILED: a running state has no pid"; exit 1; }
    grep -qx 'state=running' "$state_file" || { echo "selftest FAILED: write_state lost the state"; exit 1; }
    rm -f "$state_file"

    python3 - "$tmp/My.Game.zip" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("My.Game/game/My.Game.exe", "MZ")
    z.writestr("My.Game/game/My.Game_Data/level0", "x")
PY
    set -- unpack "$tmp/My.Game.zip"; mode=$1; archive=$(readlink -f "$2")
    task=$archive; state_file="$STATE_DIR/$(printf '%s' "$task" | md5sum | cut -c1-16).state"
    unpack
    [ -x "$tmp/Games/My.Game/game/My.Game.exe" ] || [ -f "$tmp/Games/My.Game/game/My.Game.exe" ] \
        || { echo "selftest FAILED: game not in ~/Games"; exit 1; }
    grep -qx 'state=ready' "$state_file" || { echo "selftest FAILED: state is not ready"; exit 1; }
    grep -qx "dest=$tmp/Games/My.Game" "$state_file" || { echo "selftest FAILED: dest is not the game dir"; exit 1; }

    remove --trash
    [ ! -e "$archive" ] || { echo "selftest FAILED: archive still there"; exit 1; }
    [ ! -e "$state_file" ] || { echo "selftest FAILED: state file left behind"; exit 1; }
    # Where the trash is, is gio's business (a different mount gets its own
    # .Trash-<uid>), so only the exit status and the removal are asserted here.

    # --delete is the other answer the panel can send: no trash involved.
    python3 - "$tmp/Other.zip" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("Other/game/Other.exe", "MZ")
PY
    set -- unpack "$tmp/Other.zip"; archive=$(readlink -f "$2")
    task=$archive; state_file="$STATE_DIR/$(printf '%s' "$task" | md5sum | cut -c1-16).state"
    unpack
    remove --delete
    [ ! -e "$archive" ] || { echo "selftest FAILED: --delete left the archive"; exit 1; }
    [ ! -e "$state_file" ] || { echo "selftest FAILED: --delete left the state file"; exit 1; }

    # Both unpack names taken: the content must land in a fresh folder (3),
    # never nested inside a pre-existing one — and the pre-existing folders keep
    # their own files untouched. A state dest records created=yes for remove().
    # The claim is atomic: mkdir takes the name or fails, so a folder created
    # by someone else in the glare between check and move can never be the
    # destination (marketplace #18034, second round).
    python3 - "$tmp/Clash.zip" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("Clash/game/Clash.exe", "MZ")
PY
    mkdir -p "$tmp/Games/Clash" "$tmp/Games/Clash (2)"
    : > "$tmp/Games/Clash/keep.txt"; : > "$tmp/Games/Clash (2)/keep.txt"
    set -- unpack "$tmp/Clash.zip"; archive=$(readlink -f "$2")
    task=$archive; state_file="$STATE_DIR/$(printf '%s' "$task" | md5sum | cut -c1-16).state"
    unpack
    grep -qx "dest=$tmp/Games/Clash (3)" "$state_file" \
        || { echo "selftest FAILED: unpack did not take the fresh name (3)"; exit 1; }
    grep -qx 'created=yes' "$state_file" \
        || { echo "selftest FAILED: unpack did not record created=yes"; exit 1; }
    [ -f "$tmp/Games/Clash (3)/game/Clash.exe" ] \
        || { echo "selftest FAILED: the game is not in the fresh folder"; exit 1; }
    [ -f "$tmp/Games/Clash/keep.txt" ] && [ -f "$tmp/Games/Clash (2)/keep.txt" ] \
        || { echo "selftest FAILED: a pre-existing folder was moved into"; exit 1; }
    [ ! -e "$tmp/Games/Clash/game" ] && [ ! -e "$tmp/Games/Clash (2)/game" ] \
        || { echo "selftest FAILED: unpack nested into a pre-existing folder"; exit 1; }

    # A creation error that is not "name taken" (full disk, read-only) must
    # fail at once — never retry forever, never keep the stage (marketplace
    # #18034, third round). A PATH stub makes mkdir fail with ENOSPC-shaped
    # text only for the claim, and counts the calls: the loop must stop at 1.
    python3 - "$tmp/Alien.zip" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("Alien/game/Alien.exe", "MZ")
PY
    mkdir -p "$tmp/stubbin"
    cat > "$tmp/stubbin/mkdir" <<'STUB'
#!/bin/sh
# The claim mkdir (last argument under $GAMES_DIR) fails like a full disk;
# every other mkdir (stage, state dir) passes through to the real one.
case "$*" in
    *"/Games/Alien"*)
        n=$(cat "$GAMESHELF_STUB_COUNT" 2>/dev/null || echo 0); n=$((n + 1))
        echo "$n" > "$GAMESHELF_STUB_COUNT"
        echo "mkdir: cannot create directory '$2': No space left on device" >&2
        exit 1 ;;
esac
exec /bin/mkdir "$@"
STUB
    chmod +x "$tmp/stubbin/mkdir"
    set -- unpack "$tmp/Alien.zip"; archive=$(readlink -f "$2")
    task=$archive; state_file="$STATE_DIR/$(printf '%s' "$task" | md5sum | cut -c1-16).state"
    if ( GAMESHELF_STUB_COUNT="$tmp/mkdir-calls" PATH="$tmp/stubbin:$PATH" archive="$archive" state_file="$state_file" unpack ) 2>/dev/null; then
        echo "selftest FAILED: unpack claimed a folder on a full disk"; exit 1
    fi
    grep -qx 'state=failed' "$state_file" \
        || { echo "selftest FAILED: a full-disk claim did not record failure"; exit 1; }
    calls=$(cat "$tmp/mkdir-calls" 2>/dev/null || echo 0)
    [ "$calls" = 1 ] \
        || { echo "selftest FAILED: mkdir retried a non-EEXIST error ($calls tries)"; exit 1; }
    [ -z "$(find "$tmp/Games" -name '.gameshelf-unpack.*' -print -quit)" ] \
        || { echo "selftest FAILED: a failed claim left the stage behind"; exit 1; }
    [ ! -e "$tmp/Games/Alien" ] \
        || { echo "selftest FAILED: a failed claim left a game folder"; exit 1; }

    # A game folder is deleted with the same verb, but only inside GAMES_DIR and
    # only when GameShelf made it: the busy state above carries created=yes.
    mkdir -p "$tmp/Games/Some Game/game"; : > "$tmp/Games/Some Game/game/x.exe"
    printf 'state=ready\nkind=unpack\ntitle=Some Game\ndest=%s\ncreated=yes\n' \
        "$tmp/Games/Some Game" > "$STATE_DIR/some.state"
    archive="$tmp/Games/Some Game"; state_file="$STATE_DIR/some.state"
    remove --delete
    [ ! -e "$tmp/Games/Some Game" ] || { echo "selftest FAILED: --delete left the game folder"; exit 1; }
    # Without that record the same folder is not ours to take recursively: a
    # pre-existing folder whose owner never asked us to unpack anything there.
    # This is the #18034 cell: dest must be proven created, not merely inside.
    mkdir -p "$tmp/Games/Not Ours"
    if ( archive="$tmp/Games/Not Ours"; state_file="$STATE_DIR/none.state"; remove --delete ) 2>/dev/null; then
        echo "selftest FAILED: deleted a folder GameShelf did not create"; exit 1
    fi
    [ -d "$tmp/Games/Not Ours" ] || { echo "selftest FAILED: the uncreated refusal removed it anyway"; exit 1; }
    mkdir -p "$tmp/outside"
    if ( archive="$tmp/outside"; remove --delete ) 2>/dev/null; then
        echo "selftest FAILED: deleted a folder outside GAMES_DIR"; exit 1
    fi
    [ -d "$tmp/outside" ] || { echo "selftest FAILED: the refusal removed it anyway"; exit 1; }
    # The Games directory itself is not a descendant of itself: deleting it would
    # take the whole library with it. The trailing /*/ in the guard is what
    # refuses it, so this is the cell that keeps that slash honest.
    if ( archive="$GAMES_DIR"; remove --delete ) 2>/dev/null; then
        echo "selftest FAILED: deleted the Games directory itself"; exit 1
    fi
    [ -d "$GAMES_DIR" ] || { echo "selftest FAILED: the Games-dir refusal deleted it anyway"; exit 1; }
    # A sibling that merely shares the prefix ("Games2") is outside too.
    mkdir -p "$tmp/Games2"
    if ( archive="$tmp/Games2"; remove --delete ) 2>/dev/null; then
        echo "selftest FAILED: deleted a sibling-prefix folder"; exit 1
    fi
    [ -d "$tmp/Games2" ] || { echo "selftest FAILED: the sibling refusal deleted it anyway"; exit 1; }

    # A folder a live task is still writing must not be removed from under it:
    # the state file names the dest and a pid that is still us (the parent
    # shell of this test). A dead pid frees the remove again — with created=yes
    # in the state, because only unpack()-made folders are removable at all.
    mkdir -p "$tmp/Games/Busy Game"
    printf 'state=running\nkind=unpack\ntitle=Busy Game\ndest=%s\ncreated=yes\npid=%s\n' \
        "$tmp/Games/Busy Game" "$$" > "$STATE_DIR/busy.state"
    if ( archive="$tmp/Games/Busy Game"; state_file="$STATE_DIR/busy.state"; remove --delete ) 2>/dev/null; then
        echo "selftest FAILED: removed a folder being unpacked"; exit 1
    fi
    [ -d "$tmp/Games/Busy Game" ] || { echo "selftest FAILED: the busy refusal removed it anyway"; exit 1; }
    printf 'state=running\nkind=unpack\ntitle=Busy Game\ndest=%s\ncreated=yes\npid=999999999\n' \
        "$tmp/Games/Busy Game" > "$STATE_DIR/busy.state"
    ( archive="$tmp/Games/Busy Game"; state_file="$STATE_DIR/busy.state"; remove --delete ) \
        || { echo "selftest FAILED: a dead pid still blocks the remove"; exit 1; }
    [ ! -e "$tmp/Games/Busy Game" ] || { echo "selftest FAILED: --delete left the freed folder"; exit 1; }

    # An installer's prefix is ours the same way: a strict child of the wine
    # dir is removable, the wine root itself is not.
    WINE_ROOT="$tmp/wine"
    mkdir -p "$WINE_ROOT/GameX-ab12/pfx"
    ( export GAMESHELF_WINE_DIR="$WINE_ROOT"; archive="$WINE_ROOT/GameX-ab12"; state_file="$STATE_DIR/none.state"; remove --delete ) \
        || { echo "selftest FAILED: a prefix child was refused"; exit 1; }
    [ ! -e "$WINE_ROOT/GameX-ab12" ] || { echo "selftest FAILED: prefix child survived --delete"; exit 1; }
    if ( export GAMESHELF_WINE_DIR="$WINE_ROOT"; archive="$WINE_ROOT"; remove --delete ) 2>/dev/null; then
        echo "selftest FAILED: deleted the wine root"; exit 1
    fi
    [ -d "$WINE_ROOT" ] || { echo "selftest FAILED: the wine-root refusal deleted it anyway"; exit 1; }

    # An archive whose entries point outside its folder is refused before
    # anything is written: no staging leftovers, the state says failed.
    python3 - "$tmp/Evil.zip" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("../evil.txt", "x")
    z.writestr("Good/game/Good.exe", "MZ")
PY
    before_evil=$(find "$tmp/Games" -name 'evil.txt' | wc -l)
    if unpack_into "$tmp/Evil.zip" "$tmp/evil-stage" 2>/dev/null; then
        echo "selftest FAILED: a traversal archive extracted"; exit 1
    fi
    after_evil=$(find "$tmp/Games" -name 'evil.txt' | wc -l)
    [ "$before_evil" = "$after_evil" ] || { echo "selftest FAILED: ../evil.txt escaped the staging folder"; exit 1; }
    [ ! -e "$tmp/evil-stage/Good" ] || { echo "selftest FAILED: a refused archive still unpacks its good entries"; exit 1; }

    # Candidate search: only the game, not the uninstaller or Windows' own exes —
    # and not the plumbing Proton puts in every prefix (measured: a fresh prefix
    # holds Program Files (x86)/Steam/steam.exe, and that was offered as the game).
    mkdir -p "$tmp/pfx/drive_c/Games/Shelf/game" "$tmp/pfx/drive_c/windows/system32" \
             "$tmp/pfx/drive_c/Program Files (x86)/Steam" "$tmp/pfx/drive_c/Program Files/Internet Explorer"
    : > "$tmp/pfx/drive_c/Games/Shelf/game/Shelf.exe"
    : > "$tmp/pfx/drive_c/Games/Shelf/unins000.exe"
    : > "$tmp/pfx/drive_c/windows/system32/edit.exe"
    : > "$tmp/pfx/drive_c/Program Files (x86)/Steam/steam.exe"
    : > "$tmp/pfx/drive_c/Program Files/Internet Explorer/iexplore.exe"
    found=$(find_games "$tmp/pfx")
    [ "$found" = "$tmp/pfx/drive_c/Games/Shelf/game/Shelf.exe" ] \
        || { echo "selftest FAILED: candidate search found '$found'"; exit 1; }

    # A prefix that already holds a game is adopted instead of installing it all
    # over again: the copy gets a stub game-wine.sh that only answers --prefix.
    mkdir -p "$tmp/adopt/drive_c/Games/Adopted/game" "$tmp/fake/bin" "$tmp/inst"
    : > "$tmp/adopt/drive_c/Games/Adopted/game/AdoptedGame.exe"
    : > "$tmp/inst/Setup.exe"
    cp "$(readlink -f "$0")" "$tmp/fake/bin/game-setup.sh"
    printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$FAKE_CALLS"\nfor a in "$@"; do [ "$a" = --prefix ] && echo "$FAKE_PREFIX"; done\nif [ "${2:-}" = --setup ] && [ -n "${FAKE_SETUP_FAIL:-}" ]; then echo "winetricks: prefix is busy" >&2; exit 1; fi\ncase "$*" in */DIR=*) [ -n "${FAKE_INSTALL_FAIL:-}" ] && exit 253 ;; esac\nexit 0\n' > "$tmp/fake/bin/game-wine.sh"
    chmod +x "$tmp/fake/bin/game-wine.sh"
    GAMESHELF_STATE_DIR="$tmp/state-adopt" GAMESHELF_QUIET=1 FAKE_PREFIX="$tmp/adopt" FAKE_CALLS="$tmp/calls" \
        sh "$tmp/fake/bin/game-setup.sh" install "$tmp/inst/Setup.exe"
    adopt_state=$(ls "$tmp/state-adopt"/*.state)
    grep -qx 'state=ready' "$adopt_state" || { echo "selftest FAILED: adopt did not end ready"; exit 1; }
    grep -q 'AdoptedGame.exe' "$adopt_state" || { echo "selftest FAILED: adopt lost the game"; exit 1; }

    # GAMESHELF_VERBS puts the runtime into the same prefix before the installer,
    # so the prefix is prepared with --setup in Proton mode.
    mkdir -p "$tmp/empty/drive_c/Games" "$tmp/inst2"
    : > "$tmp/inst2/Setup.exe"
    GAMESHELF_STATE_DIR="$tmp/state-verbs" GAMESHELF_QUIET=1 FAKE_PREFIX="$tmp/empty" FAKE_CALLS="$tmp/calls" \
        GAMESHELF_VERBS="dotnet48 vcrun2022" sh "$tmp/fake/bin/game-setup.sh" install "$tmp/inst2/Setup.exe" \
        || true   # no game in the prefix, so it ends failed on purpose
    grep -q -- '--proton --setup --in .* dotnet48 vcrun2022' "$tmp/calls" \
        || { echo "selftest FAILED: GAMESHELF_VERBS never reached --setup"; exit 1; }

    # The panel sends the verbs as argv, and a log that names the framework makes
    # the failure carry needs=dotnet48 — that is what the row's button reads.
    mkdir -p "$tmp/inst3" "$tmp/state-hint"; : > "$tmp/inst3/Setup.exe"
    : > "$tmp/calls3"
    GAMESHELF_STATE_DIR="$tmp/state-hint" GAMESHELF_QUIET=1 FAKE_PREFIX="$tmp/empty" FAKE_CALLS="$tmp/calls3" \
        sh "$tmp/fake/bin/game-setup.sh" install --verbs dotnet48 "$tmp/inst3/Setup.exe" || true
    grep -q -- '--proton --setup --in .* dotnet48$' "$tmp/calls3" \
        || { echo "selftest FAILED: install --verbs did not reach --setup"; exit 1; }
    h=$(printf '%s' "$(readlink -f "$tmp/inst3/Setup.exe")" | md5sum | cut -c1-16)
    printf 'Setup requires .NET Framework 4.8 or later\n' > "$tmp/state-hint/$h-install.log"
    GAMESHELF_STATE_DIR="$tmp/state-hint" GAMESHELF_QUIET=1 FAKE_PREFIX="$tmp/empty" FAKE_CALLS="$tmp/calls3" \
        sh "$tmp/fake/bin/game-setup.sh" install "$tmp/inst3/Setup.exe" || true
    grep -qx 'needs=dotnet48' "$tmp/state-hint/$h.state" \
        || { echo "selftest FAILED: a .NET log did not mark the state"; exit 1; }
    # A setup step that fails says why, instead of a generic line.
    GAMESHELF_STATE_DIR="$tmp/state-fail" GAMESHELF_QUIET=1 FAKE_PREFIX="$tmp/empty" FAKE_CALLS="$tmp/calls3" \
        FAKE_SETUP_FAIL=1 sh "$tmp/fake/bin/game-setup.sh" install --verbs dotnet48 "$tmp/inst3/Setup.exe" || true
    grep -q 'prefix is busy' "$tmp/state-fail"/*.state \
        || { echo "selftest FAILED: a failed setup step lost its reason"; exit 1; }

    # What a failed install says: the reason, not Inno's "Log closed." — and a
    # repack is never told to extract into the root of Z:.
    printf '2026-11-24 14:54:07.865   Creating directory: Z:\\Games\n2026-11-24 14:54:07.865   Fatal exception during installation process (Exception):\n                          Setup was unable to create the directory "Z:\\Games".\n2026-11-24 14:54:14.628   Log closed.\n' > "$tmp/fitgirl.log"
    said=$(log_tail "$tmp/fitgirl.log")
    case "$said" in
        *"unable to create"*) ;;
        *) echo "selftest FAILED: log_tail said '$said'"; exit 1 ;;
    esac
    grep -q -- '/DIR=C:\\Games' "$tmp/calls3" \
        || { echo "selftest FAILED: the installer got no /DIR inside the prefix"; exit 1; }
    # A log that says "succeeded" while the installer exits 253 must not become
    # the row's message: the exit code is the honest part.
    printf '2026-11-24 14:59:29.977   Installation process succeeded.\n' > "$tmp/lies.log"
    h2=$(printf '%s' "$(readlink -f "$tmp/inst3/Setup.exe")" | md5sum | cut -c1-16)
    cp "$tmp/lies.log" "$tmp/state-lies/$h2-install.log" 2>/dev/null || { mkdir -p "$tmp/state-lies"; cp "$tmp/lies.log" "$tmp/state-lies/$h2-install.log"; }
    GAMESHELF_STATE_DIR="$tmp/state-lies" GAMESHELF_QUIET=1 FAKE_PREFIX="$tmp/empty" FAKE_CALLS="$tmp/calls3" \
        FAKE_INSTALL_FAIL=1 sh "$tmp/fake/bin/game-setup.sh" install "$tmp/inst3/Setup.exe" || true
    grep -q 'installer exited 253' "$tmp/state-lies/$h2.state" \
        || { echo "selftest FAILED: a lying log became the reason"; exit 1; }
    echo "selftest ok: unpack, state, trash, candidates, adopt, verbs, 2 reasons, /DIR, exit-code, game-folder, refuse-outside"
}

mode=${1:-}
case "$mode" in
    unpack|install|remove|--selftest) ;;
    *) sed -n '2,9p' "$0" >&2; exit 2 ;;
esac
[ "$mode" = --selftest ] && { selftest; exit 0; }

# install may name the runtime the prefix needs, as argv so the panel can send
# it: install --verbs dotnet48 <installer>.
if [ "$mode" = install ] && [ "${2:-}" = --verbs ]; then
    GAMESHELF_VERBS="${3:-}"
    set -- "$mode" "${4:-}"     # mode stays at $1, the installer at $2
fi
export GAMESHELF_VERBS="${GAMESHELF_VERBS:-}"

archive=$(readlink -f "${2:-.}" 2>/dev/null) || archive=
[ -e "$archive" ] || { echo "game-setup.sh: no such file: ${2:-}" >&2; exit 1; }
task=$archive
state_file="$STATE_DIR/$(printf '%s' "$task" | md5sum | cut -c1-16).state"

case "$mode" in
    unpack)  unpack ;;
    install) install ;;
    remove)  remove "${3:-}" ;;
esac
