#!/bin/sh
# Upgrade ecobox's bundled ReLoq C to a newer upstream version.
#
#   reloq/update.sh              # latest upstream main
#   reloq/update.sh v2.5.0       # a tag, branch or commit
#   reloq/update.sh --check      # only show whether upstream has moved on
#
# What it does, in order — and it never leaves a broken engine in place:
#   1. fetches https://github.com/hozosch/Reloq-C and checks out the target
#      (in $RELOQ_SRC, ../../Reloq-C, or reloq/build/Reloq-C — same as build.sh)
#   2. keeps the current binary as bin/reloq_synth.prev
#   3. rebuilds bin/reloq_synth with build.sh
#   4. smoke-tests it: voice list, every language, every settings flag, the
#      dictionaries. Any failure restores the previous binary and exits 1.
#   5. refreshes dictionaries/community from upstream data/community
#   6. re-pins the commit in build.sh (so build.sh on another machine builds
#      exactly this version)
#   7. prints what changed in the engine's public settings header, so new
#      settings can be exposed in ecobox (see reloq/README.md, "New settings").
#
# The app needs no restart: each synthesis spawns the binary afresh, and the
# audio-cache key includes the binary's mtime, so old audio is re-made on demand.
# Afterwards: chown -R ecobox:ecobox reloq, and commit reloq/ (binary included).
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=https://github.com/hozosch/Reloq-C
TARGET=origin/main
CHECK_ONLY=0
case "${1:-}" in
	--check) CHECK_ONLY=1 ;;
	-h|--help) sed -n '2,25p' "$0"; exit 0 ;;
	"") ;;
	*) TARGET=$1 ;;
esac

PINNED=$(sed -n 's/^REF=\${RELOQ_REF:-\([0-9a-f]*\)}$/\1/p' "$HERE/build.sh")

if [ -z "${RELOQ_SRC:-}" ]; then
	if [ -f "$HERE/../../Reloq-C/include/reloq_eci.h" ]; then
		RELOQ_SRC=$(cd "$HERE/../../Reloq-C" && pwd)
	else
		RELOQ_SRC="$HERE/build/Reloq-C"
		[ -d "$RELOQ_SRC/.git" ] || git clone "$REPO" "$RELOQ_SRC"
	fi
