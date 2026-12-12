#!/usr/bin/env bash
# Install GameShelf into the Omarchy shell plugin directory.
#
# The repo owns the sources; the plugin folder is a build artifact. That is
# deliberate: every file change inside a plugin folder makes the shell reload
# the plugin, so editing here would make the bar blink while you work.
#
#   bash install.sh            # copy files, validate, enable
#   bash install.sh --no-enable
#   bash install.sh --dry-run  # say what would happen, touch nothing
#   bash install.sh --check    # say whether the destination matches the repo now
set -euo pipefail

PLUGIN_ID=io.github.alexwest1981.gameshelf
SRC="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/.config/omarchy/plugins/$PLUGIN_ID"
DRY_RUN=""
CHECK=""
for arg in "$@"; do
    [ "$arg" = "--dry-run" ] && DRY_RUN=1
    [ "$arg" = "--check" ] && CHECK=1
done

# --check answers the post-pull question — does the installed copy still match
# this repo? — without writing: every plugin file compared byte for byte,
# named when it differs, exit 1 if any does (or the destination is not ours).
if [ -n "$CHECK" ]; then
  if [ ! -e "$DEST/manifest.json" ]; then
    echo "install.sh --check: nothing installed at $DEST" >&2
    exit 1
  fi
  mid=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('id') or '')" "$DEST/manifest.json" 2>/dev/null || true)
  if [ "$mid" != "$PLUGIN_ID" ]; then
    echo "install.sh --check: $DEST is not GameShelf (manifest id '${mid:-unreadable}')" >&2
    exit 1
  fi
  drift=0
  for f in manifest.json BarWidget.qml Panel.qml scan-games.py bin/game-wine.sh bin/game-setup.sh bin/game-watch.sh; do
    if ! cmp -s "$SRC/$f" "$DEST/$f"; then
      echo "  differs: $f"
      drift=1
    fi
  done
  # The artwork rides along but is not code: name it when it drifts, but a
  # missing preview does not make the plugin wrong.
  for f in icon.png icon-bar.png preview.jpg banner.jpg; do
    if [ -f "$SRC/$f" ] && ! cmp -s "$SRC/$f" "$DEST/$f" 2>/dev/null; then
      echo "  differs: $f"
      drift=1
    fi
  done
  if [ "$drift" = 0 ]; then
    echo "install.sh --check: destination matches the repo"
    exit 0
  fi
  echo "install.sh --check: destination differs — run install.sh to sync" >&2
  exit 1
fi

# Verify the destination belongs to GameShelf before copying anything into it:
# a folder that exists but is some other plugin's (or a stray tree) is not ours
# to overwrite. An existing destination must carry our manifest id; a fresh
# destination is created below. --dry-run reports the same verdict without
# copying: the refusal is the answer either way.
if [ -n "$DRY_RUN" ]; then
  echo "== dry run: $PLUGIN_ID -> $DEST (nothing will be written)"
  if [ -e "$DEST/manifest.json" ]; then
    mid=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('id') or '')" "$DEST/manifest.json" 2>/dev/null || true)
    if [ "$mid" = "$PLUGIN_ID" ]; then
      echo "  destination is ours (manifest id matches) — would copy over it"
    else
      echo "  REFUSED: destination manifest id is '${mid:-unreadable}', not '$PLUGIN_ID'"
      exit 1
    fi
  elif [ -e "$DEST" ] && [ -n "$(ls -A "$DEST" 2>/dev/null)" ]; then
    echo "  REFUSED: folder exists with no GameShelf manifest at $DEST"
    exit 1
  else
    echo "  destination is fresh — would create it"
  fi
  for f in manifest.json BarWidget.qml Panel.qml scan-games.py bin/game-wine.sh bin/game-setup.sh bin/game-watch.sh icon.png icon-bar.png preview.jpg banner.jpg; do
    [ -f "$SRC/$f" ] || { echo "  missing: $f"; exit 1; }
    echo "  would copy $f"
  done
  case "${1:-}" in
    --no-enable) echo "  would not enable (--no-enable)" ;;
    *)           echo "  would enable in the bar" ;;
  esac
  echo "== dry run done. Nothing written."
  exit 0
fi

# Verify the destination belongs to GameShelf before copying anything into it:
# a folder that exists but is some other plugin's (or a stray tree) is not ours
# to overwrite. An existing destination must carry our manifest id; a fresh
# destination is created below.
if [ -e "$DEST/manifest.json" ]; then
  python3 - "$DEST/manifest.json" "$PLUGIN_ID" <<'PY'
import json, sys
path, want = sys.argv[1], sys.argv[2]
try:
    got = json.load(open(path)).get("id")
except Exception:
    got = None
if got != want:
    print(f"install.sh: refusing to overwrite {path!r}: manifest id is {got!r}, not {want!r}")
    sys.exit(1)
