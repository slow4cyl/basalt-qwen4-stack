# Qwen4-35B-A3B on RTX 5090 — reproducible Basalt serving stack

One command reproduces the full serving stack tuned on **capella** (RTX 5090 32 GB,
EPYC 4585PX, 46.6 GiB RAM): the pinned Basalt engine image, the 34.4 GB NVFP4
model pack (downloaded from Hugging Face, hash-verified), the control wrapper
with every tuning knob, the 5090 expert-placement profile, the standing
refusal-dose vectors, and optional host tuning. ~937 tok/s realistic
single-stream, 3.9K aggregate at 64 slots — see Performance below.

Everything it fetches is public and permissively licensed (see Licenses).
Nothing here needs capella's hardware, OS, or network.

## What you get

- **Engine**: Basalt @ `e98ded51` (upstream `main` @ 2026-12-12, MIT) + the
  bundled cvec-separate patch (rank-2 control-vector combine) built into
  `basalt-qwen4:main-cvec-separate` (~5.9 GB image). Heads-up: `--version`
  still prints `v0.7.3` — upstream never bumped the version string on main;
  the image tag/sha is the identity.
- **Model**: `Qwen4-35B-A3B-NVFP4.basalt` (34.4 GB, Apache-2.0) — weights,
  tokenizer/chat protocol, vision tower, MTP + DFlash2 drafters in one file.
  OpenAI- and Anthropic-compatible API.
- **Refusal-dose vectors**: the SC117/cxfcxf rank-2 pair (2 × 214 KB,
  Apache-2.0, sha256-verified) — the wrapper's standing `EXTRA_ARGS` dose.
  If the download fails, the generated launcher starts stock instead
  (warned, never fatal).
- **Wrapper** `qwen4.sh`: start/stop/restart/status/logs + ~25 env knobs
  (every default below is campaign-verified; see `VERSIONS.md`).
- **Profile**: `qwen4exp-40x256-5090.prof` — expert placement tuned for the
  RTX 5090 32 GB (other GPUs: set `PROFILE=` empty for engine auto-pick).
- **Host tuning** (optional): sysctl (BBR/fq, dirty ratios, latency knob) +
  NVMe poll queues. Boot-level tuning (kernel cmdline) is box-specific —
  examples in `VERSIONS.md`, apply at your own discretion.

## Performance (RTX 5090 32 GB)

Measured on capella, standing config (2026-12-14 re-verification):

| metric | value |
|---|---|
| Realistic single-stream, sustained | ~937 tok/s |
| Aggregate at 64 slots (10 s quick-saturation window) | 3,961 tok/s — 64/64 slots held, 574 W mean, no throttle |
| Prefill, cold 16K-token class | ~39.7K tok/s |
| Coding chat, greedy (qwengine-bench spec) | turn1 827 / turn2 775 tok/s |
| Long-prompt window pp32768+tg256 (engine-side) | 1,483–1,576 tok/s |
| TTFT | ~0.1 s warm, ~0.24 s cold prompts |
| Determinism | greedy output bitwise-identical across reps |

Same hardware, normalized: Qwen4-35B-A3B on one RTX 5090, single-stream decode
on free-form text — the only class published numbers survive comparison in
(256-token windows, structured/schema workloads, and concurrency aggregates
all inflate). Community measurements, Dec 2026:

| setup | decode tok/s | notes |
|---|---|---|
| **This stack, tuned (64 slots)** | **937** | realistic sustained; 3.9K aggregate at 64 slots |
| NInfer (native artifact) | ~660 | its 1,289 headline is structured-output work |
| Strata (IQ2_S + DFlash2) | 417–520 | QAT packs built for 32 GB cards |
| qwen4_fast | 443–496 | its 975 headline is structured @4K |
| Basalt, untuned community configs | 445–547 | same engine, stock flags/power |
| vLLM (NVFP4, single 5090) | 234–254 | official recipe |
| SGLang (NVFP4) | ~249 | official cookbook |
| llama.cpp (UD-Q4_K_XL + MTP) | 175–254 | spread = quant/build variance |

The landscape moves weekly — treat the comparison rows as point-in-time
(Dec 2026) and re-check before quoting. Never blend workload classes.

## Prerequisites

