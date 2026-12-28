import { createServerClient } from '@supabase/ssr'
import { NextResponse, type NextRequest } from 'next/server'

// Role/membership cache — cuts the second DB round trip this middleware used
// to pay on every single /admin or /portal navigation (auth.getUser() itself
// stays untouched below; it's the *separate* admin_users/portal_users lookup
// this caches). Safe to cache: current_admin_role() (used by every RLS
// policy) independently re-queries admin_users via auth.uid() on every real
// data call regardless of what middleware does, so this is pure UX route
// gating, not a security boundary — a stale cached role for up to 10 minutes
// after a permission change can't grant access to anything RLS wouldn't
// already allow live. Keyed to the exact auth user id so a different login
// on the same browser (or a logout) can never read someone else's cached
// role — a mismatch just falls back to the DB, self-correcting.
const ADMIN_ROLE_COOKIE = 'dp_admin_role'
const PORTAL_OK_COOKIE = 'dp_portal_ok'
const ROLE_CACHE_MAX_AGE = 600 // 10 minutes

function readCachedAdminRole(request: NextRequest, userId: string): string | null {
  const raw = request.cookies.get(ADMIN_ROLE_COOKIE)?.value
  if (!raw) return null
  const sep = raw.indexOf(':')
  if (sep === -1) return null
  const cachedUserId = raw.slice(0, sep)
  return cachedUserId === userId ? raw.slice(sep + 1) : null
}

function writeCachedAdminRole(response: NextResponse, userId: string, role: string) {
  response.cookies.set(ADMIN_ROLE_COOKIE, `${userId}:${role}`, {
    httpOnly: true, sameSite: 'lax', secure: process.env.NODE_ENV === 'production', path: '/', maxAge: ROLE_CACHE_MAX_AGE,
  })
}

function readCachedPortalOk(request: NextRequest, userId: string): boolean {
  return request.cookies.get(PORTAL_OK_COOKIE)?.value === userId
}

function writeCachedPortalOk(response: NextResponse, userId: string) {
  response.cookies.set(PORTAL_OK_COOKIE, userId, {
    httpOnly: true, sameSite: 'lax', secure: process.env.NODE_ENV === 'production', path: '/', maxAge: ROLE_CACHE_MAX_AGE,
  })
}

// Edge-compatible rate limiter for /api/admin/login and /api/portal/login
// Uses a module-level Map (shared within the same worker instance)
const loginAttempts = new Map<string, { count: number; windowStart: number }>()
const LOGIN_WINDOW_MS = 60_000  // 1 minute window
const LOGIN_MAX_REQ   = 10      // max 10 POST requests to a login API per minute per IP

function middlewareRateLimit(request: NextRequest): NextResponse | null {
  const path = request.nextUrl.pathname
  if ((path !== '/api/admin/login' && path !== '/api/portal/login') || request.method !== 'POST') return null

  const ip =
    request.headers.get('x-forwarded-for')?.split(',')[0].trim() ??
    request.headers.get('x-real-ip') ??
    'unknown'
  // Keyed by IP+path — a burst of staff login attempts must not also rate-limit
  // portal logins (or vice versa) from the same IP (e.g. a shared village NAT).
  const key = `${ip}:${path}`

  const now = Date.now()
  const state = loginAttempts.get(key)

  if (!state || now - state.windowStart > LOGIN_WINDOW_MS) {
    loginAttempts.set(key, { count: 1, windowStart: now })
    return null
  }

  state.count += 1
  if (state.count > LOGIN_MAX_REQ) {
    const retryAfter = Math.ceil((LOGIN_WINDOW_MS - (now - state.windowStart)) / 1000)
    return new NextResponse(
      JSON.stringify({ error: 'Too many requests. Please slow down.', retryAfter }),
      {
        status: 429,
        headers: {
          'Content-Type': 'application/json',
          'Retry-After': String(retryAfter),
          'X-RateLimit-Limit': String(LOGIN_MAX_REQ),
          'X-RateLimit-Remaining': '0',
        },
      }
    )
  }

  return null
}

