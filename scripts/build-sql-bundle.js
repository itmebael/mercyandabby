const fs=require('node:fs');
const files=[
 '20261130_transaction_claim_columns.sql',
 'transaction_management_enhancements.sql','edit_transaction_details.sql',
 '20261108_transaction_safeguards.sql','20261108_registration_age.sql','20261108_registration_rejection.sql',
 '20261108_operations.sql','20261108_receipt_provenance.sql','20261108_google_auth.sql',
 '20261108_auth_security.sql','20261108_transaction_api.sql','20261108_scheduler.sql'
];
const header=`-- GCORD: all November 8 revisions for the EXISTING database.
-- Run this file once in the Supabase SQL Editor as postgres; safe to rerun.
-- No base schema, table recreation, transaction deletion or historical cleanup.
-- All changes commit together. A failure rolls back the whole bundle.
BEGIN;
DO $preflight$
BEGIN
 IF to_regclass('public.transactions') IS NULL OR to_regclass('public.users') IS NULL
 OR to_regclass('public.scan_sessions') IS NULL OR to_regclass('public.user_sessions') IS NULL THEN
  RAISE EXCEPTION 'Existing GCORD schema is required. Do not run the destructive base schema on a live database.';
 END IF;
 IF to_regprocedure('public.app_current_user_id()') IS NULL
 OR to_regprocedure('public.app_is_admin()') IS NULL
 OR to_regprocedure('public.app_verify_password(text,text)') IS NULL
 OR to_regprocedure('public.app_verified_auth_email()') IS NULL THEN
  RAISE EXCEPTION 'Apply the existing session, verified-auth and earnings migrations first; see database/APPLY_REVISIONS.md.';
 END IF;
 IF to_regprocedure('extensions.crypt(text,text)') IS NULL THEN
  RAISE EXCEPTION 'Enable pgcrypto in the extensions schema using the existing verified-auth setup before applying this bundle.';
 END IF;
END $preflight$;
`;
const output=header+files.map(file=>'\n-- Source: '+file+'\n'+fs.readFileSync('database/'+file,'utf8').replace(/^BEGIN;\s*$/gm,'').replace(/^COMMIT;\s*$/gm,'')).join('\n')+'\nCOMMIT;\n';
fs.writeFileSync('database/APPLY_ALL_REVISIONS.sql',output);
console.log('Generated database/APPLY_ALL_REVISIONS.sql from '+files.length+' migrations.');
