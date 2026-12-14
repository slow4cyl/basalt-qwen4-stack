#!/usr/bin/env python3
"""apply-cvec-separate.py - run from a basalt clone root (after checking out the base commit).

Replaces the three heavily-changed files (kept next to this script), inserts the small edits
anchored on unique lines, then regenerates the flag table (tools/flags/gen.py).  Fails loudly
when an anchor is not found exactly once.
"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))

# ---- 1. full-file replacements
for src, dst in [
    ("cvec.hpp", "include/basalt/models/qwen4exp/kernels/cvec.hpp"),
    ("cvec.cu", "src/models/qwen4exp/kernels/cvec.cu"),
    ("control_vectors.cpp", "src/models/qwen4exp/cli/control_vectors.cpp"),
]:
    if not os.path.exists(dst):
        sys.exit(f"missing {dst} - run from the clone root")
    shutil.copyfile(os.path.join(HERE, src), dst)
    print("replaced", dst)


def insert_lines(path, anchor, new_lines, before=False, add_indent=True):
    """Insert new_lines after the (unique) line containing anchor, or before it."""
    with open(path) as f:
        lines = f.read().split("\n")
    hits = [i for i, ln in enumerate(lines) if anchor in ln]
    if len(hits) != 1:
        sys.exit(f"anchor {anchor!r} found {len(hits)} times in {path}")
    i = hits[0]
    if add_indent:
        indent = lines[i][: len(lines[i]) - len(lines[i].lstrip())]
        body = [indent + ln for ln in new_lines]
    else:
        body = list(new_lines)
    j = i if before else i + 1
    lines[j:j] = body
    with open(path, "w") as f:
        f.write("\n".join(lines))
    print(f"inserted {len(new_lines)} line(s) into {path} (anchor: {anchor!r})")


# ---- 2. options.hpp: the new field
insert_lines(
    "include/basalt/models/qwen4exp/options.hpp",
    "int cvec_single = -1;",
    [
        "int cvec_combine = 0;                  ///< 0 = blend: the files' directions are summed into one per layer (llama.cpp); 1 = separate: each of up to two files is its own pass, in order",
    ],
)

# ---- 3. flags.cpp: parse the new flag (Choice kind validates the word before we get here)
insert_lines(
    "src/models/qwen4exp/flags.cpp",
    "case Flag::adapt_swaps:",
    [
        'case Flag::cvec_combine: o.cvec_combine = text == "separate" ? 1 : 0; break;',
    ],
    before=True,
)

# ---- 4. flags.toml: the flag's row (gen.py writes flag_table.inc, --help and the docs row from it)
insert_lines(
    "data/flags.toml",
    'cvec-dir.doc = ',
    [
        'cvec-combine.flag = {value = "blend|separate", type = "choice", choices = ["blend", "separate"], default = "blend", error = "--cvec-combine: blend or separate, got \'{value}\'", models = ["qwen4exp"]}',
        'cvec-combine.help = "how several vectors combine per layer: summed into one direction (default, llama.cpp), or each its own pass, in order"',
        'cvec-combine.doc = {type = "`blend`, `separate`", default = "`blend`", text = "Flash-Next only. `blend`: the files\' directions are summed into one direction per layer (llama.cpp\'s semantics). `separate`: up to two files, each applied as its own projection (or addition), in order - the rank-2 form Qwen4\'s refusal vectors need (SC117\'s abliteration edits two directions per layer)."}',
    ],
)

# ---- 5. cvec_parity.cpp: the rank-2 test, before the final verdict line
TEST = r"""    // ---- 7. --cvec-combine separate: two directions per layer, each its own pass in order (rank-2)
    std::printf("separate\n");
    {
        // fresh unit directions at kLayer: v1 (s = 1) and v2 (s = 0.5), v2 deliberately NOT orthogonal to v1,
        // so the sequential result differs from what a blend of the two would give
        std::vector<float> u1((size_t) N), u2((size_t) N);
        double n1 = 0.0;
        for (auto& x : u1) { x = nd(rng); n1 += (double) x * x; }
        n1 = std::sqrt(n1);
        double n2 = 0.0;
        for (int64_t j = 0; j < N; ++j) {
            u2[(size_t) j] = nd(rng) + 0.5f * u1[(size_t) j] / (float) n1;
            n2 += (double) u2[(size_t) j] * u2[(size_t) j];
        }
        n2 = std::sqrt(n2);
        std::vector<float> dA((size_t) (L * N), 0.0f), sA((size_t) L, 0.0f);
        std::vector<float> dB((size_t) (L * N), 0.0f), sB((size_t) L, 0.0f);
        for (int64_t j = 0; j < N; ++j) {
            dA[(size_t) (kLayer * N + j)] = (float) (u1[(size_t) j] / n1);
            dB[(size_t) (kLayer * N + j)] = (float) (u2[(size_t) j] / n2);
        }
        sA[(size_t) kLayer] = 1.0f;
        sB[(size_t) kLayer] = 0.5f;
        if (!k::cvec_upload(dA, sA, /*project*/ 0, 4, 44, N, HC, err, dB, sB)) {
            std::fprintf(stderr, "%s\n", err.c_str());
            return 2;
        }
        check(k::cvec().covers(kLayer), "separate: a layer either table steers is covered");
        up(dR, R);
        k::cvec_apply(dR, kLayer, T, D, nullptr, 0, nullptr, 0, false, nullptr);
        ck(cudaDeviceSynchronize(), "separate");
        {
            const auto got = down(dR, R.size());
            double worst = 0.0;
            for (int64_t t = 0; t < T; ++t)
                for (int64_t c = 0; c < HC; ++c) {
                    const float* h = R.data() + t * D + c * N;
                    const float* v1 = dA.data() + kLayer * N;
                    const float* v2 = dB.data() + kLayer * N;
                    // sequential: v1 first (s = 1), then v2 (s = 0.5) on the updated stream
                    double d1 = 0.0;
                    for (int64_t j = 0; j < N; ++j) d1 += (double) h[j] * v1[j];
                    std::vector<double> h1((size_t) N);
                    for (int64_t j = 0; j < N; ++j) h1[(size_t) j] = h[j] - d1 * v1[j];
                    double d2 = 0.0;
                    for (int64_t j = 0; j < N; ++j) d2 += h1[(size_t) j] * v2[j];
                    for (int64_t j = 0; j < N; ++j) {
                        const double want = h1[(size_t) j] - 0.5 * d2 * v2[j];
                        worst = std::fmax(worst, std::fabs((double) got[(size_t) (t * D + c * N + j)] - want));
                    }
                }
            std::printf("    max |err| %.3g\n", worst);
            check(worst < 1e-4, "separate: h - s1(h.v1)v1, then - s2(h'.v2)v2, in order");
        }
        // a layer only the SECOND table steers: covered, and that direction alone applies there
        const int64_t kOnly2 = 8;
        for (int64_t j = 0; j < N; ++j) dB[(size_t) (kOnly2 * N + j)] = dA[(size_t) (kLayer * N + j)];
        sB[(size_t) kOnly2] = 1.0f;
        if (!k::cvec_upload(dA, sA, /*project*/ 0, 4, 44, N, HC, err, dB, sB)) {
            std::fprintf(stderr, "%s\n", err.c_str());
            return 2;
        }
        check(k::cvec().covers(kOnly2) && !k::cvec().covers(kOff), "separate: a second-table-only layer is covered");
        up(dR, R);
        k::cvec_apply(dR, kOnly2, T, D, nullptr, 0, nullptr, 0, false, nullptr);
        ck(cudaDeviceSynchronize(), "separate, second table only");
        {
            const auto got = down(dR, R.size());
            double worst = 0.0;
            for (int64_t t = 0; t < T; ++t)
                for (int64_t c = 0; c < HC; ++c) {
                    const float* h = R.data() + t * D + c * N;
                    const float* v = dB.data() + kOnly2 * N;
                    double dot = 0.0;
                    for (int64_t j = 0; j < N; ++j) dot += (double) h[j] * v[j];
                    for (int64_t j = 0; j < N; ++j)
                        worst = std::fmax(worst, std::fabs((double) got[(size_t) (t * D + c * N + j)] - (h[j] - dot * v[j])));
                }
            check(worst < 1e-4, "separate: a second-table-only layer projects v2 alone (s = 1)");
        }
        // the per-request switch reaches both tables: off is the stock model again, bitwise
        k::cvec_set_enabled(false);
        up(dR, R);
        k::cvec_apply(dR, kLayer, T, D, nullptr, 0, nullptr, 0, false, nullptr);
        ck(cudaDeviceSynchronize(), "separate off");
        check(std::memcmp(down(dR, R.size()).data(), R.data(), R.size() * 4) == 0, "separate, off: R unchanged");
        k::cvec_set_enabled(true);
    }

"""
insert_lines(
    "tests/models/qwen4exp/kernels/cvec_parity.cpp",
    'std::printf(g_fail ? "cvec_parity: %d FAILED',
    TEST.split("\n")[:-1],
    before=True,
    add_indent=False,
)

# The generator fills existing table rows and rejects missing keys.
insert_lines(
    "docs/configuration/index.md",
    "| `cvec-dir` |",
    ["| `cvec-combine` |"],
)

# ---- 6. regenerate the flag table (flag_table.inc, --help, docs rows, server parser)
subprocess.run([sys.executable, "tools/flags/gen.py"], check=True)
print("gen.py done")
