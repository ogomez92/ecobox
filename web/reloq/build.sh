#!/bin/sh
# Build reloq/bin/reloq_synth (the ReLoq C engine + ecobox's one-shot CLI,
# linked statically into one file) for this machine.
#
#   reloq/build.sh                 # uses $RELOQ_SRC, ../../Reloq-C, or clones
#   RELOQ_SRC=/path/to/Reloq-C reloq/build.sh
#
# Needs: a C11 compiler, GNU make, git (only when it has to clone). The engine
# build takes a few minutes and ~3 GB of RAM at -j8. The result has no runtime
# dependencies at all on Linux (static), so the committed x86-64 binary runs on
# any x86-64 Linux; on another arch (arm64, …) just run this script.
# On Windows, run it from an MSYS2 MinGW64 shell; it produces reloq_synth.exe.
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=https://github.com/hozosch/Reloq-C
# The ReLoq C commit the committed binary was built from (2.4.1 + main).
REF=${RELOQ_REF:-23eb9929bd2beb1d4850331714913ce92820ea41}

if [ -z "${RELOQ_SRC:-}" ]; then
	if [ -f "$HERE/../../Reloq-C/include/reloq_eci.h" ]; then
		RELOQ_SRC=$(cd "$HERE/../../Reloq-C" && pwd)
	else
		RELOQ_SRC="$HERE/build/Reloq-C"
		if [ ! -d "$RELOQ_SRC/.git" ]; then
			git clone "$REPO" "$RELOQ_SRC"
		fi
		git -C "$RELOQ_SRC" fetch --quiet origin || true
		git -C "$RELOQ_SRC" checkout --quiet "$REF"
	fi
fi
echo "ReLoq C source: $RELOQ_SRC ($(git -C "$RELOQ_SRC" rev-parse --short HEAD 2>/dev/null || echo '?'))"

CC=${CC:-cc}
JOBS=${JOBS:-$(nproc 2>/dev/null || echo 4)}

# The engine's own Makefile builds the object files and the rules archive as
# prerequisites of its shared library; we link those same objects ourselves.
make -C "$RELOQ_SRC/eci" -j"$JOBS" CC="$CC" libreloq_eci.so

OUT="$HERE/bin/reloq_synth"
STATIC=-static
case "$(uname -s)" in
	MINGW*|MSYS*|CYGWIN*) OUT="$OUT.exe" ;;
	Darwin) STATIC= ;;  # macOS has no static libc
esac

mkdir -p "$HERE/bin"
OBJ=$(mktemp -d)
trap 'rm -rf "$OBJ"' EXIT
"$CC" -O2 -std=c11 -Wall -Wextra -Werror -pedantic -I"$RELOQ_SRC/include" \
	-c "$HERE/src/reloq_synth.c" -o "$OBJ/reloq_synth.o"
"$CC" -O3 -flto="$JOBS" -fno-strict-aliasing -ffp-contract=off $STATIC \
	"$OBJ/reloq_synth.o" "$RELOQ_SRC"/eci/build/posix/*.o \
	"$RELOQ_SRC/vendor/openevv61/build/release/libreloq61.a" \
	-pthread -Wl,--gc-sections -lm -s -o "$OUT" 2>"$OBJ/link.log" || {
	cat "$OBJ/link.log" >&2
	exit 1
}

echo "built $OUT"
"$OUT" --list >/dev/null && echo "voice list ok"
printf 'ReLoq C is ready.' | "$OUT" >/dev/null && echo "synthesis ok"
