import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// Order 1, Dec 29 round-4-retest leftovers order: restoring "catch a
// running bus from a stop ahead" (A6, f50ca14c, made the whole card
// tap target inert once its time passed, with no exception for one
// the driver had actually started) and the new "cars sharing their
// route" section. Needs migrations 1369-1371 applied before it can
// pass -- see docs/morning-report-dec29e.md.

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`order1: ${name} is not set — run via "npm run test:roles".`)
  return v
}

const SUPABASE_URL = requireEnv('NEXT_PUBLIC_SUPABASE_URL')
const ANON_KEY = requireEnv('NEXT_PUBLIC_SUPABASE_ANON_KEY')
const SERVICE_ROLE_KEY = requireEnv('SUPABASE_SERVICE_ROLE_KEY')

const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, { auth: { autoRefreshToken: false, persistSession: false } })

const clientCache = new Map<string, Promise<SupabaseClient>>()
async function clientForAuthUser(authUserId: string): Promise<SupabaseClient> {
  const cached = clientCache.get(authUserId)
  if (cached) return cached
  const promise = (async () => {
    const { data: authUser, error: auErr } = await admin.auth.admin.getUserById(authUserId)
    if (auErr || !authUser?.user?.email) throw new Error(`order1: could not resolve auth email for ${authUserId}: ${auErr?.message}`)
    const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
    if (linkErr || !link?.properties?.hashed_token) throw new Error(`order1: generateLink failed for ${authUserId}: ${linkErr?.message}`)
    const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
    if (verifyErr || !verified?.session) throw new Error(`order1: verifyOtp failed for ${authUserId}: ${verifyErr?.message}`)
    const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    await client.auth.setSession(verified.session)
    return client
  })()
  clientCache.set(authUserId, promise)
  return promise
}
async function clientForPortalUsername(username: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('portal_users').select('auth_user_id').ilike('username', username).maybeSingle()
  if (error || !row) throw new Error(`order1: portal_users "${username}" not found: ${error?.message}`)
  return clientForAuthUser(row.auth_user_id)
}

// QA-BUS-03, Rawalpindi -> Karachi, runs daily, real QA bookings exist
// on it already -- never mutated here, only read via routes_running_now.
const QA_ROUTE_RWP_KHI = '1004334c-33d6-4847-a7b7-4d884ee6d4de'
// A route with no run started today at all, for the "departed, not
// caught" side of the same assertion.
const QA_ROUTE_PESHAWAR_KARACHI = 'e3a42546-0b37-4944-b200-ea798cf0267c' // QA-BUS-01
const QA_VEHICLE_FOR_OFFER = '9a80087f-36ac-460f-8416-7421132cf833' // QA-BUS-02's vehicle, borrowed for an ephemeral trip-offer row only

test('order 1 item 1: a running QA route reports has_active_run and open seats', async () => {
  const rider = await clientForPortalUsername('qatestrider')
  const todayStart = new Date(); todayStart.setHours(6, 0, 0, 0)
  const { data: run, error: runErr } = await admin.from('route_runs')
    .insert({ route_id: QA_ROUTE_RWP_KHI, direction: 'outbound', started_at: todayStart.toISOString() })
    .select('id').single()
  expect(runErr).toBeNull()
  try {
    const { data, error } = await rider.rpc('routes_running_now', { p_route_ids: [QA_ROUTE_RWP_KHI, QA_ROUTE_PESHAWAR_KARACHI] })
    expect(error).toBeNull()
    const rows = (data ?? []) as { route_id: string; has_active_run: boolean; seats_available: number | null }[]
    const running = rows.find((r) => r.route_id === QA_ROUTE_RWP_KHI)
    const notRunning = rows.find((r) => r.route_id === QA_ROUTE_PESHAWAR_KARACHI)
    expect(running?.has_active_run).toBe(true)
    expect(running?.seats_available).toBeGreaterThan(0)
    expect(notRunning?.has_active_run).toBe(false)
  } finally {
    await admin.from('route_runs').delete().eq('id', run!.id)
  }
})

test('order 1 item 2: a same-day Rawalpindi->Chakwal car offer is visible to a rider and books in place', async () => {
  const { data: offer, error: offerErr } = await admin.from('vehicle_trip_offers').insert({
    vehicle_id: QA_VEHICLE_FOR_OFFER, origin: 'Rawalpindi', destination: 'Chakwal', classification: 'intercity',
    travel_date: new Date().toISOString().slice(0, 10), seats_available: 3, listed_fare_per_seat_pkr: 500, status: 'open',
  }).select('id').single()
  expect(offerErr).toBeNull()
  try {
    // There is no non-test fleet in production to borrow a vehicle
    // from (checked: zero rows for `fleets.is_test = false`), and
    // public_open_trip_offers correctly hides every is_test fleet's
    // offers from a bare anon call via fleet_hidden_from_public --
    // confirmed by reading that function, not guessed. qatestrider is
    // on qa_otp_allowlist, so it sees test-fleet data the same way a
    // real public visitor would see a real fleet's -- that's the
    // closest live equivalent to "a visitor sees this offer" today.
    const rider = await clientForPortalUsername('qatestrider')
    const { data, error } = await rider.rpc('public_open_trip_offers', { p_origin: 'Rawalpindi', p_destination: 'Chakwal', p_travel_date: new Date().toISOString().slice(0, 10) })
    expect(error).toBeNull()
    expect((data ?? []).some((o: { id: string }) => o.id === offer!.id)).toBe(true)

    // p_leg must be passed explicitly -- see the matching comment on
    // buses/page.tsx's own call site for why a 2-key call is ambiguous.
    const { error: bookErr } = await rider.rpc('book_trip_offer', { p_trip_offer_id: offer!.id, p_seats_requested: 1, p_leg: 'oneway' })
    expect(bookErr).toBeNull()
    // book_trip_offer (two-arg) writes vehicle_trip_bookings +
    // vehicle_trip_fare_offers, not ride_bookings -- both FK back to
    // this offer, so clear them before the offer itself in finally.
    await admin.from('vehicle_trip_bookings').delete().eq('trip_offer_id', offer!.id)
    await admin.from('vehicle_trip_fare_offers').delete().eq('trip_offer_id', offer!.id)
  } finally {
    await admin.from('vehicle_trip_offers').delete().eq('id', offer!.id)
  }
})
