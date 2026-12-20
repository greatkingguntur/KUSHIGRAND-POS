\set ON_ERROR_STOP on
BEGIN READ ONLY;
SET LOCAL statement_timeout = '3s';
SET LOCAL lock_timeout = '1s';
SELECT pg_database_size(current_database()) AS bytes,
       numbackends, deadlocks, temp_bytes FROM pg_stat_database WHERE datname=current_database();
DO $$
BEGIN
  IF EXISTS (SELECT FROM pg_index i JOIN pg_class c ON c.oid=i.indrelid
             WHERE c.relnamespace='public'::regnamespace AND NOT i.indisvalid)
    OR to_regclass('public.restaurant_memberships_user_idx') IS NULL THEN
    RAISE EXCEPTION 'Invalid public index or missing membership lookup index';
  END IF;
END $$;
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT restaurant_id, role FROM public.restaurant_memberships
WHERE user_id='00000000-0000-0000-0000-000000000000' AND status='active' LIMIT 50;
ROLLBACK;
