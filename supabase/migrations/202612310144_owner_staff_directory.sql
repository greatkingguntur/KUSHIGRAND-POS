-- Owner-visible staff directory for the Web staff management page.
begin;
create or replace function public.list_restaurant_staff_memberships(p_restaurant_id uuid)
returns table(user_id uuid, email text, role text, status text, created_at timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.has_restaurant_role(p_restaurant_id, array['owner']) then
    raise exception 'Only the restaurant owner can view staff management' using errcode = '42501';
  end if;
  return query
    select m.user_id, u.email::text, m.role, m.status, m.created_at
      from public.restaurant_memberships m
      join auth.users u on u.id = m.user_id
     where m.restaurant_id = p_restaurant_id
       and lower(m.role) <> 'owner'
     order by u.email;
end;
$$;
revoke all on function public.list_restaurant_staff_memberships(uuid) from public, anon;
grant execute on function public.list_restaurant_staff_memberships(uuid) to authenticated;
commit;
