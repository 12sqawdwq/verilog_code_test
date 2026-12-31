"""Draw the figures in docs/ from the VCD files in docs/waves/. Needs matplotlib."""
import re
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

DOCS = Path(__file__).resolve().parent.parent / "docs"
PERIOD = 600  # ps


def read_vcd(name):
    ids, sig, now = {}, {}, 0
    for line in (DOCS / "waves" / name).read_text().splitlines():
        if m := re.match(r"\$var \w+ \d+ (\S+) (\w+)", line):
            ids.setdefault(m[1], []).append(m[2])
            sig[m[2]] = []
        elif line.startswith("#"):
            now = int(line[1:])
        elif m := re.match(r"b(\S+) (\S+)|([01xz])(\S+)$", line):
            for s in ids.get(m[2] or m[4], []):
                sig[s].append((now, m[1] or m[3]))
    return sig


def at(trace, t):
    v = "x"
    for when, value in trace:
        if when > t:
            break
        v = value
    return v


def value(bits, width):
    return "x" if set(bits) - set("01") else f"{int(bits, 2):0{width}X}"


def draw(ax, sig, rows, t0, t1):
    for i, (label, name, valid) in enumerate(rows):
        y = -1.5 * i
        ax.text(t0 - 0.012 * (t1 - t0), y + 0.45, label, ha="right", va="center", fontsize=9, family="monospace")
        tr = sig[name]
        edges = [t0] + [t for t, _ in tr if t0 < t < t1] + [t1]
        if valid is None:
            xs, ys = [], []
            for a, b in zip(edges, edges[1:]):
                v = at(tr, a)
                xs += [a, b]
                ys += [y + (0.9 if v == "1" else 0.45 if v in "xz" else 0)] * 2
            ax.plot(xs, ys, color="black", lw=1.1)
        else:
            edges = sorted(set(edges) | {t for t, _ in sig[valid] if t0 < t < t1})
            spans = []
            for a, b in zip(edges, edges[1:]):
                v = value(at(tr, a), 8) if at(sig[valid], a) == "1" else None
                if spans and spans[-1][2] == v:
                    spans[-1][1] = b
                else:
                    spans.append([a, b, v])
            for a, b, v in spans:
                if v is None:
                    ax.plot([a, b], [y + 0.45] * 2, color="0.6", lw=1)
                    continue
                ax.fill_between([a, b], y, y + 0.9, facecolor="0.93", edgecolor="black", lw=0.9)
                if b - a > 0.055 * (t1 - t0):
                    ax.text((a + b) / 2, y + 0.43, v, ha="center", va="center", fontsize=8, family="monospace")
    ax.set_xlim(t0, t1)
    ax.set_ylim(-1.5 * (len(rows) - 1) - 0.4, 1.3)
    ax.set_yticks([])
    for s in ("top", "left", "right"):
        ax.spines[s].set_visible(False)


def clock_lines(ax, t0, t1):
    for t in range(PERIOD // 2, t1, PERIOD):
        if t >= t0:
            ax.axvline(t, color="0.8", lw=0.6, zorder=0)


SEND = [("clk", "clk", None), ("header", "data_insert", "valid_insert"), ("payload in", "data_in", "valid_in"),
        ("ready_in", "ready_in", None), ("ready_out", "ready_out", None)]
OUT = [("data_out", "data_out", "valid_out"), ("last_out", "last_out", None)]


def compare(files, out, t0, t1):
    fig, axes = plt.subplots(len(files), 1, figsize=(12, 3.1 * len(files)), sharex=True)
    for ax, (name, title) in zip(axes, files):
        draw(ax, read_vcd(name), SEND + OUT, t0, t1)
        clock_lines(ax, t0, t1)
        ax.set_title(title, loc="left", fontsize=11)
    axes[-1].set_xlabel("time (ps)")
    fig.subplots_adjust(left=0.1, right=0.985, top=0.94, bottom=0.08, hspace=0.22)
    fig.savefig(DOCS / out, dpi=150)


compare([("original_rtl.vcd", "Original RTL: the header leaves, the payload never does"),
         ("rtl.vcd", "Rewritten RTL: header and payload leave without a gap")], "before_after.png", 1200, 8400)
compare([("rtl.vcd", "RTL simulation, no delays"),
         ("post_layout.vcd", "Post-layout simulation, cell and wire delays included")], "rtl_vs_layout.png", 1200, 8400)

# One clock edge up close: each data_out bit settles at its own time.
rtl, lay = read_vcd("rtl.vcd"), read_vcd("post_layout.vcd")
edge = next(t for t, v in rtl["data_out"] if value(v, 8) == "D1D2D3D4")
end = edge + PERIOD
settle = max(t for t, _ in lay["data_out"] if edge <= t < end) - edge
fig, ax = plt.subplots(figsize=(12, 5.2))
t0, t1 = edge - 60, edge + 340
sig = {"clk": lay["clk"], "rtl": rtl["data_out"], "lay": lay["data_out"], "rv": rtl["valid_out"], "lv": lay["valid_out"]}
first, final = (at(lay["data_out"], t).zfill(32) for t in (edge, end))
bits = [b for b in range(31, -1, -1) if first[31 - b] != final[31 - b]]
bits = bits[::max(1, len(bits) // 4)]
for b in bits:
    sig[f"b{b}"] = [(t, v if v in "xz" else v.zfill(32)[31 - b]) for t, v in lay["data_out"]]
rows = [("clk", "clk", None), ("data_out RTL", "rtl", "rv"), ("data_out layout", "lay", "lv")]
rows += [(f"layout bit {b}", f"b{b}", None) for b in bits]
draw(ax, sig, rows, t0, t1)
ax.axvline(edge, color="0.7", lw=0.8, zorder=0)
ax.axvline(edge + settle, color="0.7", lw=0.8, ls="--", zorder=0)
ax.set_title(f"One output word up close: the last bit settles {settle} ps after the clock edge (dashed line)", loc="left", fontsize=11)
ax.set_xlabel("time (ps)")
fig.subplots_adjust(left=0.13, right=0.985, top=0.93, bottom=0.1)
fig.savefig(DOCS / "output_delay.png", dpi=150)
print("settle", settle, "ps")
