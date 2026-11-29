# Progress — Marvel's Wolverine (PPSA03671 v01.001.005) on Linux

Approach: **native relinking, no CPU emulation** (same as `../pcportastrobot`, but
Linux-native via AnyPS5 instead of the Windows PE + Kyty GPU hybrid).

## Current state & reassessment (2026-11-20)

**Locked-in wins (all local; perf wins env-only, no AnyPS5 code change; tree clean at
`3699e98249`).** `Tools/run.sh` now reproduces the full measured working config
(imports 5000 + texcache 4500 + interim monster skips + stability knobs).

- **Bring-up:** intro renders (PS Studios → Marvel Games → Insomniac); blockers 1–5
  fixed/committed; vramWork locked (`3699e98249`).
- **Steady FPS ~2.3×** (frame p50 770→329 ms): restoring `APS5_HOST_IMPORT_MIB=5000`
  (the run.sh default) now that the monster is skipped lets storage write-backs go
  **GPU-direct** (1275 vs 66) instead of CPU memcpy. The old "5000 falsified" was the
  monster NIR OOM, not GTT — that cause is gone. Caveat: memory headroom thin at load
  peaks (avail min ~650 MiB, GTT peak ~7.4/8.2 GiB).
- **Content-load stalls −26…−61%, copies −23%:** `APS5_TEXTURE_CACHE_MIB=4500`
  (VRAM-backed) eliminates the "used uncached" re-snapshot churn. Steady FPS unchanged.

**Playable is NOT reachable on this box without two deep fixes:**

