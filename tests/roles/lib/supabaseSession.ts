import type { BrowserContext } from '@playwright/test'

// Pulls the access_token @supabase/ssr already wrote into the browser's
// own cookie jar after a real sign-in (see qaSignIn.ts) — used only for
// the handful of negative checks that need to call a specific RPC
// directly (e.g. "can this rider read someone else's booking?") rather
// than through a UI action. Never used to sign in; qaSignIn.ts is the
// only path that establishes a session.
export async function extractAccessToken(context: BrowserContext): Promise<string | null> {
  const cookies = await context.cookies()
  const authCookies = cookies
    .filter((c) => /^sb-.*-auth-token(\.\d+)?$/.test(c.name))
    .sort((a, b) => {
      const ai = Number(a.name.split('.')[1] ?? -1)
      const bi = Number(b.name.split('.')[1] ?? -1)
      return ai - bi
    })
  if (authCookies.length === 0) return null

  let raw = authCookies.map((c) => decodeURIComponent(c.value)).join('')
  if (raw.startsWith('base64-')) {
    raw = Buffer.from(raw.slice('base64-'.length), 'base64').toString('utf8')
  }
  try {
    const parsed = JSON.parse(raw)
    if (Array.isArray(parsed)) return parsed[0] ?? null // legacy [access_token, refresh_token, ...]
    return parsed?.access_token ?? null
  } catch {
    return null
  }
}
