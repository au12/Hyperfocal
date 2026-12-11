#!/bin/bash
# Removes Hyperfocal Import: the app, its background item, its settings and saved keys.
# Photos are never touched. If photos are still held on this Mac for the server, they
# stay where they are, and so does the record of them.
set -euo pipefail
DEST="$HOME/Applications/Hyperfocal Import.app"
STATE="$HOME/Library/Application Support/Hyperfocal Import"
LABEL="com.au12.hyperfocal-import.inserted"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"

pkill -x HyperfocalImport 2>/dev/null || true
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$AGENT"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
[[ -d "$DEST" ]] && "$LSREGISTER" -u "$DEST" >/dev/null 2>&1 || true
rm -rf "$DEST"
security delete-generic-password -s com.au12.hyperfocal-import -a immich-api-key >/dev/null 2>&1 || true
security delete-generic-password -s com.au12.hyperfocal-import -a hyperfocal-password >/dev/null 2>&1 || true

if [[ -f "$STATE/imported.jsonl" ]] && grep -q '"state":"held"' "$STATE/imported.jsonl"; then
  echo "✓ Hyperfocal Import removed."
  echo "  Photos may still be held on this Mac (by default in ~/Pictures/Hyperfocal Import)."
  echo "  They and the record of them ($STATE) were left in place."
else
  rm -rf "$STATE"
  echo "✓ Hyperfocal Import removed, with its settings and import history."
fi
