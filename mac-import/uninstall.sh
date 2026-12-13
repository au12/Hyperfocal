#!/bin/bash
# Removes Hyperfocal Import: the app, its background item, its settings and saved keys,
# and what Open in was allowed (with what is left of Hyperfocal Opener, the app it
# replaced). Photos are never touched. If photos are still held on this Mac for the
# server, they stay where they are, and so does the record of them.
set -euo pipefail
APPS=("/Applications/Hyperfocal Import.app" "$HOME/Applications/Hyperfocal Import.app"
      "/Applications/Hyperfocal Opener.app" "$HOME/Applications/Hyperfocal Opener.app")
STATE="$HOME/Library/Application Support/Hyperfocal Import"
LABEL="com.au12.hyperfocal-import.inserted"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"

# Asked to quit first; a copy that turns that down (it is importing) is stopped.
pkill -x HyperfocalImport 2>/dev/null || true
for _ in $(seq 20); do pgrep -x HyperfocalImport >/dev/null 2>&1 || break; sleep 0.1; done
pkill -9 -x HyperfocalImport 2>/dev/null || true
pkill -x HyperfocalOpener 2>/dev/null || true
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$AGENT"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
for app in "${APPS[@]}"; do
  [[ -d "$app" ]] || continue
  "$LSREGISTER" -u "$app" >/dev/null 2>&1 || true
  # The installer package's copy in /Applications is owned by root: sudo asks for your password.
  rm -rf "${app:?}" 2>/dev/null || sudo rm -rf "${app:?}"
done
# Forget the installer package's receipts, if it was installed that way.
for receipt in com.au12.hyperfocal-import.app com.au12.hyperfocal-import.launch; do
  if pkgutil --pkg-info "$receipt" >/dev/null 2>&1; then sudo pkgutil --forget "$receipt" >/dev/null || true; fi
done
security delete-generic-password -s com.au12.hyperfocal-import -a immich-api-key >/dev/null 2>&1 || true
security delete-generic-password -s com.au12.hyperfocal-import -a hyperfocal-password >/dev/null 2>&1 || true
defaults delete com.au12.hyperfocal-import >/dev/null 2>&1 || true
defaults delete com.au12.hyperfocal-opener >/dev/null 2>&1 || true

if [[ -f "$STATE/imported.jsonl" ]] && grep -q '"state":"held"' "$STATE/imported.jsonl"; then
  echo "✓ Hyperfocal Import removed."
  echo "  Photos may still be held on this Mac (by default in ~/Pictures/Hyperfocal Import)."
  echo "  They and the record of them ($STATE) were left in place."
else
  rm -rf "${STATE:?}"
  echo "✓ Hyperfocal Import removed, with its settings and import history."
fi
