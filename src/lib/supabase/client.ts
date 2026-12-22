'use client'
import { createBrowserClient } from '@supabase/ssr'

// A single shared instance, not one per call. Every page calls createClient() directly
// inside the component body (const supabase = createClient()), so a fresh client on
// every call meant a new object reference on every render — and any useEffect/useCallback
// that lists supabase as a dependency (there are many) would re-run on every re-render,
// not just once. That re-fetches and re-sets state constantly, and can race with and
// silently clobber in-progress edits (e.g. an editable bill's line items getting reset
// mid-edit from a stale reload, dropping items that were never re-saved).
//
// makeClient() is a concrete (non-generic) wrapper around the generic createBrowserClient
// call — caching via ReturnType<typeof createBrowserClient> directly loses the resolved
// Database/SchemaName generics app-wide (every .from().select() call degrades to
// implicit-any). Routing through this monomorphic helper keeps the resolved type intact.
// Set by middleware.ts from the request's Host header, resolved against
// tenants.slug — read here once at client-init time (the cookie is
// already present in document.cookie by the time this module runs, since
// it was set server-side before the page's HTML was sent). Lets
// request_tenant_id() in RLS show an anonymous visitor the right
// tenant's public content for their subdomain; absent on the primary
// domain/localhost/previews, where every policy falls back to dhab-pari
// exactly as before. Harmless for an authenticated request too —
// my_tenant_id() always wins over it.
function readTenantIdCookie(): string | undefined {
  if (typeof document === 'undefined') return undefined
  const match = document.cookie.match(/(?:^|; )x-tenant-id=([^;]+)/)
  return match ? decodeURIComponent(match[1]) : undefined
}

// Shares the session cookie across every *.dhabpari.com subdomain — the
// GupShup community app (gupshup.dhabpari.com) is a separate Next.js
// deployment on the same Supabase project, and this is what lets someone
// already logged into the main portal land there already signed in, with
// no separate handoff/token exchange. A leading-dot domain cookie is only
// valid on a real deployment (a bare "localhost" has no dot for it to
// attach to), so this stays host-only in dev/preview.
const SHARED_COOKIE_DOMAIN = process.env.NODE_ENV === 'production' ? '.dhabpari.com' : undefined

// Real bug found live, 2026-12-22: a device logged in before this
// cookie-domain sharing shipped (2026-12-14) keeps its original
// host-only sb-*-auth-token cookie forever -- nothing before that date
// ever wrote one with a domain attribute, and (until the same-day fix
// to /api/admin/login, /api/platform/login and
// /api/platform/start/confirm-code, which had the identical gap) some
// login routes kept writing fresh host-only cookies too, so the
// browser can end up holding two cookies of the same name (host-only
// and .dhabpari.com) side by side. document.cookie can return either
// one first, so @supabase/ssr sometimes parses the stale value.
//
// First version of this function deleted *any* host-only match
// unconditionally -- caught live the same day: right after an admin
// login whose cookie hadn't been rewritten with the domain attribute
// yet, that host-only cookie was the ONLY copy of the real session,
// and deleting it logged the admin straight back out into whatever
// stale cookie (if any) was left. document.cookie repeats a name once
// per cookie sharing it, so counting occurrences in the raw string
// tells genuine duplicates (safe to collapse) apart from a lone
// cookie (the active session, host-only or not -- never delete it).
// Still only runs after the client's own session resolution settles,
// never upfront, so an in-progress read is never racing the deletion.
function clearLegacyHostOnlyAuthCookies() {
  if (typeof document === 'undefined') return
  const allNames = document.cookie.split('; ').map((c) => c.split('=')[0])
  const counts = new Map<string, number>()
  for (const n of allNames) counts.set(n, (counts.get(n) ?? 0) + 1)
  for (const [name, count] of counts) {
    if (count > 1 && /^sb-.*-auth-token(\.\d+)?$/.test(name)) {
      document.cookie = `${name}=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT`
    }
  }
}

function makeClient() {
  const tenantId = readTenantIdCookie()
  const client = createBrowserClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    {
      ...(tenantId ? { global: { headers: { 'x-tenant-id': tenantId } } } : {}),
      ...(SHARED_COOKIE_DOMAIN ? { cookieOptions: { domain: SHARED_COOKIE_DOMAIN } } : {}),
    }
  )
  if (SHARED_COOKIE_DOMAIN) client.auth.getSession().finally(clearLegacyHostOnlyAuthCookies)
  return client
}

let browserClient: ReturnType<typeof makeClient> | undefined

export function createClient() {
  if (!browserClient) {
    browserClient = makeClient()
  }
  return browserClient
}
