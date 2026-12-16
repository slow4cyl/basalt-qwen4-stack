# Benchmark your RTX 5090

[Back to setup](../README.md) · [Engine and pack](../VERSIONS.md) · [Measurements](data/)

From the repository root, run the first command on an idle server. The second command sends two 64-client waves and will occupy every slot. It can evict other conversations from cache.

```bash
python3 benchmarks/run.py
python3 benchmarks/run.py --clients 64
```

The script uses only the Python standard library and connects to `127.0.0.1:18185`. Use `--port` for a different local port, `--runs` for a different number of repetitions, or `--clients 48` to try a smaller batch. If your installation requires a key, set `QWEN_API_KEY` in the benchmark process environment.

The benchmark uses the same greedy Python LRU cache task as the reference tests. For one client it reports the median engine decode rate across five requests capped at 512 tokens. For concurrent runs it adds an individual work item number to the prompt and requests 384 tokens per client. Each wave starts behind a thread barrier. The script reports output tokens divided by time from the first request to the final completion, plus p95 time to first visible text. It flags competing traffic and changed replies on repeats. A different cache history, GPU state or host can change both output and speed.

## P24 on Basalt v0.8.0

[Engineering notes](../docs/P24.md) · [512K run](CONTEXT.md) · [P24 measurements](data/p24/)

The short script above retains the older 384-token concurrent workload. The 15 December series used separate prompts and budgets. Compare each row only with its own control. In the CSVs, Y is the qualified earlier image, P24 is the experimental layer on that earlier image, Y080 is the ported v0.8.0 control and **P24080 is the build installed by `--variant p24`**.

| Test | Y080 | P24080 | Difference |
|---|---:|---:|---:|
| Warm solo code, engine tok/s | 915.64 | 935.88 | +2.21% |
| Warm solo prose, engine tok/s | 575.28 | 590.28 | +2.61% |
| Independent code, 1,024 tokens, client tok/s | 732.55 | 748.45 | +2.17% |
| Independent prose, 896 tokens, client tok/s | 506.31 | 518.34 | +2.38% |
| 48 code clients × 448 tokens, aggregate tok/s | 3,479 | 4,327 | +24.37% |
| 64 code clients × 512 tokens, aggregate tok/s | 3,958 | 4,936 | +24.70% |
| 64 prose clients, up to 480 each, aggregate tok/s | 3,230 | 4,225 | +30.82% |
| 64 mixed clients × 512 tokens, aggregate tok/s | 3,667 | 4,562 | +24.41% |

Two pairs ran in opposite orders on the same tuned 5090. Each process supplies one replication. Coding throughput improved 24.51% and 24.89% in those pairs. That is limited evidence about variance. [Workloads](data/p24/workloads.csv) includes both orders and counts of changed replies. [Delivery](data/p24/delivery.csv) contains mean per-launch P95 latency in milliseconds and mean counts of streams with 50 ms pauses. Multiply the latter by two for totals over both launches.

[Answers](data/p24/answers.csv) compares outputs across builds and repeats. [History](data/p24/history-summary.csv) compares different preceding workloads. [Active times](data/p24/active-means.csv) and [startup](data/p24/startup-median.csv) use seconds. [Rebuild the charts](../scripts/figures.py) with `python3 scripts/figures.py`.

## Throughput

**Stable Y archive.** All results below belong to the 14 December series. Its sustained test does not qualify P24.



**Reference system** · 14 December 2026 · One RTX 5090 32 GB · AMD EPYC 4585PX · 46.6 GiB RAM · NVMe · Linux · NVIDIA 620.85.02 · CUDA 13.4.3 · 600 W limit

This card had a custom clock and voltage profile, including a +404 MHz XBAR offset. Earlier, higher offsets caused intermittent output differences. Start with your own card at stock settings. The kit does not install a clock profile. These numbers describe one machine.

| Workload | Tuned run 1 | Tuned run 2 | Mean tok/s |
|---|---:|---:|---:|
| Code · solo | 907.8 | 907.5 | **907.7** |
| Prose · solo | 570.0 | 569.9 | **570.0** |
| Essays · 8 clients | 1,522.7 | 1,520.8 | **1,521.8** |
| Essays · 32 clients | 2,817.8 | 2,790.8 | **2,804.3** |
| Code · 48 clients | 3,700.9 | 3,696.0 | **3,698.4** |
| Essays · 64 clients | 3,789.5 | 3,803.9 | **3,796.7** |
| Field guides · 64 clients | 3,239.6 | 3,240.8 | **3,240.2** |
| Code · 64 clients | 3,863.5 | 3,877.6 | **3,870.6** |
| Mixed · 64 clients | 3,661.2 | 3,652.4 | **3,656.8** |

