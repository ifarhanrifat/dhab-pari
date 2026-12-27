-- Dec 27 fix order, L15: qatestrider2 never received a QA sign-in
-- code. Confirmed live: it simply had no row in qa_otp_allowlist at
-- all (every other QA account does) -- /api/qa-login/request-code
-- silently no-ops for any account not on this allowlist, by design
-- (same response whether the account doesn't exist, isn't allowlisted,
-- or is rate-limited), so there was never an error to see. Add the
-- missing row with the same email-alias convention as qatestrider's.
insert into qa_otp_allowlist (account_type, account_id, notify_email, note)
values ('portal_user', 'ee7e9ee7-70dc-478c-b221-73b3e76fa7c1', 'riz.official355+qarider2@gmail.com', 'qatestrider2 (existing)')
on conflict do nothing;
