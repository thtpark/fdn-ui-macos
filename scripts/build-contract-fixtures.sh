#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="$(cd "${1:?Usage: build-contract-fixtures.sh FOUNDATION_SOURCE}" && pwd)"
python3 - "$ROOT/foundation-source.json" "$SOURCE" <<'PY'
import json, pathlib, re, subprocess, sys
pin = json.load(open(sys.argv[1]))
if not re.fullmatch(r"[0-9a-f]{40}", pin["commit"]) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", pin["version"]):
    raise SystemExit("Foundation source lock contains invalid version/commit fields.")
source = pathlib.Path(sys.argv[2])
commit = subprocess.check_output(["git", "-C", str(source), "rev-parse", "HEAD"], text=True).strip()
if commit != pin["commit"] or (source / "VERSION").read_text().strip() != pin["version"]:
    raise SystemExit("Foundation source differs from the locked version/commit.")
if subprocess.check_output(["git", "-C", str(source), "status", "--porcelain"], text=True).strip():
    raise SystemExit("Contract fixtures require a clean exact Foundation source.")
PY
mkdir -p "$ROOT/.build/contract-fixtures"
cd "$SOURCE"
VERSION="$(tr -d '\r\n' < VERSION)"
COMMIT="$(git rev-parse HEAD)"
go build -trimpath -buildvcs=false \
  -ldflags "-X github.com/thtpark/fdn/internal/domain.Version=$VERSION -X github.com/thtpark/fdn/internal/domain.Commit=$COMMIT" \
  -o "$ROOT/.build/contract-fixtures/agent-cli" ./cmd/agent-cli
go build -trimpath -buildvcs=false -o "$ROOT/.build/contract-fixtures/fixtureobserver" ./tests/fixtureobserver
