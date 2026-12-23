import { defineConfig } from '@playwright/test'

// Role test kit (job: "Send it to Claude Code", 2026-12-23) — runs
// read-only checks against the LIVE site, signed in as fixed QA
// accounts via a passwordless magic-link exchange (tests/roles/lib/
// qaSignIn.ts), never a password. See tests/roles/README.md for the
// full shape. Env (SUPABASE_SERVICE_ROLE_KEY, NEXT_PUBLIC_SUPABASE_URL,
// NEXT_PUBLIC_SITE_URL) comes from .env.local via `node --env-file`,
// not loaded here — see the npm script.
export default defineConfig({
  testDir: './tests/roles',
  timeout: 45_000,
  fullyParallel: false, // one QA account signing in at a time is plenty, and keeps the live-site load light
  retries: 0,
  reporter: [['list'], ['json', { outputFile: 'tests/roles/screenshots/results.json' }]],
  use: {
    // The real host, not the bare apex: dhabpari.com 308-redirects to
    // www.dhabpari.com (Vercel's domain redirect) — harmless for a plain
    // page load, but it's one extra hop on every request for no reason
    // once qaSignIn.ts already has to target www directly (see its own
    // comment) to avoid losing the magic link's #access_token on that hop.
    baseURL: 'https://www.dhabpari.com',
    screenshot: 'off', // specs take their own named screenshots explicitly instead
    trace: 'off',
  },
})
