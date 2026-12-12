# VERSIONS — pins & reference facts (as of 2026-12-12)

## Hard pins

| component | pin | source | license |
|---|---|---|---|
| Engine | `jesdga95/basalt` @ `e98ded51ac173551e9512fbaabc67fb7473f9b80` (upstream main @ 2026-12-12 19:28 UTC; `--version` prints v0.7.3 — never bumped) | github.com/jesdga95/basalt | MIT |
| Model pack | `Qwen4-35B-A3B-NVFP4.basalt`, 34,384,266,513 B (34.4 GB / 32.0 GiB) | HF `jesdga/Qwen4-35B-A3B-Basalt` | Apache-2.0 |
| Pack sha256 | `09bc931b1a7b8e2544fcc2b9d8c567f72e778fd4b4cbad0d7c21f7a74e3d07c0` | HF model card | — |
| Image tag | `basalt-qwen4:main-e98ded51` (~5.88 GB) | built by install.sh | — |
| Build base | `nvidia/cuda:13.4.3-devel-ubuntu24.04` + `-runtime-ubuntu24.04` | Docker Hub | NVIDIA |
| Build flags | `BASALT_MODELS=qwen4exp`, `CMAKE_CUDA_ARCHITECTURES=120` (sm_120a), Release | Dockerfile.qwen4 | — |
| Drafter | DFlash2 bundled in pack (Q8_0/BF16 projections) — default on one card; pack also carries the 2026-12-07-updated MTP head | pack | Apache-2.0 |

## Wrapper defaults (qwen4.sh, campaign-verified)

`IMAGE=basalt-qwen4:main-e98ded51` · `HOST=0.0.0.0` · `PORT=18185` ·
`MAX_CONTEXT=1048576` · `MAX_RUNNING=4` · `KV=nvfp4` · `KV_POOL=on` ·
`VRAM_RESERVE_MIB=700` · `DRAFTER=dflash2` · `--spec 8 --suffix-draft 3` (engine
defaults; normalization clamps spec to min(spec+2,8)) · `--ram-reserve-mib 2048` ·
`PROFILE=/models/qwen4exp-40x256-5090.prof` · `RELAXED=0.9` · `PROMPT_CACHE=6` ·
`ROUTE_PRIOR=` (off) · `PREFILL_CHUNK=auto:8192` (2026-12-12: confirmed gain, was auto:16384) · `PROFILE_SAVE=/data/expert-profile-learned.prof` ·
`PLE_IO=direct` · `SCRIPT_FILTER=auto` · `CONN_CACHE_MIB=4096` ·
restart policy: `no` (deliberate).

Empty-value semantics: every knob uses `${VAR-default}` — an explicit empty
value means off/omit (the colon form `${VAR:-default}` silently defeats this;
do not "fix" it back).

## Campaign verdicts behind the defaults (2026-12-11/12, capella)

- **Main rebuild over 0.7.3**: keep_main=YES — sampled 542.0±29.2 vs 516.5±17.4
  (Δ+25.5 > thr 22.7), greedy 696.9±3.4 vs 662.0±3.2 (Δ+34.8 > thr 5.4),
  md5 byte-identical across engines, acc/dl flat. (Route-prior-OFF config.)
- **ple-io direct vs ram**: speed-neutral (Δ within noise), greedy md5 identical,
  frees the 10.7 GiB page-locked n-gram table → adopted `direct` for headroom.
