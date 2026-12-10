-- Restaurant-scoped browser printer preferences for Web POS.
begin;
alter table public.web_pos_settings
  add column if not exists printer_name text not null default '' check (char_length(printer_name) <= 120),
  add column if not exists receipt_paper_width text not null default '80mm' check (receipt_paper_width in ('58mm','80mm','a4')),
  add column if not exists auto_print_receipt boolean not null default false,
  add column if not exists print_receipt_logo boolean not null default true;
commit;
