//! The operations pages of `zmine serve` (docs/GUI.md): load and sync
//! history, warnings, and the schema, read from zmine's own tables. Every
//! query returns one text column of JSON.

const std = @import("std");

pub const default_limit = 50;
pub const max_limit = 500;
/// Rows of a run's or a sync's detail listed at most.
pub const detail_rows = 1000;

/// `$1` offset, `$2` limit, both as text.
pub const runs_sql =
    \\select json_build_object(
    \\    'total', (select count(*) from zmine_import_run),
    \\    'runs', coalesce((select json_agg(r order by r.run_id desc) from (
    \\        select r.run_id, r.recorded_at, r.source, r.source_path, r.manifest_source, r.on_conflict,
    \\            r.block_count, r.tool_version, p.profile_name,
    \\            (select count(*) from zmine_import_warning w where w.run_id = r.run_id) as warning_count,
    \\            (select count(*) from zmine_block b where b.current_run_id = r.run_id) as current_blocks
    \\        from zmine_import_run r
    \\        join zmine_profile p on p.profile_id = r.profile_id
    \\        order by r.run_id desc
    \\        offset $1::text::bigint limit $2::text::bigint
    \\    ) r), '[]'::json)
    \\)::text
;

/// `$1` the run ID as text.
pub const run_sql = std.fmt.comptimePrint(
    \\select json_build_object(
    \\    'run', to_jsonb(r) || jsonb_build_object('profile_name', p.profile_name),
    \\    'files', (select coalesce(json_agg(json_build_object('role', f.role, 'path', f.path, 'size', f.size,
    \\            'modified_at', f.modified_at) order by f.role, f.path), '[]'::json)
    \\        from zmine_import_run_file f where f.run_id = $1::text::bigint),
    \\    'block_count', (select count(*) from zmine_import_run_block x where x.run_id = $1::text::bigint),
    \\    'blocks', (select coalesce(json_agg(json_build_object('block_name', x.block_name,
    \\            'current', exists (select 1 from zmine_block b where b.current_run_id = x.run_id and b.block_name = x.block_name))
    \\            order by x.source_block_ordinal), '[]'::json)
    \\        from (select * from zmine_import_run_block where run_id = $1::text::bigint
    \\            order by source_block_ordinal limit {d}) x),
    \\    'warning_count', (select count(*) from zmine_import_warning w where w.run_id = $1::text::bigint),
    \\    'warnings', (select coalesce(json_agg(to_jsonb(w) - 'run_id' order by w.ordinal), '[]'::json)
    \\        from (select * from zmine_import_warning where run_id = $1::text::bigint
    \\            order by ordinal limit {d}) w)
    \\)::text
    \\from (select * from zmine_import_run where run_id = $1::text::bigint) r
    \\join zmine_profile p on p.profile_id = r.profile_id
, .{ detail_rows, detail_rows });

/// `$1` offset, `$2` limit.
pub const syncs_sql =
    \\select json_build_object(
    \\    'total', (select count(*) from zmine_sync_run),
    \\    'syncs', coalesce((select json_agg(s order by s.sync_id desc) from (
    \\        select * from zmine_sync_run
    \\        order by sync_id desc
    \\        offset $1::text::bigint limit $2::text::bigint
    \\    ) s), '[]'::json)
    \\)::text
;

/// `$1` the sync ID.
pub const sync_sql = std.fmt.comptimePrint(
    \\select json_build_object(
    \\    'sync', to_jsonb(s),
    \\    'logged', (select coalesce(json_object_agg(a.action, a.n), '{{}}'::json) from (
    \\        select action, count(*) as n from zmine_sync_change where sync_id = s.sync_id group by action) a),
    \\    'changes', (select coalesce(json_agg(to_jsonb(c) - 'sync_id' order by c.recorded_at, c.pdbid), '[]'::json)
    \\        from (select * from zmine_sync_change where sync_id = s.sync_id
    \\            order by action = 'failed' desc, recorded_at, pdbid limit {d}) c)
    \\)::text
    \\from zmine_sync_run s where s.sync_id = $1::text::bigint
, .{detail_rows});

