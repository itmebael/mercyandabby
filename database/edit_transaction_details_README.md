Apply `edit_transaction_details.sql` in the Supabase SQL Editor after
`admin_staff_earnings.sql` and `transaction_management_enhancements.sql`.
Deploy `dashboard.html` and `supabase-api.js` together with the migration.

If existing delete/edit RPCs report permission denied, apply
`fix_transaction_rpc_permissions.sql`. It enables the anon API role used by
custom `x-gcord-session` requests; RPC session and ownership checks still apply.

The transaction edit form saves reference, recipient, claimant, phone number,
amount, receipt date/time, status, source, and notes. Admins can change all these
fields. Staff can correct their own receipt details; reference, amount, and
status still require an admin. Deleted transactions cannot be edited.

Updates and before/after audit snapshots are committed together. Existing
duplicate checks and earnings triggers still run. A reference already verified
on another transaction is classified as duplicate even if Verified was selected.
Recorded-by attribution, record timestamps, and deletion history stay automatic.

Verify in a test database: edit each field as an admin, reload and inspect the
saved values, then inspect `transaction_audit_events`. Test a repeated verified
reference, a staff edit on their own and another user's transaction, a deleted
transaction, and a monetary correction with an existing earnings entry.
