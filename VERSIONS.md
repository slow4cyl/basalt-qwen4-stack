# Build and configuration

[README](README.md) · [Performance and methods](benchmarks/README.md) · [Launcher](config/qwen4.sh)

## P24 · Basalt v0.8.0

Run `./install.sh --variant p24`. [The installer](install.sh) builds `basalt-qwen4:p24-0.8.0` from the following source. It uses container `basalt-qwen4-p24`, directory `~/basalt-stack-p24` and the shared model, CUDA and runtime settings documented below. The original stable variant occupies a separate directory.

| Source | Exact Git commit |
|---|---|
| [Basalt v0.8.0](https://github.com/jesdga95/basalt/tree/bb70ebecd4fa0a0413aceaa42922f36b3fe810b7) | `bb70ebecd4fa0a0413aceaa42922f36b3fe810b7` |
| [Ported customizations](config/patches/p24/production.patch) | `3193bac4b274c02b794860dfda432c7d6c214731` |
| [P24](config/patches/p24/p24.patch) | `000857369845573143400fa1e2a20fd303ffe68b` |

The last two commits are reconstructed locally by [prepare-p24.py](scripts/prepare-p24.py). It verifies both patch digests, both source trees and both Git commits. The final tree is `9ba2f37c5d05ece4d045d86b21754656a9d163f1`. Metrics may display the ten-character ID `0008573698` as the integer `8573698`.

```bash
git -C ~/basalt-stack-p24/src rev-parse HEAD 'HEAD^{tree}'
python3 -B scripts/prepare-p24.py ~/basalt-stack-p24/src
```

The measured experimental binary had SHA-256 `bb2fdb0d3ce6bf73bb72dfc70c15c15afd8e08ce274d04121bae05eaea577772`. That build reused a CUDA builder and unchanged objects. This kit builds from source. The reference hash identifies the tested executable and may differ on a new toolchain. [Engineering notes and validation limits](docs/P24.md)

## Stable Y

The 14 December 2026 preset uses the four-row DFlash2 engine with the 4,160 MiB checkpoint pool. The API still identifies itself as Basalt `v0.7.3` across several revisions. Check the source revision, patches and binary when comparing machines.

### Stable source and shared components

| Component | Reference |
|---|---|
| Basalt | [`e98ded51ac173551e9512fbaabc67fb7473f9b80`](https://github.com/jesdga95/basalt/tree/e98ded51ac173551e9512fbaabc67fb7473f9b80) |
| Local changes | [Separate control vectors](config/patches/cvec-separate/) and [DFlash2 scheduling](config/patches/dflash2-5090.patch) |
| CUDA | `nvidia/cuda:13.4.3-devel-ubuntu24.04` and `nvidia/cuda:13.4.3-runtime-ubuntu24.04` |
| [Docker build](config/Dockerfile.qwen4) | Release, `BASALT_MODELS=qwen4exp`, `CMAKE_CUDA_ARCHITECTURES=120` |
| Image tag | `basalt-qwen4:perf-p2b4` |
| Pack | [Qwen4-35B-A3B-NVFP4.basalt](https://huggingface.co/jesdga/Qwen4-35B-A3B-Basalt), 34,384,266,513 bytes with bundled DFlash2 and MTP heads |
| Placement | [5090 expert profile](config/models/qwen4exp-40x256-5090.prof), adaptive swapping enabled |

The installer checks out the exact revision, applies the vector changes, regenerates the flags, and patches DFlash2. It checks the [13 changed files](config/patches/engine.sha256) against the tested tree before invoking Docker. Reruns check already patched sources. A prebuilt archive bypasses compilation and source checks. Supply an archive you trust.

## Checksums

The installer checks the model and both vectors against SHA-256 values. The URLs for these downloads use moving branches. A changed model fails verification. An unavailable or mismatched vector causes the generated launcher to omit both projections. Review the installer output before testing.

```text
09bc931b1a7b8e2544fcc2b9d8c567f72e778fd4b4cbad0d7c21f7a74e3d07c0  Qwen4-35B-A3B-NVFP4.basalt
eba9e50324261b8769ac177c40e49f6af7c00c817f61d5835ff956f59f30c515  qwen4-35b-cvec.gguf
419463e46f6177a1315fe55ace1e6b72addc705481cca2e898bd70d82cc93e8a  qwen4-35b-cvec-dir2.gguf
2a49b086aafad652b0087044751eb3c7efb4db2c520fb8ab34b9b58723c5e69a  qwen4exp-40x256-5090.prof
6bfabe1f80c8814bfa6387515c7bfec6b7b8472ecca2d095ec05a9364f52cb81  dflash2-5090.patch
```

Run the following from the kit checkout after a stable Y source install.

```bash
manifest="$PWD/config/patches/engine.sha256"
(cd ~/basalt-stack/src && git rev-parse HEAD && sha256sum --check "$manifest")
docker image inspect basalt-qwen4:perf-p2b4 --format '{{.Id}}'
docker run --rm --network none --entrypoint sha256sum basalt-qwen4:perf-p2b4 /opt/basalt/bin/basalt
```

Reference engine SHA-256 is `408a6ecdb07c94e2e434917e6982531403626c7bd5d59f03e204b8dc1c8ad967`. The reference CUDA builder reproduced that executable from the kit's patched source. Base image tags and Ubuntu packages can change between builds. A local Docker image ID or compiler output can therefore differ even with the same source.

## Serving profile

The generated `start-stack.sh` records the model and cache directories, container name, port and image. Other settings come from [qwen4.sh](config/qwen4.sh) and the environment for that launch. Keep any overrides you depend on in your own startup script.

| Area | Settings |
|---|---|
| Network | `HOST=127.0.0.1`, `PORT=18185`, Docker host network, no API key by default |
| Capacity | `MAX_RUNNING=64`, `MAX_CONTEXT=1048576`, `KV=nvfp4`, `KV_POOL=on` |
| Draft | `DRAFTER=dflash2`, `--spec 8`, `--suffix-draft 3`, `RELAXED=0.9` |
| Memory | `VRAM_RESERVE_MIB=700`, `--ram-reserve-mib 2048`, `PLE_IO=direct` |
| Prompt | `PREFILL_CHUNK=auto:8192`, `PROMPT_CACHE=6`, `CHECKPOINT_POOL_MIB=4160` |
| Conversation | `CONN_CACHE_MIB=4096`, `CONN_CACHE_MIN_TOKENS=1024`, default LRU eviction |
| Responses | `SCRIPT_FILTER=auto`, `ANSWER_ROOM=0`, two separate control vectors at 1.0 on layers 8–33 |
| Profiles | `PROFILE=/models/qwen4exp-40x256-5090.prof`, `PROFILE_SAVE=/data/expert-profile-learned.prof` |

An explicit empty value omits an optional flag such as `RELAXED`, `PROFILE` or `CHECKPOINT_POOL_MIB`. Setting `EXTRA_ARGS` replaces **all** vector arguments. The measured trial servers used loopback, fresh caches and disabled profile saving. The installed launcher saves the learned profile. No clock, voltage or power adjustment is part of this preset.

## Credits and licenses

- [Stack installer and launcher](LICENSE) · MIT
- [Basalt](https://github.com/jesdga95/basalt) by Jesús Gulfo · [MIT notice for included engine code](config/patches/LICENSE.basalt)
- [Community Qwen4 NVFP4 pack](https://huggingface.co/jesdga/Qwen4-35B-A3B-Basalt) by jesdga · Apache-2.0
- [DFlash2](https://huggingface.co/RadixArk/Qwen4-35B-A3B-Dflash2) by RadixArk · Apache-2.0
- [Control vectors](https://github.com/cxfcxf/qwen4-35b-cvec) by cxfcxf · Apache-2.0
- [CUDA base images](https://hub.docker.com/r/nvidia/cuda) · NVIDIA terms
