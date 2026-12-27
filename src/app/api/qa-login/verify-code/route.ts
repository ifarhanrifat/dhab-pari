import { NextRequest, NextResponse } from 'next/server'
import { createHash } from 'crypto'
import { createAdminClient } from '@/lib/supabase/admin'
import { createClient } from '@/lib/supabase/server'

const MAX_ATTEMPTS = 5

function hashCode(code: string) {
  return createHash('sha256').update(code).digest('hex')
}

const INVALID = { error: 'That code is wrong or has expired. Request a new one.' }

// Mints a real session the same way /api/portal/sso-redeem already
// does for GupShup's handoff (migration 1121): generateLink for the
// account's real Supabase Auth identity email (the synthetic one, for
// a portal account), then verifyOtp on a cookie-bound server client.
// No password is ever read, set, or even touched.
export async function POST(req: NextRequest) {
  let body: { account_type?: string; identifier?: string; code?: string }
  try {
    body = await req.json()
  } catch {
    return NextResponse.json({ error: 'Invalid request.' }, { status: 400 })
  }

  const accountType = body.account_type
  const identifier = body.identifier?.trim()
  const code = body.code?.trim()
  if ((accountType !== 'portal_user' && accountType !== 'admin_user') || !identifier || !code) {
    return NextResponse.json({ error: 'Invalid request.' }, { status: 400 })
  }

  const admin = createAdminClient()

  const accountRow = accountType === 'portal_user'
    ? (await admin.from('portal_users').select('id, auth_user_id, is_active').ilike('username', identifier).maybeSingle()).data
    : (await admin.from('admin_users').select('id, auth_user_id, is_active').ilike('email', identifier).maybeSingle()).data

  if (!accountRow || !accountRow.auth_user_id || !accountRow.is_active) {
    return NextResponse.json(INVALID, { status: 400 })
  }

  const { data: allowed } = await admin.from('qa_otp_allowlist')
    .select('id').eq('account_type', accountType).eq('account_id', accountRow.id).maybeSingle()
  if (!allowed) return NextResponse.json(INVALID, { status: 400 })

  const { data: codeRow } = await admin.from('qa_login_codes')
    .select('id, code_hash, attempts, expires_at, used_at')
    .eq('account_type', accountType).eq('account_id', accountRow.id)
    .is('used_at', null).order('created_at', { ascending: false }).limit(1).maybeSingle()

  if (!codeRow || codeRow.attempts >= MAX_ATTEMPTS || new Date(codeRow.expires_at).getTime() < Date.now()) {
    return NextResponse.json(INVALID, { status: 400 })
  }

  if (codeRow.code_hash !== hashCode(code)) {
    await admin.from('qa_login_codes').update({ attempts: codeRow.attempts + 1 }).eq('id', codeRow.id)
    return NextResponse.json(INVALID, { status: 400 })
  }

  // One-time use, same as every other code-based flow in this app.
  await admin.from('qa_login_codes').update({ used_at: new Date().toISOString() }).eq('id', codeRow.id)

  const { data: authUser } = await admin.auth.admin.getUserById(accountRow.auth_user_id)
  if (!authUser?.user?.email) {
    return NextResponse.json({ error: 'Could not sign in.' }, { status: 500 })
  }

  const { data: linkData, error: linkError } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
  if (linkError || !linkData?.properties?.hashed_token) {
    return NextResponse.json({ error: 'Could not sign in.' }, { status: 500 })
  }

  const supabase = await createClient()
  const { error: verifyError } = await supabase.auth.verifyOtp({ token_hash: linkData.properties.hashed_token, type: 'magiclink' })
  if (verifyError) {
    return NextResponse.json({ error: 'Could not sign in.' }, { status: 500 })
  }

  return NextResponse.json({ success: true })
}
