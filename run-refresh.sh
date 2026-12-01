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
for probe in InjuryProbe ProspectProbe UsageProbe RankingProbe LineupProbe LikelyProbe RotationProbe BullpenProbe PlatoonProbe DiagnosticsProbe; do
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
