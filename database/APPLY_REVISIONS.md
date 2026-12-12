# Apply all revisions

1. Back up the existing Supabase database.
2. Open the Supabase SQL Editor, select the existing GCORD project, and run **APPLY_ALL_REVISIONS.sql** as postgres. The bundle is one transaction, is safe to rerun, and enables one named daily Cron job. Do not run `gcord_schema.sql`; it recreates tables.
3. Apply `20261212_cash_out_commission.sql` after `commission_tiers_earnings.sql`. Then apply `20261212_editable_cash_out_commission.sql`. The initial rate is 2% and can be edited in System Settings. New eligible cash-outs use the saved rate, rounded to the nearest centavo. Previously saved commission amounts remain in the ledger. Deploy the updated frontend files and the `api` directory together after the SQL succeeds. The new transaction and log queries require the migration.
4. Configure these server environment variables in `.env.local` for the Node server or in the deployment platform's environment settings:

   - `ROBOFLOW_API_KEY`: the existing OCR workflow key.
   - `ROBOFLOW_WORKFLOW_URL`: the existing workflow endpoint, if it differs from the default.
   - `SUPABASE_URL`: `https://zmbzjqwhxbjjhiqpmsvj.supabase.co` for the existing project.
   - `SUPABASE_SECRET_KEY`: the Supabase project's server-only `sb_secret_...` key. The legacy service-role JWT is also supported through `SUPABASE_SERVICE_ROLE_KEY`. Keep these keys in the deployment environment and redeploy after setting them.

   Secure receipt saving fails closed when the backend configuration is missing. Authorized manual entry remains available. Scanning requires recognizable receipt content and a valid application session before consuming OCR resources. The server obtains a single-use database proof binding the extracted reference, date and amount to that user. A proof does not establish that a payment actually occurred. Scanned receipts retain a payment-verification flag until a trusted reconciliation integration is available.

5. In Supabase Authentication URL Configuration, allow the deployed `login.html` callback and `http://localhost:8001/login.html`. Google is enabled in the project's public provider settings as checked November 8, 2026. Google Cloud must use the project's Supabase Auth callback URL as its authorized redirect. See [Supabase Google setup](https://supabase.com/docs/guides/auth/social-login/auth-google). New Google identities complete the same age-18 registration details and require administrator approval; no privileged profile is created automatically.
6. Open Admin Settings → Archiving and log retention. Review the desired policy. Automatic monthly transaction archiving is enabled for a new policy; reapplying the migration preserves an administrator's existing setting. Operational logs default to 12 months and archive rather than delete. Protected accountability logs are never eligible for cleanup. The daily job runs at 00:05 Philippine time; it applies monthly/yearly cleanup boundaries and archives records from earlier recording months when enabled. Archived transactions remain available in archive views and reports.

The bundle expects the existing session, verified-auth, signup demographics and earnings architecture. Its preflight checks stop without committing if prerequisites are missing. Existing `claimed_at` is Date Claimed. Existing soft-delete metadata stores archives; no parallel archive/date columns or transaction tables are created. Historical audit events establish the one-edit restriction without changing their transaction outcomes.

Duplicate references are rejected during saving. Existing duplicate rows are retained and excluded from transaction lists and totals.
Manually archived transactions appear in the Transaction Management archive and are excluded from transaction totals and reports. Records archived by scheduled maintenance still count as verified transactions.

To start a new workspace activity history, run `20261212_hide_old_activity.sql` last. It hides transactions, related earnings, and system logs that exist when first applied. Saved records and account access are preserved. Reapplying it keeps the same cutoff.

## Verify deployment

Run `npm ci`, then `npm test`. Run `npm run test:browser` with Edge installed, or set `BROWSER_EXECUTABLE` to a Chromium executable. The database suite uses an isolated PostgreSQL engine with the real migrations and pgcrypto. Browser tests use synthetic HTTP fixtures; they do not touch production records. Cron and live Supabase RLS must also be checked in the deployed project.

After deploying, verify an approved administrator and staff login, a Google callback, a real readable GCash receipt, an unrelated image, an unreadable image, proof expiry, a duplicate reference, one successful correction followed by a blocked correction, claim-date recording, archiving, date/month filters, reports by staff, and policy settings. Image recognition cannot independently prove receipt authenticity; compare uncertain payments with authorized GCash transaction history.

Check the scheduler after applying:

```sql
SELECT jobname, schedule, active FROM cron.job WHERE jobname='gcord-daily-maintenance';
SELECT * FROM public.operational_policy;
SELECT action_code, actor_name, transaction_id, created_at
FROM public.system_logs ORDER BY created_at DESC, id DESC LIMIT 10;
```

Implementation sources remain separate for review. Regenerate the combined SQL with `npm run build:sql` after changing a migration.
