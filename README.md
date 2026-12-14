<h1 align="center">Qwen4-35B-A3B on a single RTX 5090</h1>

<p align="center">
  Serve Qwen4 locally with Basalt, Docker, and a 32 GB Blackwell GPU.<br>
  <strong>NVFP4 weights</strong> · <strong>DFlash2 decoding</strong> · <strong>1,048,576-token context</strong> · <strong>64 request slots</strong>
</p>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#performance">Benchmarks</a> ·
  <a href="#configuration">Configuration</a> ·
  <a href="#access-control">Access control</a> ·
  <a href="VERSIONS.md">Build pins</a>
</p>

Run text and vision requests through a web console, the OpenAI-compatible Chat Completions API,
or the Anthropic-compatible Messages API. The installer builds a pinned
[Basalt](https://github.com/jesdga95/basalt) image, verifies the
[34.4 GB model pack](https://huggingface.co/jesdga/Qwen4-35B-A3B-Basalt), and installs a
launcher with an expert placement profile tuned for the RTX 5090.

| Solo coding | Solo prose | 64 concurrent clients | Cold prefill at 1M |
|---:|---:|---:|---:|
| **913** tok/s | **573** tok/s | **3,378** tok/s aggregate | **23,750** input tok/s |

These numbers come from [four different workloads](#performance) on the same GPU.
The default [control vectors and relaxed drafting](#model-behavior) change model behavior.

## Quick start

### Prerequisites

- Linux x86-64 and an RTX 5090 with 32 GB of VRAM. The installer checks for Blackwell compute capability 12.0 or 12.1.
- NVIDIA driver 580 or newer with CUDA 13 support, Docker, and the [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html).
- Bash, Git, Python 3, `curl`, and `sha256sum` or `shasum`.
- At least 50 GiB free on the home filesystem. Allow extra space for Docker build layers.

Check that your shell can see the GPU and reach Docker.

```bash
nvidia-smi --query-gpu=name,memory.total,compute_cap --format=csv
docker info
```

### Install and start locally

> [!WARNING]
> The launcher defaults to **all network interfaces** (`0.0.0.0`) with **no API key**.
> The commands below keep the service on this machine. Include `HOST=127.0.0.1` on every
> start or restart unless you intend to share it.

```bash
git clone https://github.com/slow4cyl/qwen4-rtx5090-stack.git &&
  cd qwen4-rtx5090-stack &&
  ./install.sh --no-start &&
  HOST=127.0.0.1 ~/basalt-stack/start-stack.sh start
```

The installer downloads the model, checks its SHA-256 digest, and builds the engine.
`--no-start` lets you set the network binding before the first launch. The last command
starts the server in the background. Check readiness from a terminal.

```bash
~/basalt-stack/start-stack.sh status
curl -fsS http://127.0.0.1:18185/health
```

When you see `"loaded": true`, open the [web console](http://127.0.0.1:18185/) or send a request.

### Send your first request

```bash
curl -fsS http://127.0.0.1:18185/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "Qwen4-35B-A3B",
    "messages": [{"role": "user", "content": "Explain a KV cache in two sentences."}],
    "reasoning_effort": "none",
    "max_tokens": 128,
    "stream": false
  }'
```

| Client or service | Address |
|---|---|
| OpenAI SDK base URL | `http://127.0.0.1:18185/v1` |
| Anthropic Messages endpoint | `http://127.0.0.1:18185/v1/messages` |
| Model discovery | [`/v1/models`](http://127.0.0.1:18185/v1/models) |
| Web console | [`/`](http://127.0.0.1:18185/) |
| Runtime statistics | [`/metrics`](http://127.0.0.1:18185/metrics) |

## Performance

**Reference machine** · RTX 5090 32 GB at a 600 W power limit · AMD EPYC 4585PX ·
46.6 GiB RAM · Linux · CUDA 13.4.3 container · 14 December 2026

Each run started a fresh server with [Basalt `e98ded51`](VERSIONS.md), the
[`cvec-separate` patch](config/patches/cvec-separate/), and an empty cache.
Both runs used 64 slots, NVFP4 KV cache, DFlash2, and both control vectors.
The headline figures average the two runs before rounding.

### Generation

| Workload | Run 1 | Run 2 | Measurement |
|---|---:|---:|---|
| Coding, greedy | 912.8 | 913.3 | Engine tok/s, one client |
| Prose, temperature 0.7 | 573.4 | 573.4 | Engine tok/s, one client |
| 8 clients | 1,508 | 1,515 | Aggregate API tok/s |
| 32 clients | 2,753 | 2,766 | Aggregate API tok/s |
| 64 clients | 3,398 | 3,359 | Aggregate API tok/s |

Solo results use the median of five 512-token generations for a Python LRU cache
implementation and an explanation of why rivers meander. Both used seed 42 with reasoning
off. Concurrent tests used 512-token essay requests and counted output tokens from the
first request to the last completion in each wave. At 64 clients, each run included two
waves. The 95th percentile time to first token was **1.93–1.96 seconds**.

An [earlier test](VERSIONS.md) measured **3,961 tok/s** during a 10-second window with
all slots busy. The API figures above include the time it takes to admit clients and
finish the last responses.

### Long context

| Prompt size | Cold prefill | First response | Immediate replay |
|---|---:|---:|---:|
| 16,277 tokens | 32,652–35,439 tok/s | 484–523 ms | 19–20 ms |
| 65,437 tokens | 38,796–38,814 tok/s | 1.71 s | 20–21 ms |
| 999,898 tokens | 23,745–23,755 tok/s | 42.3 s | 128–134 ms |

The model correctly returned a verification word placed halfway through each synthetic
prompt. Both timing columns include the complete short answer. Repeating the longest
prompt reused **999,893 tokens** from the cache.

**All 64 slots share one KV cache.** The 1,048,576-token limit applies to a single
conversation. The server cannot reserve that many tokens for every slot at once.
Long conversations can displace model experts
from VRAM, reducing decode speed even for short requests. Check `engine.expert_slots` and
`engine.expert_total` in `/metrics` when comparing runs.

> [!NOTE]
> A repeated 64-slot greedy test on the reference build produced different tokens from
> solo decoding in 2 of 64 slots. The four-slot test matched. If exact replay matters,
> validate your workload at the concurrency you plan to use.

## Configuration

Use the generated `start-stack.sh` for kit installs. It calls [`qwen4.sh`](config/qwen4.sh)
with the installation's model directory, cache directory, image, and port.

```bash
~/basalt-stack/start-stack.sh status  # Check the container and API
~/basalt-stack/start-stack.sh logs    # Follow logs until Ctrl+C
```

Use `stop` to remove the running container and `start` to bring it back.
A restart clears in-memory conversation state. Environment overrides apply to that launch.
The container does not restart automatically after a reboot.

### Model behavior

Two settings are especially useful when comparing outputs with another Qwen4 deployment.

- **Relaxed drafting** (`RELAXED=0.9`) affects sampled requests. It can accept a
  high-probability draft token even when the target model sampled a different token.
  Set `RELAXED=` for strict drafting.
- **Control vectors** apply two separate projections at strength 1.0 on layers 8–33.
  They reduce the likelihood of refusals. Set `EXTRA_ARGS=` to disable them. The generated launcher
  also disables them if the installer cannot verify both downloads.

To run with strict drafting and no control vectors, use the following command.

```bash
HOST=127.0.0.1 RELAXED= EXTRA_ARGS= ~/basalt-stack/start-stack.sh restart
```

<details>
<summary><strong>Runtime settings</strong></summary>

| Variable | Default | Purpose |
|---|---|---|
| `MAX_RUNNING` | `64` | Maximum concurrent requests. Lower it to allocate fewer slots. |
| `MAX_CONTEXT` | `1048576` | Token limit per conversation. |
| `KV` / `KV_POOL` | `nvfp4` / `on` | KV storage format and shared allocation. |
| `DRAFTER` | `dflash2` | Speculative decoder. The pack also includes MTP. |
| `PREFILL_CHUNK` | `auto:8192` | Automatic prompt processing chunk size with an 8,192-token cap. |
| `PROFILE` | RTX 5090 profile | Use `PROFILE=` for automatic placement on another supported GPU. |
| `VRAM_RESERVE_MIB` | `700` | Headroom for graphs and temporary buffers. |
| `PLE_IO` | `direct` | Reads from SSD, saving about 10.7 GiB of pinned host RAM versus `ram`. |
| `PROMPT_CACHE` | `6` | Number of prompt checkpoints. |
| `CONN_CACHE_MIB` | `4096` | RAM budget for parked conversations, excluding idle slots' own snapshots. |
| `ANSWER_ROOM` | `0` | Disables automatic token reservation for the final answer. Use `ANSWER_ROOM=` for engine defaults. |
| `SCRIPT_FILTER` | `auto` | Automatic output script filtering. |
| `EXTRA_ARGS` | Control-vector flags | Replaces the entire extra argument list when set. |
| `BASALT_ENV` | Empty | Comma-separated `NAME=value` pairs passed into Docker. |

</details>

<details>
<summary><strong>Installer options and host tuning</strong></summary>

| Option | Effect |
|---|---|
| `--prefix DIR` | Change the installation directory from `~/basalt-stack`. |
| `--port N` | Set the port recorded in the launcher. Default is `18185`. |
| `--no-start` | Install without launching the container or running the automatic smoke test. |
| `--mode load --image-tar FILE` | Load a Docker archive tagged `basalt-qwen4:main-cvec-separate` instead of compiling. |
| `--dry-run` | Print the installation plan. |
| `--install-host-tuning` | Apply the optional [host settings](host-tuning/) using sudo. |
| `--skip-verify` | Bypass the model checksum. Leave verification enabled for normal installs. |

The [bootstrap script](get.sh) downloads the current `main` archive and forwards these
options to the installer.

Host tuning changes system-wide networking, memory, and NVMe behavior.
Review the files first. The installer backs up existing files with a `.bak-kit` suffix.
The NVMe module setting takes effect on the next module load or reboot.

</details>

## Access control

For local use, keep the loopback binding. To require a key for API requests, create
the file in the installation's cache directory. Docker mounts that directory at `/data`.

```bash
(set -C && umask 077 && openssl rand -hex 32 > ~/basalt-stack/cache/api.key) &&
  HOST=127.0.0.1 API_KEY_FILE=/data/api.key ~/basalt-stack/start-stack.sh restart
```

The command uses OpenSSL and refuses to overwrite an existing key.
Configure clients to send `Authorization: Bearer <key>` or `x-api-key: <key>`.
Include `API_KEY_FILE` again on future starts. The health endpoints and web console
remain accessible without the key. If you share the server, restrict network access
to trusted clients. The wrapper uses host networking and grants the container
`SYS_ADMIN` and `SYS_NICE`. Use a trusted image.

## Troubleshooting

| Symptom | What to check |
|---|---|
| Installer finds an existing `basalt-qwen4` container | Inspect it with `docker ps -a --filter name=basalt-qwen4`. An existing install can usually be started directly. |
| GPU unavailable inside Docker | Check that the NVIDIA Container Toolkit is installed and registered with Docker. |
| Source clone fails or flag generation reports a missing `cvec-combine` row | Update older copies of the kit. Retry with a fresh `--prefix` to avoid partially patched source. |
| Model checksum fails | Compare the digest with [VERSIONS.md](VERSIONS.md). Move the mismatched pack aside before downloading again. |
| Server appears stuck loading | Check `~/basalt-stack/start-stack.sh logs` and `/health`. With authentication enabled, an unauthenticated `/v1/models` check can fail even when the model is loaded. |
| Generation slows after long chats | Check expert residency, cache restores, and concurrent requests in `/metrics`. |
| Response ends before the answer | Increase the output budget or lower the client's reasoning effort. |

## Removal

From the cloned repository, run `./uninstall.sh`. For a custom installation, use
`PREFIX=/path/to/install ./uninstall.sh`. Review the confirmation carefully.
Removal deletes the container, image, and **entire installation directory**, including
the model pack and cache. Restore any host tuning separately from your backups.

## Credits and licenses

This kit is [MIT licensed](LICENSE). See [VERSIONS.md](VERSIONS.md) for exact revisions,
checksums, and the tuning history. The engine can report `v0.7.3` across different builds.
Use the Git revision and Docker image ID to identify a build. The NVFP4 pack is a
community repack of Qwen4.

| Component | Source | License |
|---|---|---|
| Basalt engine | [jesdga95/basalt at e98ded51](https://github.com/jesdga95/basalt/tree/e98ded51ac173551e9512fbaabc67fb7473f9b80) | MIT |
| Qwen4-35B-A3B NVFP4 pack | [jesdga/Qwen4-35B-A3B-Basalt](https://huggingface.co/jesdga/Qwen4-35B-A3B-Basalt) | Apache-2.0 |
| DFlash2 drafter | [RadixArk](https://huggingface.co/RadixArk/Qwen4-35B-A3B-Dflash2) | Apache-2.0 |
| Control vectors | [cxfcxf/qwen4-35b-cvec](https://github.com/cxfcxf/qwen4-35b-cvec) | Apache-2.0 |
| CUDA 13.4.3 base images | [NVIDIA CUDA](https://hub.docker.com/r/nvidia/cuda) | NVIDIA terms |
