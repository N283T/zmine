#!/usr/bin/env bash
# Put the release files that scripts/make-dump.sh wrote into a Zenodo draft
# (docs/DUMP.md#publishing): a new dataset record, or with ZENODO_RECORD a
# new version of the dump's record. The draft is left for a person to look
# at and publish on Zenodo; nothing is published here.
#
#   ZENODO_TOKEN    a personal access token with deposit:write (required)
#   ZENODO_RECORD   the id of the latest published version of the dump's record,
#                   to add a version to it (omit for the first dump)
#   ZENODO_URL      https://zenodo.org (default), or https://sandbox.zenodo.org
#   ZENODO_CREATOR  the creator's name, "Family, Given" (default: git's user.name)
#
# Usage: scripts/zenodo-dump.sh DIR

set -euo pipefail

dir=${1:?usage: zenodo-dump.sh DIR}
: "${ZENODO_TOKEN:?set ZENODO_TOKEN to a Zenodo token with deposit:write}"
api=${ZENODO_URL:-https://zenodo.org}/api
creator=${ZENODO_CREATOR:-$(git config user.name)}

cd "$dir"
pdb=$(ls zmine-pdb-v*-*.tar | tail -1)
stem=${pdb#zmine-pdb-}
stem=${stem%.tar}
version=${stem%%-*}
date=${stem#*-}
chem=zmine-chem-$stem.dump
files=("$pdb" SHA256SUMS)
[[ -e $chem ]] && files=("$pdb" "$chem" SHA256SUMS)
shasum -a 256 -c SHA256SUMS >&2
# The entry count, when the PG* variables reach the database dumped.
entries=$(psql -X -Atqc "select to_char(count(*), 'FM999,999,999') from pdb.zmine_block" 2>/dev/null || true)

call() { curl -sS --fail-with-body -H "Authorization: Bearer $ZENODO_TOKEN" "$@"; }

if [[ -n ${ZENODO_RECORD:-} ]]; then
    # A new version starts as a copy of the latest one, files included.
    draft=$(call -X POST "$api/deposit/depositions/$ZENODO_RECORD/actions/newversion" | jq -r .links.latest_draft)
    deposition=$(call "$draft")
    for id in $(jq -r '.files[].id' <<<"$deposition"); do
        call -X DELETE "$draft/files/$id" >/dev/null
    done
else
    deposition=$(call -X POST -H 'Content-Type: application/json' -d '{}' "$api/deposit/depositions")
fi
id=$(jq -r .id <<<"$deposition")
bucket=$(jq -r .links.bucket <<<"$deposition")
echo "draft $id" >&2

for file in "${files[@]}"; do
    echo "uploading $file" >&2
    call --upload-file "$file" "$bucket/$file" >/dev/null
done

ymd=${date:0:4}-${date:4:2}-${date:6:2}
description="<p>A PostgreSQL dump of a <a href=\"https://github.com/N283T/zmine\">zmine</a> database: every PDBx/mmCIF entry of the PDB archive${entries:+ ($entries entries)} as synced from PDBj on $ymd, loaded into the entry schema <code>pdb</code>, and the Chemical Component Dictionary, BIRD, and component models in the schema <code>chem</code>.</p>
<p><code>$pdb</code> is a <code>pg_dump</code> directory (zstd) in a tar; <code>$chem</code> a <code>pg_dump</code> custom-format file; <code>SHA256SUMS</code> their checksums. They need PostgreSQL 18 or later, and the chem schema the zchem extension. They work with the zmine versions of schema version $version. Restoring, pointing the database at a mirror of your own (<code>zmine relocate</code>), and keeping it current (<code>zmine sync</code>) are described in <a href=\"https://github.com/N283T/zmine/blob/main/docs/DUMP.md\">docs/DUMP.md</a>.</p>
<p>The PDB data are from the wwPDB archive, which is in the public domain (CC0).</p>"

metadata=$(jq -n \
    --arg title "zmine database dump: the PDB archive in PostgreSQL ($ymd, schema $version)" \
    --arg description "$description" \
    --arg creator "$creator" \
    --arg version "$version-$date" \
    --arg date "$ymd" \
    '{metadata: {
        upload_type: "dataset",
        title: $title,
        description: $description,
        creators: [{name: $creator}],
        version: $version,
        publication_date: $date,
        license: "cc-zero",
        access_right: "open",
        keywords: ["Protein Data Bank", "PDBx/mmCIF", "PostgreSQL", "zmine"],
        related_identifiers: [{identifier: "https://github.com/N283T/zmine", relation: "isSupplementTo", resource_type: "software"}]
    }}')
call -X PUT -H 'Content-Type: application/json' -d "$metadata" "$api/deposit/depositions/$id" >/dev/null

echo "Uploaded. Look at the draft and publish it there:" >&2
echo "${ZENODO_URL:-https://zenodo.org}/uploads/$id"
