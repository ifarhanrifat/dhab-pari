import { NextRequest, NextResponse } from 'next/server'
import { createAdminClient } from '@/lib/supabase/admin'
import { createClient } from '@/lib/supabase/server'
import { getPublicSiteContext } from '@/lib/publicSite'
import { getCookieTenantId } from '@/lib/tenant'

// Mirrors src/app/api/admin/login/route.ts's rate-limit shape exactly, but
// for portal_users — entirely separate in-memory limiter/table, no shared
// state with staff login. Portal users log in with a username (never a
// phone number, per direction — usernames are also the public identity for
// future chat/voting), which resolves server-side to the underlying
// synthetic-email identity via a service-role lookup (usernames aren't
// derivable client-side the way the old mobile-based synthetic email was).
const attempts = new Map<string, { count: number; lockedUntil: number; lastAttempt: number }>()

const MAX_ATTEMPTS = 5
const LOCKOUT_MS = 15 * 60 * 1000
const WINDOW_MS = 10 * 60 * 1000

function getClientIp(req: NextRequest): string {
  return req.headers.get('x-forwarded-for')?.split(',')[0].trim() ?? req.headers.get('x-real-ip') ?? 'unknown'
}

function getRateLimitState(ip: string) {
  const now = Date.now()
  const state = attempts.get(ip)
  if (!state) return { blocked: false, remaining: MAX_ATTEMPTS, retryAfter: 0 }
  if (state.lockedUntil === 0 && now - state.lastAttempt > WINDOW_MS) {
    attempts.delete(ip)
    return { blocked: false, remaining: MAX_ATTEMPTS, retryAfter: 0 }
  }
  if (state.lockedUntil > now) {
    return { blocked: true, remaining: 0, retryAfter: Math.ceil((state.lockedUntil - now) / 1000) }
  }
  return { blocked: false, remaining: Math.max(0, MAX_ATTEMPTS - state.count), retryAfter: 0 }
}

function recordFailure(ip: string) {
  const now = Date.now()
  const state = attempts.get(ip) ?? { count: 0, lockedUntil: 0, lastAttempt: now }
  state.count += 1
  state.lastAttempt = now
  if (state.count >= MAX_ATTEMPTS) state.lockedUntil = now + LOCKOUT_MS
  attempts.set(ip, state)
}

function recordSuccess(ip: string) {
  attempts.delete(ip)
}

function syntheticEmail(mobile: string) {
  return `${mobile.replace(/[^0-9]/g, '')}@portal.dhabpari.local`
}

// GupShup's native Android app is a separate installed app with its own
// sandboxed WebView storage — the shared .dhabpari.com cookie trick only
// works within ONE browsing context, so a session created by navigating to
// the dhab-pari native app's own login screen can never be seen by
// GupShup's app at all. Rather than duplicate this entire login flow
// (synthetic-email resolution, rate limiting, blocked-account handling) a
// second time over there, GupShup's own login screen calls straight into
// this same route with `credentials: 'include'`. The Set-Cookie response
// (Domain=.dhabpari.com, set by the shared helper in src/lib/supabase/
// server.ts) is honored by the calling WebView's own cookie jar regardless
// of which origin's JS initiated the request — exactly the SSO mechanism
// this route already implements, just reached by a direct API call instead
// of a page navigation. Scoped to this one trusted origin, not a wildcard,
// since this endpoint sets a real session cookie.
const GUPSHUP_ORIGIN = 'https://gupshup.dhabpari.com'

function corsHeaders(req: NextRequest): HeadersInit {
  const origin = req.headers.get('origin')
  if (origin !== GUPSHUP_ORIGIN) return {}
  return { 'Access-Control-Allow-Origin': GUPSHUP_ORIGIN, 'Access-Control-Allow-Credentials': 'true', 'Vary': 'Origin' }
}

export async function OPTIONS(req: NextRequest) {
  return new NextResponse(null, {
    status: 204,
    headers: { ...corsHeaders(req), 'Access-Control-Allow-Methods': 'POST, OPTIONS', 'Access-Control-Allow-Headers': 'Content-Type' },
  })
}

