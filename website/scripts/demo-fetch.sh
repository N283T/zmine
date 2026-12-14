#!/usr/bin/env bash
# Puts the demo's recording, kept as zmine-demo.tar.gz on the repository's
# `demo-recording` prerelease, into website/static/demo, where the build
# copies it from. Needs gh, signed in or with GH_TOKEN.
set -euo pipefail
demo=$(cd "$(dirname "$0")/.." && pwd)/static/demo
rm -rf "$demo/r" "$demo/index.json"
gh release download demo-recording --repo N283T/zmine --pattern zmine-demo.tar.gz --output - |
  tar -xz -C "$demo"
echo "demo: $(find "$demo/r" -type f | wc -l | tr -d ' ') recorded answers"
