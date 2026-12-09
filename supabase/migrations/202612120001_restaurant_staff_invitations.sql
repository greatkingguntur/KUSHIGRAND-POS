-- Secure restaurant-scoped staff invitations and one-time acceptance.
begin;

create table if not exists public.restaurant_staff_invitations (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  email text not null check (email = lower(trim(email)) and char_length(email) between 3 and 254),
  role text not null check (role in ('manager','cashier','server','kitchen')),
  permissions jsonb not null default '{}'::jsonb check (jsonb_typeof(permissions) = 'object'),
  invited_by uuid not null references auth.users(id) on delete restrict,
  status text not null default 'pending' check (status in ('pending','accepted','revoked','expired')),
  expires_at timestamptz not null default (now() + interval '7 days'),
  accepted_by uuid references auth.users(id) on delete restrict,
  accepted_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((status = 'accepted') = (accepted_by is not null and accepted_at is not null))
);

create index if not exists restaurant_staff_invitations_email_pending_idx
  on public.restaurant_staff_invitations(email, expires_at)
  where status = 'pending';
create index if not exists restaurant_staff_invitations_restaurant_pending_idx
  on public.restaurant_staff_invitations(restaurant_id, created_at desc)
  where status = 'pending';

alter table public.restaurant_staff_invitations enable row level security;
revoke all on public.restaurant_staff_invitations from anon, authenticated;
grant select, insert, update, delete on public.restaurant_staff_invitations to service_role;

create or replace function public.accept_restaurant_staff_invitation(p_invitation_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_email text;
  v_invitation public.restaurant_staff_invitations%rowtype;
  v_membership_id uuid;
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;

  select lower(u.email) into v_email
    from auth.users u
   where u.id = v_user_id
     and u.email_confirmed_at is not null;
  if v_email is null then
    raise exception 'Verify your email before accepting this invitation' using errcode = '42501';
  end if;

  select * into v_invitation
    from public.restaurant_staff_invitations i
   where i.id = p_invitation_id
   for update;

  if not found then
    raise exception 'Invitation not found' using errcode = 'P0002';
  end if;
  if v_invitation.email <> v_email then
    raise exception 'This invitation was sent to a different email address' using errcode = '42501';
  end if;
  if v_invitation.status <> 'pending' then
    raise exception 'This invitation has already been used or revoked' using errcode = '55000';
  end if;
  if v_invitation.expires_at <= now() then
    update public.restaurant_staff_invitations
       set status = 'expired', updated_at = now()
     where id = v_invitation.id;
    raise exception 'This invitation has expired. Ask the restaurant owner to send a new one' using errcode = '55000';
  end if;
  if not exists (
    select 1 from public.restaurants r
     where r.id = v_invitation.restaurant_id and r.status = 'active'
  ) then
    raise exception 'This restaurant is not currently accepting staff access' using errcode = '42501';
  end if;

  insert into public.restaurant_memberships(restaurant_id, user_id, role, permissions, status)
  values (v_invitation.restaurant_id, v_user_id, v_invitation.role,
          v_invitation.permissions, 'active')
  on conflict (restaurant_id, user_id) do update
    set role = excluded.role,
        permissions = excluded.permissions,
        status = 'active',
        updated_at = now()
    where public.restaurant_memberships.status = 'invited'
  returning id into v_membership_id;

  if v_membership_id is null then
    raise exception 'This account already has a membership in this restaurant' using errcode = '23505';
  end if;

  update public.restaurant_staff_invitations
     set status = 'accepted', accepted_by = v_user_id,
         accepted_at = now(), updated_at = now()
   where id = v_invitation.id;

  insert into public.audit_events(restaurant_id, actor_user_id, action, entity_type, entity_id, details)
  values (v_invitation.restaurant_id, v_user_id, 'staff_invitation_accepted',
          'restaurant_membership', v_membership_id::text,
          jsonb_build_object('role', v_invitation.role, 'invitation_id', v_invitation.id));

  return v_membership_id;
end;
$$;

revoke all on function public.accept_restaurant_staff_invitation(uuid) from public, anon;
grant execute on function public.accept_restaurant_staff_invitation(uuid) to authenticated;

commit;
