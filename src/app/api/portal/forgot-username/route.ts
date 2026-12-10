import { NextRequest, NextResponse } from 'next/server'
import { createAdminClient } from '@/lib/supabase/admin'
import { sendEmail } from '@/lib/email/resend'
import { portalUsernameReminderEmail } from '@/lib/email/portalUsernameReminderEmail'
import { getTenantName } from '@/lib/tenant'

// New self-service flow, 2026-12-10: real report -- only "forgot
// password" existed, nothing helped someone who forgot the username
// itself. There's no SMS provider anywhere in this codebase (confirmed
// by search), so this can't text a code to the phone number the way a
// villager would expect -- it can only email it, same channel
// forgot-password already uses, and that email is optional on
// portal_users. So this looks the account up by mobile (guaranteed on
// file, unlike email) and emails the username if an email is on file;
// if not, the generic response still tells them to contact their
// committee office, which already can look it up in /admin/portal-accounts.
const attempts = new Map<string, { count: number; windowStart: number }>()
const MAX_PER_WINDOW = 5
const WINDOW_MS = 10 * 60 * 1000

function getClientIp(req: NextRequest): string {
  return req.headers.get('x-forwarded-for')?.split(',')[0].trim() ?? req.headers.get('x-real-ip') ?? 'unknown'
}

function rateLimited(ip: string): boolean {
  const now = Date.now()
  const state = attempts.get(ip)
  if (!state || now - state.windowStart > WINDOW_MS) {
    attempts.set(ip, { count: 1, windowStart: now })
    return false
  }
  state.count += 1
  return state.count > MAX_PER_WINDOW
}

function normalizeMobile(raw: string): string {
  let digits = raw.replace(/[^0-9]/g, '')
  if (digits.startsWith('92') && digits.length === 12) digits = '0' + digits.slice(2)
  return digits
}

export async function POST(req: NextRequest) {
  const ip = getClientIp(req)
  if (rateLimited(ip)) {
    return NextResponse.json({ error: 'Too many attempts. Try again later.' }, { status: 429 })
  }

  let body: { mobile?: string }
  try {
    body = await req.json()
  } catch {
    return NextResponse.json({ error: 'Invalid request.' }, { status: 400 })
  }

  const mobile = normalizeMobile(body.mobile ?? '')
  if (mobile.length < 10) {
    return NextResponse.json({ error: 'Enter your mobile number.' }, { status: 400 })
  }

  const admin = createAdminClient()
  const { data: portalUser } = await admin.from('portal_users')
    .select('id, email, username, auth_user_id, tenant_id')
    .eq('mobile', mobile)
    .maybeSingle()

  // Same generic response regardless of outcome -- never reveal whether a
  // mobile number is registered, or whether it has an email on file.
  if (portalUser?.auth_user_id && portalUser.username && portalUser.email) {
    try {
      const tenantName = await getTenantName(admin, portalUser.tenant_id)
      await sendEmail({
        to: portalUser.email,
        subject: `Your ${tenantName} portal username`,
        html: portalUsernameReminderEmail(portalUser.username, tenantName),
      })
    } catch (err) {
      console.error('portal forgot-username: email send failed', err)
    }
  }

  return NextResponse.json({ success: true })
}
