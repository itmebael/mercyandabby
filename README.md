# Run locally

Supabase and bcrypt browser scripts are served from this project to avoid
third-party CDN storage warnings. Bundled versions are Supabase JS 2.118.0
(`supabase.vendor.js`) and bcryptjs 2.4.3 (`bcrypt.vendor.js`); their license
notices are included in the corresponding `.vendor.LICENSE` files. Deploy
these files alongside the HTML pages when publishing updates.

Use Node.js 22 or newer and run `npm start` from this directory. Open
http://localhost:8001/scan.html and sign in there.

Open the dashboard at http://localhost:8001/admin-dashboard.html after signing
in. Do not open the HTML files directly from File Explorer (`file://`); browser
storage and Supabase authentication require the site to run from localhost.

In Windows PowerShell, use `npm.cmd start` (or `node local-server.js`) if script
execution policy blocks `npm`.

You can also use `npm run dev` (`npm.cmd run dev` in Windows PowerShell) to
start the same local server.

The server loads `ROBOFLOW_API_KEY` and `ROBOFLOW_WORKFLOW_URL` from `.env.local`.
Keep this file private. Receipt images go through `/api/roboflow-workflow` on the
backend; the API key is never sent to the browser.

A static server such as `python -m http.server` cannot run the scan API and
returns HTTP 501 for scan requests. Use `npm start` to enable cloud scanning.

For Vercel, configure those environment variables in the project settings.
Vercel runs the existing `api/roboflow-workflow.js` function directly.

## Apply the system revisions

See [the 37-item revision and verification report](database/REVISION_STATUS_20261117.md) for current implementation status, database changes, test results, and outstanding live checks. The November 17 pass enables monthly archiving for new policies and records automatic archives with a distinct system audit event while preserving saved administrator policies.

Run [database/APPLY_ALL_REVISIONS.sql](database/APPLY_ALL_REVISIONS.sql) in the existing Supabase project, then deploy the revised files together. Follow [database/APPLY_REVISIONS.md](database/APPLY_REVISIONS.md) for backend keys, Google callback configuration and automatic archiving/log retention. Never run the destructive base schema on an existing database.

Secure scanning requires `SUPABASE_SECRET_KEY` or the legacy `SUPABASE_SERVICE_ROLE_KEY` on the server. Use `.env.example` as the variable template and keep real keys in `.env.local` or the deployment environment. Scanned references are bound to a single-use backend extraction proof and receipts remain flagged for payment verification.

Run npm test for regression/PostgreSQL checks and npm run test:browser for headless Edge acceptance checks. npm run build:sql regenerates the migration bundle.
