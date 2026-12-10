-- Ensure reporting timezone exists when earlier migrations have already
-- created web_pos_settings without the later profile/settings columns.
begin;
alter table public.web_pos_settings
 add column if not exists timezone text not null default 'Asia/Kolkata';
commit;
