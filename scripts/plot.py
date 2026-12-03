"""Draw results/overview.png from the CSV files written by scripts/bench.sh full."""

import csv
from pathlib import Path

import matplotlib.pyplot as plt

RESULTS = Path(__file__).resolve().parent.parent / "results"

SURFACE = "#fcfcfb"
TEXT = "#0b0b0b"
TEXT_2 = "#52514e"
GRID = "#e4e3df"
COLOR = {"relay": "#2a78d6", "direct": "#eb6834"}
LABEL = {"relay": "relay through host (llama.cpp)", "direct": "direct server-to-server"}


def read(name):
    with open(RESULTS / name, newline="") as f:
        return list(csv.DictReader(f))


def style(ax, title, xlabel):
    ax.set_facecolor(SURFACE)
    ax.set_title(title, color=TEXT, fontsize=10, loc="left")
    ax.set_xlabel(xlabel, color=TEXT_2, fontsize=9)
    ax.tick_params(colors=TEXT_2, labelsize=8)
    ax.grid(axis="y", color=GRID, linewidth=0.8)
    ax.set_axisbelow(True)
    for side in ("top", "right"):
        ax.spines[side].set_visible(False)
    for side in ("left", "bottom"):
        ax.spines[side].set_color(GRID)
    ax.set_ylim(bottom=0)


def main():
    fig, axes = plt.subplots(1, 3, figsize=(12, 3.6), facecolor=SURFACE)

    # E1: one request at a time.
    ax = axes[0]
    rows = read("e1_scaling.csv")
    for placement, ls, marker, where in (("local", "-", "o", "one VM"), ("nodes", "--", "s", "one node each")):
        for mode in ("relay", "direct"):
            pts = [(int(r["servers"]), float(r["steps_per_s"]))
                   for r in rows if r["placement"] == placement and r["mode"] == mode]
            xs, ys = zip(*pts)
            ax.plot(xs, ys, ls, marker=marker, markersize=5, linewidth=2, color=COLOR[mode],
                    label=f"{mode}, {where}")
    ax.set_xticks(sorted({int(r["servers"]) for r in rows}))
    ax.set_ylabel("decoding steps per second", color=TEXT_2, fontsize=9)
    style(ax, "One request: more servers, no speed-up", "servers")
    ax.legend(fontsize=7, frameon=False, labelcolor=TEXT_2, loc="lower left")

    # E2: concurrent requests on 4 servers.
    ax = axes[1]
    rows = read("e2_concurrency.csv")
    for mode in ("relay", "direct"):
        pts = [(int(r["sessions"]), float(r["steps_per_s"])) for r in rows if r["mode"] == mode]
        xs, ys = zip(*pts)
        ax.plot(xs, ys, "-", marker="o", markersize=5, linewidth=2, color=COLOR[mode], label=LABEL[mode])
    ax.set_xscale("log", base=2)
    ax.set_xticks(sorted({int(r["sessions"]) for r in rows}))
    ax.get_xaxis().set_major_formatter(plt.ScalarFormatter())
    style(ax, "Concurrent requests on 4 servers", "concurrent requests")
    ax.legend(fontsize=7, frameon=False, labelcolor=TEXT_2, loc="lower right")

    # E4: random server crashes.
    ax = axes[2]
    rows = read("e4_faults.csv")
    for mode in ("relay", "direct"):
        pts = [(100 * float(r["crash_prob"]), float(r["steps_per_s"])) for r in rows if r["mode"] == mode]
        xs, ys = zip(*pts)
        ax.plot(xs, ys, "-", marker="o", markersize=5, linewidth=2, color=COLOR[mode], label=LABEL[mode])
    exact = all(r["exact_output"] == "true" for r in rows)
    note = "output bit-identical in every run" if exact else "some runs differ from the reference"
    ax.text(0.98, 0.95, note, transform=ax.transAxes, ha="right", va="top", fontsize=8, color=TEXT_2)
    ax.set_xticks(sorted({100 * float(r["crash_prob"]) for r in rows}))
    style(ax, "Random crashes, supervised restarts", "chance a request crashes its server (%)")
    ax.legend(fontsize=7, frameon=False, labelcolor=TEXT_2, loc="lower left")

    fig.tight_layout()
    fig.savefig(RESULTS / "overview.png", dpi=150, facecolor=SURFACE)


if __name__ == "__main__":
    main()