Each solo rate is the median of five 512-token runs with seed 42 and reasoning off. Prose used temperature 0.7. Concurrent essays used 512 tokens and two waves at 64 clients. The other concurrent workloads used 384 tokens. The table averages the unrounded run measurements. The short script above isolates the coding tasks. The full tests also ran synthetic retrieval, vision, structured output, tool and disconnect workloads between batches.

### What changed

- **A** is the earlier Basalt build with separate vector support. **Q** adds four-row DFlash2 at 48 or more slots, segmented KV preparation and a corrected proposal stride. [Original measurements](data/bench404-AQ.csv) · [Varied workloads](data/bench404-AQ-variety.csv)
- **Y** is the stable preset. It adds two cache settings to Q. The final comparison ran Q, Y, Y, Q in fresh processes at the same clocks. Both pairings improved throughput on all four 64-client tasks. [Complete table](data/p4pairy-QY.csv)
- The [progress table](data/progress-Y.csv) compares A with Y across the two rounds. The final cache change alone improved 64-client throughput by **1.84–4.37%** over Q and reduced the p95 time to first visible text by **6.69–11.57%**. Solo performance stayed flat. Two paired trials show repeatability on this host, with limited information about variance. [All three configurations](data/progress-Y.csv)

## Long context

A long chat can fill the shared KV pool. When that happens, some experts may move to CPU memory. Full residency on the test system was 10,240 experts. The deep sequence reached 8,510. A repeated coding prompt can produce different text if the active experts or reused state change.

| Cold prompt | Input tok/s | Measurement |
|---|---:|---|
| 16,277 tokens | 32,130 | Mean of the final pair |
| 65,437 tokens | 38,584 | Mean of the final pair |
| 999,898 tokens | 25,183 | Final deep test |

The 16K and 65K cold rates were 0.61% and 0.13% lower than Q. In the [deep sequence](data/p4longy-deep.csv), the server read 999,898 tokens, repeated the request, read 389,896 different tokens, answered 14 coding prompts and returned to each archive. Q and Y matched on all 19 answers. Both found all five keys and reused 999,897 and 389,891 tokens on the two returns.

### Why one checkpoint mattered

![Stable Y reduced the 65K retry from 1,813 ms to 49 ms](../docs/images/retention.svg)

The previous pool held 63 saved checkpoints plus a buffer for a save in flight. Filling every slot could displace the checkpoint taken just before an answer. The completed conversation was too long to match an exact retry of the original request. With 4,160 MiB the pool held 64 saved checkpoints plus the save buffer. A separate 1,024-token threshold favored longer conversations in the parked RAM cache.

| After intervening traffic | Previous Q | Tuned Y | Change |
|---|---:|---:|---:|
| New question on the 65K archive | 1,820.68 ms | 60.06 ms | −96.70% |
| Exact retry after 64 JSON and 64 tool requests | 1,813.47 ms | 49.37 ms | −97.28% |
| Exact retry after 64 code and 64 mixed requests | 1,832.12 ms | 50.39 ms | −97.25% |

These times include the complete short answer. The change costs about 63 MiB in additional locked checkpoint memory and can retain more history in RAM. Post-pressure retries of the 663-token prompt missed on both configurations. All twelve edits of archive keys returned the updated value without stale reuse. [Long retries](data/p4pairy-cache.csv) · [Short and edited histories](data/p4pairy-short.csv)

## Sustained load

The final run completed **56 cycles in 1,805.24 seconds**, totaling **17,080 API requests**. Each cycle included image inputs, an interrupted stream, 64 tool arguments, 64 strict JSON objects, a fresh archive, concurrent generations and a return to that archive.

| Check | Result |
|---|---:|
| Seeded load replies matching by text digest, length and finish reason | 9,408 / 9,408 |
| Strict JSON IDs and tool arguments | 3,584 each |
| Image checks | 112 / 112 |
| Recovered disconnects | 56 / 56 |
| 65K retries reading only five prompt tokens | 56 / 56 |
| Median cold response / median retry | 1,859 ms / 53 ms |
| Native 128-token sequences matching after sustained load | 675 / 675 |

The first 52 cycles also matched an earlier run at the same offset. This comparison includes the same streamed replies and both archive answers per cycle. [Cycles](data/cycles.jsonl) · [Matched measurements](data/p4longy-match.csv) · [Native check](data/p4longy-hot.csv) · [Qualification log](data/qualification.txt)

### Limits and rejected changes

The retained configuration passed the measured tests. Use a strict schema for agents that parse JSON. In the paired tests some plain prompts returned Markdown fences and some integer-only answers included bold formatting. [Prompt-only results](data/p4pairy-answers.csv)

The source build excludes two experimental NVFP4 paths that changed sampled replies, an eviction patch with one unexplained mismatch in 3,192 streamed answers, and a larger 4,608 MiB pool that changed 13 of 14 coding responses during expert movement. The benchmark does not establish identical output for every prompt, clock setting or workload.
