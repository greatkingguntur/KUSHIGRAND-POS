-- Floor-plan positions are stored in CSS pixels by Waiter POS.
-- Permit the same pixel coordinate range used by the drag handler.
begin;
alter table public.dining_tables
  drop constraint if exists dining_tables_position_check;
alter table public.dining_tables
  add constraint dining_tables_position_check
  check (
    position_x >= 0 and position_x <= 10000
    and position_y >= 0 and position_y <= 10000
  );
commit;
