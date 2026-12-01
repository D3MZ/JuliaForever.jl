#!/usr/bin/env python3
"""Render first-parent Julia line history in the style of the v2 Hercules chart."""

import argparse
from datetime import datetime, timedelta, timezone
from pathlib import Path
import subprocess

import matplotlib
matplotlib.use("Agg")
import matplotlib.dates as mdates
import matplotlib.pyplot as plt
from matplotlib import colors, ticker
import numpy as np
import yaml


def tick_hours(repo):
    # Hercules stores a dense time × cohort matrix. Use hourly resolution for
    # short histories and coarsen the buckets before the matrix gets too large.
    timestamps = subprocess.check_output(
        ["git", "-C", str(repo), "log", "--first-parent", "--format=%ct"], text=True
    )
    times = [int(stamp) for stamp in timestamps.splitlines()]
    span_hours = (max(times) - min(times)) // 3600 + 1
    return next((hours for hours in (1, 24, 168) if span_hours <= hours * 1000), 672)


def read_history(repo, hercules):
    hours = tick_hours(repo)
    command = [str(hercules), "--burndown", "--first-parent", "--tick-size", str(hours),
               "--granularity", "1", "--sampling", "1", "--whitelist", r"\.jl$", str(repo)]
    report = yaml.safe_load(subprocess.check_output(command, text=True))
    burndown = report["Burndown"]
    if (burndown["tick_size"], burndown["granularity"], burndown["sampling"]) != (hours * 3600, 1, 1):
        raise ValueError("Unexpected Hercules time resolution")
    rows = [[int(value) for value in row.split()] for row in burndown["project"].splitlines() if row.strip()]
    matrix = np.asarray(rows, dtype=np.int64)
    if matrix.ndim != 2 or not matrix.size or np.any(matrix < 0):
        raise ValueError("Invalid Hercules line history")
    tick_seconds = hours * 3600
    start = report["hercules"]["begin_unix_time"] // tick_seconds * tick_seconds
    return datetime.fromtimestamp(start, timezone.utc), timedelta(hours=hours), matrix


def render_chart(origin, tick, rows, output):
    # Keep the step edges, not the redundant samples in between. The last row
    # is the surviving line count at the end of the last recorded bucket.
    changed = np.flatnonzero(np.any(rows[1:] != rows[:-1], axis=1)) + 1
    edges = [0, *changed, len(rows)]
    times = [origin + int(index) * tick for index in edges]
    active = np.flatnonzero(np.any(rows, axis=0))
    data = rows[np.minimum(edges, len(rows) - 1)][:, active].T
    final = int(rows[-1].sum())
    cmap = matplotlib.colormaps["turbo"]
    norm = colors.Normalize(mdates.date2num(origin), mdates.date2num(times[-1]))
    palette = [cmap(norm(mdates.date2num(origin + int(index) * tick))) for index in active]

    plt.rcParams.update({
        "font.family": "DejaVu Sans", "figure.facecolor": "#f8fafc", "axes.facecolor": "#ffffff",
        "xtick.color": "#53647b", "ytick.color": "#53647b", "font.size": 12,
        "svg.hashsalt": "juliaforever-history",
    })
    fig = plt.figure(figsize=(12, 5.6))
    fig.text(0.10, 0.915, "Julia line history", fontsize=23, fontweight="bold", color="#142235")
    ax = fig.add_axes([0.10, 0.31, 0.83, 0.55])
    if len(active):
        ax.stackplot(times, *data, colors=palette, step="post", linewidth=0)
    ax.set_xlim(times[0], times[-1])
    ax.set_ylim(0, max(1, float(rows.sum(axis=1).max()) * 1.18))
    ax.yaxis.set_major_locator(ticker.MaxNLocator(nbins=4, integer=True))
    ax.yaxis.set_major_formatter(ticker.StrMethodFormatter("{x:,.0f}"))
    locator = mdates.AutoDateLocator(minticks=3, maxticks=6, tz=timezone.utc)
    ax.xaxis.set_major_locator(locator)
    date_format = "%b %d\n%H:%M" if tick < timedelta(days=1) else "%b %d\n%Y"
    ax.xaxis.set_major_formatter(mdates.DateFormatter(date_format, tz=timezone.utc))
    ax.tick_params(axis="both", length=0, pad=7)
    ax.grid(axis="y", color="#dce4ed", linewidth=0.8)
    ax.set_axisbelow(True)
    for edge in ("top", "right", "left"):
        ax.spines[edge].set_visible(False)
    ax.spines["bottom"].set_color("#cbd5e1")
    ax.annotate(f"{final:,} lines", xy=(times[-1], final), xytext=(-6, 8), textcoords="offset points",
                ha="right", va="bottom", fontsize=13, fontweight="bold", color="#142235",
                bbox=dict(boxstyle="round,pad=0.32", fc="white", ec="#cbd5e1"))

    fig.text(0.10, 0.14, "Last edited (UTC)", fontsize=11, fontweight="bold", color="#53647b")
    cax = fig.add_axes([0.10, 0.093, 0.83, 0.027])
    legend = fig.colorbar(matplotlib.cm.ScalarMappable(norm=norm, cmap=cmap), cax=cax,
                          orientation="horizontal")
    stops = np.linspace(norm.vmin, norm.vmax, 3)
    legend.set_ticks(stops, labels=[mdates.num2date(stop).strftime(date_format.replace("\n", " ")) for stop in stops])
    legend.ax.tick_params(labelsize=10, length=0, pad=6, colors="#53647b")
    legend.outline.set_visible(False)

    output.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(output, metadata={"Title": "Julia line history", "Date": None,
                                   "Description": "Tracked .jl lines, including tests, grouped by when they were last edited on the first-parent Git history."})
    plt.close(fig)
    return final


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path("."))
    parser.add_argument("--hercules", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True, help="SVG path")
    args = parser.parse_args()
    origin, tick, rows = read_history(args.repo.resolve(), args.hercules.resolve())
    print(f"Rendered {render_chart(origin, tick, rows, args.output):,} Julia lines to {args.output}")


if __name__ == "__main__":
    main()