// Resolves which tenant's public website a request is for, from its Host
// header, matched against tenants.slug (via a lightweight REST lookup —
// anon has narrow, RLS-gated read access to active tenants only, see
// migration 624/625). Returns null on the primary domain, localhost, a
// preview URL, or any unrecognized/inactive subdomain — every RLS
// policy's own coalesce() then falls back to dhab-pari's existing
// hardcoded tenant exactly as before this feature existed, so the
// primary site can never regress from this. Only affects anonymous
// public browsing: an authenticated session's my_tenant_id() always
// takes precedence over this in every policy, regardless of domain.
async function resolveTenantId(request: NextRequest): Promise<string | null> {
  try {
    const host = (request.headers.get('host') ?? '').split(':')[0].toLowerCase()
    const rootDomain = (process.env.NEXT_PUBLIC_DOMAIN?.trim() || 'dhabpari.com').toLowerCase()
    if (!host || host === rootDomain || host === `www.${rootDomain}`) return null

    const suffix = `.${rootDomain}`
    if (!host.endsWith(suffix)) return null

    const slug = host.slice(0, -suffix.length)
    if (!slug || slug === 'www') return null

    const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL
    const anonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY
    if (!supabaseUrl || !anonKey) return null

    const lookup = await fetch(
      `${supabaseUrl}/rest/v1/tenants?select=id&slug=eq.${encodeURIComponent(slug)}&is_active=eq.true`,
      { headers: { apikey: anonKey, Authorization: `Bearer ${anonKey}` } }
    )
    if (!lookup.ok) return null

    const rows = (await lookup.json()) as { id: string }[]
    return rows.length === 1 ? rows[0].id : null
  } catch {
    return null
  }
}

export async function proxy(request: NextRequest) {
  const tenantId = await resolveTenantId(request)
  const { pathname } = request.nextUrl
  const isAdminOrPortal =
    pathname.startsWith('/admin') || pathname.startsWith('/api/admin') ||
    pathname.startsWith('/portal') || pathname.startsWith('/api/portal')

  // Everything else (the public site) never needed the auth-gating logic
  // below at all — skip straight past it so an anonymous visitor to e.g.
  // /donate or /news doesn't pay for an extra auth.getUser() round trip
  // just so a tenant cookie can be attached.
  if (!isAdminOrPortal) {
    const response = NextResponse.next()
    if (tenantId) response.cookies.set('x-tenant-id', tenantId, { sameSite: 'lax', path: '/' })
    return response
  }

  const response = await proxyAuthGate(request)
  if (tenantId) response.cookies.set('x-tenant-id', tenantId, { sameSite: 'lax', path: '/' })
  return response
}

