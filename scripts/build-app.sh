#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
CONFIGURATION=debug
IDENTITY=-
APP="$ROOT/.build/Foundation.app"
DISTRIBUTION=false
CORE="${FOUNDATION_CORE_SOURCE:-}"
while test "$#" -gt 0; do
  case "$1" in
    --release) CONFIGURATION=release; DISTRIBUTION=true; shift ;;
    --development-release) CONFIGURATION=release; shift ;;
    --core) CORE="${2:?Missing Foundation core checkout}"; shift 2 ;;
    --sign-identity) IDENTITY="${2:?Missing signing identity}"; shift 2 ;;
    --output) APP="${2:?Missing output app path}"; shift 2 ;;
    *) printf 'Unknown option: %s\n' "$1" >&2; exit 2 ;;
  esac
done
if test "$DISTRIBUTION" = true && [[ "$IDENTITY" != "Developer ID Application: "* ]]; then
  printf '%s\n' 'Distribution requires an explicit Developer ID Application identity; development/iPhone certificates are not substitutes.' >&2
  exit 1
fi
case "$APP" in
  /*.app) ;;
  *) printf '%s\n' 'Output must be an absolute .app path.' >&2; exit 2 ;;
esac
test ! -L "$APP" || { echo 'Refusing a symlink app destination.' >&2; exit 1; }
if test "$DISTRIBUTION" = true && test -e "$APP"; then
  echo 'Distribution requires a fresh app output path, not an existing bundle.' >&2
  exit 1
fi
VERSION="$(tr -d '\r\n' < VERSION)"
COMMIT="$(git rev-parse HEAD)"
DIRTY=false
if test -n "$(git status --porcelain)"; then DIRTY=true; fi
if test "$DISTRIBUTION" = true && test "$DIRTY" = true; then
  echo 'Distribution requires a clean source checkout.' >&2
  exit 1
fi
# Build the local, unprivileged Founder component against the reviewed SDK.
# SwiftPM alone remains sufficient for previews and read-only development.
PIN="$(python3 -c 'import json;print(json.load(open("foundation-source.json"))["commit"])')"
if [[ -z "$CORE" ]]; then
  CORE="$ROOT/.build/foundation-core-$PIN"
  if [[ ! -e "$CORE" ]]; then
    mkdir -p "$ROOT/.build"
    git clone --depth 1 --branch "v$(python3 -c 'import json;print(json.load(open("foundation-source.json"))["version"])')" \
      https://github.com/thtpark/fdn.git "$CORE"
  fi
fi
[[ "$(git -C "$CORE" --no-replace-objects rev-parse HEAD)" == "$PIN" ]] ||
  { echo "Foundation SDK differs from foundation-source.json" >&2; exit 1; }
HELPER="$APP/Contents/Helpers/FoundationFounderUpdate"
mkdir -p "$APP/Contents/Helpers"
bash scripts/founder-update/build.sh "$CORE" "$HELPER"
if test "$DISTRIBUTION" = true; then
  /usr/bin/codesign --force --options runtime --timestamp --sign "$IDENTITY" "$HELPER"
else
  /usr/bin/codesign --force --sign "$IDENTITY" "$HELPER"
fi
/usr/bin/codesign --verify --strict "$HELPER"
npm ci --ignore-scripts --no-audit --no-fund
swift build --configuration "$CONFIGURATION" --arch arm64 --product FoundationDesktop
BIN_DIR="$(swift build --configuration "$CONFIGURATION" --arch arm64 --show-bin-path)"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
/usr/bin/ditto "$BIN_DIR/FoundationDesktop" "$APP/Contents/MacOS/FoundationDesktop"
swift scripts/generate-icon.swift "$ROOT/.build/Foundation.iconset"
/usr/bin/iconutil -c icns "$ROOT/.build/Foundation.iconset" -o "$APP/Contents/Resources/Foundation.icns"
/usr/bin/ditto "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE"
/usr/bin/ditto "$ROOT/NOTICE" "$APP/Contents/Resources/NOTICE"
/usr/bin/ditto "$ROOT/CHANGELOG.md" "$APP/Contents/Resources/CHANGELOG.md"
/usr/bin/ditto "$ROOT/.build/checkouts/SwiftTerm/LICENSE" "$APP/Contents/Resources/SwiftTerm-LICENSE"
/usr/bin/ditto "$ROOT/node_modules/@novnc/novnc" "$APP/Contents/Resources/noVNC"
test -f "$APP/Contents/Resources/noVNC/LICENSE.txt"
test -f "$APP/Contents/Resources/noVNC/core/rfb.js"
python3 - "$APP" "$ROOT" "$VERSION" "$COMMIT" "$DIRTY" "$CONFIGURATION" "$DISTRIBUTION" <<'PY'
import json, pathlib, plistlib, subprocess, sys
app, root = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
version, commit, dirty, configuration, distribution = sys.argv[3:]
plist = {
    "CFBundleIdentifier": "dev.foundation.desktop", "CFBundleName": "Foundation",
    "CFBundleDisplayName": "Foundation", "CFBundleExecutable": "FoundationDesktop",
    "CFBundleIconFile": "Foundation.icns", "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": version, "CFBundleVersion": "3",
    "LSMinimumSystemVersion": "14.0", "NSHighResolutionCapable": True,
    "LSArchitecturePriority": ["arm64"], "LSRequiresNativeExecution": True,
    "NSAppTransportSecurity": {"NSAllowsLocalNetworking": True},
    "CFBundleURLTypes": [{
        "CFBundleURLName": "dev.foundation.entity",
        "CFBundleTypeRole": "Viewer",
        "CFBundleURLSchemes": ["foundation"],
    }],
}
(app / "Contents/Info.plist").write_bytes(plistlib.dumps(plist))
metadata = {
    "version": version, "commit": commit, "dirty": dirty == "true",
    "configuration": configuration, "architecture": "arm64",
    "distribution": distribution == "true",
    "foundation": json.loads((root / "foundation-source.json").read_text()),
}
(app / "Contents/Resources/FoundationBuild.json").write_text(json.dumps(metadata, indent=2) + "\n")
PY
if test "$DISTRIBUTION" = true; then
  /usr/bin/codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
else
  /usr/bin/codesign --force --sign "$IDENTITY" "$APP"
fi
/usr/bin/codesign --verify --strict "$APP"
test "$(/usr/bin/lipo -archs "$APP/Contents/MacOS/FoundationDesktop")" = arm64
printf 'Built app (%s, distribution=%s): %s\n' "$CONFIGURATION" "$DISTRIBUTION" "$APP"
printf 'Live setup: open "%s"\n' "$APP"
printf 'Isolated preview: open "%s" --args --preview\n' "$APP"
