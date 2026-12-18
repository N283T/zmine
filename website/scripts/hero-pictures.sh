#!/usr/bin/env bash
# Draws the pictures of the home page's hero with zdepict, from a local mirror
# of the PDB's divided mmCIF files: the floor of entries in grey, and 4HHB in
# the site's colours, turning (zdepict --format spin). Needs zdepict 0.5 or
# later, cwebp, and ffmpeg with libwebp.
#
#   website/scripts/hero-pictures.sh /data/pdb/structures/divided/mmCIF
set -euo pipefail
mirror=${1:?usage: hero-pictures.sh MMCIF_MIRROR}
zdepict=${ZDEPICT:-zdepict}
site=$(cd "$(dirname "$0")/.." && pwd)
out=$site/static/img/hero
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$out"

for id in 1ubq 1aon 1gfl 1bna 1kx5 6vxx 4ins 1bl8 1tim 1crn 1mbn 2ptc \
  1pma 1jb0 1fha 1stp 4ake 1d66 1hrc 6lu7 2rh1 1lyz 4v6x 5xnl; do
  assembly=()
  case $id in 1fha | 1stp | 1pma) assembly=(--assembly 1) ;; esac
  "$zdepict" "$mirror/${id:1:2}/$id.cif.gz" ${assembly[@]+"${assembly[@]}"} -o "$work/$id.png" \
    --width 360 --height 360 --look toon --saturation 0 --background none \
    --outline-color '#060606' --trim --trim-margin 8
  cwebp -quiet -q 82 -alpha_q 90 "$work/$id.png" -o "$out/$id.webp"
done

# 4HHB turns: the frames of one turn, which <zdepict-spin> plays.
rm -rf "$out/4hhb"
"$zdepict" "$mirror/hh/4hhb.cif.gz" --format spin --out-dir "$work/4hhb" --width 640 --height 640 \
  --look toon --chain-color '*=#d6d6d6,A=#f7a41d,C=#f7a41d' --background none \
  --outline-color '#060606'
mkdir -p "$out/4hhb"
mv "$work"/4hhb/4hhb-*.webp "$out/4hhb/"
mv "$work/4hhb/zdepict-spin.js" "$site/src/assets/zdepict-spin.js"
