#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
id=$(cat depth-cache/current)
[[ "$id" =~ ^stage\.[a-zA-Z0-9]+$ ]]
source="depth-cache/generations/$id"
for f in likely-lineup optimal-lineup rotation bullpen injury platoon; do test -s "$source/$f-snapshot.json"; done
for f in watch series game-lineup; do test -s "$f-snapshot.json"; done
stage=$(mktemp -d App/.snapshots.XXXXXX)
trap 'rm -rf "$stage"' EXIT
for f in likely-lineup optimal-lineup rotation bullpen injury platoon; do cp "$source/$f-snapshot.json" "$stage/"; done
for f in watch series game-lineup; do cp "$f-snapshot.json" "$stage/"; done
rm -rf App/Snapshots
mv "$stage" App/Snapshots
echo 'App snapshots prepared. Rebuild BaseballCentral in Xcode.'