- **script-filter auto**: no speed regression; mitigates stray-CJK failures (#1638).
- **route-prior 3**: NOT faster (Δ−13.7 vs thr ±21.2), quality flat, lossy +
  nondeterministic → default OFF.
- **kv-resident / QSA cap / smaller conversation cache**: all rejected in the
  Phase-4 window (no signal / quality cost).
- 4-slot Pareto-era numbers (C-table, 2.41× burst scaling, ±22.6/±74.3
  thresholds) are config-dependent history, not current guidance.
- **prefill auto:8192 (V01) — CONFIRMED + IMPLEMENTED as wrapper default
  (2026-12-12)**: run3 local +2197 (z +16.7, both reps elevated); same-session
  confirmation A/B n=12: 41,883 -> 45,012 (+3129; parity-split +4315/+1944 —
  consistent in both bimodal states; new-config sd 943 vs old 5024 = tighter);
  single 550.4 and p64c 52,174 unaffected. Backup: qwen4.sh.bak-20261212-pre-prefill8192.
  auto:32768 remains AVOID (p64c ~-6%, three-run consistent).
- **Engine main rebuild (2026-12-12 evening)**: pin bumped 35b7a4bb -> e98ded51.
  Upstream dropped requirements.txt (venv now built by cmake via uv + uv.lock) —
  Dockerfile.qwen4 mirrors their root Dockerfile; build path verified on capella
  (image basalt-qwen4:main-e98ded51, swap healthy in 12 s, sanity request OK).
  Gate suite skipped by user decision; next campaign run re-anchors determinism.

## Verified-on hardware (capella — reference, NOT required)

RTX 5090 32 GB (GB202) · EPYC 4585PX 16c/32t · 46.6 GiB DDR5-6400 (OC 8400) ·
Intel Optane-class P5800X-family 1.5 TB NVMe · CachyOS · kernel 7.3.8-1-cachyos
(clang znver4) · nvdriver 0.2.0-line master build (optional; stock NVIDIA
driver 580+ works too) · 600 W power cap.

Measured (4 slots, rp-off, direct, script-filter auto): sampled 528.2±15.8 tok/s
(n=9) · burst 4×300 ≈1.2K tok/s aggregate · prefill cold ≈39.5K tok/s · warm
prompt-cache hits · TTFT ≈0.1 s warm · greedy bitwise-deterministic · organic
power 466–486 W (< cap) · MemAvailable ~20 GiB with direct.

## Optional boot-level tuning examples (box-specific; the stack runs without)

capella's kernel cmdline (for reference on similar hardware — verify before use):
`amd_pstate=active cpufreq.default_governor=performance mitigations=off
transparent_hugepage=always numa_balancing=disable pcie_aspm=off
nvme_core.default_ps_max_latency_us=0 preempt=full`
Notes: Zen5 gets ~zero extra benefit from mitigations=off (Phoronix) — it is a
single-tenant threat-model decision; THP=always pairs with defrag=defer+madvise
(the Basalt #1283 load-stall fix — CachyOS defaults already match).

## Driver pin (nvdriver path — optional, selected during setup)

| item | value |
|---|---|
| repo | github.com/nvdriver/nvdriver (MIT, QuixiAI/Eric Hartford) |
| tested sha | `6a82d2f0` (master, 2026-12-12) — kit default pin; `--master` tracks |
| toolchain | rustup-managed pinned toolchain (capella: rustup 1.29.3 / rustc 1.100.0) |
| build | top-level `make`, then `make uvm-bridge` + `make modeset-bridge`; kbuild `LLVM=1` (clang required) |
| checks | `python3 tools/check_kernel_module.py` (hard), `tools/check_modeset_symbol_conformance.py` (warn) |
| modules | 6 .ko → `/lib/modules/$(uname -r)/updates/nvdriver/` + depmod; 5 autoload (peermem optional) |
| firmware | nvdriver-firmware release archive `nvidia-linux-<arch>-<ver>-firmware.tar.zst` (+ `.sha256`), default **580.178.04** (capella field-verified combo; newest known 620.85.02) |
| config | capella-verified modprobe.d/nvdriver.conf + modules-load.d content, minus machine-specific OC offsets (`gpc_clk_offset_mhz=247`, `mem_clk_offset_mhz=6000` are capella-only) |
| Secure Boot | enabled → script refuses (exit 3); sign + enroll per upstream docs/INSTALL.md |
| caveat | NO DKMS — kernel update requires re-running the installer BEFORE rebooting |

## Kit contents

```
install.sh / uninstall.sh          one-shot installer / remover (interactive driver choice)
scripts/install-nvdriver.sh        optional host nvdriver build+install (exit 0 active / 2 reboot / 3 SB block)
config/qwen4.sh                    wrapper (all knobs documented in its header)
config/Dockerfile.qwen4            engine build file (CUDA_TAG arg, sm_120a, qwen4exp)
config/models/qwen4exp-40x256-5090.prof   5090-32GB expert placement profile (40 KB)
host-tuning/sysctl/                99-inference-host.conf, 99-latency-tuning.conf, 99-zram.conf
host-tuning/modprobe/99-nvme-poll.conf
```