/// The warnings of the current blocks, by code, and the latest ones.
pub const warnings_sql =
    \\with current as (
    \\    select w.* from zmine_import_warning w
    \\    join zmine_block b on b.current_run_id = w.run_id and b.pdbid = w.pdbid
    \\)
    \\select json_build_object(
    \\    'by_code', (select coalesce(json_agg(c order by c.warnings desc, c.code), '[]'::json) from (
    \\        select code, count(*) as warnings, sum(occurrences) as occurrences,
    \\            count(distinct pdbid) as entries
    \\        from current group by code) c),
    \\    'latest', (select coalesce(json_agg(to_jsonb(w) order by w.run_id desc, w.ordinal), '[]'::json) from (
    \\        select * from current order by run_id desc, ordinal limit 200) w)
    \\)::text
;

/// The schema: its metadata, the profiles its runs used, and its tables
/// with their estimated rows and sizes.
pub const schema_sql =
    \\select json_build_object(
    \\    'schema', current_schema(),
    \\    'metadata', (select to_jsonb(m) - 'categories' from zmine_schema_metadata m),
    \\    'profiles', (select coalesce(json_agg(json_build_object('profile_id', p.profile_id,
    \\            'profile_name', p.profile_name, 'profile_digest', p.profile_digest,
    \\            'runs', (select count(*) from zmine_import_run r where r.profile_id = p.profile_id),
    \\            'resolved_profile', p.resolved_profile) order by p.profile_id), '[]'::json)
    \\        from zmine_profile p),
    \\    'tables', (select coalesce(json_agg(t order by t.bytes desc, t.name), '[]'::json) from (
    \\        select c.relname as name, c.relkind = 'v' as view,
    \\            greatest(c.reltuples, 0)::bigint as estimated_rows,
    \\            pg_total_relation_size(c.oid) as bytes
    \\        from pg_class c
    \\        where c.relnamespace = current_schema()::regnamespace and c.relkind in ('r', 'v')) t),
    \\    'total_bytes', (select sum(pg_total_relation_size(c.oid))
    \\        from pg_class c where c.relnamespace = current_schema()::regnamespace and c.relkind = 'r')
    \\)::text
;

/// Every table and view the console can read, by schema, with its columns,
/// their types, and the primary key: the SQL page's schema tree and the
/// names its editor completes. The current schema comes first.
pub const sql_catalog_sql =
    \\select json_build_object('current', current_schema(), 'schemas', coalesce((
    \\    select json_agg(json_build_object('name', n.nspname, 'tables', (
    \\        select coalesce(json_agg(json_build_object(
    \\            'name', c.relname,
    \\            'kind', case c.relkind when 'v' then 'view' when 'm' then 'materialized view' else 'table' end,
    \\            'rows', greatest(c.reltuples, 0)::bigint,
    \\            'description', obj_description(c.oid, 'pg_class'),
    \\            'columns', (select json_agg(json_build_array(a.attname, format_type(a.atttypid, a.atttypmod),
    \\                    array_position(k.conkey, a.attnum)) order by a.attnum)
    \\                from pg_attribute a
    \\                left join pg_constraint k on k.conrelid = c.oid and k.contype = 'p'
    \\                where a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped))
    \\            order by c.relname), '[]'::json)
    \\        from pg_class c
    \\        where c.relnamespace = n.oid and c.relkind in ('r', 'v', 'm') and has_table_privilege(c.oid, 'select')))
    \\        order by n.nspname <> current_schema(), n.nspname)
    \\    from pg_namespace n
    \\    where has_schema_privilege(n.oid, 'usage') and n.nspname not like 'pg\\_%' and n.nspname not in ('information_schema', 'public')
    \\        and exists (select 1 from pg_class c where c.relnamespace = n.oid and c.relkind in ('r', 'v', 'm'))), '[]'::json))::text
;

test "the queries are well formed" {
    try std.testing.expect(std.mem.indexOf(u8, run_sql, "limit 1000") != null);
    try std.testing.expect(std.mem.indexOf(u8, sync_sql, "'{}'::json") != null);
}
