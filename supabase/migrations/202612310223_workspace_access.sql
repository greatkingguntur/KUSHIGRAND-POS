begin;

-- Never store access tokens, device credentials, email addresses or PINs here.
create table public.pos_access_signals (
  id bigint generated always as identity primary key,
  user_id uuid not null,
  restaurant_id uuid,
  actor_id uuid default auth.uid(),
  event text not null,
  recorded_at timestamptz not null default now()
);
create index pos_access_history on public.pos_access_signals(user_id, recorded_at desc);
alter table public.pos_access_signals enable row level security;
revoke all on public.pos_access_signals from public, anon, authenticated;
grant select on public.pos_access_signals to authenticated;
create policy own_signals on public.pos_access_signals for select to authenticated
  using (user_id=(select auth.uid()));
do $$ begin
  if exists(select from pg_publication where pubname='supabase_realtime') then
    alter publication supabase_realtime add table public.pos_access_signals;
  end if;
end $$;

create function public.pos_membership_changed() returns trigger
language plpgsql security definer set search_path='' as $$
declare
  m public.restaurant_memberships;
begin
  if tg_op='DELETE' then m:=old; else m:=new; end if;
  insert into public.pos_access_signals(user_id,restaurant_id,event)
  values(m.user_id,m.restaurant_id,'membership.'||lower(tg_op)||'.'||m.status||'.'||m.role);
  if tg_op='DELETE' or m.status<>'active' or
     (tg_op='UPDATE' and old.role is distinct from new.role) then
    update public.pos_device_credentials c set revoked_at=now(),updated_at=now()
    from public.pos_devices d where c.device_id=d.id and c.restaurant_id=m.restaurant_id
      and d.restaurant_id=m.restaurant_id and d.registered_by=m.user_id and c.revoked_at is null;
  end if;
  return null;
end $$;
revoke all on function public.pos_membership_changed() from public,anon,authenticated;
create trigger pos_membership_change after insert or update of status, role, permissions or delete
on public.restaurant_memberships for each row execute function public.pos_membership_changed();

create function public.pos_credential_changed() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  insert into public.pos_access_signals(user_id,restaurant_id,event)
  select registered_by,restaurant_id,case when new.revoked_at is not null then 'device.revoked'
         when tg_op='INSERT' then 'device.issued' else 'device.rotated' end
  from public.pos_devices where id=new.device_id and restaurant_id=new.restaurant_id;
  return null;
end $$;
revoke all on function public.pos_credential_changed() from public,anon,authenticated;
create trigger pos_credential_change after insert or update of token_version,revoked_at
on public.pos_device_credentials for each row execute function public.pos_credential_changed();

create function public.my_pos_sessions()
returns table(started_at timestamptz,current_device boolean)
language sql stable security definer set search_path='' as $$
  select s.created_at,s.id::text=auth.jwt()->>'session_id'
  from auth.sessions s where s.user_id=auth.uid()
    and (s.not_after is null or s.not_after>now())
  order by s.created_at desc;
$$;
revoke all on function public.my_pos_sessions() from public,anon;
grant execute on function public.my_pos_sessions() to authenticated;

-- Only owners can change another active non-owner's role. Clear stale grants.
create function public.set_pos_staff_role(p_restaurant_id uuid,p_user_id uuid,p_role text)
returns void language plpgsql security definer set search_path='' as $$
begin
  if auth.uid() is null or auth.uid()=p_user_id or p_role is null or
     p_role not in ('manager','cashier','server','kitchen') then
    raise exception 'Invalid role change' using errcode='42501';
  end if;
  perform 1 from public.restaurant_memberships m join public.restaurants r on r.id=m.restaurant_id
    where m.restaurant_id=p_restaurant_id and m.user_id=auth.uid() and m.status='active'
    and m.role='owner' and r.status='active' for update of m;
  if not found then raise exception 'Active owner required' using errcode='42501'; end if;
  update public.restaurant_memberships set role=p_role, permissions='{}',updated_at=now()
    where restaurant_id=p_restaurant_id and user_id=p_user_id and role<>'owner'
      and status='active' and role<>p_role;
  if not found then raise exception 'No eligible role change'; end if;
end $$;
revoke all on function public.set_pos_staff_role(uuid,uuid,text) from public,anon;
grant execute on function public.set_pos_staff_role(uuid,uuid,text) to authenticated;
commit;
