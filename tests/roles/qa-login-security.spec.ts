import { test, expect } from '@playwright/test'

// Approved 2026-12-27: the QA-only emailed-code login (/api/qa-login/*)
// is allowlisted server-side -- an account not in qa_otp_allowlist must
// never be able to sign in through it, no matter what. qastaffrawalpindi
// is a real, long-standing QA account used throughout the rest of this
// suite, but was never added to the OTP allowlist -- exactly the
// "someone real, but not QA-login-enabled" case this guards.
test('qa-login: non-allowlisted account can never get a working code', async ({ request }) => {
  const reqRes = await request.post('/api/qa-login/request-code', {
    data: { account_type: 'portal_user', identifier: 'qastaffrawalpindi' },
  })
  // Same generic success whether or not the account exists/is allowlisted
  // -- never reveals which.
  expect(reqRes.status()).toBe(200)
  expect((await reqRes.json()).success).toBe(true)

  const verifyRes = await request.post('/api/qa-login/verify-code', {
    data: { account_type: 'portal_user', identifier: 'qastaffrawalpindi', code: '000000' },
  })
  expect(verifyRes.status()).toBe(400)
  expect((await verifyRes.json()).error).toBeTruthy()
})
