#!/bin/bash
set -euo pipefail
APP="${1:?Usage: package-release.sh APP OUTPUT_DIRECTORY NOTARYTOOL_PROFILE}"
OUTPUT="${2:?Missing output directory}"
PROFILE="${3:?Missing notarytool Keychain profile}"
case "$APP" in /*.app) ;; *) echo 'App must be an absolute .app path.' >&2; exit 2 ;; esac
test ! -L "$APP"
codesign --verify --strict "$APP"
codesign --display --verbose=4 "$APP" 2>&1 | grep '^Authority=Developer ID Application: ' >/dev/null || {
  echo 'Only a Developer ID Application signed app can be distributed.' >&2
  exit 1
}
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
python3 - "$APP/Contents/Resources/FoundationBuild.json" "$VERSION" <<'PY'
import json, sys
v = json.load(open(sys.argv[1]))
if not v["distribution"] or v["dirty"] or v["configuration"] != "release" or v["architecture"] != "arm64" or v["version"] != sys.argv[2]:
    raise SystemExit("Distribution metadata does not identify a clean optimized arm64 release.")
PY
mkdir -p "$OUTPUT"
ZIP="$OUTPUT/Foundation-$VERSION-macos-arm64.zip"
test ! -e "$ZIP" || { echo 'Immutable release ZIP already exists.' >&2; exit 1; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/foundation-notarize.XXXXXX")"
trap 'rm -f -- "$WORK/submission.zip"; rmdir -- "$WORK"' EXIT
umask 077
mkdir -p "$OUTPUT/.notary-state"
RECEIPT="$OUTPUT/.notary-state/$VERSION.json"
test ! -e "$RECEIPT" || { echo 'Retained notarization evidence exists; inspect the original submission before another submit.' >&2; exit 1; }
ditto -c -k --sequesterRsrc --keepParent "$APP" "$WORK/submission.zip"
AUTH=(--keychain-profile "$PROFILE")
if test -n "${FOUNDATION_NOTARY_KEYCHAIN:-}"; then AUTH+=(--keychain "$FOUNDATION_NOTARY_KEYCHAIN"); fi
xcrun notarytool submit "$WORK/submission.zip" "${AUTH[@]}" --wait --output-format json > "$RECEIPT"
python3 - "$RECEIPT" <<'PY'
import json, sys
if json.load(open(sys.argv[1])).get("status") != "Accepted":
    raise SystemExit("Notarization was not accepted; inspect the retained Apple submission before retrying.")
PY
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
codesign --verify --strict "$APP"
spctl --assess --type execute "$APP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
(cd "$OUTPUT" && shasum -a 256 "$(basename "$ZIP")" > SHA256SUMS)
python3 - "$APP/Contents/Resources/FoundationBuild.json" "$OUTPUT/release.json" "$ZIP" <<'PY'
import hashlib, json, pathlib, sys
metadata = json.load(open(sys.argv[1]))
archive = pathlib.Path(sys.argv[3])
metadata.update({"archive": archive.name, "sha256": hashlib.sha256(archive.read_bytes()).hexdigest(),
                 "notarized": True, "stapled": True})
pathlib.Path(sys.argv[2]).write_text(json.dumps(metadata, indent=2) + "\n")
PY
printf 'Verified signed, notarized release: %s\n' "$ZIP"
