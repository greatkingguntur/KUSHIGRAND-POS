-- PR2: native property and room management fields.
begin;
alter table public.hotel_rooms
  add column if not exists description text,
  add column if not exists capacity integer not null default 2 check (capacity between 1 and 50),
  add column if not exists amenities jsonb not null default '[]'::jsonb check (jsonb_typeof(amenities)='array'),
  add column if not exists image_urls jsonb not null default '[]'::jsonb check (jsonb_typeof(image_urls)='array'),
  add column if not exists layout_x numeric(10,2) not null default 0,
  add column if not exists layout_y numeric(10,2) not null default 0,
  add column if not exists layout_width numeric(10,2) not null default 112 check (layout_width between 40 and 600),
  add column if not exists layout_height numeric(10,2) not null default 76 check (layout_height between 40 and 600),
  add column if not exists layout_rotation smallint not null default 0 check (layout_rotation in (0,90,180,270)),
  add column if not exists tariff_paise bigint not null default 0 check (tariff_paise >= 0),
  add column if not exists tariff_basis text not null default 'per_night' check (tariff_basis in ('per_night','per_day','per_hour')),
  add column if not exists status_history jsonb not null default '[]'::jsonb check (jsonb_typeof(status_history)='array');
commit;
