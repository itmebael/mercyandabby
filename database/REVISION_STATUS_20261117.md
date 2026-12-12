# Panel revision verification — November 17, 2026

The existing implementation was reviewed and retained. This pass enables monthly archiving for newly created policies, preserves existing administrator settings, distinguishes automatic archive audit events and their system actor, adds maintenance regression checks, and corrects the browser suite's wait for a staff dropdown option. The SQL bundle was regenerated. No live database records were changed.

Status below describes local implementation and verification, not production acceptance. `Local pass` means the relevant automated checks passed. `Live check pending` means implementation exists but external integration or production execution remains unverified. Tests use synthetic data and isolated PostgreSQL; they cannot establish that an image represents a genuine payment.

| # | Panel requirement | Status | Implementation files | Database changes | Verification / remaining issues |
|---|---|---|---|---|---|
| 1 | Validate GCash receipt images | Live check pending | `api/roboflow-workflow.js`, `scan.html` | `20261108_receipt_provenance.sql`: single-use extraction proofs | Scan flow, fallback, validation and safeguards tests pass; genuine receipt, camera and deployed OCR tests remain. |
| 2 | Date Claimed | Local pass | `dashboard.html`, `transactions.js`, `supabase-api.js` | Existing `claimed_at`; validated claim RPC | Claim recording and future-date checks pass in database suite. |
| 3 | Protect scanned references | Local pass | `scan.html`, `supabase-api.js` | Receipt proofs and immutable reference trigger | Tampering and proof reuse rejected. |
| 4 | Inline required-field validation | Local pass | `form-validation.js`, `scan.html`, `entry-validation.js` | Transaction RPC validation | Scan/entry tests pass; browser workflow checks required fields. |
| 5 | Consistent transaction statuses | Local pass | `transactions.js`, `dashboard.html`, `supabase-api.js` | Existing transaction status enum retained | Edit and duplicate regression checks pass. |
| 6 | Monthly/manual archives and archive view | Live check pending | `dashboard.html`, `operational-settings.js` | `20261108_operations.sql`, `20261108_scheduler.sql` | Manual and maintenance tests pass, including repeat execution and policy preservation; production Cron pending. |
| 7 | Archive replaces Delete | Local pass | `dashboard.html`, `transactions.js` | Soft archive RPC; DELETE revoked | Browser confirmation and preserved-row checks pass. Internal legacy function/class names remain compatible. |
| 8 | Recipient/sender/claimant editing | Local pass | `dashboard.html`, `supabase-api.js` | Sender columns and party-edit RPC | Browser edit and SQL validation pass. |
| 9 | One permitted manual edit | Local pass | `dashboard.html`, `transactions.js` | `edit_count`, editor/time and guard trigger | Database rejects subsequent edits; browser disables Edit. |
| 10 | Manual Sender label and mapping | Local pass | `scan.html`, `supabase-api.js` | Separate sender storage, existing recipient mapping retained | Manual entry tests pass. |
| 11 | Save/Cancel controls | Local pass | `scan.html`, `dashboard.html` | None | Existing form workflow checks pass. |
| 12 | Reject future transaction dates | Local pass | `form-validation.js`, `scan.html` | Transaction date trigger/RPC checks | Frontend and database negative cases pass. |
| 13 | Read-only saved reference/date/month | Local pass | `dashboard.html` | Immutable reference/date trigger; month derived from date | Browser readonly assertions and database tampering checks pass. |
| 14 | Transaction date/month filters | Local pass | `dashboard.html`, `transactions.js` | Existing date columns queried | Browser combined filters/reset/pagination pass. |
| 15 | View complete details and processor | Local pass | `dashboard.html`, `transactions.js`, `supabase-api.js` | Existing processor attribution | Transaction rendering/claim detail tests pass. |
| 16 | Consistent cards | Local pass | `responsive.css`, `admin-dashboard.html`, `staff-dashboard.css` | None | Browser layout checks; visual review on actual devices remains useful. |
| 17 | Reports replaces Analytics navigation | Local pass | `sidebar.js`, `admin-sidebar.js`, `admin-dashboard.html` | None | Navigation and report regression checks pass. |
| 18 | Actual dashboard statistics | Local pass | `supabase-api.js`, `admin-dashboard.html` | Existing transaction queries/views | Complete-record aggregation and timezone tests pass. |
| 19 | Consolidated management | Local pass | `admin-management.html`, `admin-sidebar.js` | Existing users retained | Browser management navigation/layout pass. |
| 20 | iPhone/mobile layout and address fields | Local pass | `responsive.css`, `location-dropdown.css`, `login.html` | None | Browser overflow checks at 1440, 768, 440, 390 and 320 CSS px; real iPhone Safari pending. |
| 21 | Ten records per page | Local pass | `record-pagination.js`, `dashboard.html`, `staff-reports.js` | Complete-record retrieval retained | Browser transaction/report/log pagination and filters pass. |
| 22 | Remove redundant notifications | Local pass | `admin-topbar.js`, `staff-account-menu.js`, `notification.html` | Historical notifications preserved | Notifications removed from navigation; legacy bookmark redirects retained. |
| 23 | Staff transaction totals | Local pass | `operational-settings.js`, `supabase-api.js` | Counts derived from actual transaction queries | Aggregation regression checks and dashboard browser load pass. |
| 24 | Staff cash-out records | Local pass | `operational-settings.js` | Existing verified cash-out records/processor IDs | Dashboard renders real-query records with staff filtering and shared pagination. |
| 25 | Staff report filter and total | Local pass | `admin-reports.html`, `supabase-api.js` | Authorized report filtering | Report isolation/filter tests and browser staff options pass. |
| 26 | Activity audit trail | Local pass | `api/roboflow-workflow.js`, `supabase-api.js`, `system-logs.html` | Transaction, session, user and receipt audit functions/triggers | SQL login, edits, archives, rejection and receipt proof checks pass. |
| 27 | Professional log names | Local pass | `system-logs.html` | Normalization; distinct `TRANSACTION_AUTOMATICALLY_ARCHIVED` events | Automatic archive test checks event, null user ID and Scheduled maintenance actor. |
| 28 | Automatic retained-log cleanup | Live check pending | `operational-settings.js` | Operational retention policy and maintenance/Cron | Isolated retention preserves protected audits; production schedule and approved retention policy pending. |
| 29 | Ten logs per page | Local pass | `system-logs.html` | Existing log query | Browser next-page assertions pass. |
| 30 | Minimum eight-character passwords | Local pass | `verified-auth.js`, `form-validation.js`, `login.html` | Auth/signup/password RPC validation | Auth, system update and database password tests pass. |
| 31 | Google sign-in with approval checks | Live check pending | `verified-auth.js`, `login.html` | `20261108_google_auth.sql`, `20261108_auth_security.sql` | PKCE callback/role/approval simulation passes; real Google account and callback settings pending. |
| 32 | Focus first missing required field | Local pass | `form-validation.js`, `entry-validation.js` | Required backend fields validated | Entry tests and browser focus assertions pass. |
| 33 | Required registration rejection reason | Local pass | `admin-management.html`, `login.html` | Rejection reason, actor/time and audit trigger | Database rejects absent reason and records rejection actor/log. |
| 34 | Registration age requirement | Local pass | `verified-auth.js`, `login.html` | `20261108_registration_age.sql`: age 18 boundary | Underage rejection and exact age-18 acceptance pass. |
| 35 | Independent password visibility | Local pass | `form-validation.js`, `admin-settings.html`, `profile.html` | None | Browser independently toggles password and confirmation. |
| 36 | Confirmation below password | Local pass | `login.html`, `admin-settings.html`, `profile.html` | None | Existing form structure retained; browser password workflow passes. |
| 37 | Report date-range validation | Local pass | `admin-reports.html`, `staff-reports.js`, `supabase-api.js` | Server-side report boundary checks | Date-filter regressions and browser invalid-range blocking pass. |

## Deployment requirements

Verification executed in this pass: the complete 15-script `npm test` chain passed, including the isolated PostgreSQL safeguards suite. `node tests/browser-workflows.test.js` passed in headless Edge after fixing the hidden-option wait. Database checks now explicitly verify enabled new archive policies, prior-month archiving, distinct system audit attribution, repeated maintenance, and preservation of administrator policy on bundle reapplication.

Apply `APPLY_ALL_REVISIONS.sql` to the existing Supabase database following `APPLY_REVISIONS.md`, then deploy frontend and API together. Do not run the destructive base schema. Configure server-only OCR and Supabase credentials, Google callback URLs, and review the retention policy. Check the Cron job and production role restrictions. Existing explicit archive settings survive reapplication; new policies enable monthly archiving.

Real OCR, Google, scheduled execution and iPhone Safari acceptance remain open. The system must not be described as verified for production until those checks pass.