fi
git -C "$RELOQ_SRC" fetch --tags --quiet origin
case "$TARGET" in
	origin/*|[0-9a-f]*) NEW=$(git -C "$RELOQ_SRC" rev-parse "$TARGET^{commit}") ;;
	*) NEW=$(git -C "$RELOQ_SRC" rev-parse "origin/$TARGET^{commit}" 2>/dev/null \
		|| git -C "$RELOQ_SRC" rev-parse "$TARGET^{commit}") ;;
esac

echo "pinned:   $PINNED $(git -C "$RELOQ_SRC" log -1 --format='(%cs) %s' "$PINNED" 2>/dev/null || true)"
echo "target:   $NEW $(git -C "$RELOQ_SRC" log -1 --format='(%cs) %s' "$NEW")"
if [ "$NEW" = "$PINNED" ]; then
	echo "Already up to date."
	exit 0
fi
echo "Upstream changes since the pinned version:"
git -C "$RELOQ_SRC" log --oneline "$PINNED..$NEW" 2>/dev/null | head -40 || true
[ "$CHECK_ONLY" = 1 ] && exit 0

if [ -n "$(git -C "$RELOQ_SRC" status --porcelain --untracked-files=no)" ]; then
	echo "error: $RELOQ_SRC has local changes; commit or stash them first" >&2
	exit 1
fi
git -C "$RELOQ_SRC" checkout --quiet "$NEW"

BIN="$HERE/bin/reloq_synth"
[ -f "$BIN.exe" ] && BIN="$BIN.exe"
[ -f "$BIN" ] && cp -p "$BIN" "$BIN.prev"

restore() {
	echo "error: $1 — restoring the previous engine" >&2
	[ -f "$BIN.prev" ] && mv -f "$BIN.prev" "$BIN"
	git -C "$RELOQ_SRC" checkout --quiet "$PINNED" 2>/dev/null || true
	exit 1
}

RELOQ_SRC="$RELOQ_SRC" RELOQ_REF="$NEW" sh "$HERE/build.sh" || restore "build failed"

# --- smoke test -------------------------------------------------------------
echo "smoke test…"
COUNT=$("$BIN" --list | grep -o '"id"' | wc -l)
[ "$COUNT" -ge 120 ] || restore "voice list has only $COUNT voices (expected 120)"
WAV=$(mktemp)
trap 'rm -f "$WAV"' EXIT
for v in Reed-en-US Shelly-en-GB Reed-es-ES Reed-es-MX Reed-fr-FR Reed-fr-CA Reed-de-DE \
	Reed-it-IT Reed-zh-CN Reed-pt-BR Reed-ja-JP Reed-fi-FI Reed-ko-KR Reed-el-GR Reed-an-ES; do
	printf 'Hello 123. 你好. こんにちは. 안녕. Γεια.' | "$BIN" --voice-id "$v" >"$WAV" \
		|| restore "synthesis failed for $v"
	[ "$(wc -c <"$WAV")" -gt 1000 ] || restore "no audio for $v"
done
printf 'Dr. Smith read 42 books, isnt it? myCamelCase.' | "$BIN" --voice-id Reed-en-US \
	--gender 1 --head-size 40 --pitch 70 --inflection 50 --roughness 10 --breathiness 20 \
	--volume 90 --speed 80 --acoustic-clock 1 --pause-mode 2 --abbreviations 1 \
	--phrase-prediction 1 --word-segmentation 1 --camel-case 1 --camel-ignore-dictionary 1 \
	--process-tags 1 --original-questions 1 --pitch-declination 50 --pitch-smoothing 1 \
	--pitch-glide-ms 100 --mellow 1 --sample-rate 22050 --eq-low 16 --eq-mid 12 --eq-high 8 \
	--german-glide-opening 80 --german-glide-backness 40 --german-glide-softness 40 \
	--eq-filter 0,1,3000,18,100 --pitch-hz 120 \
	--dictionary-dir "$RELOQ_SRC/data/community" >"$WAV" 2>"$WAV.err" \
	|| { cat "$WAV.err" >&2; restore "an ecobox setting is no longer accepted"; }
if [ -s "$WAV.err" ]; then cat "$WAV.err" >&2; rm -f "$WAV.err"; restore "engine warned about the settings/dictionaries"; fi
rm -f "$WAV.err"
echo "smoke test ok"

# --- dictionaries -----------------------------------------------------------
if [ -d "$RELOQ_SRC/data/community" ]; then
	rm -rf "$HERE/dictionaries/community"
	mkdir -p "$HERE/dictionaries/community"
	cp "$RELOQ_SRC"/data/community/* "$HERE/dictionaries/community/"
	echo "community dictionaries refreshed"
fi

# --- pin ----------------------------------------------------------------------
sed -i.bak "s/^REF=\${RELOQ_REF:-[0-9a-f]*}$/REF=\${RELOQ_REF:-$NEW}/" "$HERE/build.sh"
rm -f "$HERE/build.sh.bak"
rm -f "$BIN.prev"

echo
echo "Settings header changes (expose new parameters in ecobox if any appear):"
git -C "$RELOQ_SRC" diff --stat "$PINNED" "$NEW" -- include/reloq_eci.h speechd/reloq.conf || true
git -C "$RELOQ_SRC" diff "$PINNED" "$NEW" -- include/reloq_eci.h | grep '^[+-] *RELOQ_ECI_' || echo "  (no parameter changes)"
echo
echo "Updated ReLoq C to $NEW."
echo "Next: chown -R ecobox:ecobox $HERE   and commit reloq/."
