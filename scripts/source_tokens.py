import argparse
import json
import os
from pathlib import Path
import subprocess

import tiktoken

ENCODING = "o200k_base"
BUDGET = 100_000

def count(root):
    listed = subprocess.check_output(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", ":(glob)src/**/*.jl"],
        cwd=root,
    )
    paths = {root / os.fsdecode(name) for name in listed.split(b"\0") if name}
    encode = tiktoken.get_encoding(ENCODING).encode_ordinary
    return sum(len(encode(path.read_bytes().decode("utf-8"))) for path in paths if path.is_file())

def badge(total):
    return {
        "schemaVersion": 1,
        "label": "Julia source tokens",
        "message": f"{total:,} / {BUDGET:,}",
        "color": "green" if total < BUDGET else "red",
    }

def main():
    parser = argparse.ArgumentParser(description="Count Julia source tokens against the repository budget.")
    parser.add_argument("--badge", type=Path, help="Write Shields endpoint JSON to this path.")
    parser.add_argument("--check", action="store_true", help="Fail when the Julia source reaches its token budget.")
    args = parser.parse_args()
    total = count(Path(__file__).resolve().parents[1])
    result = badge(total)
    print(f"{result['label']}: {result['message']} ({ENCODING})")
    if args.badge is not None:
        args.badge.write_text(json.dumps(result) + "\n", encoding="utf-8")
    if args.check and total >= BUDGET:
        raise SystemExit(1)

if __name__ == "__main__":
    main()
