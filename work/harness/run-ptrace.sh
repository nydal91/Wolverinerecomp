#!/usr/bin/env bash
# Launch the native port. Logs go to Logs/run-<timestamp>.log.
# Env overrides: APS5_OUTPUT_RESOLUTION, ANYPS5_FULLSCREEN, ANYPS5_GPU,
# ANYPS5_FPS_LIMIT, APS5_PAD_INPUT_FILE, WOLVERINE_ARGS (game command line).
set -euo pipefail
ROOT=/run/media/eirik/1300gb/recomps/wolverine
G="$ROOT/game"
STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="$ROOT/Logs/run-$STAMP.log"
mkdir -p "$ROOT/Logs"

export APS5_OUTPUT_RESOLUTION="${APS5_OUTPUT_RESOLUTION:-1920x1080}"
export APS5_GAME_MODE="${APS5_GAME_MODE:-auto}"
export ANYPS5_PRESENT_MODE="${ANYPS5_PRESENT_MODE:-fifo}"
# Import budget must leave GTT headroom: host imports pin guest pages into the
# ~8.2 GiB GTT heap, and the write-back readback staging needs a cached GTT type.
# At 6000 GTT runs ~96% full, BufferMemoryType falls back to the non-cached VRAM
# aperture, and the 248 MiB descriptor write-back diffs at ~10 MiB/s (frame ~490
# stall). 5000 leaves ~1.5 GiB headroom so the staging is cached and write-back is
# fast. The engine default (~4126 on 16 GB) reserves even more; don't raise this
# past ~5000 on a 16 GB / 8 GiB-GTT box.
# 2026-11-24: 4250 since hot buffers get priority (APS5_IMPORT_ROTATE / APS5_HOST_IMPORT_HOT_MIB in the driver);
# 4500-5000 filled GTT and host RAM in gameplay ("Not enough memory for command submission", device lost).
export APS5_HOST_IMPORT_MIB="${APS5_HOST_IMPORT_MIB:-4250}"
# Past the texture budget only while 512 MiB of VRAM stay free, by at most 1 GiB.
export APS5_TEXTURE_CACHE_OVERFLOW_MIB="${APS5_TEXTURE_CACHE_OVERFLOW_MIB:-1024}"
export APS5_TEXTURE_CACHE_HEADROOM_MIB="${APS5_TEXTURE_CACHE_HEADROOM_MIB:-512}"
# Gameplay draws bind a ~17,000-entry table; the driver default (65536) kept only 3-4 of them built.
export APS5_RESOURCE_CACHE_TABLE_ELEMENTS="${APS5_RESOURCE_CACHE_TABLE_ELEMENTS:-262144}"
# RADV (Mesa 26.3) crashed in gameplay in the background optimized link of a library pipeline.
export APS5_NO_PIPELINE_LTO="${APS5_NO_PIPELINE_LTO:-1}"
# Purging freed pages at once cost the queue worker most of its time in page faults.
export MIMALLOC_PURGE_DELAY="${MIMALLOC_PURGE_DELAY:-2000}"
# Sampled/storage texture cache cap (MiB), VRAM-backed (device-local heap), NOT GTT.
# Measured load-phase win: at 4500 the "used uncached" re-snapshot churn (8.5-12k/10s
# at the dynamic ~3000-3300 cap) goes to 0, content-load stalls shrink 26-61% and
# Graphics.Copy -23%; steady render FPS is unchanged. VRAM used ~9/16 GiB at 4500 on
# this box. Forces a fixed cap for sampled AND storage; lower it if VRAM pressure.
export APS5_TEXTURE_CACHE_MIB="${APS5_TEXTURE_CACHE_MIB:-4500}"
# INTERIM monster-shader skips (NOT the durable fix): the 62-callee inlined compute
# monster (~3.1M SPIR-V words) OOMs RADV spirv_to_nir (~5 GiB anon). Capping compute
# SPIR-V words and skipping refused dispatches/draws avoids the OOM and lets the game
# run, but DROPS the rendering those shaders produce (one compute effect + the UI/text
# shader 0x11d0125d00, whose buffer-18 TYPE2/FORMAT0 loads are an unmeasured gap). The
# durable fix (redundancy elimination / function splitting) is pending; see PROGRESS.md.
export APS5_MAX_COMPUTE_SPIRV_WORDS="${APS5_MAX_COMPUTE_SPIRV_WORDS:-1800000}"
# Local recompiler patch: vector loads through a TYPE 2/3 buffer V# are left out of the
# translation, so their destination VGPRs keep their values - what a PS5 does (measured,
# docs/dev/debt/shader.md "Buffer descriptor type"). Lets the UI/text shader 0x11d0125d00
# compile instead of being refused. Unset to get the refusal back.
export APS5_INERT_TYPED_READS="${APS5_INERT_TYPED_READS:-1}"
export APS5_SKIP_REFUSED_DISPATCHES="${APS5_SKIP_REFUSED_DISPATCHES:-1}"
export APS5_SKIP_REFUSED_DRAWS="${APS5_SKIP_REFUSED_DRAWS:-1}"
# Stability knobs from the measured working runs: GPU checkpoints, mimalloc with
# purge-decommit (keeps anon flat), 2 prebuild threads, 5 GiB registration prepare commit.
export APS5_GPU_CHECKPOINTS="${APS5_GPU_CHECKPOINTS:-1}"
export APS5_MIMALLOC="${APS5_MIMALLOC:-1}"
export MIMALLOC_PURGE_DECOMMITS="${MIMALLOC_PURGE_DECOMMITS:-1}"
export APS5_PREBUILD_THREADS="${APS5_PREBUILD_THREADS:-2}"
export APS5_REGISTRATION_PREPARE_COMMIT_GB="${APS5_REGISTRATION_PREPARE_COMMIT_GB:-5}"
# Required: lets faulted GPU stores land in writable mirrors (64 KiB windows) and
# write back; without it the game hangs at frame ~512 waiting on dropped stores.
export APS5_MIRROR_BDA_WRITES="${APS5_MIRROR_BDA_WRITES:-1}"
# File-triggered screenshots (touch the file to capture the next present):
export APS5_SCREENSHOT_TRIGGER="${APS5_SCREENSHOT_TRIGGER:-/tmp/opencode/shot-trigger}"
export ANYPS5_SCREENSHOTS="${ANYPS5_SCREENSHOTS:-$ROOT/shots}"
# Scripted controller input for headless test runs:
export APS5_PAD_INPUT_FILE="${APS5_PAD_INPUT_FILE:-$ROOT/work/pad-input}"

cd "$G"
echo "logging to $LOG"
python3 /run/media/eirik/1300gb/recomps/wolverine/Tools/ptrace-exec.py ./wolverine.elf ${WOLVERINE_ARGS:-} 2>&1 | tee "$LOG"
