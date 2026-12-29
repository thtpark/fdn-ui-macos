#!/bin/bash
# Compile a nested, nonprivileged helper from the same core tree as v0.3.93.
set -euo pipefail
source_dir="$(cd "$(dirname "$0")" && pwd -P)"
if [[ $# != 2 ]]; then
  echo "Usage: build.sh CORE_CHECKOUT ABSOLUTE_HELPER_PATH|--test" >&2
  exit 2
fi
cd "$1"
[[ "$(git --no-replace-objects rev-parse HEAD^{tree})" == c1a07b4bd4729f1eab12e72b278a4c35d722b9f4 &&
   "$(cat VERSION)" == 0.3.93 && -z "$(git status --porcelain --untracked-files=all)" ]] ||
  { echo 'Use a clean checkout matching the v0.3.93 core source tree.' >&2; exit 1; }
export GOPROXY=off GOWORK=off GOTOOLCHAIN=local GOFLAGS='' GOENV=off
scratch="$(mktemp -d "${TMPDIR:-/tmp}/foundation-founder-build.XXXXXXXX")"
trap 'rm -f "$scratch/overlay.json"; rmdir "$scratch"' EXIT
/usr/bin/python3 -I -B - "$source_dir" "$scratch/overlay.json" <<'PY'
import json,sys
from pathlib import Path
root = Path.cwd() / 'cmd' / 'agent-cli'
files = {str(root / name):str(Path(sys.argv[1]) / name)
         for name in ['main.go','profile.go','evidence.go','founder_test.go']}
Path(sys.argv[2]).write_text(json.dumps({'Replace':files}))
PY
flags=(-mod=readonly -trimpath -buildvcs=false -overlay="$scratch/overlay.json")
if [[ "$2" == --test ]]; then
  go test "${flags[@]}" -count=1 ./cmd/agent-cli
else
  [[ "$2" == /* && ! -L "$2" && ! -d "$2" ]] || exit 2
  go build "${flags[@]}" -o "$2" ./cmd/agent-cli
fi
