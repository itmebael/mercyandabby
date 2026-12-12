# Revision status ? November 8, 2026

Historical report: see [REVISION_STATUS_20261117.md](REVISION_STATUS_20261117.md) for current verification and remaining live checks. New policies now enable monthly archiving; existing administrator settings are preserved.

The revisions are implemented in the existing project. The live database has not been modified.

Apply [APPLY_ALL_REVISIONS.sql](APPLY_ALL_REVISIONS.sql) using [APPLY_REVISIONS.md](APPLY_REVISIONS.md), then deploy the updated files and configure the server environment variables. The bundle is additive and transactional; it excludes the destructive base schema. Automated replay tests preserve transaction fields and outcomes.

## Implemented

- Receipt image format/signature/size validation, recognizable GCash content checks, rejection of unreadable/missing essential extraction fields, and clear errors. A validated application session is required before cloud OCR. Scans use a user-bound, single-use backend proof for the extracted reference/date/amount. OCR cannot establish payment authenticity: scanned/uploaded receipts retain a separate verification flag, with no client privilege to clear it.
- Read-only scanned references and immutable saved references/dates/months, enforced in SQL. Manual entry keeps its existing recipient-column mapping and also records distinct sender information. All saved transaction writes use authorized backend RPCs.
- Required inline field errors, first-invalid focus, required select handling, future transaction date rejection, and corrected manual Sender wording. Transaction form buttons use Save and Cancel.
- Sender, recipient and claimant correction with one shared edit budget. Claim-date corrections also consume that budget. Editor, timestamp and old/new data are recorded by the backend; direct REST updates cannot bypass restrictions.
- Date Claimed uses the existing claimed_at field, appears in transaction tables/details and report exports, and stays blank when absent. Authorized users can record a valid claim date. Archived records remain available in reporting.
- Archive actions, confirmation and reason, preserved history, administrator archive views, configurable monthly automatic archiving, and a daily Supabase Cron job. Existing soft archive columns are reused.
- Ten-row transaction, log, account, duplicate, report and earnings pagination. Transaction search/staff/date/month filters reset and constrain pagination. Log date/action/user filters and archived-log inclusion work with pagination.
- Reports navigation replaces Analytics naming. Notifications, bells and notification feeds are removed; old notification bookmarks redirect to records. User management remains consolidated in the existing management page.
- Administrator dashboard cards, staff totals/breakdowns, and cash-out records by staff from actual queries. Redundant top-user ranking and analytics trend widgets were removed from the administrator dashboard.
- Report staff selection, All Staff, date ranges, archived records and accurate totals. Invalid date ranges show inline errors and prevent generation.
- Trusted transaction/user/session/receipt/claim/rejection/maintenance logs. New and historical action names are normalized, retaining original historical names in metadata. Configurable monthly/yearly operational-log retention can archive/delete eligible logs; protected accountability logs and transactions are excluded.
- Google PKCE callbacks, approval/role restrictions, existing-profile lookup and new-Google-account registration through the approved age-18 workflow. Rejected users see their reason after proving their identity. Google is enabled in the project's public provider settings; interactive Google login still needs a deployed callback test.
- Required rejection reasons with database actor/time and audit records. Age 18+ validation in frontend/backend. Password length/confirmation checks in frontend/backend, bcrypt password changes, visible password toggles and consistent field layout.
- Responsive forms, location pickers, navigation, tables/cards and dialogs, preserving the existing visual theme.

## Verification

The regression suite passes, including receipt/parser/lifecycle, manual entry, edit restrictions, report boundaries, session persistence, duplicate recording, inline validation and Google callback tests. Isolated PostgreSQL/pgcrypto tests execute the real migrations and test row preservation, one-edit protection, claim dates, roles, archiving, protected retention, rejection reasons, age-18 registration, password changes/confirmation, standard login/logout, receipt proof tampering/reuse, atomic transaction/duplicate creation and bundle reapplication. Cron is excluded from the isolated engine and must be checked in Supabase.

Headless Edge tests cover administrator editing/archiving/filtering/pagination, policy settings, log pagination, password toggles, staff manual entry, inline errors, future dates, role restrictions, and layouts at 1440, 768, 440 (iPhone 16 Pro Max), 390 and 320 CSS pixels. Browser HTTP fixtures are synthetic; no live records are written. Registration picker screenshots are in ignored test-results/.

## Deployment checks

Run the SQL bundle, deploy frontend/backend together, configure ROBOFLOW_API_KEY and SUPABASE_SERVICE_ROLE_KEY server-side, allow the login callback URLs, select retention/archive policy, and check cron.job. Real camera capture, genuine/unreadable receipt samples, a real Google account callback, production RLS and scheduled execution require live verification. A GCash payment reconciliation API is not configured; the system flags image-based receipts for authorized verification rather than claiming their authenticity.
