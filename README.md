<h1 align="center">
  <img src="docs/images/rtx-5090.svg" width="100%" alt="Qwen4 on the RTX 5090 — local inference with Basalt, NVFP4 and DFlash2">
</h1>

<p align="center">
  <strong>Run Qwen4-35B-A3B locally on one 32 GB card.</strong><br>
  64 slots &nbsp;·&nbsp; 1M-token context &nbsp;·&nbsp; Vision &nbsp;·&nbsp; Tools
</p>

<div align="center">

| 908&nbsp;tok/s | 3,871&nbsp;tok/s | 49&nbsp;ms |
|:---:|:---:|:---:|
| Solo coding | 64 clients combined | 65K cached retry |

<a href="#quick-start"><strong>Install</strong></a> &nbsp;·&nbsp;
<a href="#performance">Results</a> &nbsp;·&nbsp;
<a href="#connect-your-tools">API</a> &nbsp;·&nbsp;
<a href="#tuning">Tuning</a> &nbsp;·&nbsp;
<a href="benchmarks/README.md">Benchmark</a>

</div>

## Quick start

On **Linux x86-64** with a CUDA 13 capable driver, Docker and the [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html), you can go from a fresh checkout to a local API in three commands. Allow **50 GiB free** plus Docker build space. You'll need Bash, Git, curl, Python 3.11+ and a SHA-256 utility.

```bash
git clone https://github.com/slow4cyl/qwen4-rtx5090-stack.git
cd qwen4-rtx5090-stack
./install.sh
```

