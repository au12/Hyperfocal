#!/bin/bash
# Builds build/HyperfocalImport.pkg, a standard macOS Installer package, from
# build/Hyperfocal Import.app (run ./build.sh first):
#   HyperfocalImportApp     /Applications/Hyperfocal Import.app      (required)
#   HyperfocalImportLaunch  opens the app when the install finishes  (hidden)
# Set SIGN_IDENTITY="Developer ID Installer: …" to sign it (apple-sign.sh setup does, in CI).
# The pages, backgrounds and scripts are in pkg/; pkg/make_installer_art.py redraws the
# backgrounds from the icon.
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Hyperfocal Import.app"
OUT="build/HyperfocalImport.pkg"
[[ -d "$APP" ]] || { echo "Run ./build.sh first" >&2; exit 1; }
VERSION="${VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")}"
WORK="build/pkg"
rm -rf "$WORK" "$OUT"
mkdir -p "$WORK/root-app/Applications" "$WORK/packages" "$WORK/resources"

ditto "$APP" "$WORK/root-app/Applications/Hyperfocal Import.app"
chmod 755 pkg/scripts/*/*

# Never let Installer "relocate" the update onto some other copy with the same bundle ID
# (such as the one the old script installer put in ~/Applications): it goes to /Applications.
pkgbuild --analyze --root "$WORK/root-app" "$WORK/app.plist" >/dev/null
/usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "$WORK/app.plist"

pkgbuild --quiet --root "$WORK/root-app" --component-plist "$WORK/app.plist" \
  --identifier com.au12.hyperfocal-import.app --version "$VERSION" --install-location / \
  --ownership recommended --scripts pkg/scripts/app "$WORK/packages/HyperfocalImportApp.pkg"
pkgbuild --quiet --nopayload --identifier com.au12.hyperfocal-import.launch --version "$VERSION" \
  --scripts pkg/scripts/launch "$WORK/packages/HyperfocalImportLaunch.pkg"

sed "s/__VERSION__/$VERSION/g" pkg/Distribution.xml > "$WORK/Distribution.xml"
cp pkg/resources/*.html pkg/resources/*.png "$WORK/resources/"
SIGN=()
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  SIGN=(--sign "$SIGN_IDENTITY")
  # look in the CI signing keychain directly, not just the search list
  [[ -n "${APPLE_SIGN_KEYCHAIN:-}" ]] && SIGN+=(--keychain "$APPLE_SIGN_KEYCHAIN")
fi
productbuild --quiet --distribution "$WORK/Distribution.xml" --resources "$WORK/resources" \
  --package-path "$WORK/packages" --version "$VERSION" "${SIGN[@]+"${SIGN[@]}"}" "$OUT"
echo "✓ $OUT ($VERSION, $(du -h "$OUT" | cut -f1 | tr -d ' ')$([[ -n "${SIGN_IDENTITY:-}" ]] && echo ", signed" || echo ", unsigned"))"
