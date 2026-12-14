# Qwen4-35B-A3B on Basalt — reproducible Linux serving stack

One script reproduces the full serving stack tuned on **capella** (RTX 5090 32 GB,
EPYC 4585PX, 46.6 GiB RAM): the pinned Basalt engine image, the 34.4 GB NVFP4
model pack (downloaded from Hugging Face, hash-verified), the control wrapper
with every tuning knob, the 5090 expert-placement profile, and optional host
tuning. Fork it, clone it, run `./install.sh`.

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

## Verified performance (capella, 2026-12-12)

4 slots, route-prior OFF, ple-io direct, script-filter auto, 1M ctx, kv nvfp4:
sampled single-stream **528.2 ± 15.8 tok/s** (n=9), burst 4×300 ≈ **1.2 K tok/s**
aggregate, prefill cold ≈ **39.5K tok/s**, warm prompt-cache hits, TTFT ≈ 0.1 s
warm, greedy output bitwise-deterministic. GPU stayed under the 600 W cap
organically (466–486 W).

Update (2026-12-14, standing 64-slot config + cvec dose): quick-saturation
probe **3,961 tok/s aggregate** / 61.9 per-stream (10 s window, 64/64 slots
held, 574 W mean / 581 W max, no throttle); realistic single-stream anchor
~**937 tok/s**. The 4-slot numbers above are history, not current guidance.

## Prerequisites

- Linux x86_64 (any distro with Docker; capella runs CachyOS — not required)
- NVIDIA driver (580+ branch) + **NVIDIA Container Toolkit**
- A **Blackwell GPU, sm_120/121** (RTX 50xx / RTX PRO / GB20x). Older
  architectures are NOT supported by the engine. 16 GB cards work — experts
  that do not fit stay in system RAM (slower).
- ≥ 50 GB free disk, `git` + `python3` (build mode), `curl` or `wget`
- Docker daemon reachable by your user

## Quick start

```sh
git clone <this-repo> && cd basalt-qwen4-stack
./install.sh                 # ~10-30 min: the 34.4 GB pack download dominates
```

Then: API at `http://127.0.0.1:18185/v1` (OpenAI-compatible), web console at
`http://127.0.0.1:18185/`, controls via `~/basalt-stack/start-stack.sh status|logs`
(kit-generated launcher with paths/ports baked in; plain `qwen4.sh` needs the
MODEL_DIR/CACHE_DIR/IMAGE/PORT env). During setup you are asked to pick the
**host driver**: stock (default) or nvdriver — see Driver architecture below.

### Options

| flag | effect |
|---|---|
| `--mode load --image-tar FILE` | load a prebuilt image instead of compiling (~5.9 GB tar; zero build steps) |
| `--prefix DIR` | install location (default `~/basalt-stack`) |
| `--port N` | API port (default 18185) |
| `--no-start` | install without launching |
| `--install-host-tuning` | apply the optional sysctl/modprobe files (sudo, backups `.bak-kit`) |
| `--skip-verify` | skip the pack sha256 check (not recommended) |
| `--driver stock\|nvdriver` | host driver choice — interactive prompt during setup if omitted; `nvdriver` builds the clean-room driver for your kernel (see Driver architecture) |
| `--yes` | non-interactive: take defaults (stock driver) |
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
| GSP firmware (`--driver nvdriver` only) | GitHub `nvdriver/nvdriver-firmware` release archive (sha256-verified; default 580.178.04) | varies by version | NVIDIA blobs (repo: Other) |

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

## Driver architecture (nvdriver vs stock — read before forking the driver)

The engine image is **driver-agnostic by design**: a Docker image cannot
contain a kernel driver — containers share the host kernel. At runtime the
image gets the host driver's *userspace* (`libcuda.so` etc.) injected by the
NVIDIA container toolkit (`--gpus all`). The container needs ZERO changes to
run on either driver.

capella (the verified reference config) runs the clean-room **nvdriver on the
HOST** instead of the stock kernel module:

- **Kernel side**: `nvidia_rs*.ko` modules built from source
  (github.com/nvdriver/nvdriver, MIT) for the running kernel. **No DKMS** — a
  kernel update requires a rebuild before the next reboot (pin the kernel or
  rebuild first; capella's runbook documents the full rebuild).
- **Stock kernel modules blacklisted** (`/etc/modprobe.d/nvdriver.conf`:
  blacklist + `install nvidia* /bin/false` + `alias char-major-195-* nvidia_rs`),
  with `options nvidia_rs uvm_sysfs_compat=1 runtime_engines=1 pci_target=*`
  (plus machine-specific extras like OC clock offsets if wanted).
- **Modules autoload** (`/etc/modules-load.d/nvdriver.conf`: nvidia_rs,
  _modeset, _drm, _uvm_bridge, _modeset_bridge).
- **Userspace stays stock**: NVIDIA libs (580+ branch) remain installed and
  nvdriver drives them unmodified — `nvidia-smi` printing a compat version
  string (e.g. 620.85.02) is EXPECTED; the kernel side is nvdriver.
- **GSP firmware blobs required** under `/usr/lib/firmware/nvidia/gb202/gsp/`
  (bootloader + fmc). The `nvdriver/nvdriver-firmware` repo publishes
  hash-checked 580.178.04 archives — cleaner than manual `.run` extraction.
- **Secure Boot**: modules need MOK signing (`mokutil --import`) if SB is on;
  off-SB systems load unsigned modules fine.
- **Scope**: kernels 5.15–7.3+, x86_64 + arm64, Maxwell→Blackwell→Rubin.
  GB202/RTX 5090 is "offline wiring only" in upstream docs, but compute is
  field-verified on capella (this stack runs on it daily).

The stock driver remains the zero-effort path (install.sh prereq: any 580+
branch); nvdriver is the optional clean-room choice — unlocked features, no
artificial restrictions, fully open source. A container-native automation of
the host part exists as a pattern (privileged installer, NVIDIA GPU-operator
style); for a kit, a host-level install script is the simple equivalent — and
it is one: **the driver is a selectable choice during setup**. `./install.sh
--driver nvdriver` (or the interactive prompt when `--driver` is omitted) runs
`scripts/install-nvdriver.sh`: builds nvdriver for your kernel (pinned tested
sha `6a82d2f0`; `--master` tracks the tip), downloads the sha256-verified GSP
firmware archive from the nvdriver-firmware releases (default `580.178.04` —
capella's field-verified combo), writes the verified modprobe/modules-load
config (machine-specific options like OC offsets are NOT included), switches
live when the GPU is idle, else exits 2 = reboot pending. Secure Boot enabled
= refused (exit 3): sign + enroll first (upstream docs/INSTALL.md). No DKMS:
after a kernel update, re-run the script BEFORE rebooting.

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