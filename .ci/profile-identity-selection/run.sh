#!/bin/bash
set -euo pipefail
# Usage: run.sh ROOT_WITH_SideStore OUTPUT
ROOT="${1:?source root required}"
OUT="${2:?output directory required}"
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT"
python3 "$HERE/generate_fixture.py" --root "$ROOT" --output "$OUT" > "$OUT/generation.log"
command -v swiftc >/dev/null || { echo 'BLOCKED: swiftc unavailable; only source generation checked.' >&2; exit 2; }
swiftc -swift-version 5 -parse-as-library "$OUT/Fixture.swift" -o "$OUT/fixture"
"$OUT/fixture" | tee "$OUT/results.log"
python3 - "$OUT" <<'PY'
import json, sys
from pathlib import Path
out = Path(sys.argv[1])
report = json.loads((out / 'source-receipt.json').read_text())
report['swift_execution'] = 'passed-source-path-cases'
report['native_signing_device_install'] = 'not-run'
(out / 'execution-receipt.json').write_text(json.dumps(report, indent=2) + '\n')
PY
