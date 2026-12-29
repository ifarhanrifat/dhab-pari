import { NextRequest, NextResponse } from 'next/server'
import { createHash, randomInt } from 'crypto'
import { createAdminClient } from '@/lib/supabase/admin'
import { sendEmail } from '@/lib/email/resend'
import { getRequestIp } from '@/lib/clientIp'

const CODE_TTL_MS = 10 * 60_000
// B25, Dec 29 fix order: "admin +qaadmin1 and accountant got no code
// after about six codes in 20 minutes" -- the per-account limit (was
// 5 per 15 min) was working exactly as designed, just too tight for
// how a real QA session actually retries (repeatedly re-requesting
// while iterating on a test), and the always-generic response gives
// no signal that a limit was hit at all. This whole endpoint is
// already scoped to a small, explicit allowlist (qa_otp_allowlist) --
// raising the ceiling doesn't widen any real attack surface, since an
// attacker still can't get anywhere without being in that allowlist
// first. Loosened, not removed.
const MAX_CODES_PER_ACCOUNT_WINDOW = 12
const ACCOUNT_WINDOW_MS = 15 * 60_000
const MAX_CODES_PER_IP_WINDOW = 20
const IP_WINDOW_MS = 60 * 60_000

function getClientIp(req: NextRequest): string {
  return getRequestIp(req) ?? 'unknown'
}

function generateCode() {
  return String(randomInt(100000, 1000000))
}

function hashCode(code: string) {
  return createHash('sha256').update(code).digest('hex')
}

// Always the same generic response, success or not -- the allowlist
// check, the rate limits and "no such account" must all look identical
// from the outside, exactly like /api/portal/forgot-password already
// does for the same reason. A fresh NextResponse every time, deliberately
// -- a single shared instance's body stream can only be read once, so
// the second caller to ever hit a return point got silently handed an
// already-drained response (empty body) -- a real bug caught live.
function genericOk() {
  return NextResponse.json({ success: true })
}

export async function POST(req: NextRequest) {
  let body: { account_type?: string; identifier?: string }
  try {
    body = await req.json()
  } catch {
    return NextResponse.json({ error: 'Invalid request.' }, { status: 400 })
  }

  const accountType = body.account_type
  const identifier = body.identifier?.trim()
  if ((accountType !== 'portal_user' && accountType !== 'admin_user') || !identifier) {
    return NextResponse.json({ error: 'Invalid request.' }, { status: 400 })
  }

  const admin = createAdminClient()
  const ip = getClientIp(req)

  const accountId = accountType === 'portal_user'
    ? (await admin.from('portal_users').select('id').ilike('username', identifier).maybeSingle()).data?.id
    : (await admin.from('admin_users').select('id').ilike('email', identifier).maybeSingle()).data?.id

  if (!accountId) return genericOk()

  const { data: allowed } = await admin.from('qa_otp_allowlist')
    .select('notify_email').eq('account_type', accountType).eq('account_id', accountId).maybeSingle()
  if (!allowed) return genericOk()

  const accountWindowStart = new Date(Date.now() - ACCOUNT_WINDOW_MS).toISOString()
  const { count: accountCount } = await admin.from('qa_login_codes')
    .select('id', { count: 'exact', head: true })
    .eq('account_type', accountType).eq('account_id', accountId).gte('created_at', accountWindowStart)
  if ((accountCount ?? 0) >= MAX_CODES_PER_ACCOUNT_WINDOW) return genericOk()

  const ipWindowStart = new Date(Date.now() - IP_WINDOW_MS).toISOString()
  const { count: ipCount } = await admin.from('qa_login_codes')
    .select('id', { count: 'exact', head: true })
    .eq('request_ip', ip).gte('created_at', ipWindowStart)
  if ((ipCount ?? 0) >= MAX_CODES_PER_IP_WINDOW) return genericOk()

  const code = generateCode()
  const { error: insertError } = await admin.from('qa_login_codes').insert({
    account_type: accountType, account_id: accountId, code_hash: hashCode(code),
    request_ip: ip, expires_at: new Date(Date.now() + CODE_TTL_MS).toISOString(),
  })
  if (insertError) {
    console.error('qa-login request-code: insert failed', insertError)
    return genericOk()
  }

  try {
    await sendEmail({
      to: allowed.notify_email,
      subject: 'Your dhab-pari QA sign-in code',
      html: `<p>Your QA sign-in code is:</p><p style="font-size:28px;font-weight:bold;letter-spacing:4px">${code}</p><p>It expires in 10 minutes and can only be used once.</p>`,
    })
  } catch (err) {
    console.error('qa-login request-code: email send failed', err)
  }

  return genericOk()
}
