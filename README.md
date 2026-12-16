<h1 align="center">
  <img src="docs/images/rtx-5090.svg" width="100%" alt="Qwen4 on the RTX 5090 — local inference with Basalt, NVFP4 and DFlash2">
</h1>

<p align="center">
  <strong>Qwen4-35B-A3B on a single 32 GB RTX 5090</strong><br>
  64 request slots &nbsp;·&nbsp; 1,048,576-token context &nbsp;·&nbsp; Vision &nbsp;·&nbsp; Tools
</p>

<div align="center">

**P24 &nbsp; / &nbsp; Basalt v0.8.0**

| 936&nbsp;tok/s | 4,936&nbsp;tok/s | 16.51&nbsp;s |
|:---:|:---:|:---:|
| Warm solo code | 64 coding clients combined | Read 512K from scratch |

[**Install**](#quick-start) &nbsp;·&nbsp; [Inside P24](docs/P24.md) &nbsp;·&nbsp; [Results](#performance) &nbsp;·&nbsp; [512K test](#the-512k-test) &nbsp;·&nbsp; [API](#connect-your-tools) &nbsp;·&nbsp; [Benchmarks](benchmarks/README.md)

</div>

P24 builds Qwen4 from pinned Basalt source, downloads the NVFP4 pack and installs a placement profile for the 5090. At 64 coding clients, P24 increased throughput by **24.7%** and cut P95 time to first text from **2.30 s to 0.92 s** on Basalt v0.8.0.

## Quick start

Use Linux x86-64, an RTX 5090, a CUDA 13 compatible driver, Docker and the [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html). Have Bash, Git, curl, Python 3.11+ and a SHA-256 utility available. Allow **50 GiB free per installation** plus Docker build space. The model download is 34.4 GB.

```bash
git clone https://github.com/slow4cyl/qwen4-rtx5090-stack.git
cd qwen4-rtx5090-stack
./install.sh
```

The installer builds P24, starts the server on port 18185 and checks that the model is ready. The [launcher](docs/OPERATIONS.md) is `~/basalt-stack-p24/start-stack.sh`.

### Send your first request

Open the [local console](http://127.0.0.1:18185/) or use the API.

```bash
curl -fsS http://127.0.0.1:18185/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "Qwen4-35B-A3B",
    "messages": [{"role":"user","content":"Write a Python function that streams a large CSV in batches."}],
    "reasoning_effort": "off",
    "max_tokens": 512,
    "stream": false
  }'
```

The launcher listens on `127.0.0.1` by default. [Runtime settings](docs/OPERATIONS.md#runtime-settings) include relaxed drafting and two control vectors.

## Performance

One tuned RTX 5090, two launch orders, the same pack and prompts. The control is Basalt v0.8.0 with the earlier kit's customizations ported forward. The second column of rates adds P24. The values below are output tokens per second.

| Workload | v0.8.0 control | With P24 | Change |
|---|---:|---:|---:|
| Warm code · 1 client | 916 | **936** | +2.2% |
| Warm prose · 1 client | 575 | **590** | +2.6% |
| Code · 48 clients | 3,479 | **4,327** | +24.4% |
| Code · 64 clients | 3,958 | **4,936** | +24.7% |
| Prose · 64 clients | 3,230 | **4,225** | +30.8% |
| Mixed · 64 clients | 3,667 | **4,562** | +24.4% |

Solo figures measure engine decode. Concurrent figures count **all clients together**, including time spent waiting for the first token. The 64-client coding test requested 512 tokens per client. The older 3,871 tok/s result used a different 384-token test.

![With P24, P95 time to first visible text fell to 916 ms for code, 582 ms for prose and 882 ms for mixed requests.](docs/images/first-text.svg)

For coding, P95 completion fell from 8.13 to 6.50 seconds. [Timing data and methodology](benchmarks/README.md#p24-on-basalt-v080)

## The 512K test

We gave Qwen a 48-token starter and asked it to continue a numbered catalog. It generated 262,144 tokens in one reply. We sent that output back by itself, generated 262,144 more, then fed both replies back with a question about the first line.

![The first 256K averaged 1,487 tokens per second and the second averaged 1,334.](docs/images/context.svg)

In **6 minutes 38 seconds**, Qwen generated 524,288 tokens and reread them with **zero cached input tokens**. The fresh read took 16.51 seconds. It returned the first station name exactly. An offline comparison checked all 18,724 complete rows and the partial final row.

The second half retained 89.7% of the first half’s generation speed. [Reproduce the numbered catalog test](benchmarks/CONTEXT.md)

### One million tokens

P24 read a fresh 999,898-token prompt at **26,195 input tok/s** and retrieved the requested key. [Run details and output comparisons](docs/P24.md#test-results) · [Earlier Y benchmarks](benchmarks/README.md#throughput)

## Connect your tools

| Client | Local endpoint |
|---|---|
| Browser | [Web console](http://127.0.0.1:18185/) |
| OpenAI-compatible client | `http://127.0.0.1:18185/v1` |
| Anthropic-compatible Messages | `http://127.0.0.1:18185/v1/messages` |
| Model ID | `Qwen4-35B-A3B` |
| Diagnostics | [Health](http://127.0.0.1:18185/health) · [Models](http://127.0.0.1:18185/v1/models) · [Metrics](http://127.0.0.1:18185/metrics) |

```bash
~/basalt-stack-p24/start-stack.sh status
~/basalt-stack-p24/start-stack.sh logs    # Ctrl+C stops following the log
```

## Tuning

Start with the supplied profile and stock GPU settings. For strict drafting with the two projections disabled, run `RELAXED= EXTRA_ARGS= ~/basalt-stack-p24/start-stack.sh restart`. Restarting clears in-memory conversations. [Installation, access control, tuning and removal](docs/OPERATIONS.md)

## Run your own test

On an idle server, `python3 benchmarks/run.py` measures solo coding. [The benchmark guide](benchmarks/README.md) explains concurrency, workload differences, cache history and how to read the data.

---

[Inside the build](docs/P24.md) · [Versions, hashes and credits](VERSIONS.md) · [Measurements](benchmarks/data/) · [MIT license](LICENSE) · [Basalt](https://github.com/jesdga95/basalt) · [Qwen4 pack](https://huggingface.co/jesdga/Qwen4-35B-A3B-Basalt)
