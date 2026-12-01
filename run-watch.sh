#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build --product WatchProbe
"$(swift build --show-bin-path)/WatchProbe" --live