- Linux x86_64 (any distro with Docker; capella runs CachyOS — not required)
- NVIDIA driver (580+ branch) + **NVIDIA Container Toolkit**
- A **Blackwell GPU, sm_120/121** (RTX 50xx / RTX PRO / GB20x). Older
  architectures are NOT supported by the engine. 16 GB cards work — experts
  that do not fit stay in system RAM (slower).
- ≥ 50 GB free disk, `git` + `python3` (build mode), `curl` or `wget`
- Docker daemon reachable by your user

## Quick start

One line — fetches the kit and runs the installer (~10-30 min; the 34.4 GB
pack download dominates):

```sh
curl -fsSL https://raw.githubusercontent.com/slow4cyl/qwen4-rtx5090-stack/main/get.sh | bash
```

Installer flags pass after `--`, e.g. `... | bash -s -- --port 18186 --no-start`.
Prefer to read or fork first? Clone the repo and run `./install.sh` (options
below).

Then: API at `http://127.0.0.1:18185/v1` (OpenAI-compatible), web console at
`http://127.0.0.1:18185/`, controls via `~/basalt-stack/start-stack.sh status|logs`
(kit-generated launcher with paths/ports baked in; plain `qwen4.sh` needs the
MODEL_DIR/CACHE_DIR/IMAGE/PORT env). The stack needs only a stock NVIDIA
driver (580+) — the Docker image is driver-agnostic.

### Options

| flag | effect |
|---|---|
| `--mode load --image-tar FILE` | load a prebuilt image instead of compiling (~5.9 GB tar; zero build steps) |
| `--prefix DIR` | install location (default `~/basalt-stack`) |
| `--port N` | API port (default 18185) |
| `--no-start` | install without launching |
| `--install-host-tuning` | apply the optional sysctl/modprobe files (sudo, backups `.bak-kit`) |
| `--skip-verify` | skip the pack sha256 check (not recommended) |
| `--dry-run` | print the plan, change nothing |

`./uninstall.sh` removes container + image + prefix (host tuning reverts are
printed, never auto-executed).

## What gets downloaded

| artifact | source | size | license |
|---|---|---|---|
| model pack | HF `jesdga/Qwen4-35B-A3B-Basalt` (sha256-verified: `09bc931b…7c0`) | 34.4 GB | Apache-2.0 |
| engine source | GitHub `jesdga95/basalt` @ `e98ded51` + cvec-separate patch | ~100 MB | MIT |
| cvec pair vectors | GitHub `cxfcxf/qwen4-35b-cvec` (sha256-verified) | 428 KB | Apache-2.0 |
| build base (build mode) | Docker Hub `nvidia/cuda:13.4.3-devel/runtime-ubuntu24.04` | ~4 GB | NVIDIA |

## Using the wrapper

```sh
~/basalt-stack/qwen4.sh {start|stop|restart|status|logs}
```

Every default is an env override, e.g.:

```sh
PORT=8080 ANSWER_ROOM= PLE_IO=direct ~/basalt-stack/qwen4.sh restart
API_KEY_FILE=/data/api.key ...   # see Security
```

Key knobs (full list: `qwen4.sh` header comments):

