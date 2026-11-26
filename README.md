# Marvel's Wolverine — native Linux port (static recompilation)

A personal research project: running a legally owned PS5 copy of **Marvel's Wolverine**
(PPSA03671, v01.001.005, build `i38_gold-CL10535816-202609161846-HotFix02_RC02`)
natively on Linux. Same approach as the [Astro Bot PC port](../pcportastrobot/):
**no CPU emulation** — the PS5's x86-64 (Zen 2) code is relinked into a native Linux
ELF and runs directly on the host CPU; the PS5 system libraries, GPU driver (AGC) and
shaders are reimplemented/translated by [AnyPS5](https://github.com/boykopovar/AnyPS5)
(GPL-2.0), which targets Linux natively.

**No game files are in this repository.** You need your own decrypted dump
(`eboot.bin`, `sce_module`, `sce_sys`, `d/`, `toc`, `dag`, ...). The dump is only read;
`app0/` symlinks to it.

## Host tested

- Debian Linux, Intel Core Ultra 7 265KF (Arrow Lake), 16 GB RAM + swap
- AMD Radeon RX 6950 XT (RDNA2 — the same GPU architecture as the PS5), RADV Vulkan
- GCC 16, CMake 4.3, Ninja, Python 3.14

The relink uses `--to-intel` to rewrite AMD-only instructions for the Intel host.
`/dev/udmabuf` must be user-accessible (ACL or `kvm` group) for RADV GPU stores into
shared direct memory.

## Layout

| Path | Contents |
|---|---|
| `AnyPS5/` | Upstream toolchain clone (relinker + reimplemented PS5 libraries + AGC→Vulkan + RDNA2→SPIR-V) |
| `Tools/01-unwrap.sh` | SELF → ELF for `eboot.bin` and bundled modules (no keys needed; PS5 game segments are plaintext) |
| `Tools/02-relink.sh` | Relink into `game/wolverine.elf` (+ converted guest modules under `game/app0/`) |
| `Tools/03-assemble.sh` | Copy built system libraries to `game/libs/`, symlink dump resources into `game/app0/`, Noto font substitutes |
| `Tools/run.sh` | Launch; logs to `Logs/run-<stamp>.log` |
| `Tools/build-anyps5.sh` | Build relinker + full runtime (`JOBS=n` to limit parallelism) |
| `work/elf/` | Unwrapped input ELFs |
| `game/` | Runtime layout: `wolverine.elf`, `libs/*.prx`, `app0/` |
| `Source/patches/anyps5/` | Our AnyPS5 changes against upstream (`BASE.txt` names the base commit) |
| `work/harness/` | Long-run test harness and log summarisers |
| `Logs/` | Build, relink and run logs |
| `PROGRESS.md` | Milestones and findings |

## Build and run

```sh
Tools/build-anyps5.sh          # once; ~30-60 min, needs ~10 GB disk
Tools/01-unwrap.sh             # SELF -> ELF
Tools/02-relink.sh             # native Linux ELF
Tools/03-assemble.sh           # runtime layout
Tools/run.sh                   # play
```

Dump location defaults to
`/run/media/eirik/1300gb/wolverine/UP9000-PPSA03671_00-MARVELSWOLVERINE-files`;
override with `WOLVERINE_DUMP=<path>`.

Useful runtime switches (see `AnyPS5/docs/user/USAGE.md`):
`APS5_OUTPUT_RESOLUTION=1920x1080`, `ANYPS5_FULLSCREEN=borderless`,
`ANYPS5_FPS_LIMIT=30`, `ANYPS5_GPU=<name part>`, `APS5_GAME_MODE=auto`,
F11 fullscreen, F12 screenshot, `APS5_PAD_INPUT_FILE` + `AnyPS5/tools/pad_input.py`
for scripted controller input. `Tools/run.sh` sets `APS5_MIRROR_BDA_WRITES=1`
(required to get past the frame ~512 GPU-store hang; see `PROGRESS.md`).

## Controls

SDL gamepads work out of the box (Xbox/PlayStation layout). Keyboard + mouse
defaults (remap via `game/anyps5-input.ini`, F1 reloads it):

| PS input | Keyboard/mouse |
|---|---|
| Left stick (move) | W A S D |
| Right stick (camera) | T G F H |
| Cross (jump/interact) | Enter or Space |
| Square (attack) | Left mouse button |
| Circle | C |
| Triangle | I |
| R1 / R2 | E / Right mouse button |
| L1 / L2 | Q / R |
| L3 / R3 | Shift / Ctrl |
| Options (pause) | Escape |
| D-pad | Arrow keys |
| Touchpad left/right | Backspace / Tab |

Hotkeys: F11 fullscreen, F10 performance overlay, F12 screenshot, F9 pad status,
F7 mouse-to-stick toggle, F5/F6/F8 volume.

## Status

See `PROGRESS.md`. This is a bring-up in progress, not a finished port.

## Legal

Not affiliated with Sony, Insomniac Games or Marvel. For interoperability/research
with a legally owned copy. AnyPS5 is GPL-2.0; this project's scripts and patches are
GPL-2.0 as well. No game assets, executables, keys or firmware are distributed here.