The installer verifies the **34.4 GB model pack**, builds [Basalt](https://github.com/jesdga95/basalt) for Blackwell, installs the 5090 expert profile and starts a local server. It checks model readiness before returning. No GPU clock or system tuning changes are required.

**Open [the web console](http://127.0.0.1:18185/)** or try a first prompt from the terminal.

```bash
curl -fsS http://127.0.0.1:18185/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "Qwen4-35B-A3B",
    "messages": [{"role": "user", "content": "Write a Python function that streams a large CSV in batches."}],
    "reasoning_effort": "off",
    "max_tokens": 512,
    "stream": false
  }'
```

> [!NOTE]
> New installs listen on `127.0.0.1`. The fast preset enables relaxed drafting and two control vectors that reduce refusals. [Change either setting](#tuning) before comparing outputs with another deployment.

<details>
<summary><strong>Check your system or customize the install</strong></summary>

```bash
nvidia-smi --query-gpu=name,memory.total,compute_cap --format=csv
docker info
./install.sh --dry-run
```

| Installer option | Use it to |
|---|---|
| `--prefix /path/to/stack` | Store the pack, cache, checkout and launcher on your preferred drive. |
| `--port 18186` | Choose another API port. |
| `--no-start` | Install without starting the server or running the smoke test. |
| `--mode load --image-tar /path/to/image.tar` | Use your own Docker archive tagged `basalt-qwen4:perf-p2b4`. |
| `--install-host-tuning` | Apply optional [host settings](host-tuning/) with sudo after reviewing them. This affects the entire machine. |

An existing `basalt-qwen4` container stops a new install. If you already installed the kit, check its status first. A new build requires the [pinned engine and both patches](VERSIONS.md). Restarting an older image alone will not add them.

</details>

## Performance

One tuned **RTX 5090** at a 600 W power limit decoded a single coding request at **908 tokens/s**. With 64 coding requests arriving together, it delivered **3,871 tokens/s** across the batch, timed from the first request to the last completion. The test host had 46.6 GiB RAM and NVMe storage.

| Workload | Original | Tuned | Change |
|---|---:|---:|---:|
| Code · 1 client | 907 | **908** | ≈ flat |
| Prose · 1 client | 570 | **570** | ≈ flat |
| Code · 48 clients | 3,504 | **3,698** | +5.5% |
| Essays · 64 clients | 3,427 | **3,797** | +10.8% |
| Field guides · 64 clients | 2,899 | **3,240** | +11.8% |
| Code · 64 clients | 3,442 | **3,871** | +12.4% |
| Mixed · 64 clients | 3,252 | **3,657** | +12.4% |

All rates are output tokens/s. Original and tuned figures come from two rounds at the same GPU settings. The largest throughput gains came at high concurrency. [Per-run numbers, latency and methodology](benchmarks/README.md#throughput)

### Come back to a long conversation

Send a 65,485-token prompt, fill every slot twice with unrelated work, then retry the prompt. The previous setup reread the entire archive. The tuned cache kept **65,480 tokens** and read only **five**. The complete short answer took **49 ms** instead of **1,813 ms**.

![The complete 65K retry fell from 1,813 ms to 49 ms after two full request waves.](docs/images/retention.svg)

A follow-up asking for a different fact in the same archive took **60 ms**. A fresh 65K prompt took about **1.86 seconds** in the sustained test. Cache hits depend on the prefix and intervening traffic.

### Push toward a million tokens

The cold 999,898-token prompt ran at **25,183 input tok/s**. The server then read a second 389,896-token archive, handled 14 coding requests and returned the correct verification word from each archive. All five retrieval checks passed.

All 64 slots share one KV pool. The 1,048,576-token ceiling applies to one request. Very long chats can move experts into system RAM and slow down other requests. [Long-context results](benchmarks/README.md#long-context)

### Run your own test

From the repository directory, run the solo test on an idle server. The optional second command occupies all 64 slots.

```bash
python3 benchmarks/run.py
python3 benchmarks/run.py --clients 64
```

**30 minutes under load** &nbsp;·&nbsp; 17,080 requests &nbsp;·&nbsp; 9,408 matching seeded replies &nbsp;·&nbsp; 56 recovered disconnects

The test also covered image inputs, tool arguments, strict JSON and returning conversations. [Read the full validation report](benchmarks/README.md#sustained-load).

## Connect your tools

| Client | Local endpoint |
|---|---|
| Browser | [Web console](http://127.0.0.1:18185/) |
| OpenAI-compatible client | `http://127.0.0.1:18185/v1` |
| Anthropic-compatible Messages | `http://127.0.0.1:18185/v1/messages` |
| Model ID | `Qwen4-35B-A3B` |
| Diagnostics | [Health](http://127.0.0.1:18185/health) · [Models](http://127.0.0.1:18185/v1/models) · [Metrics](http://127.0.0.1:18185/metrics) |

Use the generated launcher for day-to-day control. A restart clears in-memory conversations. After a reboot, start the server again.

```bash
~/basalt-stack/start-stack.sh status
~/basalt-stack/start-stack.sh logs     # Follow logs until Ctrl+C
~/basalt-stack/start-stack.sh stop
~/basalt-stack/start-stack.sh start
```

<details>
<summary><strong>Require a key or serve trusted clients on your LAN</strong></summary>

The default local endpoint needs no key. To require one for API calls, create a key file in the cache directory that Docker mounts at `/data`.

```bash
(set -C && umask 077 && openssl rand -hex 32 > ~/basalt-stack/cache/api.key) &&
  API_KEY_FILE=/data/api.key ~/basalt-stack/start-stack.sh restart
```

Send `Authorization: Bearer <key>` or `x-api-key: <key>`. Include `API_KEY_FILE` again with future starts and restarts. To listen beyond this computer, explicitly set `HOST=0.0.0.0` and restrict the port to trusted clients. Health and console routes remain accessible. The launcher uses host networking and grants the container `SYS_ADMIN` and `SYS_NICE`. Use trusted images only.

</details>

## Tuning

The [launcher](config/qwen4.sh) sets the measured defaults. The [four-row DFlash2 patch](config/patches/dflash2-5090.patch) shortens speculative work from 48 active slots and batches KV preparation. The **4,160 MiB checkpoint pool** fits one more retained checkpoint than the old 4,096 MiB pool on this pack. That extra slot protected the long retry in our test.

For strict drafting with both control vectors disabled, run the following once. To restore the preset, restart again without the overrides.

```bash
RELAXED= EXTRA_ARGS= ~/basalt-stack/start-stack.sh restart
```

<details>
<summary><strong>Runtime settings and tradeoffs</strong></summary>

| Variable | Preset | What changes |
|---|---|---|
| `MAX_RUNNING` | `64` | Concurrent request slots. |
| `MAX_CONTEXT` | `1048576` | Maximum tokens per request. |
| `DRAFTER` | `dflash2` | The alternative MTP head was slower on our short code test. |
| `RELAXED` | `0.9` | Can change sampled output. Empty selects strict drafting. |
| `EXTRA_ARGS` | Two separate projections | Strength 1.0 on layers 8–33. Setting this replaces the entire vector argument list. |
| `KV` / `KV_POOL` | `nvfp4` / `on` | Shared quantized KV storage. |
| `PREFILL_CHUNK` | `auto:8192` | Caps prompt chunks at 8,192 tokens. |
| `PLE_IO` | `direct` | Reads embeddings from disk. A fast local SSD helps. |
| `CHECKPOINT_POOL_MIB` | `4160` | Shared live checkpoints. Costs 63 MiB more page-locked RAM in this setup. |
| `CONN_CACHE_MIN_TOKENS` | `1024` | Favors longer histories. Short chats can lose reuse sooner. |
| `CONN_CACHE_MIB` | `4096` | Separate RAM budget for parked conversations. |
| `VRAM_RESERVE_MIB` | `700` | GPU memory headroom. |
| `ANSWER_ROOM` | `0` | Disables automatic answer reservation. Leave enough generation budget for reasoning. |

The generated launcher disables the projections if either vector cannot be verified at installation. For exact machine-readable output, request a strict JSON schema. Plain prompts sometimes produce Markdown fences.

</details>

<details>
<summary><strong>Troubleshooting and removal</strong></summary>

| Symptom | First check |
|---|---|
| Docker cannot see the GPU | Check `nvidia-smi`, Docker access and the NVIDIA container runtime. |
| Engine patch fails | Inspect edits in the install's `src` directory. A fresh `--prefix` gives you a clean checkout. |
| Startup takes a while | Follow `~/basalt-stack/start-stack.sh logs` and look for `"loaded": true` in `/health`. |
| Model digest differs | Check the [pinned SHA-256](VERSIONS.md). Move the mismatched file aside before downloading again. |
| Slow after a large prompt | Compare `engine.expert_slots` in `/metrics` with the 10,240 fully resident experts on the test machine. |
| Empty final answer | Raise the output token budget or lower the reasoning effort. |

From the checkout, `./uninstall.sh` asks for confirmation before removing the container, image and **entire installation directory including the model and cache**. Use `PREFIX=/your/path ./uninstall.sh` for a custom prefix. Restore any host settings separately.

</details>

---

[MIT license](LICENSE) · [Build pins and credits](VERSIONS.md) · [Benchmark data](benchmarks/data/) · [Basalt](https://github.com/jesdga95/basalt) · [Qwen4 NVFP4 pack](https://huggingface.co/jesdga/Qwen4-35B-A3B-Basalt)
