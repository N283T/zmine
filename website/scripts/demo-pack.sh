#!/usr/bin/env bash
# Packs the recording in website/static/demo (website/scripts/demo-record.py)
# and replaces the one on the `demo-recording` prerelease, which the Pages
# workflow builds the site with.
set -euo pipefail
demo=$(cd "$(dirname "$0")/.." && pwd)/static/demo
out=$(mktemp -d)/zmine-demo.tar.gz
tar -czf "$out" -C "$demo" index.json r
gh release upload demo-recording "$out" --repo N283T/zmine --clobber
