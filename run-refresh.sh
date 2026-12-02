#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root="$PWD"
for arg in "$@"; do case "$arg" in --external|--savant) ;; *) echo "Unsupported option: $arg"; exit 1;; esac; done
mkdir -p depth-cache/generations
if ! mkdir depth-cache/lock 2>/dev/null; then echo 'Refresh locked; check no other refresh is running before removing depth-cache/lock'; exit 1; fi
stage=$(mktemp -d "$root/depth-cache/stage.XXXXXX")
trap 'rm -rf "$stage"; rmdir "$root/depth-cache/lock"' EXIT
swift build
bin=$(swift build --show-bin-path)
# Keep source refresh separate from the published depth chart generation.
source_dir="$root"
if [[ -f depth-cache/current ]]; then
  previous=$(cat depth-cache/current)
  [[ "$previous" =~ ^stage\.[a-zA-Z0-9]+$ ]] || exit 1
  source_dir="$root/depth-cache/generations/$previous"
fi
if [[ -f "$source_dir/refresh-cache/current" ]]; then
  generation=$(cat "$source_dir/refresh-cache/current")
  [[ "$generation" =~ ^[a-fA-F0-9-]{36}$ ]] || exit 1
  mkdir -p "$stage/refresh-cache/generations"
  cp -R "$source_dir/refresh-cache/generations/$generation" "$stage/refresh-cache/generations/"
  printf '%s' "$generation" > "$stage/refresh-cache/current"
fi
if [[ -d "$source_dir/platoon-cache" ]]; then cp -R "$source_dir/platoon-cache" "$stage/"; fi
cd "$stage"
"$bin/RefreshProbe" --live "$@"
# Reuse injury evidence only when roster membership and availability are unchanged.
if [[ "${BC_LABOUR_MODE:-unknown}" != recovery ]] && python3 - "$source_dir" "$stage" <<'PYCODE'
import json, pathlib, sys, datetime
from zoneinfo import ZoneInfo
old, new = map(pathlib.Path, sys.argv[1:])
def roster(root):
    pointer = (root/'refresh-cache/current').read_text().strip()
    data = json.loads((root/'refresh-cache/generations'/pointer/'roster-snapshot.json').read_text())
    return {k:data[k] for k in ('official','projected','clubs')}
try:
    prior = json.loads((old/'injury-snapshot.json').read_text())
    now = datetime.datetime.now(ZoneInfo('America/New_York'))
    age = now.timestamp() - (prior['updated'] + 978307200)
    limit = 3600 if 3 <= now.month <= 10 else 21600
    if not (0 <= age < limit and prior['endDate'] == now.date().isoformat() and roster(old) == roster(new)):
        sys.exit(1)
except (OSError, ValueError, KeyError, TypeError):
    sys.exit(1)
PYCODE
then
  cp "$source_dir/injury-snapshot.json" "$stage/"
  echo 'INJURY CACHE HIT: reuse evidence and rebuild current roster rows'
  "$bin/InjuryProbe" --reuse
else
  echo 'INJURY CACHE REFRESH: recovery, missing, expired or roster changed'
  "$bin/InjuryProbe" --live
fi
if [[ "${BC_LABOUR_MODE:-unknown}" == recovery ]]; then echo "RECOVERY REFRESH: force injury and prospect downloads"; fi
# Only reuse prospect evidence if the full roster membership and availability match.
if [[ "${BC_LABOUR_MODE:-unknown}" != recovery ]] && python3 - "$source_dir" "$stage" <<'PYPROSPECT'
import json, pathlib, sys
old, new = map(pathlib.Path, sys.argv[1:])
def roster(root):
    pointer = (root/'refresh-cache/current').read_text().strip()
    data = json.loads((root/'refresh-cache/generations'/pointer/'roster-snapshot.json').read_text())
    return {k:data[k] for k in ('official','projected','clubs')}
try:
    if roster(old) != roster(new): sys.exit(1)
except (OSError, ValueError, KeyError, TypeError):
    sys.exit(1)
PYPROSPECT
then
  if [[ -s "$source_dir/prospect-snapshot.json" ]]; then
    cp "$source_dir/prospect-snapshot.json" prospect-evidence-input.json
  fi
fi
"$bin/ProspectProbe" --live
rm -f prospect-evidence-input.json
for probe in UsageProbe RankingProbe LineupProbe LikelyProbe RotationProbe BullpenProbe PlatoonProbe DiagnosticsProbe; do
  "$bin/$probe" --live
done
for f in injury prospect usage ranking optimal-lineup likely-lineup rotation bullpen platoon; do test -s "$f-snapshot.json"; done
test -s diagnostics-report.txt
grep -q 'VALIDATION: 0 structural errors' diagnostics-report.txt
cd "$root"
id=$(basename "$stage")
mv "$stage" "depth-cache/generations/$id"
printf '%s' "$id" > depth-cache/current.tmp
mv -f depth-cache/current.tmp depth-cache/current
echo "PUBLISHED depth-cache/generations/$id"
