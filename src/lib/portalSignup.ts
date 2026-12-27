import type { SupabaseClient } from '@supabase/supabase-js'
import { passwordMeetsPolicy } from '@/lib/passwordPolicy'
import { DEFAULT_TENANT_ID } from '@/lib/tenant'

export interface SignupBody {
  full_name?: string; name_ur?: string; father_husband_name?: string
  mobile?: string; whatsapp_number?: string; password?: string
  donor_type?: string; country?: string; sector?: string
  username?: string; email?: string
}

export interface NormalizedSignup {
  fullName: string; nameUr: string | null; fatherName: string
  mobile: string; whatsapp: string; password: string
  donorType: 'villager' | 'overseas'; country: string | null; sector: string | null
  username: string; userEmail: string
}

export function syntheticEmail(mobile: string) {
  return `${mobile.replace(/[^0-9]/g, '')}@portal.dhabpari.local`
}

// Field-format validation only — no DB round trip. Shared between request-
// code (fail fast before sending an email nobody can act on) and confirm-
// code (the form is resent in full there, since nothing about it is
// persisted server-side while waiting on the code — see migration 516's
// comment on why).
export function validateSignupFields(body: SignupBody): { error: string } | { ok: true; data: NormalizedSignup } {
  const fullName = body.full_name?.trim()
  const mobile = body.mobile?.trim()
  const password = body.password
  const whatsapp = body.whatsapp_number?.trim()
  const fatherName = body.father_husband_name?.trim()
  const nameUr = body.name_ur?.trim() || null
  const donorType = body.donor_type === 'overseas' ? 'overseas' : 'villager'
  const country = donorType === 'overseas' ? (body.country?.trim() || null) : null
  const sector = body.sector?.trim() || null
  const username = body.username?.trim()
  const userEmail = body.email?.trim().toLowerCase() || null

  if (!userEmail || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(userEmail)) {
    return { error: 'براہ کرم ایک درست ای میل ایڈریس درج کریں۔ A valid email address is required.' }
  }
  if (!fullName || !mobile || !password || !whatsapp || !fatherName || !username) {
    return { error: "Name, father's/husband's name, mobile, WhatsApp number, username, and password are required." }
  }
  if (!/^[a-zA-Z0-9_]{6,30}$/.test(username)) {
    return { error: 'Username must be 6-30 characters: letters, numbers, and underscores only.' }
  }
  // S13, Dec 27 security review: mobile/whatsapp get interpolated as raw
  // text into a PostgREST .or() filter string in createSignupAccount
  // (matching against consumers) -- a value containing that syntax's own
  // metacharacters (',', '.', '(', ')') could break out of the intended
  // filter. Restricting to digits (plus an optional leading +) here closes
  // that off at the source rather than trying to escape it later.
  if (!/^\+?[0-9]{7,15}$/.test(mobile) || !/^\+?[0-9]{7,15}$/.test(whatsapp)) {
    return { error: 'Enter mobile and WhatsApp numbers using digits only (7-15 digits, optional leading +).' }
  }
  if (donorType === 'overseas' && !country) {
    return { error: 'Please enter your country.' }
  }
  if (!passwordMeetsPolicy(password)) {
    return { error: 'Password does not meet the requirements (12+ characters, uppercase, lowercase, a number, and a special character).' }
  }
  if (fullName.length > 200 || mobile.length > 30) {
    return { error: 'Invalid input.' }
  }

  return { ok: true, data: { fullName, nameUr, fatherName, mobile, whatsapp, password, donorType, country, sector, username, userEmail } }
}

// eslint-disable-next-line @typescript-eslint/no-explicit-any
type AdminClient = SupabaseClient<any, any, any>

export interface DuplicateCandidate { id: string; full_name: string; mobile: string; whatsapp_number: string | null; father_husband_name: string | null; auth_user_id: string | null }

// The cookie (set by src/proxy.ts from the Host header) is authoritative
// whenever it exists — nobody signing up through a real village
// subdomain can override their tenant via a crafted request body. The
// client-supplied id is only ever consulted when there's no subdomain
// context at all (the primary domain's own dropdown fallback), and even
// then only if it names a real, active tenant.
export async function resolveSignupTenantId(admin: AdminClient, cookieTenantId: string | null, clientSuppliedTenantId: string | null | undefined): Promise<string> {
  if (cookieTenantId) return cookieTenantId
  if (clientSuppliedTenantId) {
    const { data } = await admin.from('tenants').select('id').eq('id', clientSuppliedTenantId).eq('is_active', true).maybeSingle()
    if (data) return clientSuppliedTenantId
  }
  return DEFAULT_TENANT_ID
}

