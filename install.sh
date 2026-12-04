#!/usr/bin/env bash
# Install GameShelf into the Omarchy shell plugin directory.
#
# The repo owns the sources; the plugin folder is a build artifact. That is
# deliberate: every file change inside a plugin folder makes the shell reload
# the plugin, so editing here would make the bar blink while you work.
#
#   bash install.sh            # copy files, validate, enable
#   bash install.sh --no-enable
set -euo pipefail

PLUGIN_ID=io.github.alexwest1981.gameshelf
SRC="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/.config/omarchy/plugins/$PLUGIN_ID"

FILES=(manifest.json BarWidget.qml Panel.qml scan-games.py bin/game-wine.sh bin/game-setup.sh bin/game-watch.sh)

echo "== installing $PLUGIN_ID -> $DEST"
mkdir -p "$DEST/bin"
for f in "${FILES[@]}"; do
  [ -f "$SRC/$f" ] || { echo "  missing: $f"; exit 1; }
  install -m 0644 "$SRC/$f" "$DEST/$f"
  echo "  $f"
done
# The helpers are run by hand as well (the README documents the manual scan).
chmod 0755 "$DEST/scan-games.py" "$DEST/bin/game-wine.sh" "$DEST/bin/game-setup.sh" "$DEST/bin/game-watch.sh"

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
