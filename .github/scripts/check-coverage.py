"""Compare source-only Forge LCOV line coverage with a measured baseline."""
import json
from pathlib import Path
import sys


def source_coverage(text):
    hits = found = 0
    files = set()
    for record in text.split("end_of_record"):
        fields = {}
        for line in record.splitlines():
            key, separator, value = line.partition(":")
            if separator and key in {"SF", "LH", "LF"}:
                if key in fields:
                    raise ValueError(f"duplicate LCOV field: {key}")
                fields[key] = value
        filename = fields.get("SF", "")
        if not filename.startswith("src/"):
            continue
        if filename in files or ".." in Path(filename).parts:
            raise ValueError(f"invalid or duplicate source path: {filename}")
        hit, total = int(fields["LH"]), int(fields["LF"])
        if not 0 <= hit <= total:
            raise ValueError(f"invalid source counts: {filename}")
        files.add(filename)
        hits += hit
        found += total
    if not files or found == 0:
        raise ValueError("no measurable src/ records in coverage report")
    return hits, found, files


def main():
    baseline = json.loads(Path(sys.argv[1]).read_text())
    hits, found, files = source_coverage(Path(sys.argv[2]).read_text())
    missing = set(baseline["files"]) - files
    if missing:
        raise ValueError(f"baseline source records missing: {sorted(missing)}")
    old_hits, old_found = baseline["linesHit"], baseline["linesFound"]
    if not 0 < old_hits <= old_found:
        raise ValueError("invalid measured baseline")
    floor_tenths = old_hits * 1000 // old_found
    print(f"source lines {hits}/{found}; floor {floor_tenths / 10:.1f}%")
    if hits * 1000 < floor_tenths * found:
        raise ValueError("source line coverage fell below the measured percentage floor")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, OSError, IndexError) as error:
        print(f"coverage: {error}", file=sys.stderr)
        sys.exit(1)
