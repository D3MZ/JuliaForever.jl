#!/usr/bin/env python3
"""Plot lines, tokens and decisions in tracked .jl files at each first-parent commit."""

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

from source_tokens import BUDGET, ENCODING, batch, measure_blobs, totals, tree

def count_decisions(data):
    script = Path(__file__).with_name("decisions.jl")
    output = subprocess.check_output(["julia", "--startup-file=no", script], input=data)
    counts = {}
    for row in output.splitlines():
        oid, *values = row.split()
        counts[oid] = np.array(values, dtype=int)
    return counts

def edited(source, prior, ages, index):
    if source is prior:
        return ages
    result = [index] * len(source.lines)
    if prior is not None:
        for old, new, n in SequenceMatcher(None, prior.lines, source.lines, autojunk=False).get_matching_blocks():
            result[new:new + n] = ages[old:old + n]
    return result

def read_history(repo):
    log = subprocess.check_output(["git", "log", "--first-parent", "--reverse", "--format=%H %h %ct"], cwd=repo, text=True)
    commits, labels, stamps = zip(*(row.split() for row in log.splitlines()))
    dates = [datetime.fromtimestamp(int(stamp), timezone.utc) for stamp in stamps]
    trees = [tree(repo, revision) for revision in commits]
    data = batch(repo, trees)
    blobs = measure_blobs(data)
    counts = count_decisions(data)
    rows = np.zeros((len(commits), len(commits)), dtype=np.int64)
    decisions = np.zeros((len(commits), 4), dtype=int)
    tokens = []
    previous, ages = {}, {}
    for index, objects in enumerate(trees):
        files = {path: blobs[oid] for path, oid in objects.items()}
        for oid in objects.values():
            decisions[index] += counts[oid]
        moved = {previous[path]: ages[path] for path in previous if path not in files}
        ages = {path: moved[source] if path not in previous and source in moved else edited(source, previous.get(path), ages.get(path), index)
                for path, source in files.items()}
        lines, total = totals(files)
        tokens.append(total)
        edits = np.fromiter(chain.from_iterable(ages.values()), dtype=int, count=lines)
        rows[index] = np.bincount(edits, minlength=len(commits))
        previous = files
    return dates, labels, rows, tokens, decisions

