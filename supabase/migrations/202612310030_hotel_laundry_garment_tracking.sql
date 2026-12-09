-- PR4C: service catalogue and garment-level tracking extensions.
begin;
alter table public.hotel_laundry_services
  add column if not exists description text,
  add column if not exists requires_separate_wash boolean not null default false,
  add column if not exists handling_instructions text,
  add column if not exists is_taxable boolean not null default true;
alter table public.hotel_laundry_order_items
  add column if not exists garment_category text,
  add column if not exists color_description text,
  add column if not exists brand_label text,
  add column if not exists stain_notes text,
  add column if not exists damage_notes text,
  add column if not exists tracking_tag text,
  add column if not exists handling_code text not null default 'standard'
    check (handling_code in ('standard','delicate','dry_clean_only','hand_wash','no_heat','stain_treatment')),
  add column if not exists inspected_at timestamptz,
  add column if not exists inspected_by uuid references auth.users(id) on delete set null;
create unique index if not exists hotel_laundry_item_tracking_tag_uq
  on public.hotel_laundry_order_items(hotel_id,tracking_tag) where tracking_tag is not null;
create index if not exists hotel_laundry_items_handling_idx
  on public.hotel_laundry_order_items(hotel_id,handling_code);
commit;
