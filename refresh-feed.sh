#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
bash run-refresh.sh --external --savant
bash run-watch.sh
bash run-lineups.sh
bash prepare-app-data.sh
python3 publish-feed.py
