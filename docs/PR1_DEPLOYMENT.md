# Funtastik deployment and recovery

Merging changes runs CI. Database changes and Edge Function publication require a separate manual **Supabase Production Deployment** run on main. This replaces the individual hotel credential publisher. GitHub Pages keeps its own publish-on-main behavior.

## Bootstrap

Create protected GitHub environments named development, staging and production with distinct Supabase projects. Restrict deployment branches to main. Require production review. Set environment variables DEPLOYMENT_ENVIRONMENT (exact environment name), SUPABASE_PROJECT_REF, and optionally SUPABASE_POOLER_HOST (session pooler DNS name for IPv4 runners). Store SUPABASE_ACCESS_TOKEN and SUPABASE_DB_PASSWORD as environment secrets. Use environment-specific credentials. Never give a staging token production access. Ensure the runner has psql and network access to the database.

The published website and Web POS share BalajiProduct/supabase-config.js. Run python3 ops/release.py client to generate build/pos-client.json for Flutter --dart-define-from-file. For nonproduction client builds use a disposable checkout and replace the URL and publishable key together before generation. Never commit staging settings. The release validator reserves the committed public project for production.

Provision Edge runtime secrets directly in each Supabase project before rollout. Preserve the existing INTEGRATION_CREDENTIALS_ENCRYPTION_KEY. Never regenerate it during deployment. Configure RESEND_API_KEY with RESEND_FROM_EMAIL and all three TWILIO variables together if enabled. Configure OPENAI_API_KEY for AI and provider-specific webhook credentials before enabling integrations. Verify provider delivery in staging. Secrets inventory verifies names only. Direct restaurant checkout is opt-in, requires RAZORPAY_KEY_ID, RAZORPAY_KEY_SECRET and RAZORPAY_WEBHOOK_SECRET, and uses the signed webhook handler. An unchecked payment option leaves that deployment untouched. Confirm test versus live mode with the payment provider.

## Release

1. Run python3 ops/release.py check and python3 -B -m unittest discover -s ops. For new migrations append hashes by running (cd supabase/migrations && LC_ALL=C sha256sum *.sql) > ops/migrations.sha256 and inspect the diff for additions only. Never rename or edit applied migrations. Review each new function's authentication mode in ops/functions.json and supabase/config.toml.
2. Cloud Database CI starts the full local schema, runs SQL tests and checks a limited membership query with EXPLAIN ANALYZE. Review buffer counts, timing, invalid indexes and locks. The local pg_dump round trip verifies a synthetic schema only.
3. Wait for all five required main workflows on this exact SHA. Dispatch missing workflows on main. Release to development then staging. Test a restored, sanitized prior-version database upgrade and reconcile row counts, order totals, sign-in, device sync and a test checkout. Record the SHA and recovery evidence before approving production.
4. Review the selected project, release SHA and backup timestamp. Production requires an initialized migration history and a completed backup under 36 hours old. PITR-only projects require a separate verified backup policy before enabling this workflow. A fresh development or staging project can start without migration history. The CLI dry run and history comparison reject drift. The workflow never repairs history automatically.
5. Dispatch release on main, review the job summary and active function inventory, then smoke-test the same flows. Set repository variable ENABLE_DATABASE_MONITOR=true after provisioning production to run a daily read-only health check at 05:17 UTC. Subscribe to failed workflow notifications. Manual monitor runs perform no deployment.

## Incident response

Stop rollout on the first failure. Function publication is sequential and can leave mixed versions. Inspect completed entries in the job summary. For compatible schema and function inventory use rollback with a full known-good ancestor SHA and the appropriate payment selection. It rechecks historical CI, preserves current secrets and refuses migration or config differences. Verify restored functions and repeat smoke tests.

For incompatible schema changes freeze writes, preserve queued terminal operations and capture a new snapshot. Prefer a reviewed forward corrective migration. For disaster recovery restore the last verified backup into an isolated project first. Verify auth, role policies, tenant counts, accounting totals, device receipts and outstanding orders against the incident log. Reconcile transactions after the backup point before approved cutover. Reapply project secrets, storage objects, redirects and functions separately as needed. Record actual data loss and time to recovery. Never run the local CI restore script against a hosted database.