export async function POST(req: NextRequest) {
  const cors = corsHeaders(req)
  const json = (body: unknown, init?: ResponseInit) =>
    NextResponse.json(body, { ...init, headers: { ...(init?.headers ?? {}), ...cors } })

  const ip = getClientIp(req)
  const { blocked, remaining, retryAfter } = getRateLimitState(ip)
  if (blocked) {
    return json({ error: `Too many failed attempts. Try again in ${Math.ceil(retryAfter / 60)} minute(s).`, retryAfter }, { status: 429 })
  }

  let body: { username?: string; password?: string }
  try {
    body = await req.json()
  } catch {
    return json({ error: 'Invalid request.' }, { status: 400 })
  }

  const { username, password } = body
  if (!username || !password || typeof username !== 'string' || typeof password !== 'string') {
    return json({ error: 'Username and password are required.' }, { status: 400 })
  }
  if (username.length > 30 || password.length > 256) {
    return json({ error: 'Invalid credentials.' }, { status: 401 })
  }

  // Same generic "Invalid credentials" outcome whether the username doesn't
  // exist or the password is wrong — don't leak which one it was. is_active
  // is fetched here too, but only ever acted on AFTER the password itself
  // checks out below — revealing "this account is blocked" to someone who
  // hasn't proven they own it would just be a second way to leak account
  // existence.
  const admin = createAdminClient()
  const { data: portalUser } = await admin.from('portal_users').select('id, mobile, full_name, is_active').ilike('username', username.trim()).maybeSingle()
  if (!portalUser) {
    recordFailure(ip)
    const newState = getRateLimitState(ip)
    return json({ error: 'Invalid credentials.', remaining: newState.remaining, retryAfter: newState.retryAfter }, { status: 401 })
  }

  const supabase = await createClient()
  const site = await getPublicSiteContext(supabase, await getCookieTenantId())

  const { error } = await supabase.auth.signInWithPassword({ email: syntheticEmail(portalUser.mobile), password })

  if (error) {
    // A blocked account's auth.users row is banned (see
    // /api/admin/portal-users/set-active) — GoTrue rejects the sign-in
    // itself with this code before password correctness even factors in,
    // so this has to be checked ahead of the generic "invalid credentials"
    // case below, not folded into it.
    if (error.code === 'user_banned') {
      recordFailure(ip)
      return json(
        { error: `Your account has been blocked. If you think this is a mistake, message us on WhatsApp: ${site.whatsapp}.` },
        { status: 403 }
      )
    }
    recordFailure(ip)
    const newState = getRateLimitState(ip)
    const remainingMsg = newState.remaining > 0 ? ` (${newState.remaining} attempt${newState.remaining === 1 ? '' : 's'} left)` : ''
    return json({ error: `Invalid credentials.${remainingMsg}`, remaining: newState.remaining, retryAfter: newState.retryAfter }, { status: 401 })
  }

  if (!portalUser.is_active) {
    // Correct password, blocked account — sign right back out so no session
    // cookie survives this response (blocking also bans the auth.users row
    // via /api/admin/portal-users/set-active, so this branch is really only
    // reached for a blocked row whose ban hasn't propagated yet, or was set
    // before that route existed — belt and braces).
    await supabase.auth.signOut()
    recordFailure(ip)
    return json(
      { error: `Your account has been blocked. If you think this is a mistake, message us on WhatsApp: ${site.whatsapp}.` },
      { status: 403 }
    )
  }

  recordSuccess(ip)

  // Role for the brief post-login confirmation badge. portal_users has no
  // single role column (unlike admin_users) — a portal account's role, if
  // any, comes from fleet ownership or fleet_staff, so resolve it the same
  // way the fleet screens do. Owning a fleet outranks a fleet_staff row
  // (an owner who also drives still reads as "Fleet Owner").
  const { data: ownedFleet } = await admin.from('fleets').select('id').eq('owning_portal_user_id', portalUser.id).limit(1).maybeSingle()
  let role: string | null = null
  if (ownedFleet) {
    role = 'fleet_owner'
  } else {
    const { data: staffRow } = await admin.from('fleet_staff').select('role').eq('portal_user_id', portalUser.id).limit(1).maybeSingle()
    role = staffRow?.role ?? null
  }

  return json({ ok: true, full_name: portalUser.full_name, role }, { status: 200 })
}