1. **Steady perf wall (~3 fps, GPU ~70% idle):** remaining cost is non-imported storage
   write-back CPU store + sampled reads. Imports are GTT-constrained zero-copy
   (host-pointer/dma-buf, can't go to VRAM); the durable fix is a **VRAM-first guest
   backing rewrite** (the Kyty approach) — very deep, correctness-sensitive; a simple
   placement swap was already falsified. Snapshot retention does NOT break this wall.
2. **Gameplay reachability:** at frame 1074 the game **livelocks on a black screen**
   (2 threads 100% CPU, no presents, 5.2 TB import refusals); injected X does not
   dismiss it. Cause: the modal/UI renders through shader **`0x11d0125d00`**, refused
   for the **unmeasured buffer-18 TYPE2/FORMAT0 multi-component formatted-load gap**
   and skipped → black → busy-wait. This is a **correctness gap needing a PS5/RDNA2
   oracle** (none available); the debt keeps it throwing. Not a perf/input problem.

**Bottom line:** the perf attack delivered a real, measured 2.3× steady win + smaller
load stalls, but ~3 fps is still not playable and gameplay is independently blocked by
the oracle-dependent UI-shader gap. KytyPS5 itself only reaches 3–20 fps on far stronger
hardware (RTX 4080/5090 + 32 GB), so playable Wolverine is out of reach for this
15 GiB-RAM / 8 GiB-GTT box without the two deep fixes above. Recommended next step if
resumed: VRAM-first backing rewrite (perf+headroom) AND obtaining a PS5/RDNA2 oracle for
the TYPE2/FORMAT0 loads (gameplay). Details/evidence in the perf-wall + probe entries below.

**Follow-up "make it playable" attempt (2026-11-20, runs 084712 / 091006 / 092009).**
- **Rendering confirmed real:** the intro renders (Marvel Games logo, per-section tearing
  but genuine scene), and the game loads into the level. At ~frame 1150–1230 it shows the
  modal (X + O buttons, warning triangle, grey text box with **unrendered text**) — the
  text is the refused `0x11d0125d00` UI shader.
- **The "wall" is a very slow LOAD, not a deadlock:** at each stall the frame stops but
  the log and host-import counter keep climbing (~400 imports/s; e.g. 234898→247113 in
  30 s) and one thread waits on a GPU fence (`drm_syncobj_array_wait_timeout`); other
  threads spin in guest code + `clock_gettime`; `shader-disk-cache` shows recompiles.
  Each stall lasts **many minutes** (gauge: ~7 h to frame 1500) — consistent with the
  CPU resource-prep wall at its worst during level streaming.
- **Audio is not the cause:** `SDL_AUDIODRIVER=dummy` (run 091006) still stalled during
  load (frame 1155), so the `AudioOut WaitForRoom`/`clock_gettime` spin is a symptom, not
  the blocker.
- **Pad injection is timing-limited:** the game polls the pad roughly once per frame via
  `scePadRead`; with frames minutes long, a ≤5 s injected press window usually misses the
  poll (observed: X window 09:03:29–34 missed the poll at 09:03:38). Holding X
  continuously is needed, but the game stops polling during the load stalls anyway — so
  the modal cannot be driven past the load this way.
- **UI-shader experiment (tried, then REVERTED — it was wrong, not just unproven).**
  Allowing the TYPE 2/3 read descriptor to be treated as inert (`APS5_INERT_TYPED_READS=1`)
  did make shader `0x11d0125d00` compile (0 `unsupported type` throws in run 092009), but it
  does not unstick the load (that stall is resource prep, not the UI draw) and it
  contradicts the measurement: `docs/dev/debt/shader.md` ("Buffer descriptor type") records
  that on a PS5 these loads **leave the destination VGPR unchanged**, explicitly not a
  value a null V# reproduces, so returning 0 is wrong. Reverted; tree clean at
  `3699e98249`. The faithful fix is a variant mode (like `ConvertedSampleRequired` /
  `LayerRowSamplesRequired`) that recompiles the shader to emit no destination write for
  loads through TYPE 2/3, because the descriptor value is only known at materialization
  time. That is a recompiler feature (variant flag + plumbing + cache version + tests),
  not a materializer line.
- **CPU-wall root cause (run 20261120-100052 + the imports-5000 trace).** The two load
  stalls are 122 s + 55 s = **177 s of 251 s traced wall time (70 %)**, and the GPU is
  only **6 % busy** inside them, so the wall is CPU, not GPU and not bandwidth. Three
  queue workers are pegged and serialized on the global GPU mutex
  (`GpuMutex.wait.dispatch` 28.7 s + `.indirect` 25.6 s inside one stall). The dominant
  item is `Resources.Complete` (**77 s self time**), whose largest part is
  `images: sampled made snapshot` **490 creations per 10 s at 4.5 ms each (2.19 s of the
  3.61 s per-10 s device-call total)**. `[rescache] (cumulative)` shows why work repeats:
  **32241 hits / 24766 misses**, and **13388 of the misses are `same key` builds never
  inserted** — `noteReusable()` refuses every BDA build
  (`ShaderResources.cpp:3097`: `!spaceReusable && (... HoldsLease() || usesBda ...)`) and
  the reuse path that would cover it, `spaceReusable`, is gated to `drawBuild` (:3090)
  *and* requires `GuestBufferMemory::SpaceOnly()` (address space only, no captured buffer
  regions). Wolverine's compute work is address-based, so nearly every dispatch
  re-captures, re-materializes and rebuilds: **~61 dispatches/frame at ~3.4 ms = the
  208 ms `shader_resources` in a 322 ms frame**. Making BDA dispatches reusable is blocked
  by the memory lease that pins guest pages for GPU address access — the same GTT-backed
  zero-copy design that caps imports. Playable (~16 ms) needs ~20×; the available levers
  are running resource prep off the global lock and BDA lease reuse, both deep AGC work.
- **Verdict unchanged and now evidenced end to end:** not playable on this box. The wall
  is CPU resource prep that is serialized *and* mostly uncacheable because BDA leases
  cannot be reused; the UI text additionally needs the recompiler variant mode above.
  The real, verified wins remain the 2.3× steady FPS + smaller load stalls recorded above.

**Cross-check against the working KytyPS5 (Senaxx fork) install
(`~/Downloads/kytyps5-senaxx/`, 2026-11-20).** That install runs the same guest dump and
reaches gameplay/cutscenes (its `_kyty.txt` shows the game's own overlay systems —
`OverlayElementSubtitles`, `OverlayElementSkipPrompt`, `OverlayElementCinematicMessage`).
What it gave us, and what it did not:
- **No reusable code.** Kyty is GPL-3.0 and a different design (HLE with GPU-resident guest
  memory), so nothing links into this GPL-2.0 relinker. Its launcher options
  (`--shader-cache`, `--tessellation`, `--readback-linear-images`) map to machinery
  AnyPS5 already has. It runs at 1280x720; AnyPS5 at 720p output measured **31 vs 29
  presents/10 s** = no change (CPU-bound), and the dynamic-resolution image tables still
  choose the **largest** variant (3840x2160) regardless of output mode.
- **Reusable game data (not code).** Its save state was copied into `game/_sd/`
  (`_sd` is `libSceSaveData.native`'s root). AnyPS5 now finds and mounts it
  (`dirNameSearch ... hit=1`, `mount3 i38-slot1-settings-autosave`, `i38-slot1-game-autosave`),
  so the game starts from the user's mid-game save with Graphics Mode = Performance.
- **It moved the wall to memory.** With that save the game loads the *same* level assets
  Kyty loads (`/d/0/tex_body_parts`, `tex_gore`, `zone_overlay`) and reaches **frame
  ~1057–1139**, then is **reproducibly OOM-killed**: anon ~5.8 GB plus 19–22 GB swap
  (~25 GB demand on a 15 GiB-RAM box; free RAM falls to ~200–300 MiB, then the kernel
  kills `wolverine.elf`). Each attempt allocates roughly **13 GB within ~2 minutes** at the
  load step, while the GPU stays idle.
- **Ruled out as the memory cause:** the shader-preparation budget (5 → 2 GiB: same OOM),
  the compute word cap (never fired — 0 `above APS5_MAX_COMPUTE_SPIRV_WORDS`), mimalloc
  retention (`MIMALLOC_PURGE_DELAY=0`, `ARENA_EAGER_COMMIT=0`, `RESERVE_HUGE_OS_PAGES=0`:
  same OOM), and output resolution. Note GTT on a discrete RADV card is system RAM, so the
  5000 MiB import budget pins ~5 GiB of the 15 GiB unswappable.
- **So the next blocker after the CPU wall is a host-memory blow-up in the level-load path**,
  not missing gameplay logic. Finding it needs allocation-level profiling (it is one large
  step, not gradual growth); surviving it needs either that fix or more swap headroom.

**Level-load OOM fixed; title screen + main menu reached (2026-11-21).**
- Live gdb backtraces at 8/11 GB showed the queue worker inside RADV
  `vkCreateComputePipelines` (`VulkanDevice::createComputePipeline` <- `PrepareDispatch`).
  The new `[dispatch] creating a pipeline for N SPIR-V words` log (now printed for every
  compute pipeline > 1M words, `VulkanDevice.cpp`) named it: compute **`0x11d049aa00`**,
  **1,974,625 words** (under the old 2.5M cap). Compiling it needs > 9 GB on top of the game.
- Also fixed: the cap was only checked on the fresh-recompile path; shaders adopted from
  the resolve-ahead pass or found in the dispatch cache skipped it. `Dispatch.cpp` now
  checks right after `lookup_cache` (all paths).
- `Tools/run.sh`: `APS5_MAX_COMPUTE_SPIRV_WORDS` 2500000 -> **1800000** (refuses 0x11d049aa00;
  its dispatches are skipped). Run 20261121-065140: no OOM, memory flat (~7.8 GB anon+swap),
  frame 1259, **title screen renders** (forest scene; logo drawn mirrored left-right —
  open bug), X accepted -> main menu (panel lines visible, **menu text missing**: UI shader
  0x11d0125d00 refused), loads ~4 min at 0.07-0.14 fps, then **black screen** at ~14 fps
  falling to ~1.4 (the documented modal/UI busy-wait; X presses do not clear it).
- UI/text shader 0x11d0125d00 (stage 1, buffer 18 V# `1125f000 c3200000 021bc3bf 91b00fac`,
  TYPE 2, formatted 3-4 component loads at pc 0x1940..): `APS5_INERT_TYPED_READS=1` (default in
  `run.sh`) implements the **measured PS5 behaviour** instead of refusing: the materializer throws
  `InertLoadRequired(pc)` for a read-only buffer read through a TYPE 2/3 V#, the recompile loops
  (`Recompiler.cpp::RecompileImpl`, driver `ShaderRegistry.cpp::CaptureInvocation`) add the pc to
  `GuestContext::inertLoadPcs` (hashed in `CacheKey.hpp`, owned by `SourceEntry`,
  `OwnedRecompileRequest`, `PreparedShaderState::inertLoadPcs`), and the translator
  (`BufferInstructions.cpp`) emits no load and no VGPR write at those pcs. One recompile per load
  (once per shader, then disk-cached). Verified offline with `agc_shader_replay`: the shader
  compiles (157677 words) with the switch and refuses as before without it; other shaders compile
  identically. A first attempt that zeroed the V# (loads read 0) drew the UI panels but no text --
  consistent with the shader relying on the destination's previous value.
- Run 20261121-073406 (exact inert loads): main menu now draws its panels, slot list with a
  yellow highlight and R1/Triangle/X prompts, but **glyph text is still invisible** and every UI
  image is **mirrored left-right** (logo, "R1") -- two open UI bugs (likely UV/texture sampling,
  not positions; needs a frame capture). X -> load -> black screen again: game render index
  advances (3477) but presents stop; a backtrace shows queue worker 0x0 in
  `ReadTextureSurface -> GuestMemory::ReadCommitted` (CPU texture prep) while the box swaps in
  26-51 MB/s (game VmSwap 7.7 GB, RssAnon 1.5 GB, RssShmem 0.9 GB). **The level-load wall on
  this 15 GB host is now swap**: game working set + 5 GB pinned GTT imports exceed RAM.
- **GAMEPLAY REACHED (run 20261121-073406, ~26 min after launch):** after the ~15 min black
  load, screenshot `shots/PPSA03671-20261121-075956.png` shows Wolverine in third person on a
  night jungle path (burning jeep, full lighting). Presents < 1 fps at that point (first run after
  a shader-cache rebuild + heavy swap-in), so not playable yet, but the port boots to gameplay.
- **Host-RAM work (2026-11-21):** heap profiling (gdb `mi_stats_print` + breakpoint on
  `mi_page_fresh_alloc` for large sizes) showed the AGC driver's mimalloc heap (not GTT) grows to
  9-10 GB during the level load, mostly swapped. Cache caps (`APS5_RESOURCE_PLAN_MB=512`,
  `APS5_DISPATCH_CACHE_BYTES=256 MiB`, `APS5_REGISTRATION_PREPARE_COMMIT_GB=3`) changed nothing.
  Fix: `GuestBufferMemory::WriteBack` now frees each region's `uploaded` reference copy (a 248 MiB
  written region was copied 16x in 4 min and kept alive by cached builds); live huge blocks fell
  10.5 -> 7.4 GiB at the same point. Run fixA-084947 reached gameplay at ~27 min (baseline: not by
  28 min). Remaining growth: 1-2 MiB SPIR-V specialization buffers (241 GiB allocated in 20 min);
  which cache keeps them is not yet proven.
- **Driver heap content (2026-11-21, scratchpad `heapsample.py`: samples committed mimalloc
  pages via /proc/PID/pagemap + /proc/PID/mem and classifies them).** Default settings: 90 s after
  launch the heap is 5 GB, 1.7 GB of it SPIR-V (registration preparation + pipeline-journal
  replay), already swapped. `APS5_LAZY_SHADER_PREPARE=1 APS5_PIPELINE_JOURNAL_THREADS=0` cut the
  startup heap to 3 GB (SPIR-V 37 MB) but NOT the level-load peak (8.3 GB at 16 min either way).
  During the load the heap is mostly host copies of guest data: ~2 GB BC-compressed texture
  blocks (StorageTexture::original / texture snapshots), ~2.4 GB other guest-derived data,
  1.5 GB committed zero pages, 0.75 GB SPIR-V, 0.5 GB float (vertex-like) data.
  `APS5_TEXTURE_CACHE_MIB=2048` (with the two above) shrank the heap to 4.9 GB at 8 min but the
  run hung on the Marvel Games intro (`WAIT_REG_MEM ... timed out`, render index frozen); the
  same run without the texture cap passed the intro, so the cap is the likely trigger (one run
  each, not proven). No switch exists to drop the per-texture host copies; doing so means
  reworking the driver's change detection.
  Run exp3-100101 (fix + lazy prepare + no journal replay) reached gameplay at ~24 min vs ~27 min
  for fixA (fix only) -- one run each, within run-to-run noise; not added to run.sh.
- **Gameplay frame-rate wall (run prof-111201, APS5_PROFILE_DRAW=1, gameplay reached ~19 min).**
  In gameplay one draw's resource build took **105 s**: `guest upload of 16 regions, 3123 MiB
  (largest 2736 MiB) ... (11617 textures ...)`, holding the GPU mutex the whole time (the other
  queue waited 108 s). The game binds a bindless table of ~11.6K textures; the sampled texture
  cache holds ~12.1K entries in its 4500 MiB budget (VRAM-derived; VRAM 14.7 of 16 GB in use),
  so the table does not stay cached. During loads the cache's hot-set rule (no eviction of an
  entry used this or last *present*) froze with presents stopped: `[texture-cache] 0 evicted,
  3819-8306 used uncached per 10 s` -> every new texture rebuilt on each use.
  Tried: `cacheFrame()` (ShaderResources.cpp) ticking the cache frame every 2 s without a present.
  Run clock-113513: the load evicted instead of refusing (0 uncached), but gameplay came at ~24 min
  vs ~19 -- no gain, so it is opt-in only (APS5_SAMPLED_IDLE_CLOCK=1). Note run.sh already forces
  APS5_TEXTURE_CACHE_MIB=4500 (sampled AND storage); VRAM now 14.9/16 GB used (was ~9 GB when that
  value was chosen). The gameplay wall is the ~11.6K-texture bindless draw (~100 s per build). Also added (off by default):
  `APS5_STORAGE_HOST_COPY_MIB` budget for StorageTexture host copies (DropHostCopy).
- Intro FPS measured via `APS5_VIDEOOUT_TELEMETRY_DIR`: ~2.3-3.9 fps in the intro, ~10-15 fps
  on light screens (title/black), 0.07-0.14 fps during level loads.
- Test harness: scratchpad `long-run.sh` (detached run + memory guard + screenshots +
  scripted X via `AnyPS5/tools/pad_input.py`). The old driver is in
  `work/libSceAgcDriver.prx.bak-20261120`.

- **Kept VRAM work buffers (2026-11-21, tried, NEGATIVE, now opt-in).** Gameplay profile showed the
  248 MiB written descriptor region re-read, re-uploaded and diffed on nearly every dispatch (~75-120 ms
  each). Added `GuestMemory::ChangedBlocksSince` and a cache in `GuestBufferMemory.cpp` (`KeptWork`,
  `APS5_VRAM_WORK_CACHE_MIB`, default 0 = off) that keeps the work buffer + diff baseline across uses
  and re-reads only changed 64 KiB blocks. First run: never fired, because `deviceLocalHasRoom` needs
  12.5% VRAM free and gameplay VRAM is ~14.9/16 GB. With the cache also allowed in host memory
  (run 20261121-215416): 150 hits / 228 busy / 22 misses of 400 uses, 36% of bytes re-read, BUT
  248 MiB uploads hit ~35 s stalls (baseline p99 ~1.6 s) and the run did not reach gameplay in 30 min
  (baseline ~19 min). Likely the extra pinned host memory deepened swap on this 15 GiB box. Deployed
  driver restored from `work/libSceAgcDriver.prx.bak-prekeptwork`. Might be worth retrying with a lower
  `APS5_TEXTURE_CACHE_MIB` so the VRAM-only variant gets room.

- **VRAM-only kept work + `APS5_TEXTURE_CACHE_MIB=3000` (run 20261121-231045, `APS5_VRAM_WORK_CACHE_MIB=512`):
  host OOM-kill at ~480 s, before the 248 MiB path ran (no `[vramwork]` line); the kernel also killed
  systemd-journald. No control run with 3000 alone, so the cause is not separated. Driver restored again.
  Host-placed keeping is now behind `APS5_VRAM_WORK_KEEP_HOST=1`.

- **Control: `APS5_TEXTURE_CACHE_MIB=3000` alone, original driver (run 20261122-074810):** no OOM, but
  presents stop at ~317 s (frame ~750, title screen) and never resume in 30 min; baseline 4500 reaches
  gameplay at ~19 min. So freeing VRAM by shrinking the texture cache is not viable (matches the 2048
  intro hang above), and the VRAM-only kept-work variant cannot get room that way. Kept-work stays off.

- **Write-back diff over uncached readbacks FIXED (2026-11-22, run 20261122-101034).** The gameplay
  105-108 s "guest upload" stalls were `GuestMemory::writeChanged` reading a GPU readback that
  `Context::BufferMemoryType` had placed in the uncached VRAM aperture (cached GTT heap over its soft
  budget; new `[gpu] host-coherent buffer ... placed in memory type 3 (heap 1)` log confirms it in
  gameplay: heap 0 at 7053-7155 of 7841 MiB). Fix: `writeChanged` copies each 4 KiB of `current` into a
  cached bounce buffer with SSE4.1 streaming loads (`streamCopy`) before diffing. Result vs baseline
  prof-111201: worst 248 MiB upload 105191 ms -> 12913 ms; write-changed 213 s for ~0.7 GiB in the
  gameplay window -> 132 s for 259 GiB over the whole run. Gameplay reached at ~23.5 min (baseline ~19,
  single runs). Tried first and REVERTED to opt-in: keeping the cached type past the budget
  (`APS5_CACHED_HOST_PAST_BUDGET=1`) -> GTT exhausted, "Not enough memory for command submission",
  device lost (run 20261122-094721).
- **Next gameplay wall: bindless texture thrash.** After the fix, one gameplay draw runs for 10+ min:
  `[texture-cache] 0 cached, 3600-4000 used uncached per 10 s` with the cache full at 4500 MiB / ~8K
  entries while the draw's table binds ~11.6K textures, so every use rebuilds thousands of textures on
  the CPU. VRAM (16 GB) cannot hold a larger cache and lowering it hangs the title (see above).

- **2026-11-24: bindless texture thrash, hot imports, duplicate textures (driver + `Tools/run.sh`).**
  All in `libSceAgcDriver`; backups in `work/` (`*.bak-overflow`, `*.bak-tablereuse`, `*.bak-hotimports`, `*.bak-share`, `run.sh.bak-20261124`).
  1. *Texture cache overflow* (`APS5_TEXTURE_CACHE_OVERFLOW_MIB`, `APS5_TEXTURE_CACHE_HEADROOM_MIB`): a full, all-hot cache
     admits past its budget while VRAM has room (~4,000 textures were rebuilt per 10 s, now 0 in most windows).
  2. *Image table reuse*: one-layer 2D array partners no longer disable it (1% -> ~100% of tables reused in gameplay windows).
  3. *Hot host imports*: on-demand eviction of imports never worked with a recorder active, so the first runs imported kept the
     budget and the 248 MiB buffer was copied per dispatch (7.5 s of every 10 s). A run refused 6 times in 60 s now gets
     priority (`APS5_IMPORT_ROTATE`, `APS5_HOST_IMPORT_HOT_MIB`). Victims: <= 512 MiB, idle 10 s; retiring the 2736 MiB
     heap import ran the host out of memory (run 20261124 hot1).
  4. *Shared images*: 3,900 textures (1.65 GiB) were cached twice, as 2D and as one-layer 2D array (T# word 3 bit 30). The second
     is now a view of the first (`Texture::CanShareImage`, `APS5_NO_TEXTURE_SHARING=1` = off). The ~16k-texture set fits in 4500 MiB.
  5. `run.sh`: imports 4250, 262144 cached table elements, `MIMALLOC_PURGE_DELAY=2000`, `APS5_NO_PIPELINE_LTO=1` (RADV 26.3
     segfaulted in a background optimized pipeline link, once, at ~1317 s).
  6. `libSceVideoOut`: keeps the last display mode when SDL finds no display (a monitor-sleep crash; not tested).
  Result: gameplay at ~10-18 min (was ~19-32), frames advance at ~40-55 s each (before: single draws > 100 s). GPU busy ~0.2 s per
  frame, so the limit is CPU/driver time. Run final2 stayed up 20+ min in gameplay; earlier runs that day ended in
  "Not enough memory for command submission" (imports 5000/4500) or `vkCreateDescriptorPool` -2 (elem/final1/share2).
  Open: VRAM climbs to the full 16 GiB in gameplay; per-draw table builds (`bindings` 1.5-8 s per 10 s) and `lookup`
  (`revalidateFull` after the "depth surface" fast-fail, up to 8 s per 10 s); the intro is slower than at imports 5000 (~23 vs ~39 presents / 10 s).

- **2026-11-25: table analysis memo + descriptor-set hoard fixed (`libSceAgcDriver`).** Backups: `work/*.bak-tablememo`; this build:
  `work/libSceAgcDriver.prx.20261125-tablememo`. Harness: `work/harness/` (`long-run.sh`, `frames.py` s/frame, `draws.py` ms/draw).
  1. `analyzeTable` (ShaderResources.cpp): dynamic-resolution families and 2D/array partners of an image table are kept per thread
     (words compared in full); "largest accessible" is picked from a presorted list instead of describing every member per call.
  2. `DescriptorCache::Recycle` kept up to 4096 sets per (layout, table size) and never trimmed: 4520 dedicated pools were live at a
     `vkCreateDescriptorPool -2` crash (failing pool: 19522 descriptors). Dedicated sets now go to the bounded `kept` list (default 32).
     Live dedicated pools in gameplay: 12-19.
  Old driver, same day (run base2-olddriver): 43.7 s/frame, 17.1 ms/draw. New (run new1): 34.6 s/frame, 13.4 ms/draw. One run each;
  the two changes were not separated. Yesterday's log (old Mesa): 51.3 s/frame. Build avg per built draw did not improve (25-27 ms);
  fewer draws needed a build (6892 of 23781 vs 11224 of 24695).
  Open: new1 aborted at 1373 s with "guest writes over native multisample depth are not implemented" (DepthSurface.cpp), not in any
  earlier game log, cause unknown. VRAM still reports 0 MiB free in gameplay.
  Pitfall: `ninja libSceAgcDriver.prx` builds only the unpatched library. Build `core/libs/libs/libSceAgcDriver.prx` and check with `cmp`/`nm`.

- **2026-11-25 (cont.): revalidation experiments.** Same harness, one run each.
  - `APS5_TABLE_INDEX=1` (existing opt-in write index, plus re-lookup of depth elements in `indexRevalidate`): 62.5 s/frame vs 34.6 (new1),
    build avg 46 ms vs 27. Accepted proofs cost ~0.05 ms, but ~50 subscriptions per 10 s cover ~11M blocks. Left off.
  - Attachment recheck (`AttachmentLookup`, `fastRevalidate`; off with `APS5_NO_ATTACHMENT_RECHECK=1`): sampled multisample targets no
    longer force the full ~17k-texture walk ("depth surface" fast-fails 300-480 per 10 s -> none in the sampled windows). The same proofs then fail on
    "pending image" (100-340 per 10 s), so 35.1 s/frame = no change; lookup 4.7 vs 5.4 ms/draw. Run recheck1 ran > 1745 s, no crash.
  - The multisample-depth abort did not recur (runs index1, recheck1); `[depth] native multisample depth ...` now names the plane if it does.
  - Deployed: `work/libSceAgcDriver.prx.20261125-recheck`. Next: the "pending image" fast-fails.

- **2026-11-25: what the Senaxx Kyty fork does differently (log/strings; fork source not available, upstream clone in `../KytyPS5`).**
  Correction to earlier entries: upstream KytyPS5 is **GPL-2.0-only** (README, LICENSE), not GPL-3.0; the fork's own terms are unchecked.
  AnyPS5's AGENTS.md still says no copied-in third-party sources (submodule or attributed adaptation), so treat it as a design reference.
  - `Image heap: the game's heap at 0x11e0007aa0, 222336 bytes` (6948 32-byte T#s): one resident bindless array mirrors the game's own
    table; a page watch finds changed entries. First fill 6947 entries; later passes mostly ~300-800. Ours re-resolves/binds ~17k per draw build.
  - Also in its log: sparse game buffers + sparse page table, recording thread, compute-ahead (16 threads), 1280x720 output.
  Plan: a resident image heap in AnyPS5 (per-table persistent descriptor set, update-after-bind, dirty elements only) first.

- **2026-11-25: image table redundancy measured (`APS5_TABLE_STATS=1`, run stats1, 83 gameplay windows).**
  13,431 tables were resolved again (not reused): 180.8M element lookups, of which 180.74M gave the same texture object as last time
  (18,734 changed, 6,259 first seen: 99.99% redundant). Another 6,553 tables (93.2M elements) were reused. Per 10 s (median): 10 distinct
  tables, 18,769 distinct elements, 117 elements changed. Classified "new words" 11,624 tables, "not current" 1,707, "state moved" 100
  (epoch 98, allocations 12, depth serial 2); "new words" is inflated: FindReusedTable drops every table when the state moves, so
  the next ones look new. The split between real and dropped is therefore not measured, but ~10 distinct tables per 10 s bounds the
  real ones. Stats caveat: same = same Texture pointer; pixels refreshed inside a kept texture still need their own check.
  35.5 s/frame with stats on. Design (from Kyty ImageHeap, own implementation): intern elements by words+profile, keep tables across
  epochs, re-look-up only elements whose memory/pending/depth state moved; then a shared update-after-bind array with slot maps.

- **2026-11-25: image tables kept across collect epochs (part 1 of the resident table; off with `APS5_NO_TABLE_KEEP=1`).**
  Entries that cannot be proved (pending overlap, written, evicted) become live alone instead of dropping the table (max 1024).
  `APS5_VERIFY_TABLE_KEEP=1` looks every kept entry up too. Runs: verify1 124 mismatches of 177.5M, verify3 26 (stopped early), verify4
  (prelookup of live entries, no help, removed) 145+ ; cause: the reuse path did not FlushDepthPlanes as a lookup does, also wrong in
  the old in-epoch reuse (mismatches with 0 kept epochs). TableCurrent now flushes (`APS5_NO_TABLE_DEPTH_FLUSH=1` off): verify5 0 of 50.0M
  (gameplay). verify2 never left the menu: no evidence. The menu text was already missing with the old driver.
  Timing, one run each, same binary: keep1 29.7 s/frame 9.68 ms/draw (16102 tables reused, 2681 resolved); nokeep1 34.1 s/frame,
  12.73 ms/draw (18389 / 23528) over its longer run, 31.4 s/frame over the first ten steps that match keep1's length. Table
  rebuilds fall about 8x; s/frame gain 5-13%, within run-to-run noise.
  OPEN: verify5 (1497 s) and keep1 (1081 s) aborted "guest writes over native multisample depth" (both planes stamped written,
  consecutive generations, verify5). new1 aborted the same way before this change; nokeep1 (flush on, keep off), verify1 and verify4
  (keep on, no flush) did not. Two of two with keep AND flush: a link is possible, not shown. Deployed: recheck build (restored);
  the tablekeep build is `work/libSceAgcDriver.prx.20261125-tablekeep`, source left with the change.

- **2026-11-25: multisample-depth abort, not reproduced; table-keep timing repeated.** `[depth] state` (DepthSurface.cpp) now prints the
  written blocks, uniform value, publication state and callers when it fires. ms1 and ms2 (keep + depth flush, as keep1, 35 min each):
  no abort. Keep + flush gameplay runs so far: 2 aborts (verify5, keep1), 2 without (ms1, ms2). Keep or flush off: new1 aborted;
  recheck1, nokeep1, nokeep2, verify1, verify4 did not (some shorter). A higher rate with keep + flush is possible, not shown. Cause unknown.
  Candidates read, not confirmed: PublishToGuest leaves sampling.initial's generation old when it merged guest bytes or the guard
  is partial, so the next CheckCurrent refuses; or the game reuses the block (no retirement for multisampled depth).
  s/frame over the first 10 / 24 gameplay frames: off nokeep1 32.8/34.2, nokeep2 34.7/42.7, recheck1 35.0/35.8; on keep1 29.3/-,
  ms1 22.1/20.5, ms2 29.1/28.6. Same scripted opening scene. nokeep2 got down to 474 MiB available memory. Spread large,
  ranges do not overlap. This corrects the "within noise" remark in the entry above.
  Deployed: `work/libSceAgcDriver.prx.20261125-tablekeep-msdiag`; rollback `...20261125-recheck`.

- **2026-11-25: "pending image" revalidation answered without the full table walk (T1).** 98% of the draw lookup phase is Revalidate;
  in ms2 pending-image full walks took 548 of 697 s. Changes (ShaderResources.cpp): (a) refreshOwnObjects no longer requires table
  entries in placing order (partnered array entries come last; every such draw fell back as "uncached"; off `APS5_NO_T1_UNORDERED`);
  (b) entries without a rule (snapshot, not imported, surface key) get their own lookup, must return the same object, and are
  accepted as the walk accepts them (`APS5_NO_T1_LOOKUP`); up to 3 rounds (`APS5_NO_T1_ROUNDS`); (c) BUG FIX, old: the full walk over a
  table not in the reuse list ignored partners and always returned false, so needless rebuilds (failed: nokeep2 15977); (d) T1 checks
  variant representatives as the walk does. `APS5_VERIFY_PROOFS_REPORT=1` reports instead of aborting. Verify: t1verify2 1 of 10483
  (snapshot overlap accepted), t1verify3 1 of 30427, t1verify4 6 of 45158 (representatives), t1verify5 (final) 0 of 60250.
  Timing t1a (final, one run, 35 min, no abort, picture normal): 24.0 s/frame, 8.16 ms/draw, lookup 4.88. ms1 18.3 / 5.67 / 2.88,
  ms2 27.2 / 9.58 / 6.35: NO demonstrated gain; inside the spread. Full walks nearly gone but T1 costs about as much.
  No multisample abort in t1verify (1700 s), t1verify4, t1verify5, t1a; t1verify2 and t1verify3 were stopped by the verify abort.
  Deployed: `work/libSceAgcDriver.prx.20261125-t1`; rollback `...-tablekeep-msdiag`.

- **2026-11-25: one stale table entry cost 221 s of ~950 s; opt-in skip (`APS5_SKIP_STALE_ALIAS=1`).** `APS5_T1_TIMES=1` prints wall/CPU
  per revalidation step and the worst surfaces. Run t1times: lookup-view 221.7 s wall (167.8 CPU, 53.9 waited), 99% at 0x113d770000
  (30412 x 7.28 ms): a 1664x936 fmt 75 table entry over the live 2560x1440 fmt 36 target; every draw's table made the driver write the
  target back (about 15 MiB), in most logged cases without any change for the entry (version, generation same). The rule skips a
  pending overlap only for table entries, both plain 2D single level, no DCC/BC, element size AND both extents different, keys
  uncompressed. It is a deviation: an entry really sampled would show old content. Only fastRevalidate skips; builds and full walks do not.
  stale1 (T1 times on): lookup-view 0.1 s, per draw 4.54 ms (lookup 1.37), s/frame 10/24/50 frames 19.3/18.0/16.5. Against t1a
  30.5/27.2/24.5, t1times 28.4/26.1, ms2 29.1/28.6/26.9, ms1 22.1/20.5/19.2 (best earlier). One run; picture normal in 4 shots.
  Aborted at 1907 s: the multisample-depth abort, now with diagnostics: 0x11b2310000, CheckCurrent from ApplyFastClear in prepareDraw;
  host written 1, publication planes 2, initial depth 1.0; plane 0 uniform 0x3f800000, plane 1 uniform 0x01010101 (initial depth value);
  CollectWrittenBlocks listed 0 ranges since the generation (its return value was not checked, so 0 may mean refused). So the memory holds
  its initial depth value; a false stamp and a real re-clear by the game are NOT yet told apart (host image was drawn, so
  a real clear must clear it). Remaining: fast-passed 103 s, walk 68 s, prologue 19 s.
  Deployed: `work/libSceAgcDriver.prx.20261125-stalealias` (skip off unless the variable is set).

### 2026-11-26 — GPU-resident guest buffers (region heap mirrors)

- Draw builds that had to copy a guest buffer through the CPU (no host import: the import budget is
  full) were never cached, so the same sets were rebuilt over and over. Such a region (>= 64 KiB,
  not written by the build) is now served by a **heap mirror**: the existing device-local copy
  (`ResidentBuffer`) that the address-based path already keeps current per 64 KiB block from the
  write tracking. Whole registered range up to 64 MiB, else a 2 MiB-rounded window.
  `GuestBufferMemory::bindRegionMirror`, `RegionMirrorUse`, `RefreshRegionMirrors`.
- The build is then reusable: `DirectRegions` lists such regions and `ShaderResources` keeps them;
  every hit (cache or recipe, both through `MovedReadOnlyBuffers`) first flushes pending GPU writes
  over each region, collects it, and refreshes the mirror only when the region changed since it
  was last proven (84% of hits skip). The changed blocks reach the GPU through staging copies in
  submission order. A replaced mirror refuses the hit (never seen: 0 stale).
- Off switches: `APS5_NO_REGION_HEAP_MIRROR=1`, `APS5_NO_REGION_MIRROR_FAST=1`.
- `[region-mirror]` line (profiling) counts binds, refusals, refreshes, unchanged hits.
- Measured with `work/harness/fps.py` (frames in fixed spans after the level load; one run each):

  | run | settings | 600 s | 900 s | 1200 s (s/frame) |
  |---|---|---|---|---|
  | stale1 | before | 12.2 | 13.0 | 13.5 |
  | mirror1 | mirrors, full refresh on every hit | 11.5 | 13.2 | 13.3 |
  | mirror2 | + unchanged fast path | 11.8 | 12.7 | 13.0 |
  | mirror3 | + `APS5_RESOURCE_CACHE_TABLE_ELEMENTS=524288` | 10.3 | 11.5 | 12.1 |

  With the mirrors the table budget matters (the sets now get inserted, and 17k-element tables
  filled the 65,536-element budget). Heap mirrors hold ~3.8 GiB of VRAM, as before (the
  address-based path already kept the same mirrors).
- All three mirror runs hit the multisample-depth crash at ~1920-1934 s (now reproducible).

### 2026-11-26 — multisample depth crash: stencil plane fill on a target without HTILE

- The crashing surface (1024x1024, 4 samples, D32S8, no HTILE) is a "uniform plane" target whose
  plane list is {depth, stencil}. The game fills the stencil plane with 1 (0x01010101). Fills are
  turned into native stencil clears by `NoteDepthMetadataFill` + `CheckCurrent`, but both
  hard-coded the stencil plane at index 2 (the HTILE layout), so the fill was never recognised and
  `CheckCurrent` aborted ("guest writes over native multisample depth are not implemented").
- Fix: `StencilPlaneIndex()` (1 for uniform-plane targets) and `StencilFillTracked()`;
  `APS5_NO_UNIFORM_STENCIL_FILL=1` restores the old behaviour.
- The game also fills the whole 16 MiB **depth** plane with 1.0 (`[depth] fill` log line). That
  is now replayed as a native depth clear the same way (`depthPlaneClear*` in `DepthSurface`).
- Caution: the first stencil-only test (`stencil1`) survived only because the `[depth] state`
  diagnostic read the planes (flushing pending writes) before the final check. The check is now
  decided before the diagnostic (`planesUnchanged`); `depth1` then crashed on the depth fill as
  expected, and `depth2` (both fills handled) ran the full 2400 s with no diagnostic and a normal
  picture after the old crash point.
- `ResourceCache::TableElementBudget()` default raised to 524,288 (from 65,536); docs updated.

  | run | 600 s | 900 s | 1200 s (s/frame) | end |
  |---|---|---|---|---|
  | stale1 (before today) | 12.2 | 13.0 | 13.5 | crash 1907 s |
  | mirror3 | 10.3 | 11.5 | 12.1 | crash 1934 s |
  | depth2 (all of today's changes) | 10.2 | 11.7 | 12.6 | ran 2400 s |

- Deployed: `work/libSceAgcDriver.prx.20261126-final` (= depth2 + the new table default).

## Where the frame time goes (2026-11-26, final1 at ~1200 s)

- The game's render thread spins at 100% in `PushBuffer::WaitForFrame` (pause loop waiting for the
  GPU to finish an older frame), so the game is waiting on the driver, not the other way round.
- Per draw packet (6130 us): recompile 2853, GPU-mutex lock wait 1943, vectors 595,
  Graphics::Draw 483. `draw-commit` is starved (cond_wait), `qworker 0x0` runs SPIR-V
  specialization (`materializeDrawStage` -> `SpecializeSpirv`).
- The recompile result memo (`APS5_RESULT_MEMO_MB`, default 256) thrashes: ~1000 results trimmed
  and ~300 misses per 10 s at 10-13 ms each (~4 s of every 10 s). Trim is LRU to 75%, so it is a
  capacity problem. Test in progress: `memo1` with `APS5_RESULT_MEMO_MB=1024`.
- Next: GPU-mutex holds by the draw site (23 holds, 1122 ms per 10 s, max 381 ms) and the compute
  queue's storage-texture write-backs.

### 2026-11-29 — result memo capacity is not the limit; the GPU mutex is

- Found: a memo'd result inserted in both the exact and the masked table was counted twice
  (`resultBytes` added per entry), so the 256 MiB budget held ~128 MiB. A one-count fix (sibling
  link, bytes handed over on drop) passed `agc_shader_result_memo_*` but was REVERTED: memo2
  (`APS5_RESULT_MEMO_MB=640`, old accounting = ~320 MiB real) cut misses 10.8k -> 3.8k per 300 s
  and frame time did not improve (12.0 / 14.1 / 15.0 s/frame vs final1 11.5 / 12.5 / 13.0; a
  driver build ran during memo2, one run each). Backup of the fix: `work/Recompiler.cpp.bak-memocount`
  is the PRE-fix file; the fix itself was not kept.
- Why: in final1 the draw thread holds the global GPU mutex for **6.1 s of every 10 s** (lookup +
  resource bindings under the lock) and the compute queue holds it 2.5 s (indirect 1.75 s, max
  409 ms); each waits ~1.8-2.5 s per 10 s behind the other. ~85% of wall time is serialized under
  one lock; misses are paid while the other queue holds it. perf: driver threads ~45% busy, the
  game render thread spins in `PushBuffer::WaitForFrame`.
- Conclusion: further gains need less work under `GuestMemory::GpuMutex()` in the draw path
  (`Draw.cpp` `lockForDraw` is taken before lookup/resources) or running lookup/resource builds
  unlocked — the deep change already noted on 2026-11-20.

### 2026-11-29 (cont.) — memory experiments; same-day baseline matters

- Same-day baseline base3 (20261126-final driver): 13.0 / 14.8 / 16.0 s/frame, peak game anon+swap
  10.37 GB — ~15% slower than final1 on 11-26 (machine state). Compare today's runs with base3 only.
- hostcopy1 `APS5_STORAGE_HOST_COPY_MIB=512`: copies were only ~0.6 GB; peak -0.2 GB, 15.8 / 17.6 /
  18.8 s/frame = REJECTED.
- Allocation tracer `work/harness/allocsites.gdb.py` (gdb on `mi_page_fresh_alloc`, blocks >= 256 KiB):
  ~40 GB of large blocks per 90 s of gameplay, top `SpecializeSpirv` 13.7 GB (specialized modules hold
  SPIR-V weakly, so ~80 rebuilds/s), then image-table resolve, `ShaderInvocation` copies,
  `captureValidation`. This is churn, not retention.
- `APS5_KEEP_SPECIALIZED_SPIRV_MB` (new, Recompiler.cpp `keepSpecializedSpirv`, CLOCK-swept keep-alive;
  default 0 = off): at 256, rebuilds ~800 -> ~1 per 10 s and memo Populate 8-13 -> 3-7 ms, but spirv1
  13.3 / 15.5 / 16.2 s/frame and peak 10.49 GB = neutral vs base3. Tests: agc_shader_layer_specialization_kept.
  Build: `work/libSceAgcDriver.prx.20261129-spirvkeep` (default 256 there; source now defaults to 0).
- `work/harness/heapsample.py PID N`: classifies resident heap pages (gameplay: 3.1 GB resident + 5.5 GB
  swapped; ~50% of resident is zero / mostly zero).
- plan1 `APS5_RESOURCE_PLAN_MB=256` (plans held 944 -> <=256 MiB, 35-200 reloads per 10 s): run in
  progress at the pause; result not yet read (`work/harness/plan1`).
- Deployed: `20261126-final` (unchanged).

### 2026-11-26 — why gameplay draws rebuild their resources (diagnosis, no speed-up yet)

- After the stale-alias skip, the largest draw cost is resource **builds**: in `stale1` 43k of
  163k gameplay draws built new descriptor sets at ~11 ms each (~480 s of ~740 s draw time).
  `work/harness/phases.py` sums the [draws] phases.
- 34k of the misses were "same key": the set had been built before but was not in the cache.
  New `APS5_PROFILE_DRAW` instrumentation records each key's last fate
  (`ResourceCache::Fate`, "same key by last fate" in the miss churn line). Result: almost all are
  **never inserted**, because `noteReusable` finds a guest region **copied through the CPU**
  (`GuestBufferMemory::DirectRegions` refusal 3; `[cpu-region]` lines list them).
- Draw builds that miss copy big read-only buffers: typically 8 MiB + 20 MiB (29 MB per build),
  sometimes a 260 MB one. They are copied because they have no host import: the import budget is
  full (4616 of 4250 MiB pinned, ~470k imports refused).
- Tried, all rejected:
  - `APS5_RESOURCE_CACHE_TABLE_ELEMENTS=1048576`: no change (budget was not the cause).
  - `APS5_HOST_IMPORT_MIB=7000`: device lost at a sparse dma-buf bind after 10 s.
  - `APS5_HOST_IMPORT_MIB=5200`: budget fills again, free RAM ~0.7 GB, 40 ms/draw (much worse).
  - Reusing builds whose copied regions are small (<= 64 KiB) with a fresh snapshot per use:
    implemented, but gameplay misses all carry the big copies, so it never applied; reverted
    (source in `work/*.bak-copiedreuse` is the pre-change state).
- Next real fix: keep these large read-only guest buffers resident on the GPU (device copy kept
  current by write tracking, as Kyty does) instead of host imports or per-build CPU copies.
- Deployed: `work/libSceAgcDriver.prx.20261126-diag` (stale-alias build + profiling-only diagnostics).

## Dump facts

- `eboot.bin`: PS5 SELF (magic `0xEEF51454`), 192,387,018 bytes; segments plaintext →
  `unwrap_self.py` works without keys. Unwrapped ELF: 192,061,294 bytes.
- Bundled modules: `sce_module/libc.prx`, root `libcohtml.Prospero.prx` (Coherent GT UI),
  `libRenoirCore.PS5.prx`, `fakelib/{libSceAgc,libSceAgcDriver,libScePsml}.sprx`
  (game-bundled stubs, all SELF, all unwrap cleanly).
- Assets: Insomniac engine `toc` (40 MB) + `dag` (5.4 MB) + `d/0`, `d/1` trees (183 GB),
  `known_islands.dat` (PSLD), `playgo-languages/`, `pkg_settings.set`, `commandline.txt`.
- `commandline.txt` is a review-build command line: `-level levels/i33/i33.level -lobby
  -mission_graph nodegraph/missions/i33.missions.nodegraph ...` — the game reads it from
  `/app0/commandline.txt` itself.
- `sce_sys/playgo-chunk.dat` present → PlayGo chunk metadata available.
- Game imports **46 system modules / 1580 external prx references**; all 46 modules
  exist in AnyPS5's `core/libs/prx`.

## Milestones

| # | Milestone | Status | Evidence |
|---|-----------|--------|----------|
| 1 | Environment ready | ✅ | Arrow Lake 20c, RX 6950 XT (RDNA2/RADV), GCC 16, CMake 4.3, Ninja; `/dev/udmabuf` ACL `user:eirik:rw-` |
| 2 | Toolchain fetched | ✅ | AnyPS5 `main` shallow clone + all submodules (`Logs/build-full.log`) |
| 3 | Relinker built | ✅ | `AnyPS5/build-relinker/core/relinker/relinker` |
| 4 | SELF unwrap | ✅ | eboot + 6 modules unwrapped (`work/elf/`) |
| 5 | Relink to Linux ELF | ✅ | `Logs/relink.log`: "Conversion complete", `--to-intel` clean, 1580 external refs |
| 6 | Full runtime built | ✅ | `Tools/build-anyps5.sh` (`Logs/build-full.log`, `Logs/build-libs-fix1.log`) |
| 7 | Runtime layout | ✅ | `Tools/03-assemble.sh`: `game/wolverine.elf` + 414 libs + app0 symlinks |
| 8 | First boot | ✅ | loader binds all imports (audit: 0 absent), guest `module_start` runs, game opens assets, spawns threads |
| 9 | First frame | ✅ | `anyps5-report.json`: firstDraw 0.85 s, firstPresent 34 s; renders the i33 level (GFX Sun Shadows / Apply Lighting, CMP Ray Tracing Update / Anim Vert Ziva), 2560x1440 guest output |
| 10 | Interactive | ⏳ | present stalls fixed (blockers 1–3); intro now renders to frame ~1006, then host OOM during content load (blocker 5) |
| 11 | Intro sequence renders | ✅ | nested bindless sampler shader `0x11d049aa00` compiles; PS Studios → Marvel Games logos (`Logs/debug-20261119-073455.log`, shots `PPSA03671-20261119-073909.png` / `-074438.png`) |

## Bring-up fixes so far

- **Import audit** (`work/analysis/import-audit2.json`, `--modules work/guest-modules`):
  1664 implemented / 58 partial / 16 stub / **0 absent**. The 11 `library_mismatch`
  imports live only in the never-loaded `libkernel_sys.prx`.
- **libkernel**: re-exported 11 NIDs the title imports from libkernel that AnyPS5
  only had in libkernel_sys (5 real mirrors, 6 `NotImplemented` stubs) —
  `System/src/TitleInfo.cpp`.
- **libc**: added the 6 `std::__sce_v2` / Dinkumware exports the title needs
  (`_Getctype`, `_Getcvt`, `_Fiopen`, `_Random_device`, `_Thrd_hardware_concurrency`,
  `_BADOFF`), forwarding to the old-ABI implementations; locale table layouts
  derived from game call-site disassembly.
- **Relinker**: guest modules in runtime directories (`--module-dir`) that the
  executable *needs* were mapped at startup but their `module_start` deferred
  forever (Linux only initializes deferred modules from `dlopen_nid_postfix`).
  Fixed `deferLinuxStart` in `GuestModuleBuilder.cpp` to start required modules
  at launch; verified Agc/AgcDriver `DT_INIT` emitted and `AgcInit` executed.
- **fakelib dropped**: the game's bundled `fakelib/{libSceAgc,libSceAgcDriver,libScePsml}.sprx`
  are devkit shims (AgcDriver opens `/dev/gc`); relinking them converted crashes
  the boot. AnyPS5's host `libSceAgc`/`libSceAgcDriver`/`libScePsml` export every
  NID the title imports from them, so `Tools/02-relink.sh` no longer converts
  `fakelib/` (kept in `app0/` only as the original files the title may stat).
- All AnyPS5 changes carry debt fragments in `docs/dev/debt/changes/`
  (`wolverine-sce-v2-locale-kernel-exports.md`, `wolverine-linux-needed-module-start.md`).

## Current blocker (frame ~512 present stall) — root cause found

- The stall is caused by **dropped GPU stores**: two 4-byte compute stores per
  dispatch (feedback counters at `0x11871f7e2c`/`0x11871f7e34`, stage 4,
  pc `0x128`/`0x404`) into a 1.1 GiB registered view based at `0x11871f7e24`.
  The view's base is not import-aligned, so no import rule can cover it
  (`importPieces`/`budgetedImportPieces`/window imports all require
  `range.address % alignment == 0`); it is served by a read-only mirror/copy.
  The recompiled shader's BDA permission check then records a Permission fault
  (reason=2) and the store is **dropped** at batch completion
  (`Recorder.cpp` completions → `BdaResources::checkFault`). The game spins
  waiting for the value the store should have written (main thread busy-loop at
  exe `0x40ca7xx`, render threads in `pause` spins) → presents stop.
- The stores are **not** attributable to any buffer descriptor element
  (raw FLAT/GLOBAL / GPU-selected-descriptor path), so
  `APS5_ALL_BUFFERS_WRITTEN=1` alone does not help (tested: same faults).
- Fix implemented (opt-in `APS5_MIRROR_BDA_WRITES=1`, reactive + windowed): a
  Permission fault records its guest address (`NoteBdaStoreFault`); later
  addressable builds add a **64 KiB window** around each faulted address
  (clamped to the owning writable mirror/copy region's served range) to the
  build's `writes`. The BDA table's write overlay splits the range and grants
  Write to the window alone; `takeHeapReferences`/`WriteBack` iterate the
  writes intervals, so reference copies and diffs stay 64 KiB; further faults
  widen coverage. Verified in `GuestBufferMemory.cpp`: `AddressRanges` overlay,
  `CachedAddressTable` (keys per-build tables by writes, so space-cache hits
  get the overlay too), `HasCopiedWrites` forces completion write-back.
  - v1 (grant every writable mirror's whole served range): OOM before first
    present — multi-GiB heap-mirror reference copies (`vkQueueSubmit -4`).
  - v2 (reactive, whole faulted region): the fault lands in a 2.5 GiB
    registered heap base; its whole-range reference thrashed the 16 GB host.
  - v3 (reactive, 64 KiB windows): one fault, one 64 KiB grant
    (`0x11871f0000+0x10000`), no further faults. **The hard hang is gone**: the
    feedback counters now receive the GPU stores (read back `2` in guest memory
    via gdb), the main thread leaves the old `0x40ca7xx` spin, and
    `RenderFrameIndex` climbs past 824 (was stuck ~500). Verified the whole
    write-back chain delivers the stores.
- **NEW blocker (exposed by the fix): the 248 MiB descriptor write-back reads
  non-cached GPU memory at ~8–17 MiB/s.** Once past the counter hang the game
  stalls again near frame ~489–500. gdb: a `draw-commit`/qworker thread spins in
  `GuestMemory::writeChanged`'s SSE diff under the **global write-tracker lock**
  (`storeOwn`), scanning the **248 MiB write interval `0x11e128c040+0xf800000`**;
  main + a guest thread spin on the GPU fence meanwhile; even the 10 s stats
  logger stops (everything blocks behind the tracker lock). No page faults
  (majflt flat) → not swap; the reads are from a `/dev/dri/renderD128` GEM
  mapping at ~8–17 MiB/s (uncached), ~15–30 s per write-back, repeating.
  - **The GPU-readback mechanism already exists and fires.** Instrumented
    `RecordCopyBacks` (`APS5_TRACE_COPY_BACKS=1`) and the `[bigbuf]` write-back
    line (`APS5_TRACE_BIGBUF=1`, now reports `readback=`): the range gets
    `code=6` (a copy-readback staging buffer is recorded) and `readback=1`
    (WriteBack diffs the staging, not the copy buffer). So the bottleneck is NOT
    a missing readback.
  - **Root cause: the readback staging buffer is itself non-cached.** It is a
    `Buffer` with default `HOST_VISIBLE|HOST_COHERENT` properties;
    `Context::BufferMemoryType` prefers a `HOST_CACHED` GTT type, but when that
    heap's budget is exhausted it falls back to a host-visible type in another
    heap — the **VRAM aperture (non-cached)** on this RADV device. gdb confirms
    the diff `current` pointer is the staging's GEM mapping, read at ~17 MiB/s.
  - **Why GTT is exhausted: the `APS5_HOST_IMPORT_MIB=6000` override.** GTT is
    8.22 GiB (`mem_info_gtt_total`); at 6000 it runs 96.5% full
    (`mem_info_gtt_used` 7.93 GB). Host imports pin guest-arena pages into GTT.
    The engine's **default** budget (`HostImportBudget`) deliberately reserves
    GTT headroom — on this 16 GB box it computes ~4126 MiB, reserving ~4 GiB —
    precisely so cached host buffers fit. Overriding to 6000 ate that reserve.
    (The earlier "forcing HOST_CACHED is unsafe" note was wrong:
    `HOST_COHERENT|HOST_CACHED` is spec-coherent; the engine already prefers it,
    cf. the comment at `Resources.cpp` "CPU reads most of these buffers back…
    very slow from write-combined memory". The issue is placement, not coherency.)
  - **CONFIRMED FIX: `APS5_HOST_IMPORT_MIB=5000`** (GTT used drops to ~6.5 GB,
    ~1.6 GiB headroom; the 248 MiB staging rounds to a 256 MiB pool capacity and
    is reused after first allocation). At 5000 the 248 MiB write-back ran **110×
    with `readback=1` and no stall**, the game blew past the old frame~490 hang to
    frame 562+, and the intro renders cleanly (Marvel Games logo,
    `shots/PPSA03671-20261119-055131.png`). `Tools/run.sh` now defaults to 5000.
    A code safeguard (force cached on the readback staging, and/or cap the import
    budget to preserve the GTT reserve) is the robust follow-up so a high override
    can't silently defeat the cached intent.
- Budget 7000 MiB imports more but an 816 MiB sparse bind then fails
  (`radv/amdgpu: Not enough memory for command submission` → device lost).
  Higher import budgets also exhaust GTT (above); ~5000 MiB or the default
  (~4126) leaves headroom for cached write-back staging on 16 GB.
- **Blocker 3 (FIXED): dropped one-shot BDA stores → GPU hard-recovery / device
  lost near frame ~600.** With budget 5000 + v3 windows the game died with
  `radv/amdgpu: … context is lost … guilty of a hard recovery` → `vkQueueSubmit
  -4`. `APS5_GPU_CHECKPOINTS=1` (AMD buffer markers) localized it to a **compute
  dispatch indirect** (program `0x9d7a500` variant `0xb56`, args `43720,1,1` from
  `0x122685ea80` — sane). It hung the token after an identical dispatch finished
  → data-dependent. Immediately before: a flood of **sequential BDA Permission
  faults** (`0x118c700000`→`0x118ca00000`, instruction `0x84`, compute) on a ~1 GiB
  writable **heap mirror**. A shader writes the buffer sequentially; the v3
  reactive grant is always one 64 KiB window behind the frontier, so each
  address's **first (one-shot) store is dropped**, corrupting data the dispatch
  reads.
  - **Fix (verified): grant Write to the whole writable mirror/copy**
    (`GuestBufferMemory::addressWritable`, under `APS5_MIRROR_BDA_WRITES=1`) so
    stores land in the mirror instead of faulting. Result: **faults=0, grants=0,
    no hard recovery** (`Logs/debug-20261119-060631.log`); the game passes the old
    crash and renders the intro cleanly (frame 572+,
    `shots/PPSA03671-20261119-060945.png`). The earlier device-lost runs
    (`…054822`, `…055459`) had `hard recovery=1`; this run has 0.
  - Latent gap (not yet manifested, not on the critical path): `writes` is fed by
    `AddWritable` (shader V# write tracking) **and** BDA fault windows
    (`noteMirrorBdaWrites`). V#-written copies still write back (1360 `[bigbuf]`
    write-backs with faults=0). But **BDA-table stores** (the heap mirror above)
    are not V#-tracked; with no faults they add no `writes`, so their mirror bytes
    may not reach guest memory (GPU reads correct, CPU reads stale). Clean fix:
    feed `writes` from the **written-page record** (`BdaAbi::ForEachWrittenRange`,
    already consumed by `markWrittenPages`→`MarkPossiblyWritten`). Caveat: that
    record holds only **2048 chunks × 128 KiB = 256 MiB of distinct written chunks
    per use**; a larger sequential write in one dispatch overflows
    (`markWrittenPages` throws). No overflow seen through the intro. No v1-OOM
    risk from the permission change (it doesn't add to `writes`).
- **Blocker 4 (FIXED): nested bindless sampler descriptors — a
  documented, substantial shader-recompiler gap.** Whole-region Write unmasked it:
  compute shader `0x11d049aa00` now fails to recompile with
  `GetSamplerResource dword 0 is not a valid runtime value; chain:
  ReadConstBuffer@0xb600(GetBufferResource(LoadAddressU32@0xb5f0(GetAddressResource(
  ReadConstBuffer@0x2454(GetBufferResource(ReadConst(GetSrtResource,…)),…)))))`.
  A sampler descriptor (S#) is read from a buffer whose address is itself read
  from another buffer (multi-level indirect / bindless). `ResourceTracker::
  GetHandle`→`ValidateSource`→`SrtWalker::ValidateRuntimeValue` rejects it because
  the outer `ReadConstBuffer` is not a "raw read" (`IsRawRead` requires
  `memoryInfo[].kind == ScalarBuffer`; a pointer-loaded buffer is not). This shader
  appears in all logs but only throws here — the device-lost runs crashed before
  compiling it at use.
  - This is the **documented** limitation in `docs/dev/debt/shader.md`: "nested
    sampler columns and deeper buffer nesting remain refused" (nested image
    tables entry), and the descriptor-web entry (non-rebuildable S#/T# dwords from
    buffer memory). It is a real feature, not a bring-up tweak: per AnyPS5
    conventions it needs a general implementation plus hardware-oracle (PS5 /
    RDNA2) measurement, and touches the SRT snapshot machinery in
    `ResourceTracker`/`ResourceMaterializer`/`SrtWalker`. Diagnostic run
    `Logs/debug-20261119-063129.log` (annotated chain) confirms: every memory read in
    the chain is raw (`ScalarBuffer`/`ScalarAddress`, `raw=1`); the refusal is the
    `Phi[inv=0]` cluster in the offset of the `ReadConstBuffer@pc=0x2454` pair —
    loop-carried phis, i.e. the descriptor index varies per loop iteration, which
    per-dispatch specialization cannot bind. `CollectDescriptorPhis` stops at memory
    reads, so the descriptor-web split never sees these phis either.
- **Blocker 4 resolution (2026-11-19, nested-sampler planner, commit
  `f6f17a6106`):** extended the
  existing nested-image-table planner in `ResourceTracker.cpp` instead of adding
  a new mechanism: a nested child column read at an immediate offset now binds
  one record (stride 4, key 0, no key domain) for T# **and S#** (direct
  single-record columns still refused); the exclusive-use check is relaxed to
  "every use of the V# is a scalar read" (the target shader's loaded V# dwords
  also feed `ShiftRightLogical32` bitfield extraction); parent columns are
  deduped via `FindTableColumn`; reads feeding unplanned consumers keep their
  original handle (`m_retainedTableHandles`, argument rewrite skipped), and
  planning-only marking now requires the whole memory-index user set planned
  and non-retained. `ResourceMaterializer.cpp`: the sampler loop's `hasIndirect`
  also fires when the column's heapSource itself has a tableColumn (matches the
  image logic). Temporary plan/chain diagnostics were stripped before commit.
  - **In-game validation:** the 07:31 run compiled `0x11d049aa00` at use and
    dumped the full 12 MB `game/shader_11d049aa00.req` (360239 captured memory
    regions — resource capture only happens after a successful prepare); the
    07:34 run at `APS5_HOST_IMPORT_MIB=3500` loaded it from cache and the intro
    advanced PS Studios → Marvel Games to frame ~1006 with no resource-analysis
    failure (`Logs/debug-20261119-073455.log`). Offline, resource analysis passes
    on `shader_11d049aa00.prepare.req`; replaying the full `.req` hits a
    separate pre-existing replay-tool gap (the computed `s_swappc_b64` target at
    pc 0x2470 needs runtime specialization replay lacks), so `--materialize`/
    `--spv` on the captured req remain future work.
  - **Test gate (AGENTS.md):** 54 focused tests (image tables / samplers /
    nested table calls / bindless / descriptor webs + 3 recompiler unit tests),
    `main` (`work/anyps5-main`, origin/main `7c836568c8`) vs the change, layer
    1.4.363, `ANYPS5_REQUIRE_VULKAN=1 ANYPS5_NO_SHADER_CACHE=1`: **identical
    results — 52 passed / 1 failed / 1 skipped on both**; the one failure
    (`agc_driver_image_table_packed_guards`, "unrecoverable packed table format
    was not poisoned") fails identically on main — pre-existing on this host.
    0 `VUID-` errors in either log; 54 layer inserts each, no missing-layer
    lines. Logs: `/tmp/opencode/tests-main.log`, `/tmp/opencode/tests-change.log`.
    (First change-side run showed 12 "failures": 11 were unbuilt skip-stubs
    outside `ANYPS5_AGC_EXECUTION_TESTS`, fixed by extending the list.)
  - Debt fragment `wolverine-nested-sampler-columns.md` changes the nested
    image-tables entry; console (gfx1013) equivalence unmeasured — no PS5/RDNA2
    oracle for this path.
- **Blocker 5 (CURRENT FRONTIER): host OOM during content load.** With the
  shader gap closed the game advances past the intro into level/content
  loading, and host anon memory grows ~80 MiB/s (RssAnon 2.6 → 6.2 GiB in 45 s
  in the 5000 MiB run) until the kernel OOM-kills the game
  (`oom_score_adj=200`; ~27 GiB committed = 7.7 GiB anon RSS + ~20 GiB swap).
  - `APS5_HOST_IMPORT_MIB=5000`: cold run OOM 07:21:21 before dispatch
    (`Logs/debug-20261119-071455.log`); warm run OOM ~4 min
    (`Logs/debug-20261119-072722.log`) — the cold-recompile spike is not the
    sole cause.
  - `APS5_HOST_IMPORT_MIB=3500` (GTT usage 2838 vs 6169 MiB; GTT is system RAM
    on this discrete GPU, so the lower budget frees host RAM): intro healthy
    (anon ~1.5–1.7 GiB, available ~5 GiB), frame ~1006, then OOM 07:48:58
    during content load (`Logs/debug-20261119-073455.log`). 3500 is safe for
    blocker 2's write-back staging (≤5000 leaves headroom, measured above).
  - **Attribution (2026-11-19, LD_PRELOAD interposer + gdb syscall-catch):** the
    growth is entirely **host-side** (0x7f… addresses), in ~128 MiB-aligned
    fully-resident anon slabs that merge into one ~7 GiB VMA
    (`flags[rd wr mr mw me ac sd]`, **no `dd`/DONTDUMP**). Guest demand is tiny:
    `APS5_TRACE_MEMORY` shows only ~113 MiB of guest anon maps; guest anon RSS
    stays ~12 MiB. Guest direct memory is **memfd-backed** (`memfd:direct memory`,
    RssShmem ~1.7 GiB in the intro) and its RSS collapses to ~0 during the burst.
    - Not mimalloc arenas: `libmimalloc.so` is **not mapped**; the
      `mimalloc: process init` line is the game's own statically-linked mimalloc
      (`kMiMalloc` string in `wolverine.elf`). `libmimalloc.so` is only loaded via
      the opt-in `APS5_MIMALLOC` re-exec (`MimallocRestart.cpp`).
    - **Decisive:** gdb `catch syscall mmap` during the burst shows the growth is
      **1 MiB anonymous `MAP_PRIVATE` blocks allocated by glibc `malloc`
      (`mmap64 → _int_malloc → sysmalloc`) on behalf of `libvulkan_radeon.so`
      (RADV)** — i.e. the Vulkan driver's CPU-side memory during content load,
      not guest demand or AnyPS5 heap mirrors. RADV is stripped and
      debuginfod.debian.net has no debuginfo for this build (404), so the exact
      RADV function is not yet named; the backtrace is a RADV worker thread.
    - Tooling: `Tools/memmon.sh` (CSV + smaps VmFlags via `Tools/smaps-sample.py`),
      `/tmp/opencode/bigmmap.c` (LD_PRELOAD mmap/mremap/mprotect/munmap interposer
      with backtraces), `/tmp/opencode/bt-decode.py` (decodes prx frames via
      `game/libs` `.dynsym`→`.symtab`), `/tmp/opencode/catchmmap.gdb`.
    - **Follow-up (same day):** the allocating thread is a **game worker
      (`qworker 0x0`)** inside RADV, not a driver thread. Deep backtraces +
      disassembly of the stripped RADV (offsets `0x4adb95` malloc caller,
      `0x6fd330` recursive walker) show a **NIR control-flow-tree walk that
      creates instructions** (malloc + `exec_list` insert + parent pointer) —
      i.e. NIR construction/cloning during shader compilation. The 64 MiB mmaps
      are **glibc `new_heap` arena heaps** (the "128 MiB-aligned slabs" are
      merged adjacent 64 MiB heaps); 128 MiB mmaps are direct large mallocs.
    - **VkPipelineCache ruled out as the sole cause:** an experimental
      `APS5_NO_VK_PIPELINE_CACHE=1` knob (skip `Graphics::PipelineCache`
      creation; all consumers already handle null) still OOM'd identically at
      t≈830 with the same RADV backtraces. Graphics `VkShaderModule`s are
      destroyed after pipeline creation (`Pipeline.cpp`), compute likewise.
    - **glibc tuning run: OOM again** (`MALLOC_ARENA_MAX=2
      MALLOC_MMAP_THRESHOLD_=131072 MALLOC_TRIM_THRESHOLD_=262144`; t≈855 in
      140448, t≈1140 in 151427 — burst timing varies run-to-run, the "Wind"
      intro scene streams content non-deterministically). A mid-burst gdb
      `call malloc_stats()` reported 2.45 GiB in-use vs 7 GiB RssAnon, initially
      read as "~4.6 GiB outside malloc". **That gap was a measurement artifact**
      (incomplete `call` snapshot at the OOM edge); smaps ground-truth below
      shows the anon RSS *is* glibc malloc.
    - **DEFINITIVE attribution (run 151427, kernel-level gdb catch + smaps):**
      the grower is **glibc malloc arena heaps from RADV shader compilation**.
      `Logs/smaps-20261119-151427-1161.txt` shows ~30+ perfectly
      **128-MiB-aligned contiguous RW-anon VMAs** (`7f1548000000`→`7f1460000000`,
      ~4 GiB, `flags[rd wr mr mw me ac sd]`) = merged adjacent 64 MiB `new_heap`
      heaps. gdb `catch syscall mmap` catches them created as 64/128 MiB
      `PROT_NONE` via `mmap64 → _int_malloc → sysmalloc → new_heap →
      libvulkan_radeon.so` (game `qworker` thread 50), then committed RW.
      **gdb gotcha:** a `$rax == 9` guard on the catchpoint silently filters
      *every* stop (0 hits); the working condition is on `$rsi`/`$r10` only
      (`/tmp/opencode/catchanon.gdb`, `catchblind.gdb`).
    - **Ruled out definitively:** raw guest syscalls — raw-binary disassembly
      (`objdump -D -b binary -m i386:x86-64`, the ELF has no `.text` section so
      `llvm-objdump -d`/`-D --start-address` silently disassemble nothing) of
      the 99 MiB eboot text gives **36005 `ud2`, 0 `syscall`** (all trapped);
      sub-16 KiB anon mmaps (gdb 4–16 KiB catch = **0** during burst); mremap /
      brk = 0; private-file COW (all host memfd aliases `MAP_SHARED`, private
      file maps `PROT_READ`). The interposer v4 (`/tmp/opencode/bigmmap.c`,
      lazy-init, wraps `syscall()`) saw no host anon PLT mmaps during the burst
      because the heaps go through glibc-internal `__mmap` (not PLT-interposable).
    - **Mechanism:** RADV NIR construction during content-load shader/pipeline
      compilation allocates GiB via glibc malloc; `MALLOC_ARENA_MAX=2` funnels
      all compile threads into 2 arenas whose 64 MiB heaps grow monotonically
      and are **never returned** (non-main arena heaps aren't auto-trimmed;
      `MALLOC_TRIM_THRESHOLD_` only trims the main brk top). Snapshot
      in-use≈system → mostly **live peak compile set** + heap ratchet. RSS
      ratchets to ~7 GiB → global OOM (15 GiB RAM + 25 GiB swap box,
      `oom_score_adj=200`).
    - **Fix test in progress: `APS5_MIMALLOC=1`** (run 153846; `libmimalloc.so`
      re-exec preload via `MimallocRestart.cpp`, `MIMALLOC_PURGE_DECOMMITS=1`
      returns freed pages to the OS). If live retention dominates, next levers:
      bound concurrent pipeline compilation, evict the never-evicted
      `computePipelines` map (`VulkanDevice.cpp` ~730), or VRAM-first placement.
    - **mimalloc result (154146/160545): fixes the gradual ratchet, residual
      spike remains.** anon held ~1.5–1.9 GiB for 700–800 s (glibc climbed to
      7 GiB), then a **sudden ~4 GiB live spike** at deep content load
      ("PrepareSrgbOverlay") still OOM'd (t≈780–900, varies). gdb caught the
      spike: a single **4096 MiB** `MAP_ANON|MAP_NORESERVE` mmap via
      `mimalloc _mi_malloc_generic → libvulkan_radeon.so +0xadb95` — the *same*
      RADV NIR walker. So a pathological shader's NIR (or several compiling at
      once) reserves GiB. **Interposer + mimalloc deadlock:** mimalloc allocates
      OS memory via public `mmap` PLT → re-enters bigmmap `mmap`→`lazy()`→
      `pthread_once` (same thread) → hang at init; drop the interposer when
      `APS5_MIMALLOC=1` (glibc uses hidden `__mmap`, never re-entered).
    - **Concurrency-cap attempt FALSIFIED (162556/164226).** The registration
      prebuild pool defaults to `max(2, hardware_concurrency/2)` = **10 threads**
      on this 20-core box (`APS5_PREBUILD_THREADS`); registration-prepare memory
      budget defaults to **RAM/2 ≈ 7.5 GiB** (`APS5_REGISTRATION_PREPARE_COMMIT_GB`).
      Capping `APS5_PREBUILD_THREADS=2 APS5_REGISTRATION_PREPARE_COMMIT_GB=5` did
      **not** stop the spike (still ~7 GiB anon, t≈780–860, "PrepareSrgbOverlay").
      The spike is **draw-time first-use preparation** (`SourceHandleFor` →
      `PrepareDeferredAbis`, unbounded across draw threads), not the registration
      prebuild pool; and it is a **few monster shaders**, not a cold-compile storm
      (deep-content shaders are already cache hits; only ~55 "no artifact
      prepared" per run).
    - **DEFINITIVE two-source spike (gdb catchspike2, run 164226):**
      (1) **RADV NIR construction** — thread 54 reserves mimalloc arenas
      2 GiB×16 + 4 GiB×2 via `_mi_malloc_generic → libvulkan_radeon.so`
      (the monster shader's NIR). (2) **`GuestBufferMemory::copyRegion` host
      write-back shadows** — thread 21 allocates `std::vector<std::byte>` 1 GiB×4
      via `ShaderResources::buildComplete → UploadFinish → copyRegion`
      (`GuestBufferMemory.cpp:7050` `region.uploaded.assign(...)`). These are the
      **write-back diff baseline** for writable buffers that took the **host-copy
      fallback because their import was refused**; `region.uploaded` is **never
      cleared** (lives as long as the region/build; erased only on rebuild at
      5590/6520) → ~4 GiB of persisting host RAM. Import refusals are budget-driven
      (`budgetRefusals`, `stillRefused`: pinned total ≥ `APS5_HOST_IMPORT_MIB`=3500);
      imports are `VK_EXT_external_memory_host` (host/GTT memory by definition,
      `hostHeapIndex` :2045 picks the largest non-DEVICE_LOCAL heap).
      `APS5_STAGING_SHADOW_MAX_MIB` bounds **device-local (VRAM) staging shadows,
      NOT these host `uploaded` vectors**.
    - **`RADV_DEBUG=noopt` attempt FALSIFIED (170218):** identical spike. So the
      RADV explosion is in **NIR construction (spirv_to_nir), not the opt passes**.
      (This PikaOS Mesa 26.3.0 build prints no "Enabled debug options" line, even
      for a bogus flag — absence of the print is not evidence of rejection.)
    - **Diagnostic (172038, `APS5_PROFILE_DRAW=1`): the host-copy fallback is ALL
      "outside imports"** — 63000 CPU-copy ops / ~214 GiB cumulative churn, 0
      snapshots, 0 misaligned; dominated by guest granules `0x11a0000000`
      (130 GiB), `0x1140000000` (41 GiB), `0x11e0000000` (28 GiB). These big
      buffers are never imported → host-copied every use with a persisting
      duplicate `uploaded` shadow (~2 GiB/region: copy buffer + diff shadow).
      Uploads line: **50 s import-lookup + 52 s guest-read cumulative** — this
      churn is also a major FPS bottleneck. Staging (6658–6680) only applies to
      regions already in an import, and `APS5_STAGING_SHADOW_MAX_MIB` defaults to
      ~960 MiB so a 1 GiB buffer can never stage. `APS5_WRITTEN_SHADOW_*` is a
      different ≤8 MiB BDA-staging mechanism, not these vectors.
    - **Import-budget raise attempts (env-only):** `APS5_HOST_IMPORT_MIB=6500`
      (173842) **aborted at t≈28** — pinning 6 GiB exhausted the shared GTT/host
      heap (usage 7039/7780) → a 64 MiB dma-buf import for command submission
      failed `vkQueueSubmit (-4)`. `=5000` (174007) left dma-buf headroom and cut
      host-copy churn (11000 ops/37 GiB) but **raised baseline anon (~2.9 GiB)**
      and the RADV spike still OOM'd, now **earlier (t≈301) at a different phase
      ("Anim Vert Ziva")**. Conclusion: the **RADV NIR monster-compile fires at
      multiple content-load phases** and total demand (guest + NIR + copies)
      exceeds this 15 GiB box; import-budget tuning only reshuffles scarce GTT.
    - **Env-only levers exhausted.** Remaining fixes are invasive AGC/recompiler
      changes (full focused-test gate): **VRAM-first guest-buffer placement**
      (host-visible 16 GiB BAR; frees GTT + host RAM, removes the host-copy
      fallback and its FPS churn — the Kyty approach) and **identifying/bounding
      the monster shader's NIR** (recompiler pathology or compile-memory cap).
      Push still blocked on gh re-auth.
    - **Monster root cause FOUND offline (2026-11-19, no run needed).** The warm
      SPIR-V cache holds **447 entries >1 MiB**; the largest is **bound=820395
      (820k SSA IDs), ~17 MiB SPIR-V, 928802 instructions, 62502 basic blocks in
      ONE function, 125 OpSwitch, 246 loop-merges, 114408 OpSelect, 56037
      OpIEqual, 81883 OpBitcast** (5 identical-size copies = one guest shader
      under 5 resource states). It samples images heavily (4774
      OpImageSampleExplicitLod), so it is not pure compute. Cause:
      `GraphBuilder.cpp:1771-1794` lowers each computed `s_swappc_b64` **table
      call**'s N targets into a **linear chain of N comparison blocks**
      (IEqual+Select+Branch each); ~125 calls x ~500 targets ~= 62500 blocks.
      Targets map to existing shared blocks (`:1208`), so the cost is the
      selector chain, not inlined bodies. General fix = compact `OpSwitch` /
      binary-search lowering, but that spans GraphBuilder+Structurizer+
      SpirvBackend (deep, high correctness risk). The 1.29M/1.6M-word shaders in
      the log already have **pipeline-cache hits (5-6 ms)**; the 4.4M-word
      monster OOMs in RADV `spirv_to_nir` **before** its pipeline can be cached,
      so it recompiles every run, and it **cannot be materialized offline**
      (computed swappc needs runtime specialization).
    - **`APS5_FORCE_STRUCTURIZER_FALLBACK=1` is NOT viable.** It collapses the
      splitting explosion but flag/predicated structurization makes the
      **videoout** compute shader `0x11d0323c00`'s sampler appear runtime-
      selected -> hard abort `DescriptorBindingBuilder::Populate unnormalized
      guest sampler samples an image selected at run time` (the image-table
      debt, `ResourceMaterializer.cpp:2523`) at t=31. Isolated: NO_SHADER_CACHE
      *without* the fallback runs fine, so the fallback itself is the trigger.
      The monster also samples heavily, so the fallback would likely break it
      too.
    - **`uploaded` host-shadow mechanism mapped.** `copyRegion`
      (`GuestBufferMemory.cpp:7050/7061`) duplicates the copy buffer into a
      separate `std::vector<std::byte> region.uploaded` **only for `written`
      regions**; `WriteBack` (`:7992/8002`) diffs GPU output against it
      (`storeChanged ... WriteChangedKeepingGuest`) to preserve concurrent CPU
      writes. The copy buffer is the GPU's working buffer (overwritten), hence
      the duplicate. `written` regions are never upload-cache hits (`:7003`
      `cacheable = ... && !written`), so they always re-assign `uploaded`;
      clearing it post-WriteBack is safe but does NOT cut the in-flight peak
      (gdb: 4x1 GiB live in one buildComplete). The device-local **staging**
      path (VRAM shadow, no host baseline) already exists but **requires an
      import** (`UploadPrepare :6645 findImport`; entry==nullptr -> skip) and is
      size-capped (`stagingWanted :6479`, `writtenShadowMax` default 8 MiB
      discrete / 256 MiB swept; `liveShadowLimit` ~1 GiB). The big granules are
      **outside imports**, so staging cannot reach them; importing more is
      GTT-constrained (budget raises already falsified). Robust fix = give big
      written non-import regions a **device-local working buffer** (keep the
      host copy buffer as the baseline, drop the `uploaded` duplicate): frees
      ~4 GiB anon (the larger OOM source) + removes host-copy churn. Invasive
      AGC change, mirrors staging, needs the focused-test gate.
    - **PATH B implemented as a placement swap (`vramWork`, run 200717).** Rather
      than the invasive staging-style rewrite, `copyRegion` keeps the region an
      ordinary copied write (no `gpuCopy`/`deviceLocal` flags, so reuse,
      `HasCopiedWrites` and write-back tracking are unchanged) and swaps memory
      placement for written non-sparse non-import regions ≥8 MiB
      (`APS5_VRAM_WORK_MIN_KIB`, disable `APS5_NO_VRAM_WORK`): the GPU working
      buffer `region.buffer` goes to host-visible device-local VRAM (BAR, memory
      types 3/4) and the diff baseline `region.workBaseline` to a cached GTT
      buffer. Upload reads guest→baseline(GTT)→memcpy→buffer(BAR) (no CPU read of
      the aperture); `RecordCopyBacks` already GPU-reads-back the written
      sub-ranges of a `writableCopy` (code=6), and `WriteBack` diffs readback vs
      the cached baseline. The `copyReadbackMinBytes` floor is waived for these
      regions so a readback always exists. Net: the working buffer's ~4 GiB leaves
      system RAM for VRAM, the anonymous `uploaded` duplicate is gone, and both
      diff operands are cached. **Result: the early monster NIR spike now fits
      (anon peak ~3.0 GiB vs 7+ GiB OOM), the uncached-read present stall is gone
      (14 presents/10 s vs 1/10 s for a BAR-baseline-only attempt), and the intro
      renders cleanly through Insomniac to active rendering (RenderFrameIndex 900,
      722 flips, 0 device-lost/hard-recovery).** A BAR-baseline-only attempt
      (baseline in uncached VRAM, working buffer still GTT) fixed the OOM but
      re-introduced the ~8–17 MiB/s uncached diff-read present stall — the baseline
      must stay cached. Focused-test gate: 54 tests identical to same-base main
      (52 pass / 1 pre-existing fail / 1 skip), 0 new VUID-, layer inserted 55×.
    - **Remaining OOM (run 200717, t≈872): the monster shader NIR, not baselines.**
      Past the intro, compute shader `0x11d049aa00` recompiles at first use
      (3,094,226 SPIR-V words, 360,238 captured regions) and its RADV
      `spirv_to_nir` adds ~4 GiB anon (1731→7041 MiB at t≈751) on top of the
      ~3 GiB gameplay baseline → global OOM (anon-rss 7.3 GiB). `vramWork` removed
      the uploaded-shadow source; the monster NIR is now the sole OOM cause and
      the next frontier (compact OpSwitch/table-call lowering in GraphBuilder, or
      a compile-memory cap). Lowering `APS5_HOST_IMPORT_MIB` to 2000 to free GTT
      was counterproductive (run 202620): fewer imports force more host copies
      whose baselines stay anon, raising early anon to ~3.5 GiB. The monster OOMs
      before its pipeline caches, so it recompiles every run; finishing
      `spirv_to_nir` once with enough headroom would cache it for warm runs.
    - **Monster structure decoded offline (no game run needed).** The guest code
      is tiny: **11,620 code words** (~2,905 instructions), wave32, compute
      32×1×1, but **360,239 captured memory regions** and a data-dependent
      `s_swappc_b64` at PC 0x2470 that is **not statically resolvable** — so
      `agc_shader_replay` (plain and `--materialize`) cannot recompile it offline;
      the swappc target needs the runtime capture. The SPIR-V was instead
      extracted straight from the shader disk-cache entry
      (`game/shader_cache/3f664b26f3090461/ccd5f4c0….bin`: 48-byte header + key +
      aligned payload; payload = u32 runtimeAbiVersion(14) + u64 word-count + raw
      words; `ShaderDiskCache.cpp` `encodeArtifact`/`Reader::Spirv`). The prepared
      module is **4,418,498 words / 928,338 instructions** (materializes to the
      3,094,226 words seen at dispatch). Opcode census: **62,502 OpLabel (blocks),
      22 OpFunction, 56,037 OpIEqual, 20,203 OpBranchConditional, 20,068
      OpSelectionMerge, 53,341 OpPhi, 42,121 OpBranch, only 125 OpSwitch**, max
      selection nesting ~30. So the explosion is the **swappc/jump-table
      comparison-chain dispatchers** (one `IEqual`+conditional block per call
      target), not deep nesting. The backend already emits OpSwitch elsewhere
      (`SpirvDescriptors.cpp:300`, `SpirvAluEmitterRegisters.cpp:75`,
      `SpirvImageEmitter.cpp:2555`) and `Terminator` carries unused
      `indirectSelectorValues/Targets` selector-switch fields
      (`GraphBuilder.cpp:1771` instead builds a linear comparison chain; jump
      tables are capped at 256 entries by `resolveJumpTable`/`resolveDwordJumpTable`,
      so the ~62.5k blocks come from many swappc callees). Compact switch lowering
      of these chains would cut the SPIR-V several-fold and the RADV NIR with it —
      the real fix and a compile-FPS win, but invasive (GraphBuilder swappc
      lowering + structurizer + SPIR-V emission; needs the focused gate and a
      shader-cache re-key). Extractor + census: `/tmp/opencode/monster/extract.py`,
      `monster.spv`.
    - **CORRECTION — the dispatch chain is NOT the bulk; OpSwitch-on-dispatch
      won't fix it.** Per-function census of `monster.spv`: **one function (id
      168) holds 61,983 of the 62,502 blocks (99.2%)** — 53,238 OpIEqual, 20,056
      OpBranchConditional, 19,942 OpSelectionMerge, 53,225 OpPhi, 125 OpSwitch;
      the other 21 functions are ≤82 blocks. The `IEqual` operands are diverse
      (top operand in only 20.6%; ~8 hot registers in thousands each), i.e.
      callee-code registers, not one dispatch selector. The guest disassembly
      (`agc_shader_replay --asm`) shows **only ONE `s_swappc_b64`** (0x2470) in
      7,502 instructions, and `ReadTableCallees`
      (`ShaderRegistry.cpp:1052`) **caps callees at 64 per table call**
      (`limitCallees=64`, dedup via `std::set`, throws above 64; the throw is
      re-thrown at :1181, no uncapped fallback) — the monster compiled, so ≤64
      callees. Conclusion: the giant function is **~64 large callees (~970 blocks
      each) inlined by `LinkCalls` (`GraphBuilder.cpp:1687`)**, not a big
      comparison chain. Lowering the ≤64-case dispatch to OpSwitch would save
      <1% of blocks. The real levers are (a) emit callees as separate SPIR-V
      functions / `OpFunctionCall` instead of inlining (RADV/ACO compiles
      per-function → far lower peak NIR, also a compile-FPS win; major recompiler
      change), (b) prune unused callees at materialization (runtime
      specialization), or (c) a memory-headroom / pipeline-cache-prime interim so
      the single giant compile fits once and caches. The earlier "compact
      OpSwitch lowering" plan targeted the wrong cost.
    - **Monster fully decoded offline (temporary `--regions` replay extension,
      since reverted; data in `/tmp/opencode/monster/`).** The single table call
      (pc 0x2470, targetReg s14, descriptor in a buffer at userData s12+144)
      points at a **360,000-entry call table** (16-byte stride, 5.76 MB, base
      0x118f58b900) that is **mostly zero** — only a few thousand non-zero entries
      resolving to **62 distinct callees** (this is also the source of the 360,239
      captured regions: each table entry is captured as an 8-byte run). Callee
      usage is skewed (top callee 537×, then 344×/309×/114×/49×, long tail of 1×).
      The swappc target is computed from `vcc_lo`/exec masks derived from per-lane
      comparisons → **wave-uniform but varies per workgroup**, NOT dispatch-uniform.
      `ReadTableCallees` already reduces the table to its distinct non-zero targets,
      so the callee set is minimal from static data. **Pruning unused callees is
      therefore blocked:** it needs the set of targets actually dispatched across
      workgroups (runtime observation), but compiling the monster to observe them
      is exactly what OOMs (chicken-and-egg); specializing to one callee would be
      incorrect. **Redundancy census of `monster.spv`:** 61,983 blocks but only
      4,669 distinct opcode-signatures (82.6% of blocks in signatures repeated
      ≥60×); adding constant values → 10,960 signatures, 63.2% repeated ≥60×. The
      repetition is at many scales (a trivial `OpBranch` block ×15,441; patterns
      ×2,620/×2,229/×1,533), i.e. within-callee repetition plus cross-callee
      similarity — NOT 62 byte-identical callees (only 0.9% of blocks sit in the
      55–70× "one-per-callee" band), so dedup-to-one won't collapse it. Callee code
      is read from live guest memory into SRT dependencies at prepare time (not in
      the `.req` capture), so it exists only in the cached prepared SPIR-V. Net:
      the monster is a genuinely large, highly redundant shader; the viable levers
      are redundancy elimination (block tail-merge / re-roll, invasive), callee
      function-splitting (invasive), or a headroom/cache-prime interim (fragile).
      Cheap headroom levers already falsified: import budget 2000/3500/5000/6500,
      BAR-baseline, demand-paged anon.
    - **Headroom-via-placement is infeasible; monster-skip diagnostic broke the
      frame-900 ceiling.** The user chose "free host headroom" (move GPU-only
      imports GTT→VRAM). Attribution at the OOM (run 200717, t=840–869): anon
      ~7.2 GiB, GTT ~5.1 GiB, swap ~20 GiB climbing, avail ~300 MiB. BUT imports
      are **zero-copy host-pointer / dma-buf views** of guest memory that already
      lives in host RAM (`createHostPointerImport` forces a coherent GTT type,
      `GuestBufferMemory.cpp:697/757`); they are not allocated buffers that can be
      placement-swapped. VRAM-first would need the copy-based staging routing the
      checkpoint avoided as high-risk. Instead ran the cheap reversible diagnostic
      `APS5_MAX_COMPUTE_SPIRV_WORDS=2500000 APS5_SKIP_REFUSED_DISPATCHES=1` (run
      20261119-214301): the monster (3,094,226 words) is **refused+skipped, no OOM**,
      and the game advanced **past frame 900 to frame 1011** — the monster is not a
      hard blocker to gameplay. It then died on a NEW, unrelated blocker (memory
      healthy, not OOM): `shader 0x11d0125d00 stage 1 (Vertex): buffer descriptor
      uses an unsupported type (buffer 18 V# 1125f000 c3200000 021bc3bf 91b00fac)
      first used at pc 0x1940`. Decoded: **TYPE=2, FORMAT=0 (Invalid), AddTid=1,
      IndexStride=1, Swizzle=1, stride=800, num_records=35M** (a typed reading would
      be 28 GB → implausible; it is a no-op descriptor). This is the **known,
      PS5-measured gap in `docs/dev/debt/shader.md:52`**: through TYPE 2/3 with
      FORMAT 0 or a valid format, stores write nothing (no fault) and **loads / GLC
      atomics leave the destination VGPR unchanged** (≠ null, which returns 0), so
      they throw. **Offline decode of the captured `shader_11d0125d00_failed.req`
      (run 20261119-220743, frame 1014; temporary throw-detail diagnostic, since
      reverted) FALSIFIES the "measured single-dword no-op" hypothesis:** buffer 18
      is `read=1, formatted=1, descriptorFormatted=1, scalar=0, atomic=0,
      gpuDesc=0`, accessed by **8 multi-component `buffer_load_format_*` loads
      (2/3/4 dwords, typed=0)** — none single-dword. That is squarely in the debt's
      UNMEASURED set (multi-dword/multi-component; a descriptor-formatted load with
      FORMAT 0 is invalid), so per AGENTS.md it must keep throwing and CANNOT be
      implemented without a PS5 measurement (no oracle available). The earlier
      "surgical measured no-op" is NOT this blocker. Even the measured single-dword
      case would be invasive: the no-op (dest-unchanged) must be expressed at the
      translation dest-write `Select(exec, loaded, old)` (BufferInstructions.cpp:93
      → OperandAccess.cpp:736, the only site with the prior VGPR value), gated by a
      word3 spec-constant predicate folded by SpirvSpecialization.cpp:534, plus a
      materializer admission that preserves word3 (zeroing gives return-0, wrong).
      **This is a hard wall for the implement-measured-gaps approach.** Next:
      gauge-scope run 20261119-223408 adds `APS5_SKIP_REFUSED_DRAWS=1`
      (DrawCapture.cpp:301) to skip this draw too, to count remaining blockers before
      gameplay. Monster-skip + draw-skip are INTERIM workarounds (drop rendering),
      not the chosen headroom fix.
    - **Gauge-scope result (run 20261119-223408, ran overnight ~7 h to frame ~1500,
      then stopped). Refined offline — it is NOT a GPU hang:**
      with both skips, only **2 distinct shaders are refused** (monster dispatch + the
      one UI vertex draw) and NO further compile failures. **Memory is healthy the
      whole run** (anon ~2 GiB, swap stable ~5.3 GiB, avail ~2.5–3.5 GiB, GTT ~5.5 GiB;
      memmon 8664 samples) — the monster-skip removed the OOM, no leak. The engine's
      `PushBuffer::WaitForFrame / ProcessReprojection / RenderThread::Sync timed out
      after 100ms` watchdog fires on EVERY 100-frame block since frame 0 (it is a
      slow-port symptom, not a hang); active handlers progress
      `ProceduralSceneObjectRegistry` → `GlobalIllumination` → `OcclDepthBufferUpdate`
      / `Early Skinning` / `Anim Vert Ziva` / `GBufferObjectIdUpdate` as the level
      (i33) loads. Frames advance 0→1500 but at ~tens of seconds/frame during level
      rendering (a severe PERF wall, not a stop). The screenshot is a **modal dialog**
      (X/O confirm-cancel icons + orange info triangle) with its **text almost entirely
      missing** (only a bottom sliver renders) on a **black scene** — broken UI/scene
      rendering, consistent with the skipped UI vertex shader + the 2D-array
      font-atlas fallback (`ShaderResources.cpp:851 firstLayerWords`, 2,097,152
      narrowings logged at power-of-2 thresholds). The game **waits at the modal for
      input**: `work/pad-input` = `286282445733832 16384 300` = one immediate CROSS
      (0x4000) press for 300 ms that fired at run start (file mtime Nov 18), so the
      late modal gets no input. `InputCommandFile.hpp` polls the file every 100 ms and
      supports an `APS5_PAD_TIMELINE` scheduled-event format → the modal IS dismissable
      by writing a fresh higher-sequence X press live. Heavy streaming churn: ~2.06M
      host imports refused (3500 MiB budget pinned full), texture-cache thrash.
      Remaining obstacles: (a) the UNMEASURED buffer-descriptor gap (no PS5 oracle),
      (b) broken UI/scene rendering (black scene + missing dialog text), (c) a severe
      gameplay-rendering PERF wall (CPU texture coherence — see profiling below, NOT
      skinning GPU execution), (d) the modal input wait. Playable is NOT near; this is
      a multi-class bring-up wall, not a short list of measured gaps.
    - **PERF-WALL PROFILING (run 20261120-060840, APS5_PROFILE_DRAW=1 +
      APS5_TRACE_SUMMARY_EVERY=30 + APS5_TRACE_SECONDS=0:300 triggered at frame ~300;
      trace aps5-trace-3699e98249b2-1683683.json.gz, 390 presents, digest via
      tools/trace_digest.py). AUTHORITATIVE — overturns the GPU-bound hypothesis:**
      frame p50 769.7 / p99 915.3 ms (~1.3 fps) but **GPU busy only 69.1 ms/present
      (9%)** — the wall is CPU-side, the GPU is ~90% idle. Dominant per-frame phases:
      **Vulkan.Dispatch.shader_resources = 630.7 ms/frame** (245986 ms total, 22069
      calls, avg 11 ms), Driver.Packet.memory_wait = 379.4 ms/frame (1890 calls, avg
      78 ms — CPU waiting on GPU flushes), Resources.Complete = 259.5 ms/frame,
      GpuMutex.wait.label = 184.8 ms/frame. Workers 0x0/0x20 ~100% busy; worker 0x28
      waits 100% (Driver.WorkerWait.dequeue_order — indirect-dispatch ordering);
      **Graphics.Copy.bytes = 489 GB / 300 s (1.63 GB/s), 66682 copies.** Shader
      compilation is NOT the cost (12200 dispatches: 7043 dispatch-cache hits, 5157
      recompile-cache hits, 0 evictions, recompile 1.5 s total). Inside
      shader_resources, the [guestmem] timed counters attribute it: **write-changed
      (storage write-back store) 87.7 s / 179 GB ≈ 85%** + read (sampled snapshot)
      16.1 s / 116 GB ≈ 15% (scaled to 300 s ≈ 246 s = shader_resources). [storage]
      write-backs by reason: **"memory access" dominates** (e.g. 346/4617.6 MiB per
      10 s), then sampled texture / written buffer range / readback before label;
      only **66 write-backs GPU-direct** vs hundreds via CPU store. [textures]:
      **5819 CPU snapshots vs only 6 host-imports**, 16837 stage-A fast hits / 835
      full lookups, **1.26M one-layer 2D-array fallbacks** (firstLayerWords,
      ShaderResources.cpp:851) + **1.38M dynamic-resolution variant substitutions**;
      storage images cache well (157141 hits / 223 created). Mechanism:
      ReadTextureSurface→GuestMemory::ReadCommitted = GuardRead + FlushGpuWrites
      (Recorder FlushForAccess hook, Recorder.cpp:1077) + copyCommitted; the hook
      stores pending GPU-written storage images to guest memory on access
      (StorageTexture::FlushPending, Texture.cpp:5246 — only PENDING images, erased
      after store, so NOT re-storing unchanged data; the 179 GB is genuine GPU-written
      data copied to guest on first CPU access). C4 skip (AccessKeptByCpu,
      Texture.cpp:6223) is mostly "unclassified" ([hooksync]) so stores happen
      conservatively. **Architectural conclusion: the cost is CPU memcpy coherence
      (non-unified memory model) while the GPU sits idle; the fix is moving copies to
      the GPU (zero-copy imports / GPU-direct write-back), but that is GTT-budget
      constrained (raising APS5_HOST_IMPORT_MIB falsified for device-lost/OOM, see
      above). NOT a quick knob.** Candidate levers (deep, correctness/budget
      sensitive): (1) targeted GPU-visible import of the HOT storage-image/texture
      guest ranges within budget (evict cold) so write-backs/reads go GPU-direct;
      (2) extend vramWork GPU-direct write-back staging to storage images; (3) raise
      snapshot cache retention to cut the 5819 re-snapshots; (4) reduce indirect-
      dispatch ordering serialization (worker 0x28). Any AGC change needs the focused
      gate + a trace_digest main-vs-change speed claim (AGENTS.md).
    - **GPU-DIRECT WRITE-BACK WIN MEASURED (run 20261120-065142, env-only
      `APS5_HOST_IMPORT_MIB=5000` vs baseline 3500, monster skips ON, same machine/
      scene; trace aps5-trace-3699e98249b2-1699358.json.gz, 259 presents from 382).**
      The GPU-direct write-back machinery ALREADY EXISTS: `StorageTexture::writeBackLayers`
      (Texture.cpp:7630) goes GPU-direct (GPU detile straight into the import buffer)
      iff the guest destination has a `HostImport` (`importSegments`/`HostImportFor`),
      else GPU-detile-to-scratch → CPU readback → CPU memcpy store (the 85% cost).
      Imports were starved purely by the 3500 MiB cap: baseline pinned 3500/3500 with
      **370319 imports refused (14.5 TB)** while the GTT heap reported 7790 MiB budget /
      only 5206–5622 used (~2.4 GiB real headroom above the cap). `importMaxBytes`=0
      (no per-import size cap), `rangeImportWindow`=64 MiB; refusal is
      `live+bytes > budget+evictable` (GuestBufferMemory.cpp:2435). An explicit
      APS5_HOST_IMPORT_MIB STAYS even if the heap report is lower (noteReportedBudget
      :2056) and auto-lowers only if vkAllocateMemory actually fails (state.ceiling).
      **At 5000: GPU-direct write-backs 1275 vs baseline 66 (~19×).** Steady-frame
      (248 presents, excluding the content-load stall at presents 638–640):
      **frame p50 329 / p90 356 ms vs baseline 770 / 800 (~2.3×)**;
      shader_resources **630→208 ms/frame (3×)**, memory_wait 379→162 (2.3×),
      Resources.Complete 259→48 (5.4×); Graphics.Copy 50→33 GB/interval. GPU busy
      ~95 ms/present (still ~70% idle → more headroom remains). The earlier 5000
      falsification was the **monster NIR OOM** (t≈301 "Anim Vert Ziva"), NOT GTT —
      monster is now skipped so that cause is gone; run reached **frame 1055** (past
      the 900 region), 0 device-lost / 0 OOM. **CAVEAT — memory headroom traded:**
      GTT peak **7441/8222 MiB**, avail min **648 MiB** (baseline gauge had 2.5–3.5 GiB),
      swap peak 5761 MiB; survived but close to the edge at content-load peaks.
      `Tools/run.sh:22` already defaults to 5000 — the baseline profiling run used 3500
      unnecessarily; **use 5000 (run.sh default) now that monster is skipped.** This is
      the chosen GPU-direct lever realized env-only; the DURABLE fix to regain headroom
      is targeted storage-destination import prioritization within a safer budget or
      VRAM-first placement (frees GTT, the Kyty approach), not a blanket raise.
      Remaining steady wall: shader_resources 208 ms/frame (sampled textures still CPU
      snapshots — only ~6 sampled imports; budget went to storage write-back destinations),
      memory_wait 162, worker-0x28 dequeue_order wait ~346 ms/frame (indirect ordering).
    - **SNAPSHOT CACHE RETENTION — partial win, steady wall FALSIFIED (run
      20261120-075313, env-only `APS5_TEXTURE_CACHE_MIB=4500` on top of imports 5000;
      trace aps5-trace-3699e98249b2-1717227.json.gz, 245 presents from 422).** The
      sampled cache (ShaderResources.cpp `Textures()`, key=texture descriptor words
      MakeTextureKey:164, hit rule :1252 = keys match AND unchanged()/kept()/
      equalsCommitted()) was full at its dynamic ~3000–3300 MiB VRAM budget:
      [texture-cache] **"used uncached" 8539–12260/10 s** (admitTexture:390 refuses
      admission, the texture pays readSnapshot:1331 EVERY lookup) while **"found
      changed" only 0–5/10 s** (cached snapshots rarely invalidate). The budget is
      **VRAM-backed** (device-local heap 1, SampledTextureBudget:799), NOT GTT/anon;
      large snapshots >256 KiB upload to VRAM staging and park the CPU bytes (:1320).
      `APS5_TEXTURE_CACHE_MIB` forces a fixed cap for sampled AND storage (storage
      working set ~1963 MiB, won't balloon). **At 4500: "used uncached"→0, VRAM used
      9059/16368 MiB (safe).** Result vs imports-5000 default-cache: **steady p50
      329→322 / p90 356→353 ms = UNCHANGED** (steady shader_resources still ~208
      ms/frame; [guestmem] read 3.1→3.2 s, write-changed 43.7→46.0 s = unchanged).
      **Retention does NOT break the steady-render wall** — the steady cost is
      non-imported storage write-back CPU store + sampled reads, not cache admission.
      The high "uncached" was concentrated in CONTENT-LOAD phases: **load stalls shrink
      (max 122305→90551 ms −26%, 2nd 73166→28166 −61%, 3rd 55334→26306 −52%, p99
      55334→26306 −52%), Graphics.Copy 532→407 GB −23%**; run reached frame 1205 vs
      1055 (faster load progress). Memory: GTT peak 7294/8222, avail min 778 MiB, swap
      peak 5217, 0 device-lost. VERDICT: optional load-phase improvement (VRAM-safe),
      NOT a steady-FPS fix; the durable steady-wall lever remains VRAM-first import
      placement (more GPU-direct write-backs without eating GTT) / indirect-ordering.
    - **GAMEPLAY-REACHABILITY PROBE (run 20261120-081637, imports 5000 + texcache 4500,
      monster+draw skips ON, live pad via work/pad-probe APS5_PAD_TIMELINE).** With the
      perf wins the run reaches **frame 1074 in ~4.5 min** (vs gauge's hours), then
      **LIVELOCKS there**: RenderFrameIndex frozen at 1074 for 5+ min, **no presents**
      (screenshot trigger never consumed), screen **pure black**, **2 threads pegged
      100% CPU** (main + worker), import refusals climbing to **5.2 TB** (274972
      refused) — a CPU-busy retry loop, not a blocking wait and not a slow load.
      Injected X-presses (Cross 0x4000, sequence bump, start=0 fires immediately per
      InputCommandFile.hpp:46-58) do NOT dismiss/advance it; no scePad/sceMsgDialog/
      CommonDialog API calls appear in the log at the stuck point. The activity is
      shader preparation (stage-5 "prepared at use", rescache 1024→2048 "keys it
      evicted keep coming back") and the log shows **APS5_SKIP_REFUSED_DRAWS skipping
      draws that use shader 0x11d0125d00 (buffer 18 V# unsupported type)** — the SAME
      unmeasured TYPE2/FORMAT0 multi-component formatted-load gap
      (game/shader_11d0125d00_failed.req). CONCLUSION: the gameplay blocker is the
      refused UI/text shader 0x11d0125d00 — the modal/UI renders through it, it is
      skipped → black screen → the game busy-waits/livelocks at frame 1074. This is a
      CORRECTNESS gap (needs a PS5/RDNA2 oracle to implement buffer-18 TYPE2/FORMAT0
      loads), NOT a perf or input problem; the FPS wins do not address it. Pad timeline
      mechanism confirmed working (sequence bump loads events, started=now). Playable
      requires BOTH the durable perf fix AND this shader gap (no oracle available).
    - **KytyPS5 reference (user-supplied, ~/Downloads/kytyps5, build f6c16fd):**
      the emulator reaches Wolverine gameplay at 3–20 FPS on RTX 4080/5090 +
      32 GB boxes (Oct 2026 reports) — not playable there either. It uses the
      same memfd direct-memory backing + AMM emulation, compiles shaders and
      pipelines at boot with N threads, and reportedly fills the whole 16 GB
      VRAM (VRAM-first guest memory). Our dGPU has ~15 GiB VRAM mostly idle
      while host RAM OOMs; imports currently prefer the largest
      non-DEVICE_LOCAL heap (GTT, 8.22 GiB, `GuestBufferMemory.cpp` ~2045).
      VRAM-first placement is a candidate fix once attribution lands. Code
      cannot be copied (Kyty GPL-3.0 vs AnyPS5 GPL-2.0; AGENTS.md submodule
      rule) — behaviour study only.
    - Measured: a blocking `std::shared_mutex` writer lock acquires in ~1.3 ms
      under 8 continuous reader threads on this glibc (no writer starvation) —
      a future bounded-cache recycle can use `LockForSnapshot()` safely; the
      periodic saver's `TryLockForSnapshot` simply never wins mid-burst.
    - Tooling: `Tools/memmon.sh` (CSV + smaps VmFlags via `Tools/smaps-sample.py`),
      `/tmp/opencode/bigmmap.c` (LD_PRELOAD mmap/mremap/mprotect/munmap interposer
      with backtraces; note glibc-internal `__mmap` from malloc bypasses it —
      use gdb `catch syscall mmap` for those), `/tmp/opencode/bt-decode.py`
      (decodes prx frames via `game/libs` `.dynsym`→`.symtab`),
      `/tmp/opencode/catchmmap.gdb`.
- **Shader cache re-key (2026-11-19):** stripping the diagnostics changed
  `SourceVersion()` `717e21f89fd999e9` → `3f664b26f3090461` (content hash), which
  would force a full cold recompile. The warm cache (4930 entries incl. the
  target shader) was re-keyed into the new version directory: header and
  in-key version fields patched, key hashes recomputed, files renamed to the
  new `EntryName` (script `/tmp/opencode/rekey-cache.py`; the Python hash was
  verified against every stored key hash and filename before applying). The
  `vk-pipelines-*` blob is device-UUID-keyed and was copied unchanged; the old
  version directory is kept. Codegen is unchanged by the strip (diagnostics
  only), so the artifacts remain valid.
- **Consolidation (commit `ae2bd6d90b`):** the copy-region GPU-readback write-back
  (blocker 2) and whole-mirror BDA stores (blocker 3) are committed with ENVIRONMENT
  rows (`APS5_COPY_READBACK_MIN_KIB`, `APS5_TRACE_COPY_BACKS`, `APS5_MIRROR_BDA_WRITES`)
  and two debt fragments; the v3 comment blocks were removed (info lives in debt).
  `debt_fold.py --check` passes. The 11 `duplicate-export` errors from
  `b7e47ea747` and the 2 `debt-length` warnings are fixed (commit
  `b3ad9ab376`, cherry-picked into the main tree as `72c37c122a8` on
  2026-11-19 while the worker was idle; their shader WIP untouched):
  `TitleInfo.cpp` is removed
  because `ComputeNid` ignores the library name, so `libkernel_sys` already
  exports the same 11 NIDs; the Wolverine closure needs `libkernel_sys`
  directly, no game module imports these NIDs, and `ldd -r` on the relinked
  executable with the rebuilt `libkernel.prx` reports no undefined symbols.
  `check_conventions.py --base origin/main` is fully clean. Main-tree
  `libkernel.prx` rebuilt and NID-patched after the cherry-pick.
- Convention test runs (AGC focused tests, main vs change, validation layer
  1.4.363): clean worktrees `work/anyps5-main` (`origin/main`
  `f15df3256c`) and `work/anyps5-change` (`ae2bd6d90b` + `b3ad9ab376`), both
  configured `BUILD_TESTING=ON`; `select_tests.py` picks 6047/6145 tests
  (libc header fan-out), selections byte-identical. Runner
  `work/run_ctest.sh`, VUID/failure comparison `work/vuid_compare.py`; logs
  `Logs/ctest-main-20261119-092218.log`,
  `Logs/ctest-change-20261119-091625.log`.
  **Result (2026-11-19):** validation layer inserted in both runs (~1833
  instance inserts each, zero missing-layer lines); **zero `VUID-` errors in
  either run**, no new VUID types or test+VUID pairs. main 6045/6047, change
  6041/6047. Failure attribution:
  - `agc_driver_host_write_shadowed_unit` and
    `agc_driver_image_table_packed_guards` fail **identically on
    origin/main** in isolated repeats (full env) — pre-existing on this
    host, not stack regressions.
  - `agc_driver_pm4_order_signal` failed only in the change full run (which
    overlapped the main -j10 build); passes isolated in both trees — load
    flake.
  - `guest_runtime_lifecycle`, `guest_deferred_dependencies`,
    `guest_unused_import_dependencies`, `relinker_executables` fail only in
    change: they assert the old defer-required-runtime-modules semantics
    that `540851944d` intentionally changed (required module-dir modules now
    start at launch so bundled Agc/AgcDriver run AgcInit). Test expectations
    need updating to the new semantics — left to the relinker owner;
    console behavior for these cases is documented as unmeasured.
- PR overlap gate (`pr_overlap.py`, 2005 open PRs, 2026-11-19): the six new
  AGC functions (`RecordCopyBacks`, `WriteBack`, `releaseHeapReferences`,
  `addressWritable`, `noteMirrorBdaWrites`, `copyReadbackMinBytes`) are not
  on main and no open PR adds/edits them. **But `--branch
  wolverine-drop-duplicate-exports` found real overlaps** (full report:
  `work/pr-overlap-branch.txt`):
  - **PR 12840** (EagleBearerYS) "fix(agc): write back BDA stores into
    writable heap mirrors" — implements the same fix as our
    `3cdd33730e`/`ae2bd6d90b`; line conflicts in `GuestBufferMemory.hpp`
    L604-605/L635-636, `GuestBufferMemory.cpp` L6916/L7341-7355,
    `BdaResources.cpp`.
  - **PR 17796** (ashwin280802) storage-image publish into resident heap
    mirrors — conflicts at `GuestBufferMemory.cpp` L6916.
  - **PR 13863** (Celegans12) opt-in compute queue lane — conflicts at
    `GuestBufferMemory.cpp` L7341-7356.
  - **Same libc exports as `b7e47ea747`**: PR 9447
    (`_Thrd_hardware_concurrency`), PRs 9466/20576 (`_Getctype`/`_Getcvt`),
    PR 9526 (`_Random_device`/`_Fiopen`).
  - PR 20518 conflicts at `ENVIRONMENT.md` L251; ~70 more PRs share files
    but could not be compared (they conflict with base) — mostly
    ENVIRONMENT.md-only, but 4448/5372/6186/6197/6481/7642/9508/9852 also
    touch the AGC files and need manual review before pushing.
  Push/PR strategy (build on these PRs / Depends-on / coordinate) is an
  open decision for the user; nothing pushed yet.
- Overlap review (2026-11-19, user chose hold-push-review-first): full
  analysis in `work/pr-review/REPORT.md`, PR diffs in `work/pr-review/*.diff`.
  Key findings: #12840 solves the same BDA-refusal class with store-page
  pools + per-byte masks (precise, bounded memory, but hard-faults at pool
  exhaustion ~988 distinct pages/dispatch — Wolverine's wide sequential
  stores may not fit); it does NOT address the copy-readback WC stall, which
  is overlap-free and independently pushable. #17796/#13863 are complementary
  (line conflicts only). libc PRs #9447/#9466/#9526/#20576 are supersets of
  our `b7e47ea747` forwards with duplicate definitions; `_Getctype` has a
  semantic ABI conflict (theirs no-arg, ours takes locinfo and throws on
  null — NIDs are name-only, one export serves both titles). Empirical
  test DONE: `work/anyps5-pr12840` (PR head + merge of `f15df3256c` +
  only `b7e47ea747`/`540851944d`, our BDA commits absent) ran Wolverine
  300 s at MIB=5000: **656 frames, clean exit, 0 BDA refusals, 0
  write-back failures, 0 store-page exhaustion** — past the ~512-frame
  hang; intro screenshots correct (`Logs/pr12840-test-20261119-100733.log`).
  #12840's mechanism alone covers Wolverine. Attribution control DONE:
  `work/anyps5-main` at `f15df3256c` + same two prerequisites, no BDA
  fixes: **266 refusals (identical addresses) then VK_ERROR_DEVICE_LOST
  abort** (`Logs/control-test-20261119-101709.log`) — airtight A/B.
  Final recommendation in `work/pr-review/REPORT.md`: adopt #12840
  (retire our BDA mechanism from push stack, keep local until merge),
  split copy-readback half of `ae2bd6d90b` into an independent PR,
  depend on libc PRs #9447/#9466/#9526 (flag `_Getctype` ABI there),
  relinker pushable after test-expectation updates. Push decision pending
  with user.
- Push execution (user approved "Adopt #12840, push rest"): comments
  posted on #12840 (Wolverine A/B validation, issuecomment-7005225766),
  #9466 (7005226312) and #20576 (7005226702) (`_Getctype` ABI note).
  Copy-readback branch `wolverine-copy-readback-writeback` @ `16a62f705a`
  on current main `7c836568c8` in `work/anyps5-push` (hunk-exact split of
  `ae2bd6d90b`, verified); conventions clean; `pr_overlap --branch`
  failed closed (154 file-sharers) → manual pass over the 36 AGC-sharing
  PRs: no duplicate implementation; line-level coordination with #12840
  (WriteBack mirror path) and #15296 (`recorder.Keep` size arg) only.
  Focused 36-test ctest A/B (main vs branch, validation layer) running.
  **Relinker PR held**: all four failing tests pass on pure main
  (isolated repeats), so all four are consequences of `540851944d`;
  `relinker_executables` is a real design consequence (per-executable
  defer flag vs shared guest modules → sharing check hard-fails), not a
  stale expectation. Needs relinker-owner design decision; evidence in
  `work/pr-review/REPORT.md`.
- Copy-readback **PR #23596 opened** (fork branch pushed): focused A/B
  36/36 both arms, 0 VUIDs both, layer active (51 inserts each);
  test-log + overlap-disclosure comment issuecomment-7005620494.
  Relinker attribution finished via scratch relinker-only build
  (`work/anyps5-relinker-scratch`, main + `540851944d` alone): lifecycle
  'never-start' fails because `args.prx` is required there (executable
  import provider) and now carries DT_INIT (readelf A/B); three tests
  encode old semantics, `relinker_executables` is a sharing regression.
  Relinker decision pending with user.
- Relinker decision (user): **hold for owner design**. Handoff packaged in
  `work/relinker-handoff.md` (repro commands, readelf A/B, candidate
  designs, evidence paths, worker notes incl. #7642/#9508 for blocker 4).
  `540851944d` stays local-only. Shared main tree untouched (HEAD
  `72c37c122a8`, worker WIP intact); `game/libs` verified = stack build.
  Repo note: local clone was shallow (depth 1); `--deepen=100` connected
  histories; upstream main advanced to `7c836568c8` (worker branch
  untouched).
- Debug aids: `Tools/ptrace-exec.py` (PR_SET_PTRACER_ANY so gdb can attach),
  `APS5_SCREENSHOT_TRIGGER` file trigger, `APS5_TRACE_HOST_IMPORT=1`.

### Host memory ceilings (measured 2026-11-18)

- **GTT ≈ 7.66 GiB** (`mem_info_gtt_total`; the pool dma-buf host imports land
  in), VRAM ≈ 16 GiB (resident heap mirrors go here via `DeviceMemoryType`),
  15 GiB RAM + 25 GiB swap.
- Whole-range mirror BDA writes (v1) peaked at GTT 7841 MiB / VRAM 13986 MiB /
  RAM 15544 MiB / swap 8958 MiB before `vkQueueSubmit -4`
  (`Logs/mirrorbda-mon-20261118-224743.log`, 1 s samples in
  `Logs/memmon-20261118-224735.csv`). The v3 fault-window run stays far below
  that (frame ~800 snapshot: GTT ~7.5 GB, VRAM ~9.2 GB, RAM ~13.3 GB, swap
  ~4 GB); the same CSV keeps sampling it.

## Notes / risks

- 16 GB RAM host vs PS5's ~13.8 GB direct-memory budget: watch for host OOM;
  swap is 25 GB. AnyPS5 commits direct memory on map.
- Intel host: `--to-intel` applied at relink; runtime-generated AMD-only code would
  still fault (crash report names the instruction).
- Review build has debug modules (`libSceDbgThreadSanitizer`, `libSceDeci5`,
  `libScePsml_debug`) — expect assert/debug paths that a retail build would skip.
- Unimplemented AnyPS5 exports throw `NotImplemented_nid_no_patch`; each one hit at
  runtime is a bring-up task (implement generally, per AnyPS5 conventions).
