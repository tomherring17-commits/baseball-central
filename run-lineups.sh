#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build --product GameLineupProbe
.build/debug/GameLineupProbe --live "$@"
