#!/usr/bin/env bash
# Relink the game's x86-64 code into a native Linux ELF.
# --to-intel: rewrite AMD-only instructions (PS5 Zen 2 -> Intel host).
# --module-dir .: root-level middleware (libcohtml, libRenoirCore).
# fakelib/ is deliberately NOT converted: its Agc/AgcDriver/Psml stubs are
# devkit shims that open /dev/gc, and AnyPS5's host libSceAgc/libSceAgcDriver/
# libScePsml export every NID the title imports from them.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REL="$ROOT/AnyPS5/build-relinker/core/relinker/relinker"
mkdir -p "$ROOT/game" "$ROOT/Logs"
"$REL" --to-intel --module-dir . --registry \
    "$ROOT/work/elf/eboot.elf" "$ROOT/game/wolverine.elf" \
    2>&1 | tee "$ROOT/Logs/relink.log"
