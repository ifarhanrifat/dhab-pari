import { createServerClient } from '@supabase/ssr'
import { cookies } from 'next/headers'

// Shares the session cookie across every *.dhabpari.com subdomain — see
// the matching comment in src/lib/supabase/client.ts for why (the GupShup
// community app is a separate deployment on the same Supabase project).
const SHARED_COOKIE_DOMAIN = process.env.NODE_ENV === 'production' ? '.dhabpari.com' : undefined

export async function createClient() {
  const cookieStore = await cookies()
  // Set by middleware.ts from the request's Host header, resolved against
  // tenants.slug — lets request_tenant_id() in RLS show an anonymous
  // visitor the right tenant's public content for their subdomain. Absent
  // on the primary domain/localhost/previews, where every policy's own
  // coalesce() falls back to dhab-pari exactly as before. Harmless for an
  // authenticated request too — my_tenant_id() always wins over it.
  const tenantId = cookieStore.get('x-tenant-id')?.value

  return createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    {
      cookies: {
        getAll() {
          return cookieStore.getAll()
        },
        setAll(cookiesToSet) {
          try {
            cookiesToSet.forEach(({ name, value, options }) =>
              cookieStore.set(name, value, SHARED_COOKIE_DOMAIN ? { ...options, domain: SHARED_COOKIE_DOMAIN } : options)
            )
          } catch {
            // Called from Server Component — ignore
          }
        },
      },
      ...(tenantId ? { global: { headers: { 'x-tenant-id': tenantId } } } : {}),
      ...(SHARED_COOKIE_DOMAIN ? { cookieOptions: { domain: SHARED_COOKIE_DOMAIN } } : {}),
    }
  )
}

/**
 * A server client that never sends the visitor's auth session — reads as
 * `anon`, with the same tenant header as createClient() above. For public
 * content that must look the same whether or not the visitor happens to be
 * logged into the portal: several public-read RLS policies are anon-only
 * (migration 622) and a logged-in villager matched nothing on those tables
 * until 773, so the homepage's committee announcement vanished for anyone
 * signed in to the app.
 *
 * `tenantIdOverride` lets a caller who already resolved the session's own
 * tenant (getEffectiveTenantId — see src/lib/tenant.ts) pass it through
 * explicitly, since this client reads as anon and so can never resolve it
 * itself via my_tenant_id(). Omitted (undefined), it falls back to the
 * Host-header cookie exactly as before, unchanged for every existing caller.
 */
export async function createPublicClient(tenantIdOverride?: string | null) {
  const cookieStore = await cookies()
  const tenantId = tenantIdOverride !== undefined ? (tenantIdOverride ?? undefined) : cookieStore.get('x-tenant-id')?.value

  return createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    {
      cookies: {
        getAll() { return [] },
        setAll() { /* no session to persist */ },
      },
      ...(tenantId ? { global: { headers: { 'x-tenant-id': tenantId } } } : {}),
    }
  )
}
