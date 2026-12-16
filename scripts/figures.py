"""Render the two P24 figures from the checked-in measurements. No dependencies."""
import csv
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / "benchmarks/data/p24"
GREEN, ICE, WHITE, STEEL = "#b4ff53", "#7bdcf7", "#f4f7fd", "#b4c5d7"


def text(x, y, label, size=22, color=WHITE, weight=500, align="start"):
    return (f'<text x="{x}" y="{y}" fill="{color}" font-size="{size}" '
            f'font-weight="{weight}" text-anchor="{align}">{label}</text>')


def box(x, y, width, height, color, radius=4):
    return f'<rect x="{x}" y="{y}" width="{width}" height="{height}" rx="{radius}" fill="{color}"/>'


def figure(name, title, desc, content, height):
    svg = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1000 {height}" role="img" aria-labelledby="t d">',
        f'<title id="t">{title}</title><desc id="d">{desc}</desc>',
        box(0, 0, 1000, height, "#0e141e", 20),
        '<g font-family="DejaVu Sans,Arial,sans-serif">',
        box(40, 35, 7, 27, GREEN, 2), text(62, 58, title, 28, WHITE, 700),
        *content, '</g></svg>'
    ]
    (ROOT / f"docs/images/{name}.svg").write_text("\n".join(svg) + "\n")


def delivery():
    with (DATA / "delivery.csv").open() as f:
        rows = {(r["label"], r["metric"]): r for r in csv.DictReader(f)}
    marks = [text(40, 99, "Basalt 0.8.0    /    64 clients    /    P95 time to first visible text", 22, STEEL)]
    for i, (title, label) in enumerate([("Code", "code-64-117"), ("Prose", "prose-64-123"), ("Mixed", "mix-64-101")]):
        y = 145 + i * 82
        row = rows[label, "visible95"]
        marks.append(text(40, y+15, title, 24, WHITE, 700))
        for j, (arm, color) in enumerate([("Y080", "#90a4bd"), ("P24080", GREEN)]):
            ms = float(row[arm])
            x = round(ms * 0.244)
            marks += [box(166, y-15+27*j, x, 17, color),
                      text(178+x, y+1+27*j, f"{ms:,.0f} ms", 20, color, 700)]
    marks += [box(40, 378, 17, 17, "#90a4bd"), text(68, 394, "Port without P24", 21, STEEL),
              box(332, 378, 17, 17, GREEN), text(360, 394, "With P24", 21, GREEN),
              text(954, 394, "Shorter is faster", 20, STEEL, align="end")]
    figure("first-text", "How long until the first words appear?",
           "P95 first text for coding fell from 2297 to 916 ms, prose from 2430 to 582 ms and mixed from 2324 to 882 ms.",
           marks, 427)


def context():
    run = json.loads((DATA / "context.json").read_text())
    marks = [text(40, 98, "One 5090    /    sequential code    /    output tokens per second", 22, STEEL)]
    for rate in [0, 800, 1600]:
        y = 349 - round(rate * .135)
        marks += [box(107, y, 850, 1, "#35404f", 0), text(93, y+7, f"{rate:,}", 18, STEEL, align="end")]
    for k, (name, color) in enumerate([("first", GREEN), ("second", ICE)]):
        s = run[name]
        samples = [(1, s["first_text_s"])] + s["stream_samples"]
        for j, ((a, t0), (b, t1)) in enumerate(zip(samples, samples[1:])):
            height = round((b-a) / (t1-t0) * .135)
            marks.append(box(112+435*k+52*j, 349-height, 42, height, color))
        rate = s['request']['decode_tok_s']
        center = 315 + 435*k
        marks.append(text(center, 389, f"{rate:,.0f} tok/s", 27, color, 700, "middle"))
        marks.append(text(center, 419, ["First 256K", "Second 256K"][k], 21, STEEL, 500, "middle"))
    marks.append(text(500, 469, "Each bar spans 32K tokens. Initial prompt reading time is excluded.", 20, STEEL, 400, "middle"))
    figure("context", "Generating half a million tokens", "Two successive completions averaged 1487 and 1334 tokens per second. Bars use arrival times measured by the client.", marks, 497)


if __name__ == "__main__":
    delivery()
    context()
