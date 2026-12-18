# PR12 — AI Business Assistant

## Scope
Adds an owner/manager-only intelligence snapshot for restaurant and linked hotel operations, plus a natural-language assistant UI backed by the existing Supabase Edge Function AI provider configuration.

## Included
- Owner intelligence dashboard with collected sales, orders, menu contribution estimates, low-stock ingredients and hotel occupancy/folio snapshots.
- 7-day sales baseline forecast from the latest 28 calendar days.
- Sales anomaly candidates using a two-standard-deviation threshold within the selected historical period.
- Menu contribution estimates from configured recipe components and ingredient unit costs.
- Natural-language questions grounded in the generated snapshot; the assistant is instructed to state when data is missing.
- Saved AI insight history using the existing tenant-scoped `web_pos_ai_insights` table.
- Tenant and role safeguards in the snapshot RPC and Edge Function; no direct browser access to service-role credentials.

## Honest data boundaries
- Forecasts are directional baselines, not machine-learning predictions and do not model holidays, weather or external events.
- Wastage is not fabricated: the assistant reports it only when explicit wastage data is available; otherwise it identifies the missing input.
- Expense anomaly and customer retention analysis are not calculated from incomplete ledgers/history.
- Menu profitability is estimated contribution using configured recipe costs, not full net profit (labor, rent, utilities and other overheads may be absent).
- Hotel metrics are returned only for linked properties where the signed-in user is a hotel member; occupancy and folio metrics are historical operational figures, not guaranteed future revenue.
- AI generation requires `OPENAI_API_KEY` configured for the Supabase Edge Function. The database snapshot works independently of the AI provider.

## Deployment
Merging adds the migration and Edge Function source to the repository. Apply Supabase migrations and deploy the Edge Function/configure its secret separately; GitHub merge alone does not deploy either.
