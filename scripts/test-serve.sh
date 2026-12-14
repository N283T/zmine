#!/usr/bin/env bash
# End-to-end test of `zmine serve`: load the fixtures into a schema of their
# own, serve it as a role that may only read, and call the API over HTTP.

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
source scripts/assert.sh
: "${PGHOST:?}" "${PGPORT:?}" "${PGUSER:?}" "${PGDATABASE:?}"

work=$(mktemp -d "${TMPDIR:-/tmp}/zmine-serve-test.XXXXXX") || exit 1
server_pid=
cleanup() {
    if [[ -n $server_pid ]]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; fi
    rm -rf "$work"
}
trap cleanup EXIT
# Paths as zmine records them: absolute and normalized (TMPDIR may end in a
# slash).
work=$(cd "$work" && pwd -L)

zig build
zmine=$root/zig-out/bin/zmine
schema=zmine_serve_test
q() { psql -X -Atqc "$1"; }

ls tests/fixtures/pdb/*.cif.gz >"$work/manifest.txt"
sed -i.bak "s|^|$root/|" "$work/manifest.txt"
"$zmine" load --manifest "$work/manifest.txt" --schema "$schema" --validation "$root/tests/fixtures/validation" >/dev/null

# The chemistry reference data, without the zchem extension.
chem=zmine_serve_chem
for name in components prdcc prd family chem_comp_model; do
    printf '%s\n' "$root/tests/fixtures/chem/$name.cif"
done >"$work/chem.txt"
"$zmine" load --manifest "$work/chem.txt" --profile chem-v1 --schema "$chem" >/dev/null

# The role the server runs as reads and nothing else.
q "drop role if exists zmine_reader"
q "create role zmine_reader login"
for name in "$schema" "$chem"; do
    q "grant usage on schema $name to zmine_reader"
    q "grant select on all tables in schema $name to zmine_reader"
done

# A mirror for the sync job, empty until the job fetches two of the loaded
# entries into it from a local folder standing in for a site.
mirror=$work/mirror
upstream=$work/upstream
mkdir -p "$mirror" "$upstream/cr" "$upstream/ub"
cp tests/fixtures/pdb/1crn.cif.gz "$upstream/cr/"
cp tests/fixtures/pdb/1ubq.cif.gz "$upstream/ub/"

PGUSER=zmine_reader "$zmine" serve --listen 127.0.0.1:0 --schema "$schema" --jobs 2 --max-rows 3 --chem-schema "$chem" \
    --allow-sync "$mirror" --sync-user "$PGUSER" --sync-fetch "$upstream" --picture-cache "$work/pictures" \
    >"$work/stdout.txt" 2>"$work/stderr.txt" &
server_pid=$!
for _ in $(seq 100); do
    if [[ -s $work/stdout.txt ]]; then break; fi
    kill -0 "$server_pid" 2>/dev/null || { cat "$work/stderr.txt" >&2; fail; }
    sleep 0.1
done
address=$(head -n1 "$work/stdout.txt")
[[ $address =~ ^127\.0\.0\.1:[0-9]+$ ]] || fail
base=http://$address

get() { curl -sS -o "$work/body" -w '%{http_code}' "$base$1"; }
post() { curl -sS -o "$work/body" -w '%{http_code}' -H 'content-type: application/json' --data "$2" "$base$1"; }
body() { cat "$work/body"; }
has() { grep -qF -- "$1" "$work/body" || { echo "missing in response: $1" >&2; body >&2; echo >&2; fail; }; }

# The front end.
[[ $(get /) == 200 ]] || fail
has '<script src="/app.js"></script>'
[[ $(get /app.js) == 200 ]] || fail
[[ $(get /search.js) == 200 ]] || fail
[[ $(get /categories.js) == 200 ]] || fail
[[ $(get /library.js) == 200 ]] || fail
[[ $(get /assets/v1/fonts/ChakraPetch-600.ttf) == 200 ]] || fail
[[ $(get /assets/v1/brand/zmine-on-dark.svg) == 200 ]] || fail
has 'aria-label="zmine"'
[[ $(get /entry.js) == 200 ]] || fail
[[ $(get /cifview.js) == 200 ]] || fail
[[ $(get /style.css) == 200 ]] || fail
[[ $(get /nothing) == 404 ]] || fail

# Info and attributes.
[[ $(get /api/info) == 200 ]] || fail
has "\"schema\":\"$schema\""
has '"layout":"entry"'
has '"entries":5'
[[ $(get /api/attributes) == 200 ]] || fail
has '{"name":"zmine.resolution","label":"Resolution (Å)","group":"Experiment","description":'
has '"kind":"number","single":true,"available":true,"operators":["equals","less","less_or_equal","greater","greater_or_equal","exists"]}'
# Every item of the loaded categories is listed, and the dictionary of them.
has '["cell",[["angle_alpha","number",true],'
has '],["entry_id","pdbx_refine_id"]]'
has '"operators":{"text":["exact_match","contains_phrase","exists","in"],'
[[ $(get /api/dictionary) == 200 ]] || fail
# One category, loaded or not.
[[ $(get /api/dictionary/atom_site) == 200 ]] || fail
has '"category":"atom_site","description":"Data items in the ATOM_SITE category'
has '"cartn_x":{"description":'
[[ $(get /api/dictionary/no_such_thing) == 404 ]] || fail
[[ $(get /api/dictionary) == 200 ]] || fail
has '"refine":{"description":"Data items in the REFINE category record details about the structure-refinement parameters.","groups":["inclusive_group","refine_group"],"items":{'
has '"parents":[{"category":"entity","columns":["entity_id"],"parent_columns":["id"]}]'
has '"others":{"atom_site":{"description":"Data items in the ATOM_SITE category'
has '"refine_group":{"parent":"inclusive_group","description":"Categories that describe refinement."}'

# The dictionary tables of the schema, and comments on the category tables.
[[ $(q "select count(*) from $schema.zmine_dictionary") == 2 ]] || fail
[[ $(q "select count(*) from $schema.zmine_dictionary_category") == 669 ]] || fail
[[ $(q "select count(*) from $schema.zmine_dictionary_item") == 7319 ]] || fail
[[ $(q "select loaded from $schema.zmine_dictionary_category where category = 'refine'") == t ]] || fail
[[ $(q "select units from $schema.zmine_dictionary_item where item_name = '_refine.ls_d_res_high'") == angstroms ]] || fail
[[ $(q "select parent_columns from $schema.zmine_dictionary_link where child_category = 'entity_poly' and parent_category = 'entity'") == '{id}' ]] || fail
[[ $(q "select col_description('$schema.refine'::regclass, (select attnum from pg_attribute where attrelid = '$schema.refine'::regclass and attname = 'ls_d_res_high'))") == *"Units: angstroms." ]] || fail
has '"ls_d_res_high":{"description":"The smallest value(in angstroms) for the interplanar spacings for the reflection data used in the refinement.","units":"angstroms"}'

# Every entry, in PDB ID order.
[[ $(post /api/entries/search '{}') == 200 ]] || fail
has '"total":5'
[[ $(body | grep -o '"pdbid":"[0-9a-z]*"' | tr '\n' ' ') == '"pdbid":"1crn" "pdbid":"1d3z" "pdbid":"1ubq" "pdbid":"4hhb" "pdbid":"5pti" ' ]] || fail

# Conditions: the fixture values agree with what the database holds.
crn_resolution=$(q "select min(ls_d_res_high) from $schema.refine where pdbid = '1crn'")
[[ $(post /api/entries/search '{"query": {"type": "terminal", "attribute": "pdbid", "operator": "exact_match", "value": "PDB_00001CRN"}}') == 200 ]] || fail
has '"total":1'
has "\"zmine.resolution\":$crn_resolution"
has '"exptl.method":["X-RAY DIFFRACTION"]'
[[ $(post /api/entries/search '{"query": {"type": "terminal", "attribute": "exptl.method", "operator": "exact_match", "value": "solution nmr"}}') == 200 ]] || fail
has '"total":1'
has '"pdbid":"1d3z"'
[[ $(post /api/entries/search '{"query": {"type": "terminal", "attribute": "pdbx_entity_nonpoly.comp_id", "operator": "exact_match", "value": "hem"}}') == 200 ]] || fail
has '"total":1'
has '"pdbid":"4hhb"'
expected=$(q "select count(*) from $schema.zmine_block b where (select min(ls_d_res_high) from $schema.refine r where r.pdbid = b.pdbid) <= 1.5")
# A literal percent sign matches only itself; no title has one.
query='{"query": {"type": "group", "logical_operator": "and", "nodes": [
    {"type": "terminal", "attribute": "zmine.resolution", "operator": "less_or_equal", "value": "1.5"},
    {"type": "terminal", "attribute": "struct.title", "operator": "contains_phrase", "value": "%", "negation": true}]}}'
[[ $(post /api/entries/search "$query") == 200 ]] || fail
has "\"total\":$expected"
[[ $(post /api/entries/search '{"query": {"type": "terminal", "attribute": "zmine.chain_count", "operator": "greater_or_equal", "value": "4"}}') == 200 ]] || fail
expected=$(q "select string_agg(pdbid, ',' order by pdbid) from (select pdbid from $schema.zmine_chain_summary group by pdbid having count(*) >= 4) c")
[[ $(body | grep -o '"pdbid":"[0-9a-z]*"' | sed 's/"pdbid":"//; s/"//' | paste -sd, -) == "$expected" ]] || fail

# Sorting by release date, newest first, then paging.
[[ $(post /api/entries/search '{"sort": {"attribute": "zmine.initial_release_date", "direction": "desc"}, "limit": 2, "offset": 1}') == 200 ]] || fail
expected=$(q "select string_agg(pdbid, ',') from (select pdbid from $schema.pdbx_audit_revision_history group by pdbid order by min(revision_date) desc, pdbid offset 1 limit 2) d")
[[ $(body | grep -o '"pdbid":"[0-9a-z]*"' | sed 's/"pdbid":"//; s/"//' | paste -sd, -) == "$expected" ]] || fail
has '"total":5'

# A relevance sort ranks the entry a word names first, then the entries
# whose title holds a word, then the rest; words are taken literally.
[[ $(post /api/entries/search '{"sort": {"attribute": "relevance", "terms": ["5pti", "it'"'"'s", "a.b(%"]}, "limit": 1}') == 200 ]] || fail
has '"total":5'
has '"entries":[{"pdbid":"5pti"'
expected=$(q "select string_agg(pdbid, ',' order by pdbid) from $schema.struct where title ~* '\\mubiquitin'")
[[ -n $expected ]] || fail
[[ $(post /api/entries/search '{"sort": {"attribute": "relevance", "terms": ["ubiquitin"]}, "limit": 5}') == 200 ]] || fail
[[ $(body | grep -o '"pdbid":"[0-9a-z]*"' | sed 's/"pdbid":"//; s/"//' | head -n $(tr ',' '\n' <<<"$expected" | wc -l) | sort | paste -sd, -) == "$expected" ]] || fail
[[ $(post /api/entries/search '{"sort": {"attribute": "relevance", "terms": []}}') == 400 ]] || fail

# A pivot: entries by method and polymer type, and a measure by year, as
# JSON and as SQL that the console runs.
[[ $(post /api/entries/aggregate '{"pivot": {"rows": {"attribute": "exptl.method"}, "columns": {"attribute": "entity_poly.type"}}}') == 200 ]] || fail
has '"total":5,"entries_with_value":5,"op":"count"'
has '{"key":"x-ray diffraction","label":"X-RAY DIFFRACTION","count":'
[[ $(post /api/entries/aggregate '{"pivot": {"rows": {"attribute": "zmine.initial_release_date"}, "measure": {"op": "max", "attribute": "zmine.resolution"}}}') == 200 ]] || fail
has '"op":"max","rows":{"attribute":"zmine.initial_release_date","kind":"year","groups":[{"key":"1981","label":"1981","count":1},{"key":"1984"'
has '["1984","",2,1.74]'
[[ $(post /api/entries/sql '{"pivot": {"rows": {"attribute": "exptl.method"}}}') == 200 ]] || fail
has '-- A pivot of an entry search'
pivot_sql=$(body | python3 -c 'import json,sys; print(json.load(sys.stdin)["sql"])')
[[ $(post /api/sql "$(python3 -c 'import json,sys; print(json.dumps({"sql": sys.argv[1]}))' "$pivot_sql")") == 200 ]] || fail
has '"row_count":'
[[ $(post /api/entries/aggregate '{"pivot": {"rows": {"attribute": "exptl.method"}, "measure": {"op": "mean", "attribute": "exptl.method"}}}') == 400 ]] || fail

# The attributes of the free-text search, and the counts beside results.
[[ $(post /api/entries/search '{"query": {"type": "terminal", "attribute": "zmine.organism", "operator": "exact_match", "value": "homo sapiens"}}') == 200 ]] || fail
has '"pdbid":"4hhb"'
expected=$(q "select count(distinct pdbid) from (select pdbid, pdbx_gene_src_scientific_name as v from $schema.entity_src_gen union all select pdbid, pdbx_organism_scientific from $schema.entity_src_nat union all select pdbid, organism_scientific from $schema.pdbx_entity_src_syn) o where lower(v) = 'homo sapiens'")
has "\"total\":$expected,"
[[ $(post /api/entries/search '{"query": {"type": "terminal", "attribute": "audit_author.name", "operator": "contains_phrase", "value": "perutz"}}') == 200 ]] || fail
has '"total":1,'
has '"audit_author.name":["Fermi, G.","Perutz, M.F."]'
[[ $(post /api/entries/search '{"query": {"type": "terminal", "attribute": "struct_ref.pdbx_db_accession", "operator": "exact_match", "value": "p69905"}}') == 200 ]] || fail
has '"pdbid":"4hhb"'
[[ $(post /api/entries/search '{"query": {"type": "terminal", "attribute": "entity.pdbx_description", "operator": "contains_phrase", "value": "hemoglobin"}}') == 200 ]] || fail
has '"pdbid":"4hhb"'
[[ $(post /api/entries/search '{"facets": true}') == 200 ]] || fail
xray=$(q "select count(distinct pdbid) from $schema.exptl where method = 'X-RAY DIFFRACTION'")
has "{\"value\":\"X-RAY DIFFRACTION\",\"count\":$xray}"
methods=$(q "select count(distinct method) from $schema.exptl")
[[ $(body | grep -o '"exptl.method":\[[^]]*\]' | grep -o '"value"' | wc -l | tr -d ' ') == "$methods" ]] || fail
has '"zmine.resolution":[{"value":'
has '"zmine.initial_release_date":[{"value":'
[[ $(post /api/entries/search '{"facets": "yes"}') == 400 ]] || fail

# Any item of a loaded category, as a condition, a sort, and a column.
[[ $(post /api/entries/search '{"query": {"type": "terminal", "attribute": "cell.length_a", "operator": "greater", "value": "60"}, "sort": {"attribute": "cell.length_a", "direction": "desc"}, "columns": ["cell.length_a", "refine.pdbx_refine_id"]}') == 200 ]] || fail
expected=$(q "select string_agg(pdbid, ',' order by length_a desc) from $schema.cell where length_a > 60")
[[ $(body | grep -o '"pdbid":"[0-9a-z]*"' | sed 's/"pdbid":"//; s/"//' | paste -sd, -) == "$expected" ]] || fail
has '"refine.pdbx_refine_id":["X-RAY DIFFRACTION"]'
[[ $(post /api/entries/search '{"sort": {"attribute": "refine.ls_d_res_low"}}') == 400 ]] || fail
[[ $(post /api/entries/search '{"columns": ["atom_site.cartn_x"]}') == 400 ]] || fail

# Every hit as CSV or TSV, in the order asked for.
[[ $(post /api/entries/export '{"format": "csv", "columns": ["struct.title", "cell.length_a", "struct.title"], "sort": {"attribute": "pdbid", "direction": "asc"}}') == 200 ]] || fail
[[ $(head -n1 "$work/body" | tr -d '\r') == "pdbid,struct.title,cell.length_a" ]] || fail
[[ $(($(wc -l < "$work/body") - 1)) == "$(q "select count(*) from $schema.zmine_block")" ]] || fail
grep -q '^4hhb,THE CRYSTAL STRUCTURE OF HUMAN DEOXYHAEMOGLOBIN AT 1.74 ANGSTROMS RESOLUTION,63.15' "$work/body" || fail
[[ $(post /api/entries/export '{"format": "tsv", "query": {"type": "terminal", "attribute": "pdbid", "operator": "exact_match", "value": "1crn"}}') == 200 ]] || fail
[[ $(sed -n 2p "$work/body") == "1crn" ]] || fail
[[ $(post /api/entries/export '{"format": "xml"}') == 400 ]] || fail
[[ $(get /api/entries/export) == 405 ]] || fail

# A search as SQL, which the console runs to the same entries.
[[ $(post /api/entries/sql '{"query": {"type": "terminal", "attribute": "pdbx_entity_nonpoly.comp_id", "operator": "exact_match", "value": "HEM"}, "columns": ["struct.title"]}') == 200 ]] || fail
has '"sql":"-- An entry search of zmine as SQL'
has "upper(q.v) = upper('HEM'::text)"
sql=$(body | python3 -c 'import json,sys; print(json.dumps({"sql": json.load(sys.stdin)["sql"].rstrip().rstrip(";")}))')
[[ $(post /api/sql "$sql") == 200 ]] || fail
has '"4hhb"'

# A pasted list, in either ID form, and IDs not loaded are simply absent.
[[ $(post /api/entries/search '{"query": {"type": "terminal", "attribute": "pdbid", "operator": "in", "value": ["4HHB", "pdb_00001crn", "9zzz"]}}') == 200 ]] || fail
has '"total":2,'
[[ $(post /api/entries/search '{"query": {"type": "terminal", "attribute": "pdbx_entity_nonpoly.comp_id", "operator": "in", "value": ["hem", "XYZ"]}}') == 200 ]] || fail
has '"pdbid":"4hhb"'
[[ $(post /api/entries/search '{"query": {"type": "terminal", "attribute": "pdbid", "operator": "in", "value": "4hhb"}}') == 400 ]] || fail

# Distributions over the hits: a histogram, years, and values.
[[ $(post /api/entries/aggregate '{"aggregate": {"attribute": "zmine.resolution", "bins": 4, "min": 0, "max": 4}}') == 200 ]] || fail
has "\"total\":$(q "select count(*) from $schema.zmine_block"),\"attribute\":\"zmine.resolution\",\"kind\":\"histogram\""
has '"range_min":0,"range_max":4,"bins":4,"buckets":[{"value":'
[[ $(post /api/entries/aggregate '{"aggregate": {"attribute": "zmine.initial_release_date"}}') == 200 ]] || fail
has '"kind":"year"'
has '"min":1981,"max":1999,"buckets":[{"value":1981,"count":1},{"value":1984,"count":2}'
[[ $(post /api/entries/aggregate '{"query": {"type": "terminal", "attribute": "pdbid", "operator": "in", "value": ["4hhb", "1crn"]}, "aggregate": {"attribute": "exptl.method"}}') == 200 ]] || fail
has '"total":2,"attribute":"exptl.method","kind":"values","entries_with_value":2,"distinct_values":1,"buckets":[{"value":"X-RAY DIFFRACTION","count":2}]'
[[ $(post /api/entries/aggregate '{}') == 400 ]] || fail
[[ $(get /tools.js) == 200 ]] || fail

# The SQL workbench: its script, the vendored editor, and the catalog of
# what the console can read, the current schema first, with columns and
# the primary key.
[[ $(get /workbench.js) == 200 ]] || fail
[[ $(get /icons.js) == 200 ]] || fail
[[ $(get /vendor/codemirror-6.0.2/codemirror.js) == 200 ]] || fail
[[ $(get /vendor/codemirror-6.0.2/LICENSES.txt) == 200 ]] || fail
[[ $(get /api/sql/catalog) == 200 ]] || fail
has "{\"current\":\"$schema\",\"schemas\":[{\"name\":\"$schema\",\"tables\":["
has '{"name":"entity","kind":"table","rows":'
has '"columns":[["pdbid","text",1],["id","text",2],'
# EXPLAIN goes through the console like any statement.
[[ $(post /api/sql '{"sql": "explain (analyze, format json) select count(*) from entity"}') == 200 ]] || fail
has '"Node Type'

# Refused queries.
[[ $(post /api/entries/search '{"query": {"type": "terminal", "attribute": "zmine.resolution", "operator": "less", "value": "1; drop table zmine_block"}}') == 400 ]] || fail
has '"code":"bad_query"'
has '"message":"the value is not a number"'
[[ $(post /api/entries/search 'not json') == 400 ]] || fail
[[ $(get /api/entries/search) == 405 ]] || fail

# One entry.
[[ $(get /api/entries/4HHB) == 200 ]] || fail
has '"pdbid":"4hhb"'
has '"entity_summary":[{'
has '"chains":[{'
has '"assembly_summary":[{'
# The page's sections, read from the categories.
has '"struct":{"title":"THE CRYSTAL STRUCTURE OF HUMAN DEOXYHAEMOGLOBIN AT 1.74 ANGSTROMS RESOLUTION",'
has '"keywords":{"classification":"OXYGEN TRANSPORT",'
has '"doi":"10.2210/pdb4hhb/pdb"'
has '"status":{"status_code":"REL","deposited":"1984-03-07"}'
has '"revisions":[{"ordinal":1,"data_content_type":"Structure model","major":1,"minor":0,"date":"1984-07-17"}'
has '"citations":[{"id":"primary","title":"The crystal structure of human deoxyhaemoglobin at 1.74 A resolution",'
has '"methods":["X-RAY DIFFRACTION"]'
has '"space_group":"P 1 21 1"'
has '{"entity_id":"1","organism":"Homo sapiens","taxonomy_id":"9606",'
has '{"entity_id":"1","db_name":"UNP","db_code":"HBA_HUMAN","accession":"P69905"}'
has '{"entity_id":"3","comp_id":"HEM","name":"PROTOPORPHYRIN IX CONTAINING FE"}'
has '"assemblies":[{"id":"1","details":"author_and_software_defined_assembly","method":"PISA","oligomeric_details":"tetrameric","oligomeric_count":4}]'
# No validation report was loaded for 4hhb: the categories are, so the list is empty.
has '"validation":{"percentiles":[],'
has '{"name":"entity","rows":'
has "\"source_path\":\"$root/tests/fixtures/pdb/4hhb.cif.gz\""
chains=$(q "select count(*) from $schema.zmine_chain_summary where pdbid = '4hhb'")
[[ $(body | grep -o '"label_asym_id":' | wc -l | tr -d ' ') == "$chains" ]] || fail
# 1crn's validation report, and an NMR entry.
[[ $(get /api/entries/1crn) == 200 ]] || fail
has '{"type":"all_atom_clashscore","method":"x-ray","range":"all","rank":'
has '"geometry":{"clashscore":'
[[ $(get /api/entries/1d3z) == 200 ]] || fail
has '"nmr_ensemble":{"calculated":'
[[ $(get /api/entries/9xyz) == 404 ]] || fail
[[ $(get '/api/entries/1crn%27') == 404 ]] || fail

# One category of one entry, ordered by its key.
[[ $(get /api/entries/4hhb/categories/entity) == 200 ]] || fail
has '"category":"entity"'
has '"keys":["id"],"columns":["id","details","formula_weight",'
expected=$(q "select string_agg(id, ',' order by id::int) from $schema.entity where pdbid = '4hhb'")
[[ $(body | grep -o '"id":"[0-9]*"' | sed 's/"id":"//; s/"//' | paste -sd, -) == "$expected" ]] || fail
[[ $(get '/api/entries/4hhb/categories/struct_conn?limit=3') == 200 ]] || fail
has "\"total\":$(q "select count(*) from $schema.struct_conn where pdbid = '4hhb'")"
[[ $(body | grep -o '"conn_type_id":' | wc -l | tr -d ' ') == 3 ]] || fail
# A category of more than 100 columns, beyond what json_build_array takes.
[[ $(get /api/entries/1crn/categories/refine) == 200 ]] || fail
has '"keys":["entry_id","pdbx_refine_id"],"columns":["entry_id","pdbx_refine_id",'
[[ $(body | grep -o '"columns":\[[^]]*\]' | tr ',' '\n' | wc -l | tr -d ' ') -gt 100 ]] || fail
[[ $(get /api/entries/4hhb/categories/atom_site) == 404 ]] || fail
has '"code":"not_loaded"'
[[ $(get /api/entries/4hhb/categories/no_such_thing) == 404 ]] || fail
[[ $(get /api/entries/9xyz/categories/entity) == 404 ]] || fail

# The SQL console: one statement, read only, results as JSON or CSV.
sql() { post /api/sql "$(printf '{"sql": "%s"%s}' "$1" "${2:+, \"format\": \"$2\"}")"; }
[[ $(sql "select 1 as one, 'a,b' as two, null::int as three, 2.5::float8 as four, true as five") == 200 ]] || fail
has '"columns":[{"name":"one","type":"integer"},{"name":"two","type":"text"},{"name":"three","type":"integer"},{"name":"four","type":"double precision"},{"name":"five","type":"boolean"}]'
has '"rows":[[1,"a,b",null,2.5,true]],"row_count":1,"truncated":false,"max_rows":3'
[[ $(sql "select pdbid from zmine_block order by pdbid") == 200 ]] || fail
has '"rows":[["1crn"],["1d3z"],["1ubq"]],"row_count":3,"truncated":true'
[[ $(sql "select pdbid from zmine_block order by pdbid limit 3") == 200 ]] || fail
has '"row_count":3,"truncated":false'
[[ $(sql "select pdbid, block_name from zmine_block order by pdbid" csv) == 200 ]] || fail
[[ $(cat "$work/body") == $'pdbid,block_name\r\n1crn,1CRN\r\n1d3z,1D3Z\r\n1ubq,1UBQ\r\n4hhb,4HHB\r\n5pti,5PTI\r' ]] || fail
[[ $(curl -sS -o /dev/null -w '%{content_type}' -H 'content-type: application/json' --data '{"sql": "select 1", "format": "csv"}' "$base/api/sql") == 'text/csv; charset=utf-8' ]] || fail
# Errors carry PostgreSQL's message and position.
[[ $(sql "select nosuchcolumn from zmine_block") == 400 ]] || fail
has '"code":"sql_error","message":"column \"nosuchcolumn\" does not exist","sqlstate":"42703","position":8'
[[ $(sql "select 1; select 2") == 400 ]] || fail
has 'cannot insert multiple commands into a prepared statement'
[[ $(sql 'select $1::int') == 400 ]] || fail
has 'parameters such as $1 cannot be used in the console'
[[ $(sql " ; ") == 400 ]] || fail
has '"message":"the statement is empty"'
[[ $(get /api/sql) == 405 ]] || fail
# Nothing is written, and no setting outlives its request: the transaction
# is read only and rolled back, even for the reader role.
[[ $(sql "delete from zmine_block") == 400 ]] || fail
has 'cannot execute DELETE in a read-only transaction'
[[ $(q "select count(*) from $schema.zmine_block") == 5 ]] || fail
for _ in 1 2 3; do [[ $(sql "set statement_timeout = 0") == 200 ]] || fail; done
for _ in 1 2 3; do
    [[ $(sql "show statement_timeout") == 200 ]] || fail
    has '"rows":[["30s"]]'
done
[[ $(sql "set transaction read write") == 200 ]] || fail
[[ $(sql "show transaction_read_only") == 200 ]] || fail
has '"rows":[["on"]]'

# Compounds: name and ID search, compound pages, and drawings, which need
# no extension; structure search does.
[[ $(get /api/info) == 200 ]] || fail
has "\"chem_schema\":\"$chem\",\"structure_search\":false"
# The ID matches first, then names: D-phenylalanyl... of 0G6.
[[ $(post /api/compounds/search '{"mode": "text", "query": "ala"}') == 200 ]] || fail
has '"total":2,"compounds":[{"compound_id":"ALA"'
has '{"compound_id":"0G6","source":"ccd",'
has '"entries":0}'
ala_entries=$(q "select count(distinct pdbid) from $schema.chem_comp where id = 'ALA'")
has "{\"compound_id\":\"ALA\",\"source\":\"ccd\",\"name\":\"ALANINE\",\"formula\":\"C3 H7 N O2\",\"canonical_smiles\":\"C[C@H](N)C(=O)O\",\"similarity\":null,\"properties\":{\"qed\":"
has "\"lipinski_violations\":0,\"unspecified_stereocenters\":0},\"entries\":$ala_entries}"
[[ $(post /api/compounds/search '{"mode": "text", "query": "PRD_0000"}') == 200 ]] || fail
has '"total":2'
has '"compound_id":"PRD_000001","source":"prd"'
# Descriptor filters alone search every compound; a sort replaces the
# mode's order.
[[ $(post /api/compounds/search '{"mode": "text", "query": "", "filters": [{"name": "mol_weight", "max": 100}]}') == 200 ]] || fail
has '"total":1,"compounds":[{"compound_id":"ALA"'
[[ $(post /api/compounds/search '{"mode": "text", "query": "", "filters": [{"name": "heavy_atoms", "min": 1}], "sort": {"name": "mol_weight", "order": "desc"}, "limit": 1}') == 200 ]] || fail
# PRD_000020 has the descriptors of 0G6, the CCD component that defines it.
has '"total":8,"compounds":[{"compound_id":"PRD_000001"'
[[ $(post /api/compounds/search '{"mode": "text", "query": "", "filters": [{"name": "inchi", "min": 1}]}') == 400 ]] || fail
has 'a filter names no known property'
[[ $(post /api/compounds/search '{"mode": "text", "query": ""}') == 400 ]] || fail
has 'the query is empty'
[[ $(post /api/compounds/search '{"mode": "substructure", "query": "c1ccccc1"}') == 400 ]] || fail
has 'structure search needs the zchem extension in the database'
[[ $(get /api/compounds/ala) == 200 ]] || fail
has '"compound":{"compound_id":"ALA","source":"ccd"'
has "\"entries_known\":true,\"entry_count\":$ala_entries,"
has '"descriptors":[{"comp_id":"ALA","type":'
has '"properties":[{"qed":'
has '"formula":"C3H7NO2",'
[[ $(get /api/compounds/PRD_000001) == 200 ]] || fail
has '"comp_ids":["PRD_000001"]'
has '"smiles":[{"block_id":"PRDCC_000001","comp_id":"PRD_000001","canonical_smiles":'
[[ $(get /api/compounds/NOPE) == 404 ]] || fail
# Structure files are written from the stored atoms and bonds.
[[ $(get /api/info) == 200 ]] || fail
has '"structure_files":true'
[[ $(curl -sS -D "$work/headers" -o "$work/body" -w '%{http_code} %{content_type}' "$base/api/compounds/ala/structure") == '200 chemical/x-mdl-sdfile' ]] || fail
grep -qi '^content-disposition: attachment; filename="ALA_ideal.sdf"' "$work/headers" || fail
[[ $(head -1 "$work/body") == ALA ]] || fail
grep -q '^\$\$\$\$$' "$work/body" || fail
[[ $(curl -sS -o "$work/body" -w '%{http_code}' "$base/api/compounds/ALA/structure?format=mol&coordinates=2d") == 200 ]] || fail
grep -q '2D' "$work/body" || fail
[[ $(curl -sS -o "$work/body" -w '%{http_code}' "$base/api/compounds/PRD_000001/structure?format=pdb&coordinates=model") == 200 ]] || fail
grep -q '^HETATM' "$work/body" || fail
[[ $(get '/api/compounds/ALA/structure?format=cml') == 400 ]] || fail
# The compound in 3D, drawn by zdepict.
[[ $(curl -sS -o "$work/body" -w '%{http_code} %{content_type}' "$base/api/compounds/ALA/picture") == '200 image/png' ]] || fail
[[ $(head -c 4 "$work/body" | od -An -c | tr -d ' ') == '211PNG' ]] || fail
[[ $(get '/api/compounds/NOPE/picture') == 404 ]] || fail
# Every loaded category of the definition, with the dictionary's item names.
[[ $(get '/api/compounds/ALA/definition') == 200 ]] || fail
grep -q '"category" : "chem_comp_atom"' "$work/body" || grep -q '"category":"chem_comp_atom"' "$work/body" || fail
grep -q '"model_cartn_x" *: *"model_Cartn_x"' "$work/body" || fail
[[ $(get '/api/compounds/NOPE/definition') == 404 ]] || fail
[[ $(get /api/compounds/NOPE/structure) == 404 ]] || fail
[[ $(curl -sS -o "$work/body" -w '%{http_code} %{content_type}' "$base/api/compounds/ALA/image.svg") == '200 image/svg+xml' ]] || fail
grep -q '^<svg xmlns="http://www.w3.org/2000/svg"' "$work/body" || fail
cp "$work/body" "$work/plain.svg"
[[ $(get '/api/compounds/ALA/image.svg?highlight=%5BOH%5D&kind=smarts') == 200 ]] || fail
cmp -s "$work/body" "$work/plain.svg" && fail
[[ $(get '/api/depict.svg?smiles=c1ccccc1%5BN%2B%5D(%3DO)%5BO-%5D') == 200 ]] || fail
[[ $(get '/api/depict.svg?smiles=C1CC') == 400 ]] || fail
has '"code":"bad_smiles"'
# Entry search by component, which the compound page links to.
[[ $(post /api/entries/search '{"query": {"type": "terminal", "attribute": "chem_comp.id", "operator": "exact_match", "value": "ala"}}') == 200 ]] || fail
has "\"total\":$ala_entries"

# Operations: load runs, warnings, and the schema.
runs=$(q "select count(*) from $schema.zmine_import_run")
[[ $(get '/api/runs?limit=2') == 200 ]] || fail
has "\"total\":$runs,\"runs\":[{\"run_id\":$runs,"
[[ $(body | grep -o '"run_id":' | wc -l | tr -d ' ') == 2 ]] || fail
[[ $(get /api/runs/1) == 200 ]] || fail
has '"run":{'
has '"profile_name":"core-summary-v6"'
has '"block_count":1,"blocks":[{"block_name":"1CRN","current":true}]'
[[ $(get /api/runs/999) == 404 ]] || fail
[[ $(get /api/runs/x) == 404 ]] || fail
[[ $(get /api/warnings) == 200 ]] || fail
has '"by_code":'
[[ $(get /api/schema) == 200 ]] || fail
has "\"schema\":\"$schema\""
has '"layout":"entry"'
has '{"name":"zmine_block","view":false,'

# The sync job: the page starts `zmine sync` of the mirror as the writing
# role, reports it, and records it as the command line does.
[[ $(get /api/sync) == 200 ]] || fail
has '"allowed":true'
has '"lock_held":false,"latest":null'
has "\"job\":{\"state\":\"idle\",\"root\":\"$mirror\",\"fetch\":\"$upstream\""
[[ $(curl -sS -o "$work/body" -w '%{http_code}' -X DELETE "$base/api/sync") == 409 ]] || fail
[[ $(post /api/sync '{}') == 202 ]] || fail
for _ in $(seq 300); do
    get /api/sync >/dev/null
    if grep -qF '"state":"finished"' "$work/body"; then break; fi
    sleep 0.1
done
has '"state":"finished"'
has '"exit_code":0'
has 'This sync is recorded as sync 1.'
has '2 new and 0 changed files fetched'
has '"logged":2,'
has '"sync_id":1,"updated":2,'
[[ $(get /api/syncs) == 200 ]] || fail
has '"total":1'
has "\"root\":\"$mirror\""
has "\"fetch_source\":\"$upstream\",\"fetched_files\":2,"
[[ $(get /api/syncs/1) == 200 ]] || fail
has '"logged":{"updated":2}'
has "\"source_path\":\"$mirror/cr/1crn.cif.gz\""
[[ $(get /api/syncs/2) == 404 ]] || fail
[[ $(q "select source_path from $schema.zmine_block_source where pdbid = '1crn'") == "$mirror/cr/1crn.cif.gz" ]] || fail

# The file an entry was loaded from, sent as stored: gzip with
# Content-Encoding to a client that accepts gzip, which a browser undoes,
# and decompressed to one that does not, such as a viewer opening the URL.
[[ $(curl -sS -H 'accept-encoding: gzip' -o "$work/raw" -D "$work/headers" -w '%{http_code}' "$base/api/entries/5PTI/file") == 200 ]] || fail
grep -qi '^content-encoding: gzip' "$work/headers" || fail
grep -qi '^content-disposition: inline; filename="5pti.cif"' "$work/headers" || fail
cmp -s "$work/raw" tests/fixtures/pdb/5pti.cif.gz || fail
[[ $(curl -sS --compressed -o "$work/plain" -w '%{http_code}' "$base/api/entries/5pti/file") == 200 ]] || fail
gzip -dc tests/fixtures/pdb/5pti.cif.gz | cmp -s - "$work/plain" || fail
[[ $(curl -sS -o "$work/plain" -D "$work/headers" -w '%{http_code}' "$base/api/entries/5pti/file") == 200 ]] || fail
grep -qi '^content-encoding' "$work/headers" && fail
gzip -dc tests/fixtures/pdb/5pti.cif.gz | cmp -s - "$work/plain" || fail
[[ $(get /settings.js) == 200 ]] || fail
[[ $(get /api/entries/9xyz/file) == 404 ]] || fail

# Pictures: drawn once, kept in the cache under the stored ID, and not sent
# again to a browser that has the same one.
[[ $(curl -sS -o "$work/thumb.png" -D "$work/headers" -w '%{http_code} %{content_type}' "$base/api/entries/5PTI/picture") == '200 image/png' ]] || fail
head -c 8 "$work/thumb.png" | cmp -s - <(printf '\x89PNG\r\n\x1a\n') || fail
etag=$(grep -i '^etag:' "$work/headers" | tr -d '\r' | cut -d' ' -f2)
[[ $etag =~ ^\"[0-9a-f]{16}\"$ ]] || fail
ls "$work/pictures/5pti/"thumb-*.png >/dev/null || fail
[[ $(curl -sS -o "$work/again.png" -w '%{http_code}' "$base/api/entries/5pti/picture?size=thumb") == 200 ]] || fail
cmp -s "$work/thumb.png" "$work/again.png" || fail
[[ $(curl -sS -o /dev/null -w '%{http_code}' -H "if-none-match: $etag" "$base/api/entries/5pti/picture") == 304 ]] || fail
[[ $(get '/api/entries/5pti/picture?size=large') == 200 ]] || fail
[[ $(ls "$work/pictures/5pti" | wc -l | tr -d ' ') == 2 ]] || fail
[[ $(get '/api/entries/5pti/picture?size=huge') == 400 ]] || fail
[[ $(get /api/entries/9xyz/picture) == 404 ]] || fail
# After the sync, 1crn was loaded from the mirror; once that file is gone
# there is nothing to send.
rm "$mirror/cr/1crn.cif.gz"
[[ $(get /api/entries/1crn/file) == 404 ]] || fail
has '"code":"file_gone"'
[[ $(get /api/entries/1crn/picture) == 404 ]] || fail
has '"code":"file_gone"'
# zdepict's viewer page, written at build time, under a path that names the
# pinned commit, which a browser may keep.
[[ $(get /api/info) == 200 ]] || fail
viewer=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["viewer"])' "$work/body")
commit=$(sed -n 's|.*github.com/N283T/zdepict#\([0-9a-f]\{7\}\).*|\1|p' build.zig.zon)
[[ $viewer == "/vendor/zdepict-$commit/viewer.html" ]] || fail
[[ $(curl -sS -o "$work/viewer.html" -D "$work/headers" -w '%{http_code} %{content_type}' "$base$viewer") == '200 text/html; charset=utf-8' ]] || fail
grep -qi '^cache-control: public, max-age=31536000, immutable' "$work/headers" || fail
grep -q 'function fetchUrl' "$work/viewer.html" || fail
[[ $(get /vendor/molstar-5.13.1/molstar.js) == 404 ]] || fail

# Requests in parallel, more than there are workers.
for i in $(seq 8); do
    curl -sS -o "$work/parallel.$i" -H 'content-type: application/json' --data '{}' "$base/api/entries/search" &
done
wait $(jobs -p | grep -v "^$server_pid$") 2>/dev/null || true
for i in $(seq 8); do grep -qF '"total":5' "$work/parallel.$i" || fail; done

# The server keeps working after a query PostgreSQL refuses. A missing
# category table is one: the reader may not drop it, so revoke instead.
q "revoke select on $schema.\"struct\" from zmine_reader"
[[ $(post /api/entries/search '{}') == 500 ]] || fail
has '"code":"database"'
has 'permission denied'
q "grant select on $schema.\"struct\" to zmine_reader"
[[ $(post /api/entries/search '{}') == 200 ]] || fail

# Serving refuses a schema that is not a zmine schema.
q "create schema if not exists zmine_serve_empty"
if "$zmine" serve --listen 127.0.0.1:0 --schema zmine_serve_empty >/dev/null 2>"$work/refused.txt"; then fail; else status=$?; fi
[[ $status == 5 ]] || fail
grep -qF 'error: zmine_serve_empty is not a zmine schema' "$work/refused.txt" || fail
if "$zmine" serve --listen 127.0.0.1:0 --schema "$schema" --chem-schema "$schema" >/dev/null 2>"$work/refused.txt"; then fail; else status=$?; fi
[[ $status == 5 ]] || fail
grep -qF "error: $schema is not a zmine chem schema" "$work/refused.txt" || fail
if "$zmine" serve --listen nowhere >/dev/null 2>&1; then fail; else status=$?; fi
[[ $status == 2 ]] || fail

# The refused query is the only failure the server logged.
if grep -v 'failed: PG$' "$work/stderr.txt" | grep -q .; then
    cat "$work/stderr.txt" >&2
    fail
fi
echo "serve test passed"
