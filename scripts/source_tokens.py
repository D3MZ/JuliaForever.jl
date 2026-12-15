import argparse
from io import BytesIO
import json
import os
from pathlib import Path
import subprocess
from typing import NamedTuple

import tiktoken

ENCODING = "o200k_base"
BUDGET = 100_000

class Source(NamedTuple):
    lines: tuple[bytes, ...]
    tokens: int

def measure(data):
    encode = tiktoken.get_encoding(ENCODING).encode_ordinary
    return Source(tuple(data.splitlines(keepends=True)), len(encode(data.decode("utf-8"))))

def sources(root, revision, blobs):
    if revision is None:
        listed = subprocess.check_output(["git", "ls-files", "-z", "--", "*.jl"], cwd=root)
        paths = (root / os.fsdecode(name) for name in listed.split(b"\0") if name)
        return {p: measure(p.read_bytes()) for p in paths if p.is_file() and not p.is_symlink()}
    tree = subprocess.check_output(["git", "ls-tree", "-rz", revision], cwd=root)
    files = (entry.split(b"\t", 1) for entry in tree.split(b"\0") if entry.startswith(b"100") and entry.endswith(b".jl"))
    objects = {path: spec.split()[-1] for spec, path in files}
    missing = set(objects.values()) - blobs.keys()
    if missing:
        batch = subprocess.check_output(["git", "cat-file", "--batch"], input=b"\n".join(missing) + b"\n", cwd=root)
        stream = BytesIO(batch)
        for _ in missing:
            oid, _, size = stream.readline().split()
            blobs[oid] = measure(stream.read(int(size)))
            stream.read(1)  # Git separates objects with a newline.
    return {path: blobs[oid] for path, oid in objects.items()}

def totals(files):
    return sum(len(source.lines) for source in files.values()), sum(source.tokens for source in files.values())

def badge(total):
    return {
        "schemaVersion": 1,
        "label": "Julia source tokens",
        "message": f"{total:,} / {BUDGET:,}",
        "color": "green" if total < BUDGET else "red",
    }

def svg(result):
    label, message = result["label"], result["message"]
    left, right = (7 * len(text) + 12 for text in (label, message))
    width = left + right
    color = "#4c1" if result["color"] == "green" else "#e05d44"
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="20" role="img" aria-label="{label}: {message}">
  <title>{label}: {message}</title>
  <clipPath id="round"><rect width="{width}" height="20" rx="3"/></clipPath>
  <g clip-path="url(#round)">
    <rect width="{width}" height="20" fill="#555"/>
    <rect x="{left}" width="{right}" height="20" fill="{color}"/>
  </g>
  <g fill="#fff" font-family="monospace" font-size="11" text-anchor="middle">
    <text x="{left / 2:g}" y="14">{label}</text>
    <text x="{left + right / 2:g}" y="14">{message}</text>
  </g>
</svg>
"""

def main():
    parser = argparse.ArgumentParser(description="Count all tracked .jl files against the repository token budget.")
    parser.add_argument("--revision", help="Read a Git revision instead of the tracked working tree.")
    parser.add_argument("--badge", type=Path, help="Write Shields endpoint JSON to this path.")
    parser.add_argument("--svg", type=Path, help="Write SVG badge to this path.")
    parser.add_argument("--check", action="store_true", help="Fail when the Julia source reaches its token budget.")
    args = parser.parse_args()
    files = sources(Path(__file__).resolve().parents[1], args.revision, {})
    lines, total = totals(files)
    result = badge(total)
    print(f"{len(files):,} tracked .jl files · {lines:,} lines · {result['label']}: {result['message']} ({ENCODING})")
    if args.badge is not None:
        args.badge.write_text(json.dumps(result) + "\n", encoding="utf-8")
    if args.svg is not None:
        args.svg.write_text(svg(result), encoding="utf-8")
    if args.check and total >= BUDGET:
        raise SystemExit(1)

if __name__ == "__main__":
    main()