async function proxyAuthGate(request: NextRequest): Promise<NextResponse> {
  // Rate limit the login API endpoint before anything else
  const rateLimitResponse = middlewareRateLimit(request)
  if (rateLimitResponse) return rateLimitResponse

  let supabaseResponse = NextResponse.next({ request })

  const supabase = createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    {
      cookies: {
        getAll() {
          return request.cookies.getAll()
        },
        setAll(cookiesToSet) {
          cookiesToSet.forEach(({ name, value, options }) =>
            request.cookies.set(name, value)
          )
          supabaseResponse = NextResponse.next({ request })
          cookiesToSet.forEach(({ name, value, options }) =>
            supabaseResponse.cookies.set(name, value, options)
          )
        },
      },
    }
  )

  const { pathname } = request.nextUrl


  // Invite / magic-link / password-reset emails redirect back here with a PKCE
  // ?code= param — exchange it for a real session (setting the auth cookies)
  // before any auth gate below runs. Without this, the very first request for
  // the redirect target would look unauthenticated, get bounced to /admin/login,
  // and the one-time code would be discarded before ever being used.
  const code = request.nextUrl.searchParams.get('code')
  if (code) {
    await supabase.auth.exchangeCodeForSession(code)
    const url = request.nextUrl.clone()
    url.searchParams.delete('code')
    const redirectResponse = NextResponse.redirect(url)
    supabaseResponse.cookies.getAll().forEach((c) => redirectResponse.cookies.set(c))
    return redirectResponse
  }

  const {
    data: { user },
  } = await supabase.auth.getUser()

  if (pathname.startsWith('/admin/login')) {
    if (user) {
      // A session can exist without being staff (a portal_users-only session,
      // since Phase 2) — redirecting to /admin unconditionally here caused an
      // infinite loop with the /admin branch below, which bounces a
      // non-staff session right back to /admin/login. Only redirect away if
      // this session actually has an admin_users row.
      const isStaff = readCachedAdminRole(request, user.id) !== null
        || (await supabase.from('admin_users').select('id').eq('auth_user_id', user.id).eq('is_active', true).single()).data !== null
      if (isStaff) {
        const next = request.nextUrl.searchParams.get('next')
        const safeNext = next && next.startsWith('/') && !next.startsWith('//') && !next.includes('\\') ? next : '/admin'
        const url = new URL(safeNext, request.nextUrl.origin)
        return NextResponse.redirect(url)
      }
    }
    return supabaseResponse
  }

  if (pathname.startsWith('/admin')) {
    // accept-invite/forgot-password/reset-password must always render regardless
    // of session state — all three are, by definition, reached by someone with
    // no session at all. accept-invite and forgot-password now exchange a
    // typed-in code via plain server API calls (migration 565 — no Supabase
    // session/hash involved at any point, which sidesteps the scanner/magic-link
    // problems the old hash-based flow had). reset-password is kept only as an
    // inert notice for links sent before that change.
    const isPublicAuthPage = pathname.startsWith('/admin/accept-invite')
      || pathname.startsWith('/admin/forgot-password')
      || pathname.startsWith('/admin/reset-password')
    if (!isPublicAuthPage) {
      if (!user) {
        // H10, overnight order Dec 28: unlike the portal gate just above,
        // this dropped the original path entirely -- /admin/login never
        // carried a next= to return to after signing in.
        const url = request.nextUrl.clone()
        const originalPath = url.pathname + url.search
        url.pathname = '/admin/login'
        url.search = ''
        url.searchParams.set('next', originalPath)
        return NextResponse.redirect(url)
      }

      // Defense-in-depth route confinement for the two accounting roles — RLS is
      // the real data-access boundary, this just avoids serving an obviously-
      // wrong-system page (e.g. a water accountant landing on /admin/donors)
      // instead of leaving it to render empty.
      let role = readCachedAdminRole(request, user.id)
      if (role === null) {
        const { data: profile } = await supabase
          .from('admin_users')
          .select('role')
          .eq('auth_user_id', user.id)
          .eq('is_active', true)
          .single()

        // A session can be authenticated (real Supabase Auth user) without being
        // staff — since Phase 2 added portal_users, a donor/consumer session now
        // exists that previously could never occur here. Without this check none
        // of the role branches below would match (role is undefined) and such a
        // session would fall through onto /admin pages unblocked by middleware
        // (RLS would still deny the underlying data, but the page shell shouldn't
        // render for them at all).
        if (!profile) {
          const url = request.nextUrl.clone()
          url.pathname = '/admin/login'
          return NextResponse.redirect(url)
        }
        const resolvedRole: string = profile.role ?? ''
        role = resolvedRole
        writeCachedAdminRole(supabaseResponse, user.id, resolvedRole)
      }
      if (role === 'water_accountant' && (pathname.startsWith('/admin/donors') || pathname.startsWith('/admin/finance/donors_projects'))) {
        const url = request.nextUrl.clone()
        url.pathname = '/admin'
        return NextResponse.redirect(url)
      }
      if (role === 'donor_accountant' && (pathname.startsWith('/admin/billing') || pathname.startsWith('/admin/finance/water_supply') || pathname.startsWith('/admin/connections') || pathname.startsWith('/admin/tasks') || pathname.startsWith('/admin/advances'))) {
        const url = request.nextUrl.clone()
        url.pathname = '/admin'
        return NextResponse.redirect(url)
      }
      if (role !== 'super_admin' && role !== 'admin' && (pathname.startsWith('/admin/users') || pathname.startsWith('/admin/audit-log'))) {
        const url = request.nextUrl.clone()
        url.pathname = '/admin'
        return NextResponse.redirect(url)
      }
      if (role !== 'super_admin' && pathname.startsWith('/admin/settings')) {
        const url = request.nextUrl.clone()
        url.pathname = '/admin'
        return NextResponse.redirect(url)
      }
    }
  }

  // Portal (donor/consumer) auth gate — entirely separate identity/table from
  // admin_users above; a staff session with no portal_users row is simply
  // treated as unauthenticated here, same as the reverse case above.
  if (pathname.startsWith('/portal/login')) {
    if (user) {
      const isPortalUser = readCachedPortalOk(request, user.id)
        || (await supabase.from('portal_users').select('id').eq('auth_user_id', user.id).eq('is_active', true).single()).data !== null
      if (isPortalUser) {
        // G5, Dec 27 fix order: an already-signed-in rider hitting
        // /portal/login?next=... (e.g. clicking Book on the public
        // /transport search page) always landed on the bare dashboard --
        // this redirect dropped `next` entirely instead of honoring it,
        // the same way login/page.tsx's own post-login redirect already
        // does. Same same-site-only validation as that page's safeNext
        // (a bare "/" prefix, never "//", which could clone a client to
        // a protocol-relative external URL).
        const next = request.nextUrl.searchParams.get('next')
        // H10, overnight order Dec 28: same backslash bypass fixed in
        // login/page.tsx's copy of this check -- see that comment.
        const safeNext = next && next.startsWith('/') && !next.startsWith('//') && !next.includes('\\') ? next : '/portal'
        // next can carry its own query string (e.g. ?open=routeId) --
        // resolve it against the request's own origin rather than
        // reusing request.nextUrl.clone(), which would otherwise keep
        // this page's own now-stale search params (?next=...) around.
        const url = new URL(safeNext, request.nextUrl.origin)
        return NextResponse.redirect(url)
      }
    }
    return supabaseResponse
  }

  if (pathname.startsWith('/portal/signup')) {
    return supabaseResponse
  }

  // Real bug, 2026-09-27: forgot-password/reset-password redirected straight
  // back to /portal/login before ever rendering — only /portal/login and
  // /portal/signup were excluded from the auth gate below, so the blanket
  // "no session -> bounce to login" check caught these two as well, even
  // though someone requesting a password reset is by definition not logged
  // in. Same exception the /admin equivalents already had (see the
  // isPublicAuthPage comment above) — reset-password's own token arrives as
  // a URL hash fragment invisible to this server-side check, so the page's
  // own client-side JS is the only place that can ever detect that session;
  // it already shows "invalid or expired" when none shows up.
  if (pathname.startsWith('/portal/forgot-password') || pathname.startsWith('/portal/reset-password')) {
    return supabaseResponse
  }

  if (pathname.startsWith('/portal')) {
    if (!user) {
      // P26, 2026-12-24: this used to drop straight to a bare
      // /portal/login with no memory of where the visitor was headed --
      // a brand-new fleet-staff invite (dhabpari.com/portal/fleet/join,
      // which lives behind this same gate) lost that destination
      // entirely, so the login page below had no way to tell a fleet
      // visitor apart from a donor one. Preserved as `next`, same param
      // login/page.tsx already reads for its own post-login redirect.
      const url = request.nextUrl.clone()
      url.pathname = '/portal/login'
      url.searchParams.set('next', pathname)
      return NextResponse.redirect(url)
    }
    if (!readCachedPortalOk(request, user.id)) {
      const { data: portalProfile } = await supabase.from('portal_users').select('id').eq('auth_user_id', user.id).eq('is_active', true).single()
      if (!portalProfile) {
        const url = request.nextUrl.clone()
        url.pathname = '/portal/login'
        url.searchParams.set('next', pathname)
        return NextResponse.redirect(url)
      }
      writeCachedPortalOk(supabaseResponse, user.id)
    }
  }

  return supabaseResponse
}

export const config = {
  matcher: [
    '/admin/:path*', '/api/admin/:path*', '/portal/:path*', '/api/portal/:path*',
    // Public site — tenant-cookie resolution only (see resolveTenantId
    // above); none of the admin/portal auth-gating logic runs for these.
    '/((?!api|_next/static|_next/image|favicon.ico|platform).*)',
  ],
}
