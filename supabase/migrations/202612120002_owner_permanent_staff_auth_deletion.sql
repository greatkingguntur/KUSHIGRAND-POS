-- Owner-only permanent staff login deletion with a database-side FK preflight.
begin;

create or replace function public.inspect_auth_user_delete_blockers(p_user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  v_count bigint;
  v_blockers jsonb := '[]'::jsonb;
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode = '42501';
  end if;

  for r in
    select ns.nspname as table_schema,
           tbl.relname as table_name,
           att.attname as column_name,
           con.conname as constraint_name
      from pg_constraint con
      join pg_class tbl on tbl.oid = con.conrelid
      join pg_namespace ns on ns.oid = tbl.relnamespace
      join pg_class target on target.oid = con.confrelid
      join pg_namespace target_ns on target_ns.oid = target.relnamespace
      join pg_attribute att on att.attrelid = tbl.oid and att.attnum = con.conkey[1]
     where con.contype = 'f'
       and target_ns.nspname = 'auth'
       and target.relname = 'users'
       and con.confkey[1] = (
         select target_att.attnum from pg_attribute target_att
          where target_att.attrelid = target.oid and target_att.attname = 'id'
       )
       and array_length(con.conkey, 1) = 1
       and con.confdeltype in ('a', 'r')
  loop
    execute format('select count(*) from %I.%I where %I = $1',
                   r.table_schema, r.table_name, r.column_name)
       into v_count using p_user_id;
    if v_count > 0 then
      v_blockers := v_blockers || jsonb_build_array(jsonb_build_object(
        'table_schema', r.table_schema,
        'table_name', r.table_name,
        'column_name', r.column_name,
        'constraint_name', r.constraint_name,
        'matching_rows', v_count
      ));
    end if;
  end loop;
  return v_blockers;
end;
$$;

revoke all on function public.inspect_auth_user_delete_blockers(uuid) from public, anon, authenticated;
grant execute on function public.inspect_auth_user_delete_blockers(uuid) to service_role;

commit;
