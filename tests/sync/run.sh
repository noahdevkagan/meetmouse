#!/bin/bash
# Sync gate: sealing and the recovery-key envelope match the Worker and web
# app (same vectors as web-share/test/sync.test.mjs), recovery keys round
# trip, the upload queue backs off and dedupes, and restore never writes a
# meeting twice or outside the sessions folder.
set -euo pipefail
cd "$(dirname "$0")/../.."

SRC=MeetingCoach/MeetingCoach
OUT=tests/sync/.build
mkdir -p "$OUT"
swiftc -parse-as-library -O -o "$OUT/synccheck" \
  tests/sync/main.swift \
  "$SRC/Models/SyncCore.swift"
"$OUT/synccheck"
