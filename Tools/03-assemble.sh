#!/usr/bin/env bash
# Assemble the runtime layout in game/:
#   wolverine.elf + libs/ (AnyPS5 system libraries) + app0/ (game resources).
# Game resources are symlinked to the dump; the dump is only read.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DUMP="${WOLVERINE_DUMP:-/run/media/eirik/1300gb/wolverine/UP9000-PPSA03671_00-MARVELSWOLVERINE-files}"
G="$ROOT/game"
LIBS="$ROOT/AnyPS5/build/core/libs/libs"

[ -f "$G/wolverine.elf" ] || { echo "run 02-relink.sh first" >&2; exit 1; }
[ -d "$LIBS" ] || { echo "build AnyPS5 first (Tools/build-anyps5.sh); missing $LIBS" >&2; exit 1; }

mkdir -p "$G/libs" "$G/app0"
cp -f "$LIBS"/*.prx "$G/libs/"
[ -f "$LIBS/libmimalloc.so" ] && cp -f "$LIBS/libmimalloc.so" "$G/libs/" || true

# Original eboot.bin must exist under app0/ (titles test /app0/eboot.bin).
ln -sfn "$DUMP/eboot.bin" "$G/app0/eboot.bin"
for entry in sce_sys d toc dag known_islands.dat commandline.txt pkg_settings.set playgo-languages; do
    ln -sfn "$DUMP/$entry" "$G/app0/$entry"
done
# Original middleware names beside the converted .guest.prx files.
ln -sfn "$DUMP/libcohtml.Prospero.prx" "$G/app0/libcohtml.Prospero.prx"
ln -sfn "$DUMP/libRenoirCore.PS5.prx" "$G/app0/libRenoirCore.PS5.prx"
mkdir -p "$G/app0/fakelib"
for f in "$DUMP/fakelib/"*.sprx; do
    ln -sfn "$f" "$G/app0/fakelib/$(basename "$f")"
done

# System font substitutes (SST -> Noto), one directory as AnyPS5 requires.
F="$G/anyps5-fonts"
mkdir -p "$F"
for n in Light Regular Medium Bold LightItalic Italic MediumItalic BoldItalic; do
    [ -f "/usr/share/fonts/truetype/noto/NotoSans-$n.ttf" ] && \
        ln -sfn "/usr/share/fonts/truetype/noto/NotoSans-$n.ttf" "$F/NotoSans-$n.ttf"
done
for n in Light Regular Medium Bold; do
    [ -f "/usr/share/fonts/truetype/noto/NotoSansMono-$n.ttf" ] && \
        ln -sfn "/usr/share/fonts/truetype/noto/NotoSansMono-$n.ttf" "$F/NotoSansMono-$n.ttf"
    [ -f "/usr/share/fonts/opentype/noto/NotoSansCJK-$n.ttc" ] && \
        ln -sfn "/usr/share/fonts/opentype/noto/NotoSansCJK-$n.ttc" "$F/NotoSansCJK-$n.ttc"
    for script in Thai Arabic; do
        [ -f "/usr/share/fonts/truetype/noto/NotoSans$script-$n.ttf" ] && \
            ln -sfn "/usr/share/fonts/truetype/noto/NotoSans$script-$n.ttf" "$F/NotoSans$script-$n.ttf"
    done
done
echo "Runtime layout ready in $G"