def render_chart(dates, labels, rows, tokens, decisions, output):
    plt.rcParams.update({
        "font.family": "DejaVu Sans", "figure.facecolor": "#f8fafc", "axes.facecolor": "#ffffff",
        "xtick.color": "#53647b", "ytick.color": "#53647b", "font.size": 12,
        "svg.hashsalt": "juliaforever-history",
    })
    fig = plt.figure(figsize=(12, 9.7))
    fig.text(0.10, 0.94, "Tracked Julia files", fontsize=23, fontweight="bold", color="#142235")
    fig.text(0.93, 0.945, f"{len(dates):,} first-parent commits  ·  .jl  ·  {ENCODING}", ha="right", color="#53647b")
    lines = fig.add_axes([0.10, 0.70, 0.83, 0.20])
    budget = fig.add_axes([0.10, 0.46, 0.83, 0.20], sharex=lines)
    flow = fig.add_axes([0.10, 0.22, 0.83, 0.20], sharex=lines)
    edges = np.arange(len(dates) + 1)
    steps = np.minimum(edges, len(dates) - 1)
    cmap = matplotlib.colormaps["turbo"]
    norm = colors.Normalize(mdates.date2num(min(dates)), mdates.date2num(max(dates)))
    active = np.flatnonzero(np.any(rows, axis=0))
    if len(active):
        palette = [cmap(norm(mdates.date2num(dates[index]))) for index in active]
        data = rows[steps][:, active].T
        lines.stackplot(edges, *data, colors=palette, step="post", linewidth=0)
    budget.stairs(tokens, edges, baseline=None, color="#175baa", linewidth=2)
    budget.axhline(BUDGET, color="#97520a", linewidth=1, linestyle="--")
    budget.annotate(f"{BUDGET:,} budget", xy=(0, BUDGET), xytext=(6, 5), textcoords="offset points", color="#97520a", fontsize=10)
    conditions, ternaries, conjunctions, disjunctions = decisions.T
    branches = conditions + ternaries
    flow.stackplot(edges, branches[steps], conjunctions[steps], disjunctions[steps], step="post", linewidth=0,
                   colors=["#21558b", "#24a494", "#f5b352"],
                   labels=[f"{branches[-1]:,} branches ({conditions[-1]:,} if/elseif, {ternaries[-1]:,} ternaries)",
                           f"{conjunctions[-1]:,} AND (&&)", f"{disjunctions[-1]:,} OR (||)"])
    flow.legend(loc="upper left", ncols=3, frameon=False, fontsize=11, labelcolor="#142235", handlelength=1.2, handletextpad=0.5)
    lines.tick_params(labelbottom=False)
    budget.tick_params(labelbottom=False)
    ticks = np.unique(np.linspace(0, len(dates) - 1, 6, dtype=int))
    flow.set_xticks(ticks, labels=[f"{dates[i]:%b %d %H:%M}\n{labels[i]}" for i in ticks])
    for ax, values, label in ((lines, rows.sum(axis=1), "lines"), (budget, tokens, "tokens"), (flow, decisions.sum(axis=1), "decisions")):
        ax.set_xlim(0, len(dates))
        peak = max(max(values), BUDGET if ax is budget else 1)
        marks = ticker.MaxNLocator(nbins=4, integer=True).tick_values(0, peak)
        ax.set_yticks(marks[marks <= peak])
        ax.set_ylim(0, peak * 1.32)
        ax.yaxis.set_major_formatter(ticker.StrMethodFormatter("{x:,.0f}"))
        ax.tick_params(axis="both", length=0, pad=7)
        ax.grid(axis="y", color="#dce4ed", linewidth=0.8)
        ax.set_axisbelow(True)
        for edge in ("top", "right", "left"):
            ax.spines[edge].set_visible(False)
        ax.spines["bottom"].set_color("#cbd5e1")
        ax.text(0.985, 0.88, f"{values[-1]:,} {label}", transform=ax.transAxes,
                ha="right", va="center", fontsize=13, fontweight="bold", color="#142235")

    fig.text(0.10, 0.105, "Last edited (UTC)", fontsize=11, fontweight="bold", color="#53647b")
    cax = fig.add_axes([0.10, 0.069, 0.83, 0.020])
    legend = fig.colorbar(matplotlib.cm.ScalarMappable(norm=norm, cmap=cmap), cax=cax, orientation="horizontal")
    stops = np.linspace(norm.vmin, norm.vmax, 3)
    legend.set_ticks(stops, labels=[mdates.num2date(stop).strftime("%b %d %H:%M") for stop in stops])
    legend.ax.tick_params(labelsize=10, length=0, pad=6, colors="#53647b")
    legend.outline.set_visible(False)

    output.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(output, metadata={"Title": "Julia line, token and decision history", "Date": None,
                                  "Description": f"All tracked .jl files at each first-parent commit. Lines grouped by last edit; tokens counted per file with {ENCODING}. "
                                                 "Decisions count if (including filters), elseif, ternary ?:, short-circuit AND and OR. Multiple dispatch is excluded."})
    plt.close(fig)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path("."))
    parser.add_argument("--output", type=Path, required=True, help="SVG path")
    args = parser.parse_args()
    dates, labels, rows, tokens, decisions = read_history(args.repo.resolve())
    render_chart(dates, labels, rows, tokens, decisions, args.output)
    print(f"Rendered {rows[-1].sum():,} Julia lines, {tokens[-1]:,} tokens and {decisions[-1].sum():,} decisions to {args.output}")

if __name__ == "__main__":
    main()
