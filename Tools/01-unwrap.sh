#!/usr/bin/env bash
# Unwrap the dump's SELF containers into plain ELFs for the relinker.
# PS5 game SELF segments are signed but not encrypted, so no keys are needed.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DUMP="${WOLVERINE_DUMP:-/run/media/eirik/1300gb/wolverine/UP9000-PPSA03671_00-MARVELSWOLVERINE-files}"
W="$ROOT/work/elf"
U="$ROOT/AnyPS5/tools/unwrap_self.py"

mkdir -p "$W/sce_module" "$W/fakelib"
python3 "$U" "$DUMP/eboot.bin" "$W/eboot.elf"
python3 "$U" "$DUMP/sce_module/libc.prx" "$W/sce_module/libc.prx"
python3 "$U" "$DUMP/libcohtml.Prospero.prx" "$W/libcohtml.Prospero.prx"
python3 "$U" "$DUMP/libRenoirCore.PS5.prx" "$W/libRenoirCore.PS5.prx"
for f in "$DUMP/fakelib/"*.sprx; do
    python3 "$U" "$f" "$W/fakelib/$(basename "$f")"
done
echo "Unwrapped ELFs in $W"
