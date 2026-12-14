#!/usr/bin/env python3
"""Measure Qwen4 code generation on an idle local Basalt server. Standard library only."""
import argparse
import concurrent.futures
import hashlib
import json
import math
import os
import statistics
import threading
import time
import urllib.request

PROMPT = (
    "Implement a Python LRU cache with TTL using the standard library. Include type "
    "annotations, a fake clock, and five pytest tests. Explain the algorithm and edge cases in detail."
)


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--clients", type=int, choices=[1, 8, 32, 48, 64], default=1)
    cli.add_argument("--runs", type=int, help="default 5 solo or 2 concurrent waves")
    cli.add_argument("--port", type=int, default=18185)
    args = cli.parse_args()
    if not 0 < args.port < 65536 or (args.runs is not None and args.runs < 1):
        cli.error("choose a valid port and a positive number of runs")
    n = args.clients
    runs = args.runs or (5 if n == 1 else 2)
    url = f"http://127.0.0.1:{args.port}"
    headers = {"Content-Type": "application/json"}
    if os.environ.get("QWEN_API_KEY"):
        headers["Authorization"] = "Bearer " + os.environ["QWEN_API_KEY"]

    def get_state():
        with urllib.request.urlopen(urllib.request.Request(url + "/metrics", headers=headers),
                                    timeout=5) as response:
            state = json.load(response)
        slots = state["live"]["slots"]
        if slots["active"] or slots["queue_depth"] or slots["total"] < n:
            raise RuntimeError("server busy or too few slots available")
        if state["engine"]["model"] != "Qwen4-35B-A3B":
            raise RuntimeError("unexpected model")
        return state

    def generate(i):
        prompt = PROMPT if n == 1 else f"Work item {i}. {PROMPT}"
        payload = dict(model="Qwen4-35B-A3B", temperature=0, seed=42, reasoning_effort="off",
                       max_tokens=512 if n == 1 else 384, stream=True,
                       stream_options={"include_usage": True},
                       messages=[dict(role="user", content=prompt)])
        req = urllib.request.Request(url + "/v1/chat/completions", json.dumps(payload).encode(), headers)
        first = tokens = finish = None
        digest = hashlib.sha256()
        gate.wait(timeout=30)
        start = time.perf_counter()
        with urllib.request.urlopen(req, timeout=240) as response:
            for line in response:
                if not line.startswith(b"data:"):
                    continue
                raw = line[5:].strip()
                if raw == b"[DONE]":
                    break
                event = json.loads(raw)
                if "error" in event:
                    raise RuntimeError(event["error"])
                if event.get("usage"):
                    tokens = event["usage"]["completion_tokens"]
                for choice in event.get("choices", []):
                    text = (choice.get("delta") or {}).get("content")
                    if text:
                        first = first or time.perf_counter()
                        digest.update(text.encode())
                    finish = choice.get("finish_reason") or finish
        if not tokens or first is None or finish not in ("length", "stop"):
            raise RuntimeError("missing output, usage or finish reason")
        return start, time.perf_counter(), tokens, (first - start) * 1000, digest.digest()

    rates, decode = [], []
    reference = None
    for r in range(runs):
        before = get_state()
        gate = threading.Barrier(n)
        with concurrent.futures.ThreadPoolExecutor(max_workers=n) as pool:
            replies = list(pool.map(generate, range(n)))
        time.sleep(0.1)
        after = get_state()
        if after["totals"]["requests"] - before["totals"]["requests"] != n:
            raise RuntimeError("other traffic detected, retry on an idle server")
        starts, stops, counts, latency, digests = zip(*replies)
        if reference is not None and digests != reference:
            raise RuntimeError("repeat generated different text. Check placement and GPU stability.")
        reference = digests
        elapsed = max(stops) - min(starts)
        rates.append(sum(counts) / elapsed)
        p95 = sorted(latency)[math.ceil(.95 * n) - 1]
        print(f"Run {r + 1}   {sum(counts):,} output tokens   {rates[-1]:,.1f} API tok/s"
              f"   p95 first text {p95:,.1f} ms   {after['engine']['expert_slots']:,} GPU experts")
        if n == 1:
            last = after["requests"][0]
            if last["output_tokens"] != counts[0]:
                raise RuntimeError("mismatched telemetry")
            decode.append(last["decode_tok_s"])
    if decode:
        print(f"Median solo decode   {statistics.median(decode):,.1f} tok/s")
    else:
        print(f"Mean aggregate throughput across {n} clients   {statistics.mean(rates):,.1f} tok/s")


if __name__ == "__main__":
    main()
