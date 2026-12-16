# Run and manage your stack

[Quick start](../README.md) · [P24 details](P24.md) · [Versions](../VERSIONS.md)

## P24 launcher

Run `./install.sh` from the repository root to build and start P24. The launcher records the image, port, container name and mount paths.

```bash
~/basalt-stack-p24/start-stack.sh status
~/basalt-stack-p24/start-stack.sh logs
~/basalt-stack-p24/start-stack.sh stop
~/basalt-stack-p24/start-stack.sh start
```

## Installer options

| Installer option | Use it to |
|---|---|
| `--prefix /path/to/stack` | Store the pack, cache, checkout and launcher on your preferred drive. |
| `--port 18186` | Choose another API port. |
| `--no-start` | Install without starting the server or running the smoke test. |
| `--mode load --image-tar /path/to/image.tar` | Use your own Docker archive tagged `basalt-qwen4:p24-0.8.0`. |
| `--install-host-tuning` | Apply optional [host settings](../host-tuning/) with sudo after reviewing them. This affects the entire machine. |
| `--dry-run` | Print the plan before downloading anything. |

An existing container with the selected name blocks installation. Leave host tuning off unless you have reviewed the machine-wide changes. The installer backs up existing files to .bak-kit. Repeated installation may replace those backups.

## Access control

The default local endpoint needs no key. To require one for API calls, create a key file in the cache directory that Docker mounts at `/data`.

```bash
(set -C && umask 077 && openssl rand -hex 32 > ~/basalt-stack-p24/cache/api.key) &&
  API_KEY_FILE=/data/api.key ~/basalt-stack-p24/start-stack.sh restart
```

Send `Authorization: Bearer <key>` or `x-api-key: <key>`. Include `API_KEY_FILE` again with future starts and restarts. To listen beyond this computer, explicitly set `HOST=0.0.0.0` and restrict the port to trusted clients. Health and console routes remain accessible. The launcher uses host networking and grants the container `SYS_ADMIN` and `SYS_NICE`. Use trusted images only.

## Runtime settings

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

## Troubleshooting

| Symptom | First check |
|---|---|
| Docker cannot see the GPU | Check `nvidia-smi`, Docker access and the NVIDIA container runtime. |
| Engine patch fails | Inspect edits in the install's `src` directory. A fresh `--prefix` gives you a clean checkout. |
| Startup takes a while | Follow `~/basalt-stack-p24/start-stack.sh logs` and look for `"loaded": true` in `/health`. |
| Model digest differs | Check the [pinned SHA-256](../VERSIONS.md). Move the mismatched file aside before downloading again. |
| Slow after a large prompt | Compare `engine.expert_slots` in `/metrics` with the 10,240 fully resident experts on the test machine. |
| Empty final answer | Raise the output token budget or lower the reasoning effort. |

## Removal

Run `./uninstall.sh` to remove the P24 container, image and installation directory, including the model and cache. It asks for confirmation. For custom installs, supply the original `PREFIX` and `CONTAINER` environment variables. Restore optional host settings separately.
