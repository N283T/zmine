#!/usr/bin/env bash
# Archive a GitHub release on Zenodo with its source and every file attached
# to it (the database dump among them), and publish it (docs/DUMP.md#publishing).
# Run by .github/workflows/zenodo.yml when a release is published.
#
#   ZENODO_TOKEN  a token with deposit:write and deposit:actions (required)
#   GH_TOKEN      for downloading the release (required outside Actions)
#   ZENODO_URL    https://zenodo.org (default), or https://sandbox.zenodo.org
#   ZENODO_DRAFT  1 to stop at the draft instead of publishing
#
# The first release makes a record; later ones are new versions of it,
# found from the id of its first version in .github/zenodo-record (any
# version leads to the latest). Metadata come from .zenodo.json.
#
# Usage: scripts/zenodo-release.sh TAG

set -euo pipefail

tag=${1:?usage: zenodo-release.sh TAG}
: "${ZENODO_TOKEN:?set ZENODO_TOKEN}"
site=${ZENODO_URL:-https://zenodo.org}
api=$site/api
root=$(cd "$(dirname "$0")/.." && pwd)
repo=${GITHUB_REPOSITORY:-N283T/zmine}
concept_file=$root/.github/zenodo-record

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
gh release download "$tag" --repo "$repo" --dir assets
gh api "repos/$repo/zipball/$tag" >"assets/zmine-$tag.zip"
if [[ -e assets/SHA256SUMS ]]; then
    (cd assets && sha256sum -c SHA256SUMS) >&2
fi

call() { curl -sS --fail-with-body -H "Authorization: Bearer $ZENODO_TOKEN" "$@"; }

if [[ -s $concept_file ]]; then
    first=$(tr -d '[:space:]' <"$concept_file")
    latest=$(curl -sS --fail -L "$api/records/$first/versions/latest" | jq -r .id)
    draft=$(call -X POST "$api/deposit/depositions/$latest/actions/newversion" | jq -r .links.latest_draft)
    deposition=$(call "$draft")
    # A new version starts with the files of the last one.
    for id in $(jq -r '.files[].id' <<<"$deposition"); do
        call -X DELETE "$draft/files/$id" >/dev/null
    done
else
    deposition=$(call -X POST -H 'Content-Type: application/json' -d '{}' "$api/deposit/depositions")
fi
id=$(jq -r .id <<<"$deposition")
bucket=$(jq -r .links.bucket <<<"$deposition")
echo "deposition $id" >&2

for file in assets/*; do
    name=$(basename "$file")
    echo "uploading $name ($(du -h "$file" | cut -f1))" >&2
    call --upload-file "$file" "$bucket/$name" >/dev/null
done

version=${tag#v}
metadata=$(jq --arg version "$version" --arg date "$(date -u +%Y-%m-%d)" \
    --arg release "https://github.com/$repo/releases/tag/$tag" \
    '{metadata: (. + {version: $version, publication_date: $date,
        related_identifiers: [{identifier: $release, relation: "isIdenticalTo", resource_type: "software"}]})}' \
    "$root/.zenodo.json")
call -X PUT -H 'Content-Type: application/json' -d "$metadata" "$api/deposit/depositions/$id" >/dev/null

if [[ ${ZENODO_DRAFT:-} == 1 ]]; then
    echo "Left as a draft: $site/uploads/$id"
    exit 0
fi
published=$(call -X POST "$api/deposit/depositions/$id/actions/publish")
doi=$(jq -r .doi <<<"$published")
record=$(jq -r .id <<<"$published")
concept_doi=$(jq -r .conceptdoi <<<"$published")
echo "published $doi (all versions: $concept_doi, record $record)" >&2

# Name the DOI in the release notes.
notes=$(gh release view "$tag" --repo "$repo" --json body -q .body)
gh release edit "$tag" --repo "$repo" --notes "$notes

Archived on Zenodo with the files above: https://doi.org/$doi (all versions: https://doi.org/$concept_doi)." >/dev/null
if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then
    echo "Zenodo: https://doi.org/$doi (record $record)" >>"$GITHUB_STEP_SUMMARY"
fi
if [[ ! -s $concept_file ]]; then
    echo "first version: put $record in .github/zenodo-record so later releases become its versions" >&2
fi
echo "$doi"
