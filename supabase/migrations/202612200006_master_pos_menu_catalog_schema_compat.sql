-- Ensure production menu catalogue columns exist even when the original feature migration
-- was skipped or schema cache refresh did not run during deployment.
begin;

alter table public.menu_items
  add column if not exists catalog_source_id text,
  add column if not exists source_page integer,
  add column if not exists needs_review boolean not null default false,
  add column if not exists is_vegetarian boolean not null default true;

create unique index if not exists menu_items_restaurant_catalog_source_uidx
  on public.menu_items (restaurant_id, catalog_source_id);

-- Ask PostgREST to refresh its schema cache after the DDL is committed.
notify pgrst, 'reload schema';

commit;
