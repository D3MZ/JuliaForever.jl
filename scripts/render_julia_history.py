#!/usr/bin/env python3
"""Plot lines and tokens in tracked .jl files at each first-parent commit."""

import argparse
from datetime import datetime, timezone
from difflib import SequenceMatcher
from itertools import chain
from pathlib import Path
import subprocess

import matplotlib
matplotlib.use("Agg")
import matplotlib.dates as mdates
import matplotlib.pyplot as plt
from matplotlib import colors, ticker
import numpy as np

from source_tokens import BUDGET, ENCODING, sources, totals

def edited(source, prior, ages, index):
    if source is prior:
        return ages
    result = [index] * len(source.lines)
    if prior is not None:
        for old, new, n in SequenceMatcher(None, prior.lines, source.lines, autojunk=False).get_matching_blocks():
            result[new:new + n] = ages[old:old + n]
    return result

def read_history(repo):
    log = subprocess.check_output(["git", "log", "--first-parent", "--reverse", "--format=%H %ct"], cwd=repo, text=True)
    commits = [row.split() for row in log.splitlines()]
    dates = [datetime.fromtimestamp(int(stamp), timezone.utc) for _, stamp in commits]
    rows = np.zeros((len(commits), len(commits)), dtype=np.int64)
    tokens = []
    blobs, previous, ages = {}, {}, {}
    for index, (revision, _) in enumerate(commits):
        files = sources(repo, revision, blobs)
        moved = {previous[path]: ages[path] for path in previous if path not in files}
        ages = {path: moved[source] if path not in previous and source in moved else edited(source, previous.get(path), ages.get(path), index)
                for path, source in files.items()}
        lines, total = totals(files)
        tokens.append(total)
        edits = np.fromiter(chain.from_iterable(ages.values()), dtype=int, count=lines)
        rows[index] = np.bincount(edits, minlength=len(commits))
        previous = files
    return dates, rows, tokens

def render_chart(dates, rows, tokens, output):
    plt.rcParams.update({
        "font.family": "DejaVu Sans", "figure.facecolor": "#f8fafc", "axes.facecolor": "#ffffff",
        "xtick.color": "#53647b", "ytick.color": "#53647b", "font.size": 12,
        "svg.hashsalt": "juliaforever-history",
    })
    fig = plt.figure(figsize=(12, 7.4))
    fig.text(0.10, 0.92, "Tracked Julia files", fontsize=23, fontweight="bold", color="#142235")
    fig.text(0.93, 0.925, f"{len(dates):,} first-parent commits  ·  .jl  ·  {ENCODING}", ha="right", color="#53647b")
    lines = fig.add_axes([0.10, 0.60, 0.83, 0.27])
    budget = fig.add_axes([0.10, 0.29, 0.83, 0.27], sharex=lines)
    edges = np.arange(len(dates) + 1)
    cmap = matplotlib.colormaps["turbo"]
    norm = colors.Normalize(mdates.date2num(min(dates)), mdates.date2num(max(dates)))
    active = np.flatnonzero(np.any(rows, axis=0))
    if len(active):
        palette = [cmap(norm(mdates.date2num(dates[index]))) for index in active]
        data = rows[np.minimum(edges, len(dates) - 1)][:, active].T
        lines.stackplot(edges, *data, colors=palette, step="post", linewidth=0)
    budget.stairs(tokens, edges, baseline=None, color="#175baa", linewidth=2)
    budget.axhline(BUDGET, color="#97520a", linewidth=1, linestyle="--")
    budget.annotate(f"{BUDGET:,} budget", xy=(0, BUDGET), xytext=(6, 5), textcoords="offset points", color="#97520a", fontsize=10)
    lines.tick_params(labelbottom=False)
    ticks = np.unique(np.linspace(0, len(dates) - 1, 6, dtype=int))
    budget.set_xticks(ticks, labels=[dates[i].strftime("%b %d\n%H:%M") for i in ticks])
    for ax, values, label in ((lines, rows.sum(axis=1), "lines"), (budget, tokens, "tokens")):
        ax.set_xlim(0, len(dates))
        ax.set_ylim(0, max(max(values), BUDGET if ax is budget else 1) * 1.32)
        ax.yaxis.set_major_locator(ticker.MaxNLocator(nbins=4, integer=True))
        ax.yaxis.set_major_formatter(ticker.StrMethodFormatter("{x:,.0f}"))
        ax.tick_params(axis="both", length=0, pad=7)
        ax.grid(axis="y", color="#dce4ed", linewidth=0.8)
        ax.set_axisbelow(True)
        for edge in ("top", "right", "left"):
            ax.spines[edge].set_visible(False)
        ax.spines["bottom"].set_color("#cbd5e1")
        ax.text(0.985, 0.88, f"{values[-1]:,} {label}", transform=ax.transAxes,
                ha="right", va="center", fontsize=13, fontweight="bold", color="#142235")

    fig.text(0.10, 0.14, "Last edited (UTC)", fontsize=11, fontweight="bold", color="#53647b")
    cax = fig.add_axes([0.10, 0.093, 0.83, 0.027])
    legend = fig.colorbar(matplotlib.cm.ScalarMappable(norm=norm, cmap=cmap), cax=cax, orientation="horizontal")
    stops = np.linspace(norm.vmin, norm.vmax, 3)
    legend.set_ticks(stops, labels=[mdates.num2date(stop).strftime("%b %d %H:%M") for stop in stops])
    legend.ax.tick_params(labelsize=10, length=0, pad=6, colors="#53647b")
    legend.outline.set_visible(False)

    output.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(output, metadata={"Title": "Julia line and token history", "Date": None,
                                  "Description": f"All tracked .jl files at each first-parent commit. Lines grouped by last edit; tokens counted per file with {ENCODING}."})
    plt.close(fig)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path("."))
    parser.add_argument("--output", type=Path, required=True, help="SVG path")
    args = parser.parse_args()
    dates, rows, tokens = read_history(args.repo.resolve())
    render_chart(dates, rows, tokens, args.output)
    print(f"Rendered {rows[-1].sum():,} Julia lines and {tokens[-1]:,} tokens to {args.output}")

if __name__ == "__main__":
    main()
