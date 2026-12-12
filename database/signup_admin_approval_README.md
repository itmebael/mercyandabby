Apply signup_admin_approval.sql in Supabase SQL Editor after signup_demographics.sql, then deploy login.html and admin-management.html together.

Email verification creates a pending staff account. The signup success popup asks the user to wait for admin approval. Existing login checks block pending and rejected accounts. In User Management, click Review and choose Approve or Reject. Approved accounts must also be active to sign in. Existing accounts are unchanged; admin-created accounts retain their current behavior.

Signup treats N/A (any letter case, with surrounding spaces allowed) as blank in names and the optional street field. Middle name and extension are optional; first and last names remain required. Re-run signup_admin_approval.sql to apply this change to an existing database.
The approval script also reinstalls the password login approval check so pending or rejected accounts cannot receive a login session.
Google and password sign-in both require an active, admin-approved account. Pending staff do not receive an application session. Database identity and role checks also require approval. For existing installations, run account_na_normalization.sql to apply both N/A normalization and approval checks, then deploy verified-auth.js and supabase-api.js. Existing accounts created by admins remain approved.
