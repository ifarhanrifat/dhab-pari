import { createClient } from '@supabase/supabase-js'
import type { BrowserContext, Page } from '@playwright/test'
// Deep imports into @supabase/ssr's own cookie-encoding internals
// (not a public export, but there's no package.json "exports" map
// restricting it) — deliberate, see the comment below for why.
import { stringToBase64URL } from '@supabase/ssr/dist/main/utils/base64url'
import { createChunks } from '@supabase/ssr/dist/main/utils/chunker'
import qaAccounts from '../qa-accounts.json'

type RoleKey = keyof typeof qaAccounts.accounts

// Passwordless sign-in for the role test kit. No password is ever
// stored, typed, or read.
//
// First cut of this drove a real browser through the magic link's
// GoTrue redirect and let the app's own client-side code pick the
// session up from the #access_token URL fragment — that's what a real
// magic-link user's browser does, and /portal/login already runs
// createClient() client-side via DriverPendingRequestGate in the root
// layout. It didn't work: this app's @supabase/ssr browser client
// defaults to the PKCE flow, which only ever looks for a `?code=`
// query param, never an implicit `#access_token` fragment — so
// nothing ever picked the tokens up and every page stayed logged out
// (confirmed live with a bare debug script: zero cookies ever got
// set, no error beyond one unrelated stray 401).
//
// This version skips the browser trip entirely. verifyOtp() with a
// plain (anon-key) client redeems the service-role-generated token
// and returns a real session directly as data — exactly how
// src/app/api/portal/sso-redeem/route.ts already redeems its own
// handoff tokens server-side. The only remaining piece is handing
// that session to Playwright's browser in the exact shape
// @supabase/ssr's browser client expects to find in its own cookie:
// name `sb-<project-ref>-auth-token`, value `"base64-" +
// base64url(JSON.stringify(session))`, chunked past 3180 bytes — read
// straight from this project's own installed copy of the library
// rather than guessed, so a version bump of that encoding breaks this
// loudly instead of silently leaving every test logged out again.
export async function signInAsQaRole(context: BrowserContext, role: RoleKey): Promise<Page> {
  const account = qaAccounts.accounts[role as keyof typeof qaAccounts.accounts]
  if (!account) throw new Error(`qaSignIn: "${role}" is not on the QA allowlist (tests/roles/qa-accounts.json)`)

  const supabaseUrl = requireEnv('NEXT_PUBLIC_SUPABASE_URL')
  const anonKey = requireEnv('NEXT_PUBLIC_SUPABASE_ANON_KEY')
  const serviceRoleKey = requireEnv('SUPABASE_SERVICE_ROLE_KEY')

  const admin = createClient(supabaseUrl, serviceRoleKey, { auth: { autoRefreshToken: false, persistSession: false } })

  const { data: portalUser, error: puErr } = await admin
    .from('portal_users')
    .select('auth_user_id, is_active')
    .ilike('username', account.username)
    .maybeSingle()
  if (puErr) throw new Error(`qaSignIn: looking up "${account.username}" failed: ${puErr.message}`)
  if (!portalUser) throw new Error(`qaSignIn: "${account.username}" (role "${role}") does not exist in portal_users — refusing to create it. Report this instead of signing in.`)
  if (!portalUser.is_active) throw new Error(`qaSignIn: "${account.username}" (role "${role}") exists but is_active=false.`)

  const { data: authUser, error: auErr } = await admin.auth.admin.getUserById(portalUser.auth_user_id)
  if (auErr || !authUser?.user?.email) throw new Error(`qaSignIn: could not resolve an auth email for "${account.username}": ${auErr?.message}`)

  const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
  if (linkErr || !link?.properties?.hashed_token) throw new Error(`qaSignIn: generateLink failed for "${account.username}": ${linkErr?.message}`)

  const plain = createClient(supabaseUrl, anonKey, { auth: { autoRefreshToken: false, persistSession: false } })
  const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
  if (verifyErr || !verified?.session) throw new Error(`qaSignIn: verifyOtp failed for "${account.username}": ${verifyErr?.message}`)

  const projectRef = new URL(supabaseUrl).hostname.split('.')[0]
  const cookieName = `sb-${projectRef}-auth-token`
  const cookieValue = 'base64-' + stringToBase64URL(JSON.stringify(verified.session))
  const chunks = createChunks(cookieName, cookieValue)
  const isProdDomain = process.env.NEXT_PUBLIC_SITE_URL?.includes('dhabpari.com') ?? true

  await context.addCookies(
    chunks.map((c) => ({
      name: c.name,
      value: c.value,
      domain: isProdDomain ? '.dhabpari.com' : 'localhost',
      path: '/',
      sameSite: 'Lax' as const,
      secure: isProdDomain,
    }))
  )

  return context.newPage()
}

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`qaSignIn: ${name} is not set — run via "npm run test:roles" (loads .env.local), not a bare playwright invocation.`)
  return v
}