| knob | default | meaning |
|---|---|---|
| `MAX_RUNNING` | 64 | concurrent slots — standing default per user directive 2026-12-13 (64 = engine ceiling; >64 dies at arg validation). Aggregate rises 1092→3249 tok/s over 4→64 while per-stream falls 275→51 (slot-sweep verdict); the 128-slot rebuild was rejected |
| `PLE_IO` | direct | n-gram table path: `direct` (SSD reads, frees ~10.7 GiB RAM) vs `ram` (page-locked; prefer `ram` only when RAM ≥ 60 GiB) |
| `SCRIPT_FILTER` | auto | suppresses stray-CJK/foreign-script failures (issue #1638); zero cost when unhit |
| `ROUTE_PRIOR` | off | lossy router bias toward VRAM experts — A/B showed no gain; leave off |
| `RELAXED` | 0.9 | sampled-request draft relaxation (speed vs exactness) |
| `PROMPT_CACHE` | 6 | conversation checkpoints (~118 MiB RAM each) |
| `CONN_CACHE_MIB` / `CONN_CACHE_EVICTION` | 4096 / lru | parked-conversation cache |
| `KV_RESIDENT` | off | stream KV from RAM, free VRAM for experts (bitwise-identical output; unproven benefit — experiment only) |
| `BASALT_ENV` | — | comma-separated engine env passthrough (`NAME=val,NAME2=val2` → `docker -e`) |
| `EXTRA_ARGS` | cvec pair @1.0 | standing refusal dose (SC117/cxfcxf rank-2 pair, layers 8-33, separate combine; user directive 2026-12-13) — needs the cvec-separate image + vector files; `EXTRA_ARGS=` = stock |
| `ANSWER_ROOM` | 0 | output tokens reserved for closing thinking/answer; 0 = opt out (Jrod 1M-QSA-collapse fix, 2026-12-14: `auto` re-serializes deep-context token IDs mid-generation); empty = engine default (`auto`) |
| `IMAGE` | main tag | image swap (e.g. back to a 0.7.3 build) |

## Hardware variants

- **16 GB cards**: works — experts that do not fit stay in RAM (the engine
  handles placement). Expect meaningfully lower throughput.
- **≥ 60 GiB system RAM**: `PLE_IO=ram` becomes viable (page-locked table);
  on smaller RAM keep `direct` (campaign data: speed-neutral, frees 10.7 GiB).
- **Non-5090 GPUs**: drop the profile (`PROFILE=` empty → engine auto-pick);
  the bundled `.prof` is 5090-32GB-specific.
- **Very large contexts**: KV is elastically shared with the expert cache; at
  8×1M slots the pool is ~2.2× oversubscribed and admission control kicks in
  (queue / answer-room caps). Organic usage stays far below.

## Security

The API binds **0.0.0.0 with no key** by default (the wrapper keeps capella's
behavior). Before exposing the port:

```sh
# key file OUT of the process list (engine reads its first line):
echo "$(openssl rand -hex 24)" > ~/.cache/basalt-qwen4/api.key   # host path of the /data mount
API_KEY_FILE=/data/api.key ~/basalt-stack/qwen4.sh restart
```

Then update every client (add `Authorization: Bearer <key>` or `x-api-key`).
`/health`, `/api/health` and the web console stay open regardless. Client-first
ordering matters if the client is an agent that talks through this server —
update the client config while the server is still keyless, then restart the
server. Firewall the port to your LAN regardless.

## Host tuning (optional)

`host-tuning/` contains the campaign-verified sysctl/modprobe files
(inference-host: BBR+fq, dirty ratios, map/aio limits; latency:
`tcp_slow_start_after_idle=0`; zram: swappiness 100 — requires a zram swap
device, harmless without; nvme-poll: `poll_queues=1`). Apply with
`--install-host-tuning` or manually (backups `.bak-kit`). Boot-level kernel
cmdline tuning (mitigations, THP=always, governor/EPP, ASPM off, NVMe APST
off) is hardware-specific — examples documented in `VERSIONS.md`; the stack
runs fine without them.

## Forking & updating

Fork/clone freely — pins live in `VERSIONS.md` (engine sha, pack sha256,
image tag, CUDA_TAG). To track upstream: bump the engine sha in `install.sh`
+ `VERSIONS.md`, rebuild (`./install.sh` again reuses the pack), re-run your
smoke tests. The wrapper is env-driven; no patches needed to reconfigure.

## Troubleshooting

- **GPU not visible in container** → NVIDIA Container Toolkit not installed/registered.
- **Pack hash mismatch** → delete `models/Qwen4-35B-A3B-NVFP4.basalt*` and re-run (download is resumable).
- **Slow load / smoke timeout** → 34 GB pack reads dominate cold start; the
  script allows 180 s; on slow disks raise the loop or start manually.
- **Container name collision** → the wrapper uses `basalt-qwen4`; override with
  `CONTAINER=...` env or remove the old one.
- **OOM / slow on 16 GB cards** → expected; experts live in RAM. Keep
  `MAX_RUNNING` low (1-2) and context modest.

## Licenses

- Model pack: **Apache-2.0** (Qwen4-35B-A3B quantized/repacked derivative; not
  an official Qwen release). Engine Basalt: **MIT**. DFlash2 drafter:
  **Apache-2.0** (RadixArk). Control-vector pair: **Apache-2.0**
  (cxfcxf/qwen4-35b-cvec, recovered from SC117's abliteration). CUDA base
  images: NVIDIA licenses.
- This kit's own files: **MIT** (see `LICENSE`).