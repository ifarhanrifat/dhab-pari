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
// ever wrote one with a domain attribute, and nothing since has deleted
// it, so the browser now holds two cookies of the same name (host-only
// and .dhabpari.com) side by side. document.cookie can return either
// one first, so @supabase/ssr sometimes parses the stale host-only
// value -- "logged in fine, then this one read fails" on exactly the
// devices old enough to have the legacy cookie, never on a fresh
// browser profile. Deleting a cookie only matches one set with the
// exact same name+domain+path, so this targeted delete (no domain
// attribute, same as how it would originally have been set) can only
// ever remove the legacy host-only copy -- it has no way to touch the
// correctly-scoped .dhabpari.com cookie. Run only after the client's
// own session resolution settles (whichever cookie it read), never
// upfront -- clearing it first would risk wiping the one real cookie
// on a device whose session somehow never got rewritten with the new
// domain attribute yet.
function clearLegacyHostOnlyAuthCookies() {
  if (typeof document === 'undefined') return
  const names = document.cookie.split('; ').map((c) => c.split('=')[0]).filter((n) => /^sb-.*-auth-token(\.\d+)?$/.test(n))
  for (const name of names) {
    document.cookie = `${name}=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT`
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