// DB-backed checks — username uniqueness and the same duplicate/claiming
// logic the original single-step signup route always had (see its own
// long-standing comment on why an exact-mobile match on an unclaimed
// placeholder row claims it instead of blocking). Re-run at confirm time
// too, not just request time — state can change in the few minutes
// someone takes to read an email and type a code back in.
export async function checkSignupDuplicates(admin: AdminClient, data: NormalizedSignup, tenantId: string): Promise<{ error: string; status: number } | { ok: true; claiming: DuplicateCandidate | null }> {
  // Real ask, 2026-10-09: one portal identity should never span multiple
  // villages. Scoped to OTHER tenants only (neq, not a plain match) --
  // within the signing-up tenant itself, an unclaimed placeholder row with
  // this same mobile is meant to be claimed, not blocked, and that's
  // already handled correctly by the claiming logic below; this only adds
  // the cross-tenant case, which nothing checked before. A matching mobile
  // in another tenant is already blocked at the DB level too
  // (portal_users_mobile_key is a plain, un-re-keyed global unique index --
  // it was never part of migration 590's tenant_id re-keying sweep, since
  // that slice only touched notification_preferences/fcm_device_tokens/
  // portal_signup_verifications/push_subscriptions), but that surfaces as a
  // raw constraint-violation message; checking proactively here, in the
  // same style as the checks below, catches it with a clear, actionable
  // message instead.
  const { data: emailTakenElsewhere } = await admin.from('portal_users').select('id').neq('tenant_id', tenantId).ilike('email', data.userEmail).maybeSingle()
  if (emailTakenElsewhere) {
    return { error: 'An account with this email already exists in another village. Please log in there instead, or use a different email.', status: 409 }
  }
  const { data: mobileTakenElsewhere } = await admin.from('portal_users').select('id').neq('tenant_id', tenantId).eq('mobile', data.mobile).maybeSingle()
  if (mobileTakenElsewhere) {
    return { error: 'An account with this mobile number already exists in another village. Please log in there instead.', status: 409 }
  }

  const { data: usernameTaken } = await admin.from('portal_users').select('id').eq('tenant_id', tenantId).ilike('username', data.username).maybeSingle()
  if (usernameTaken) {
    return { error: 'That username is already taken.', status: 409 }
  }

  // Scoped to the signing-up tenant — the "claiming" match below links a
  // new login to an existing unclaimed placeholder row (e.g. a water
  // consumer's phone pre-registered before they ever signed up), and that
  // placeholder can only ever belong to the same village.
  const { data: candidates } = await admin.from('portal_users').select('id, full_name, mobile, whatsapp_number, father_husband_name, auth_user_id').eq('tenant_id', tenantId)
  const norm = (s: string | null | undefined) => (s ?? '').trim().toLowerCase()
  const dup = ((candidates ?? []) as DuplicateCandidate[]).find((c) =>
    norm(c.mobile) === norm(data.mobile) ||
    norm(c.whatsapp_number) === norm(data.whatsapp) ||
    (norm(c.full_name) === norm(data.fullName) && norm(c.father_husband_name) === norm(data.fatherName))
  )
  const claiming = dup && dup.auth_user_id === null && norm(dup.mobile) === norm(data.mobile) ? dup : null
  if (dup && !claiming) {
    return { error: 'An account with this mobile/WhatsApp number or name already exists. Try logging in instead.', status: 409 }
  }
  return { ok: true, claiming }
}

// The actual account creation — moved out of the original single-step
// route unchanged, just parameterized. Only ever called after a code has
// been verified (see /api/portal/signup/confirm-code).
export async function createSignupAccount(admin: AdminClient, data: NormalizedSignup, claiming: DuplicateCandidate | null, tenantId: string) {
  const email = syntheticEmail(claiming ? claiming.mobile : data.mobile)
  const { data: authUser, error: authErr } = await admin.auth.admin.createUser({
    email, password: data.password, email_confirm: true,
  })
  if (authErr || !authUser.user) {
    return { error: authErr?.message ?? 'Could not create account.', status: 400 } as const
  }

  // Scoped to the signing-up tenant — this is a service-role call with no
  // auth.uid(), so without an explicit tenant_id both of these would only
  // ever match dhab-pari's own records regardless of which village the
  // signup is actually for (see migration 626).
  const { data: matchedConsumer } = await admin.from('consumers')
    .select('consumer_id')
    .eq('tenant_id', tenantId)
    .or(`mobile.eq.${data.mobile},whatsapp_number.eq.${data.mobile},mobile.eq.${data.whatsapp},whatsapp_number.eq.${data.whatsapp}`)
    .limit(1)
    .maybeSingle()

  let matchedDonorAccountId: string | null = null
  for (const candidate of [data.mobile, data.whatsapp]) {
    const { data: match } = await admin.rpc('match_donor_account_by_phone', { p_phone: candidate, p_tenant_id: tenantId })
      .maybeSingle<{ account_id: string; already_claimed: boolean }>()
    if (match?.account_id && !match.already_claimed) { matchedDonorAccountId = match.account_id; break }
  }

  const { error: writeErr } = claiming
    ? await admin.from('portal_users').update({
        auth_user_id: authUser.user.id, username: data.username, email: data.userEmail, name_ur: data.nameUr,
        whatsapp_number: data.whatsapp, donor_type: data.donorType, country: data.country, sector: data.sector,
        consumer_id: matchedConsumer?.consumer_id ?? null,
        donor_account_id: matchedDonorAccountId,
        email_verified_at: new Date().toISOString(),
      }).eq('id', claiming.id)
    : await admin.from('portal_users').insert({
        auth_user_id: authUser.user.id, full_name: data.fullName, name_ur: data.nameUr,
        mobile: data.mobile, whatsapp_number: data.whatsapp, father_husband_name: data.fatherName,
        donor_type: data.donorType, country: data.country, sector: data.sector, username: data.username, email: data.userEmail,
        consumer_id: matchedConsumer?.consumer_id ?? null,
        donor_account_id: matchedDonorAccountId,
        email_verified_at: new Date().toISOString(),
        tenant_id: tenantId,
      })

  if (writeErr) {
    await admin.auth.admin.deleteUser(authUser.user.id)
    return { error: writeErr.message, status: 400 } as const
  }

  return { ok: true, email, password: data.password } as const
}
