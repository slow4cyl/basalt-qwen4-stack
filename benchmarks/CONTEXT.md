# P24 · 512K generated tokens on one RTX 5090

[Results](README.md) · [Saved timings, token counts and digests](data/p24/context.json)

Basalt v0.8.0 with P24 completed this single sequence in **6 min 38 s**. The server reported zero reused tokens across all three requests. The seed and the two generated halves were counted separately.

| Request | Tokens in | Tokens out | First text | Total |
|---|---:|---:|---:|---:|
| Start the sequence | 48 | 262,144 | 0.066 s | 176.27 s |
| Continue the first reply | 262,144 | 262,144 | 7.55 s | 204.05 s |
| Reread both replies and retrieve the first name | 524,335 | 8 | 16.83 s | 16.86 s |

![Generation rate by block](../docs/images/context.svg)

## Reproduce the workload

Use an idle local server with the full 1,048,576-token context. This occupies the GPU for several minutes and may displace other conversations. Use raw `/v1/completions`, temperature zero, one request at a time. Keep the text exactly as received, including trailing whitespace.

1. Stream a maximum of 262,144 tokens using the exact `seed` string in [context.json](data/p24/context.json). Basalt rejects an empty prompt.
2. Send only the first response as the next prompt at the same limit. The first response ended mid-row. Verify both completion counts in the final usage chunks.
3. Concatenate the two responses without a separator. The `/tokenize` count was 524,288. The final prompt used the strings below around the concatenation. Request up to 32 tokens without streaming.

```python
head = "\n<|im_start|>user\nRemember the first line of this catalog.\n\n"
tail = ("\n\nWhat is the first station name in this catalog? Reply with just the exact "
        "station name including its prefix and number, without quotes."
        "<|im_end|>\n<|im_start|>assistant\n<think></think>")
prompt = head + first + second + tail
```

Check the latest request in `/metrics` after each step. Confirm `reused` is zero and the server counts match. A repeated run can reuse cached prefixes. The final 47 extra tokens were formatting and the question.

P24 returned `station_393027`, which appeared once. All 18,724 complete rows followed the numeric pattern through the join. The first half averaged 1,487.3 tok/s and the second 1,333.9 tok/s. The sequence is repetitive and the two halves accepted 94.2% and 91.7% of draft tokens. This one run tests continuity and one lookup. Complex code and long-context reasoning need separate evaluation.
