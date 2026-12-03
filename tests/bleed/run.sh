#!/bin/bash
# Speaker-bleed gate: compiles the app's real BleedSuppressor.swift and runs
# it on a simulated call through speakers (two synthetic voices, a small
# room, the buffer timing of the real capture paths). Pure DSP, no audio
# hardware, a few seconds.
set -euo pipefail
cd "$(dirname "$0")/../.."

OUT=tests/bleed/.build
mkdir -p "$OUT"
swiftc -O -o "$OUT/bleedcheck" \
  tests/bleed/main.swift \
  MeetingCoach/MeetingCoach/Engine/BleedSuppressor.swift
"$OUT/bleedcheck"
