#!/usr/bin/env bash
# install.sh --selftest: the ownership guard, in a sandbox HOME.
#
# install.sh copies into ~/.config/omarchy/plugins/<id>. Before it does, it must
# verify an existing destination is GameShelf's own (manifest id match) and
# refuse otherwise. These cells pin that: a foreign destination is left
# untouched, a matching one installs, a bare empty folder installs.
#
# The runtime/network tail (wine, Proton, unrar/7z, validate, enable) is
# stubbed: `omarchy` and `steamcmd` are fake commands on a private PATH, so
# nothing touches the real box. `install`, `chmod`, `mkdir`, `ls`, `python3`
# are the real ones.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail() { echo "selftest FAILED: $1"; exit 1; }

mkdir -p "$TMP/bin"
cat > "$TMP/bin/omarchy" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "plugin validate"*) exit 0 ;;
  "plugin enable"*) exit 0 ;;
  "plugin list --json") echo '[{"id":"io.github.alexwest1981.gameshelf","enabled":true}]'; exit 0 ;;
  "pkg add"*) exit 0 ;;
  "pkg aur add"*) exit 0 ;;
  *) echo "stub omarchy: unhandled: $*" >&2; exit 0 ;;
esac
STUB
cat > "$TMP/bin/steamcmd" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$TMP/bin/omarchy" "$TMP/bin/steamcmd"

run_install() {  # run_install <home>
  HOME="$1" PATH="$TMP/bin:$PATH" bash "$ROOT/install.sh" --no-enable >/dev/null 2>&1
}
DEST_REL=".config/omarchy/plugins/io.github.alexwest1981.gameshelf"

# 1. Foreign destination: another plugin's folder must be left alone.
H1="$TMP/h1"; mkdir -p "$H1/$DEST_REL"
printf '{"id":"someone.else","name":"Other"}\n' > "$H1/$DEST_REL/manifest.json"
: > "$H1/$DEST_REL/Panel.qml"
before=$(cat "$H1/$DEST_REL/manifest.json")
if run_install "$H1"; then fail "installed over a foreign destination"; fi
[ "$(cat "$H1/$DEST_REL/manifest.json")" = "$before" ] || fail "foreign manifest was overwritten"
[ -f "$H1/$DEST_REL/Panel.qml" ] && [ ! -s "$H1/$DEST_REL/Panel.qml" ] || fail "foreign files were touched"

# 2. Matching destination: our own manifest installs over it.
H2="$TMP/h2"; mkdir -p "$H2/$DEST_REL"
printf '{"id":"io.github.alexwest1981.gameshelf"}\n' > "$H2/$DEST_REL/manifest.json"
run_install "$H2" || fail "refused a destination that is ours"
cmp -s "$ROOT/Panel.qml" "$H2/$DEST_REL/Panel.qml" || fail "Panel.qml not installed"

# 3. Fresh destination: an empty folder (or none at all) installs.
H3="$TMP/h3"; mkdir -p "$H3/$DEST_REL"
run_install "$H3" || fail "refused an empty destination folder"
[ -f "$H3/$DEST_REL/manifest.json" ] || fail "fresh install left no manifest"
H4="$TMP/h4"; mkdir -p "$H4"
run_install "$H4" || fail "refused a brand-new destination"
[ -f "$H4/$DEST_REL/manifest.json" ] || fail "brand-new install left no manifest"

# 4. Non-empty folder with no manifest: not ours, refuse.
H5="$TMP/h5"; mkdir -p "$H5/$DEST_REL"
: > "$H5/$DEST_REL/stray.txt"
if run_install "$H5"; then fail "installed into a non-empty folder with no manifest"; fi
[ -f "$H5/$DEST_REL/stray.txt" ] || fail "stray folder was removed"

# 5. --dry-run: says what would happen, writes nothing. A fresh destination
#    stays unmade, an existing one unmodified; the foreign refusal still fires.
H6="$TMP/h6"; mkdir -p "$H6"
HOME="$H6" PATH="$TMP/bin:$PATH" bash "$ROOT/install.sh" --dry-run >"$TMP/dry.out" 2>&1 \
  || fail "--dry-run refused a fresh destination"
grep -q "would copy manifest.json" "$TMP/dry.out" || fail "--dry-run did not name the files"
grep -q "destination is fresh" "$TMP/dry.out" || fail "--dry-run did not judge the destination"
[ ! -e "$H6/$DEST_REL" ] || fail "--dry-run created the destination folder"
H7="$TMP/h7"; mkdir -p "$H7/$DEST_REL"
printf '{"id":"someone.else"}\n' > "$H7/$DEST_REL/manifest.json"
if HOME="$H7" PATH="$TMP/bin:$PATH" bash "$ROOT/install.sh" --dry-run >"$TMP/dry7.out" 2>&1; then
  fail "--dry-run accepted a foreign destination"
fi
grep -q "REFUSED" "$TMP/dry7.out" || fail "--dry-run foreign refusal was not said"

# 6. --check: a matching destination passes, a drifted one is named, exit 1.
cp "$H2/$DEST_REL/Panel.qml" "$TMP/panel-before"
HOME="$H2" PATH="$TMP/bin:$PATH" bash "$ROOT/install.sh" --check >/dev/null 2>&1 \
  || fail "--check refused a matching destination"
echo "drift" >> "$H2/$DEST_REL/Panel.qml"
if HOME="$H2" PATH="$TMP/bin:$PATH" bash "$ROOT/install.sh" --check >"$TMP/check.out" 2>&1; then
  fail "--check accepted a drifted destination"
fi
grep -q "differs: Panel.qml" "$TMP/check.out" || fail "--check did not name the drifted file"
cp "$TMP/panel-before" "$H2/$DEST_REL/Panel.qml"

echo "selftest ok: foreign refused untouched, ours installs, empty/fresh installs, manifestless refused, --dry-run writes nothing, --check names drift"
