#!/bin/bash
# Set SIGNING_IDENTITY to sign; add NOTARY_PROFILE for notarization.
set -euo pipefail

root_dir="$(cd "$(dirname "$0")" && pwd)"
app_path="$root_dir/MenuNotes.app"
output_dir="${OUTPUT_DIR:-$root_dir/dist}"
dmg_path="${DMG_PATH:-$output_dir/MenuNotes-1.0.dmg}"

if [[ "$dmg_path" != /* ]]; then
    dmg_path="$root_dir/$dmg_path"
fi

bash "$root_dir/build.sh"

if [[ -n "${SIGNING_IDENTITY:-}" ]]; then
    codesign --force --deep --options runtime --timestamp \
        --sign "$SIGNING_IDENTITY" "$app_path"
    codesign --verify --deep --strict --verbose=2 "$app_path"
elif [[ -n "${NOTARY_PROFILE:-}" ]]; then
    echo "Error: NOTARY_PROFILE requires a signed app; set SIGNING_IDENTITY." >&2
    exit 1
else
    echo "Warning: building an unsigned DMG. Set SIGNING_IDENTITY for distribution." >&2
fi

stage_dir="$(mktemp -d "${TMPDIR:-/tmp}/menunotes-dmg.XXXXXX")"
trap 'rm -rf "$stage_dir"' EXIT

ditto "$app_path" "$stage_dir/MenuNotes.app"
ln -s /Applications "$stage_dir/Applications"
mkdir -p "$(dirname "$dmg_path")"
hdiutil create -quiet -volname "MenuNotes" -srcfolder "$stage_dir" \
    -ov -format UDZO "$dmg_path"

if [[ -n "${SIGNING_IDENTITY:-}" ]]; then
    codesign --force --timestamp --sign "$SIGNING_IDENTITY" "$dmg_path"
fi

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$dmg_path" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$dmg_path"
fi

echo "Built $dmg_path"
