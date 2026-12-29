-- Dec 29 fix order, B25: "qadriverbus1 got no code (not allowlisted
-- or another username). Check the allowlist and any send rate limit,
-- and list every QA username with its alias in the report."
--
-- qadriverbus1 was confirmed live as a real portal_users row
-- (534bcd5e-581d-45ac-98f2-a94e4de9e2e0) that was simply never added
-- to qa_otp_allowlist -- /api/qa-login/request-code's own allowlist
-- check silently returns its generic "success" with no code sent for
-- any account not in this table (by design, so a missing account and
-- a non-allowlisted one look identical from the outside). Checking
-- the full allowlist per the ask surfaced 9 more QA accounts with the
-- exact same gap -- 10 total, added here, each its own
-- riz.official355+qa<role>@gmail.com alias matching the existing
-- convention. Full QA username/alias list in the morning report.
INSERT INTO qa_otp_allowlist (account_type, account_id, notify_email, note) VALUES
  ('portal_user', '534bcd5e-581d-45ac-98f2-a94e4de9e2e0', 'riz.official355+qadriverbus1@gmail.com', 'qadriverbus1 (added, B25)'),
  ('portal_user', 'c31c5dba-7d94-402d-a625-8359e51664d8', 'riz.official355+qadriverbus2@gmail.com', 'qadriverbus2 (added, B25)'),
  ('portal_user', 'b2aa36d6-1a97-455f-9125-4b1162b13cd3', 'riz.official355+qadriverfour@gmail.com', 'qadriverfour (added, B25)'),
  ('portal_user', '023e3a21-6487-4f75-8ad9-12a7ff66a041', 'riz.official355+qadriverlahoreone@gmail.com', 'qadriverlahoreone (added, B25)'),
  ('portal_user', 'f27edbe4-4bee-4109-abe7-dc6ad7e17325', 'riz.official355+qadriverrawalpindione@gmail.com', 'qadriverrawalpindione (added, B25)'),
  ('portal_user', '23cc6ece-03fc-4fc8-84d7-49326c458726', 'riz.official355+qadriverrawalpinditwo@gmail.com', 'qadriverrawalpinditwo (added, B25)'),
  ('portal_user', '0248325c-d043-4414-8545-230da33d4aa2', 'riz.official355+qafleetownertwo@gmail.com', 'qafleetownertwo (added, B25)'),
  ('portal_user', 'c21d61ef-74c5-4664-a73b-6c577437e78e', 'riz.official355+qamultanterminal@gmail.com', 'qamultanterminal (added, B25)'),
  ('portal_user', '190f8564-33b5-448a-954b-68d3b6aaf014', 'riz.official355+qastaffkarachi@gmail.com', 'qastaffkarachi (added, B25)'),
  ('admin_user', 'db9188d8-d643-4cf0-8847-4d96aeab026c', 'riz.official355+qaadmin3@gmail.com', 'qa-admin-village2-plain (added, B25)')
ON CONFLICT (account_type, account_id) DO NOTHING;

-- Read-only check, once applied: every qa* portal_user/admin_user
-- should now have a qa_otp_allowlist row.
-- select pu.username, al.notify_email from portal_users pu
--   left join qa_otp_allowlist al on al.account_type='portal_user' and al.account_id = pu.id
--   where pu.username ilike 'qa%' and al.id is null;
