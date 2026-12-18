-- Ensure PostgREST refreshes its schema cache after the table-level billing RPC migration.
-- The function itself is defined in 202612180002_table_level_billing_checkout.sql.
begin;
notify pgrst, 'reload schema';
commit;