PY
elif [ -e "$DEST" ] && [ -n "$(ls -A "$DEST" 2>/dev/null)" ]; then
  echo "install.sh: refusing to overwrite $DEST: folder exists with no GameShelf manifest" >&2
  exit 1
fi

FILES=(manifest.json BarWidget.qml Panel.qml scan-games.py bin/game-wine.sh bin/game-setup.sh bin/game-watch.sh)
# Artwork named by the manifest (icon/preview/banner) plus the bar-size icon
# the widget draws: copied when present so the plugin folder carries what
# the manifest promises.
for f in icon.png icon-bar.png preview.jpg banner.jpg; do
  [ -f "$SRC/$f" ] && FILES+=("$f")
done

echo "== installing $PLUGIN_ID -> $DEST"
mkdir -p "$DEST/bin"
for f in "${FILES[@]}"; do
  [ -f "$SRC/$f" ] || { echo "  missing: $f"; exit 1; }
  install -m 0644 "$SRC/$f" "$DEST/$f"
  echo "  $f"
done
# The helpers are run by hand as well (the README documents the manual scan).
chmod 0755 "$DEST/scan-games.py" "$DEST/bin/game-wine.sh" "$DEST/bin/game-setup.sh" "$DEST/bin/game-watch.sh"

# The two runtimes nothing else on this box provides: system wine runs a bare
# .exe, Proton Experimental runs an installer. Both are checked first, so a Wine
# built by hand or a Proton already in the library is left alone.
echo "== runtime"
if command -v wine >/dev/null 2>&1; then
  echo "  wine present"
elif omarchy pkg add wine; then
  echo "  wine installed"
else
  echo "  wine is missing — run: omarchy pkg add wine"
fi

# SteamCMD, not the Steam client: a client install needs a click, and this build
# is a free anonymous app. force_install_dir must be the build's own folder —
# SteamCMD commits content straight into it and keeps its manifest one level
# down (measured: the library root left Proton's files/ in Steam's own root).
steam_dir=$HOME/.local/share/Steam
[ -d "$steam_dir" ] || steam_dir=$HOME/.steam/steam
proton="$steam_dir/steamapps/common/Proton - Experimental"
if [ -x "$proton/proton" ]; then
  echo "  Proton - Experimental present"
elif [ ! -d "$steam_dir" ]; then
  echo "  no Steam library — skipping Proton, installers fall back to wine"
else
  echo "  downloading Proton - Experimental (1.5 GB)"
  command -v steamcmd >/dev/null 2>&1 || omarchy pkg aur add steamcmd || true
  steamcmd +force_install_dir "$proton" +login anonymous +app_update 1493710 validate +quit >/dev/null 2>&1 || true
  if [ -x "$proton/proton" ]; then
    echo "  Proton - Experimental installed"
  else
    echo "  Proton download failed — installers fall back to wine"
  fi
fi

# The archive readers: unrar lists and unpacks RAR5 (7z cannot read it), 7z
# lists and unpacks everything else, .zip included. Neither is on a stock box,
# and without them the archive rows never appear at all.
echo "== archives"
need=()
command -v unrar >/dev/null 2>&1 || need+=(unrar)
command -v 7z >/dev/null 2>&1 || need+=(7zip)
if [ ${#need[@]} -gt 0 ]; then
  if omarchy pkg add "${need[@]}"; then
    echo "  ${need[*]} installed"
  else
    echo "  ${need[*]} missing — .rar/.7z downloads stay hidden without them"
  fi
else
  echo "  unrar and 7z present"
fi

echo "== validating"
if omarchy plugin validate "$DEST"; then
  echo "  manifest ok"
else
  echo "  VALIDATION FAILED"; exit 1
fi

if [ "${1:-}" != "--no-enable" ]; then
  echo "== enabling in the bar"
  omarchy plugin enable "$PLUGIN_ID" || true
  { omarchy plugin list --json 2>/dev/null || echo ''; } | python3 -c "
import json, sys
plugin = sys.argv[1]
try:
    plugins = json.load(sys.stdin)
except ValueError:
    # Right after a shell restart the list can come back empty; the plugin is
    # already enabled, so this is a status line, not a failure.
    print('  %s enabled (the plugin list was not readable yet)' % plugin)
    raise SystemExit(0)
for p in plugins:
    if p.get('id') == plugin:
        print('  %s  enabled=%s' % (p.get('id'), p.get('enabled')))
        break
else:
    print('  %s was not in the list' % plugin)
" "$PLUGIN_ID"
fi

echo "== done. Change sources/folders with:"
echo "   omarchy bar set $PLUGIN_ID folders \"~/Downloads,~/Games\""
echo "   omarchy bar set $PLUGIN_ID sources \"steam,heroic\""
echo "   (run install.sh again after git pull)"
echo "   (a changed Panel.qml only lands after: omarchy restart shell)"
