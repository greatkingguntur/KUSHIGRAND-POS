-- Fix permanent dining-table deletion.
-- The previous AFTER DELETE trigger renamed surviving rows to
-- "__table_sequence_tmp__..." values. Those temporary names violate the
-- dining_tables_name_check constraint, causing the DELETE transaction to fail.
-- Keep table names stable (gaps in "Table N" numbering are harmless) rather
-- than rewriting user-visible names as part of a delete.
begin;

drop trigger if exists dining_tables_renumber_standard_names_after_delete
  on public.dining_tables;

drop function if exists public.renumber_standard_dining_tables_after_delete();

commit;
