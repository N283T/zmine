#!/usr/bin/env bash
# Draws the pictures of the home page's hero with zdepict, from a local mirror
# of the PDB's divided mmCIF files: the floor of entries in grey, and the
# entries of the turning card in the site's colours (card/). Needs zdepict and
# cwebp.
#
#   website/scripts/hero-pictures.sh /data/pdb/structures/divided/mmCIF
set -euo pipefail
mirror=${1:?usage: hero-pictures.sh MMCIF_MIRROR}
zdepict=${ZDEPICT:-zdepict}
out=$(cd "$(dirname "$0")/.." && pwd)/static/img/hero
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$out/card"

for id in 1ubq 1aon 1gfl 1bna 1kx5 6vxx 4ins 1bl8 1tim 1crn 1mbn 2ptc \
  1pma 1jb0 1fha 1stp 4ake 1d66 1hrc 6lu7 2rh1 4hhb 4v6x 5xnl; do
  assembly=()
  case $id in 1fha | 1stp | 1pma) assembly=(--assembly 1) ;; esac
  "$zdepict" "$mirror/${id:1:2}/$id.cif.gz" ${assembly[@]+"${assembly[@]}"} -o "$work/$id.png" \
    --width 360 --height 360 --look toon --saturation 0 --background none \
    --outline-color '#060606' --trim --trim-margin 8
  cwebp -quiet -q 82 -alpha_q 90 "$work/$id.png" -o "$out/$id.webp"
done

# The card's entries: the chains drawn in orange, and the turn that stands a
# long one upright.
for card in 4hhb:A,C:0 1aon:O,P,Q,R,S,T,U:-90 1bna:A:-90 6vxx:A:-90 1kx5:A,B:0 1bl8:A,C:90 1d66:A,B:0; do
  IFS=: read -r id chains turn <<<"$card"
  "$zdepict" "$mirror/${id:1:2}/$id.cif.gz" -o "$work/$id-card.png" --width 720 --height 720 \
    --look toon --chain-color "*=#d6d6d6" --chain-color "$chains=#f7a41d" --background none \
    --outline-color '#060606' --rotate "0,0,$turn" --trim --trim-margin 8
  cwebp -quiet -q 85 -alpha_q 95 "$work/$id-card.png" -o "$out/card/$id.webp"
done
