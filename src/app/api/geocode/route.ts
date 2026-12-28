import { NextRequest, NextResponse } from 'next/server'
import { createServerClient } from '@supabase/ssr'
import { cookies } from 'next/headers'
import { createAdminClient } from '@/lib/supabase/admin'
import { getClientIp, isGeocodeRateLimited, logGeocodeAttempt } from '@/lib/geocodeRateLimit'

// Thin server-side proxy in front of Photon (photon.komoot.io, the same
// free OSM geocoder LocationPickerSheet already used directly) — added
// for exactly one reason: Urdu results.
//
// Real ask, 2026-10-26: "try to display the addresses in Urdu and not
// English." Photon rejects `lang=ur` as a query param outright
// ("Language is not supported. Supported are: default, de, en, fr" —
// confirmed live), but its "default" mode already returns a Pakistani
// place's real local-script name — not a translation, the actual name
// OSM has it tagged with — *if* the request's Accept-Language header
// says so. Confirmed live, same coordinate, two ways to ask: an
// Accept-Language: ur header returns "پنجاب"/"پاکستان"; an
// Accept-Language: en-US header (or none, on a device whose Chrome/
// Android locale is English) returns "Punjab"/"Pakistan" for the exact
// same place. And `fetch()` from the browser can't be made to send a
// different Accept-Language than the device's own — it's a header the
// browser controls, not the page — so client-side JS has no way to ask
// Photon for Urdu on an English-locale phone no matter what it passes.
// A server-side fetch has no such restriction, so this route exists
// purely to set that one header on Photon's behalf.
//
// Search ranking is the other half of why this isn't just "always ask
// for Urdu": confirmed live, a `q=Chakwal` search ranks an Indian
// village first under Accept-Language: ur (or no header at all) but
// correctly ranks Pakistan's Chakwal first under `lang=en` — Photon's
// own `lang` query param changes its whole relevance score, not just
// which name field comes back. So `mode=search` always asks Photon
// with `lang=en` (good ranking, Latin-script names); the caller then
// re-resolves each result's real label via `mode=reverse` with
// `lang=ur`, same two-step split LocationPickerSheet.tsx already does.
//
// Security retest A5, Dec 27: this route had no auth check, no rate
// limit, and interpolated lat/lon into the upstream URL as raw strings
// (query-param injection into the Photon request, no numeric/range
// validation). Every real call site is LocationPickerSheet.tsx, mounted
// only under portal/(dashboard)/... (marketplace/(mobility)/*,
// my-vehicle/routes, fleet/counters) — all session-gated by proxy.ts —
// and never from the public (logged-out) site, so this now requires a
// real portal session rather than a same-origin check.

const PK_BBOX = '60.5,23.0,77.5,37.5'
const [PK_MIN_LON, PK_MIN_LAT, PK_MAX_LON, PK_MAX_LAT] = PK_BBOX.split(',').map(Number)
// Generous margin so a driver/rider briefly near the border isn't rejected.
const BORDER_BUFFER_DEG = 5

function parseCoord(raw: string | null, min: number, max: number): number | null {
  if (raw === null) return null
  const n = Number(raw)
  if (!Number.isFinite(n)) return null
  if (n < min || n > max) return null
  return n
}

// Dec 28 incident: Photon (the free, no-SLA upstream this route proxies)
// throttled/blocked Vercel's outbound IP after a rate-limit test fired
// a burst of concurrent requests at it -- with no timeout here, every
// subsequent call just hung until Vercel's own function-duration limit
// killed it, which looks identical to a crash (empty body, bare 500) to
// any caller, instead of a clean, recognizable upstream failure.
const PHOTON_TIMEOUT_MS = 5000

async function fetchPhoton(url: string, init?: RequestInit): Promise<Response | null> {
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), PHOTON_TIMEOUT_MS)
  try {
    return await fetch(url, { ...init, signal: controller.signal })
  } catch {
    return null
  } finally {
    clearTimeout(timer)
  }
}

export async function GET(req: NextRequest) {
  const cookieStore = await cookies()
  const supabase = createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    { cookies: { getAll: () => cookieStore.getAll(), setAll: () => {} } }
  )
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) return NextResponse.json({ error: 'Not authenticated.' }, { status: 401 })
  const { data: portalUser } = await supabase.from('portal_users').select('id').eq('auth_user_id', user.id).eq('is_active', true).maybeSingle()
  if (!portalUser) return NextResponse.json({ error: 'Not authenticated.' }, { status: 401 })

  const { searchParams } = new URL(req.url)
  const mode = searchParams.get('mode')
  const lang = searchParams.get('lang') === 'ur' ? 'ur' : 'en'

  const admin = createAdminClient()
  const ip = getClientIp(req)

  if (mode === 'search') {
    const q = searchParams.get('q')?.trim()
    if (!q) return NextResponse.json({ features: [] })

    if (await isGeocodeRateLimited(admin, ip)) {
      return NextResponse.json({ error: 'Too many requests. Please wait a moment and try again.' }, { status: 429 })
    }
    await logGeocodeAttempt(admin, ip, 'search')

    const params = new URLSearchParams({ q, limit: '6', lang: 'en', bbox: PK_BBOX })
    const res = await fetchPhoton(`https://photon.komoot.io/api/?${params.toString()}`)
    if (!res || !res.ok) return NextResponse.json({ features: [] }, { status: 502 })
    return NextResponse.json(await res.json())
  }

  if (mode === 'reverse') {
    const lat = parseCoord(searchParams.get('lat'), PK_MIN_LAT - BORDER_BUFFER_DEG, PK_MAX_LAT + BORDER_BUFFER_DEG)
    const lon = parseCoord(searchParams.get('lon'), PK_MIN_LON - BORDER_BUFFER_DEG, PK_MAX_LON + BORDER_BUFFER_DEG)
    if (lat === null || lon === null) {
      return NextResponse.json({ error: 'Invalid or out-of-range lat/lon.' }, { status: 400 })
    }

    if (await isGeocodeRateLimited(admin, ip)) {
      return NextResponse.json({ error: 'Too many requests. Please wait a moment and try again.' }, { status: 429 })
    }
    await logGeocodeAttempt(admin, ip, 'reverse')

    const params = new URLSearchParams({ lon: String(lon), lat: String(lat) })
    if (lang === 'en') params.set('lang', 'en')
    const url = `https://photon.komoot.io/reverse?${params.toString()}`
    const res = await fetchPhoton(url, lang === 'ur' ? { headers: { 'Accept-Language': 'ur' } } : undefined)
    if (!res || !res.ok) return NextResponse.json({ features: [] }, { status: 502 })
    return NextResponse.json(await res.json())
  }

  return NextResponse.json({ error: 'mode must be search or reverse' }, { status: 400 })
}
