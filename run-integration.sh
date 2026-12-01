#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build
for probe in RankingProbe LineupProbe LikelyProbe RotationProbe BullpenProbe PlatoonProbe; do
  .build/debug/$probe --live
done
