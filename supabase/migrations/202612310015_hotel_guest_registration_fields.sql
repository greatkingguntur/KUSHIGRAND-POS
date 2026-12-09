-- PR3A: structured hotel guest registration fields.
begin;
alter table public.hotel_guests
  add column if not exists date_of_birth date,
  add column if not exists gender text check (gender is null or gender in ('female','male','non_binary','prefer_not_to_say')),
  add column if not exists nationality text,
  add column if not exists company_name text,
  add column if not exists preferred_language text,
  add column if not exists emergency_contact_name text,
  add column if not exists emergency_contact_phone text,
  add column if not exists accessibility_notes text;
comment on column public.hotel_guests.date_of_birth is 'Guest date of birth; access restricted by hotel guest RLS.';
comment on column public.hotel_guests.accessibility_notes is 'Guest-provided accommodation and accessibility requests; treat as confidential.';
commit;
