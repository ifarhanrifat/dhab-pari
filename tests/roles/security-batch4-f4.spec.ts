import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// F4, Dec 27 fix order: "Warn (don't block) when a single traveller's
// seat lands next to a different, single-traveller, opposite-gender
// booking." Tests the shared route_seat_adjacency_conflicts() helper
// directly against synthetic seat rows (fast, deterministic) rather
// than driving the full place_ride_booking flow, since that helper is
// exactly what both place_ride_booking/book_standalone_return_seat
// and the staff chalan view call to decide whether to warn. Same
// direct-Supabase sign-in technique as the other security spec files.

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-batch4-f4: ${name} is not set — run via "npm run test:roles".`)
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
    if (auErr || !authUser?.user?.email) throw new Error(`security-batch4-f4: could not resolve auth email for ${authUserId}: ${auErr?.message}`)
    const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
    if (linkErr || !link?.properties?.hashed_token) throw new Error(`security-batch4-f4: generateLink failed for ${authUserId}: ${linkErr?.message}`)
    const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
    if (verifyErr || !verified?.session) throw new Error(`security-batch4-f4: verifyOtp failed for ${authUserId}: ${verifyErr?.message}`)
    const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    await client.auth.setSession(verified.session)
    return client
  })()
  clientCache.set(authUserId, promise)
  return promise
}

async function clientForPortalUsername(username: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('portal_users').select('auth_user_id').ilike('username', username).maybeSingle()
  if (error || !row) throw new Error(`security-batch4-f4: portal_users "${username}" not found: ${error?.message}`)
  return clientForAuthUser(row.auth_user_id)
}

const PK_ROUTE_PESHAWAR_KHI = '6ffbb14e-ff87-4087-b9ad-d97928c3a8a4'
// High, unlikely-to-collide seat numbers so this never races a real
// booking on the same route/date — route_seat_adjacency_conflicts
// doesn't check vehicle capacity, only seat_number adjacency.
const SEAT_A = 97, SEAT_B = 98, SEAT_C = 99, SEAT_D = 100

test('F4: adjacent single-traveller, opposite-gender bookings are flagged — a same-booking mixed-gender pair is not', async () => {
  const rider = await clientForPortalUsername('qatestrider')
  const { data: riderA } = await admin.from('portal_users').select('id').ilike('username', 'qatestrider').single()
  const { data: riderB } = await admin.from('portal_users').select('id').ilike('username', 'qatestrider2').single()
  const travelDate = new Date(Date.now() + 25 * 86400000).toISOString().slice(0, 10)

  const bookingIds: string[] = []

  try {
    const { data: bookingA, error: errA } = await admin.from('ride_bookings').insert({
      route_id: PK_ROUTE_PESHAWAR_KHI, portal_user_id: riderA!.id, travel_date: travelDate,
      seats: 1, total_amount_pkr: 100, status: 'confirmed', direction: 'outbound',
    }).select('id').single()
    expect(errA).toBeFalsy()
    bookingIds.push(bookingA!.id)
    await admin.from('ride_booking_seat_numbers').insert({
      ride_booking_id: bookingA!.id, route_id: PK_ROUTE_PESHAWAR_KHI, travel_date: travelDate, direction: 'outbound',
      seat_number: SEAT_A, board_order: -1, alight_order: 2000000000, gender: 'male',
    })

    const { data: bookingB, error: errB } = await admin.from('ride_bookings').insert({
      route_id: PK_ROUTE_PESHAWAR_KHI, portal_user_id: riderB!.id, travel_date: travelDate,
      seats: 1, total_amount_pkr: 100, status: 'confirmed', direction: 'outbound',
    }).select('id').single()
    expect(errB).toBeFalsy()
    bookingIds.push(bookingB!.id)
    await admin.from('ride_booking_seat_numbers').insert({
      ride_booking_id: bookingB!.id, route_id: PK_ROUTE_PESHAWAR_KHI, travel_date: travelDate, direction: 'outbound',
      seat_number: SEAT_B, board_order: -1, alight_order: 2000000000, gender: 'female',
    })

    // A 2-seat booking, mixed gender within ITSELF -- party_seats = 2
    // on both sides, so this must never be flagged even though the
    // seats are adjacent and genders differ.
    const { data: bookingC, error: errC } = await admin.from('ride_bookings').insert({
      route_id: PK_ROUTE_PESHAWAR_KHI, portal_user_id: riderA!.id, travel_date: travelDate,
      seats: 2, total_amount_pkr: 200, status: 'confirmed', direction: 'outbound',
    }).select('id').single()
    expect(errC).toBeFalsy()
    bookingIds.push(bookingC!.id)
    await admin.from('ride_booking_seat_numbers').insert([
      { ride_booking_id: bookingC!.id, route_id: PK_ROUTE_PESHAWAR_KHI, travel_date: travelDate, direction: 'outbound', seat_number: SEAT_C, board_order: -1, alight_order: 2000000000, gender: 'male' },
      { ride_booking_id: bookingC!.id, route_id: PK_ROUTE_PESHAWAR_KHI, travel_date: travelDate, direction: 'outbound', seat_number: SEAT_D, board_order: -1, alight_order: 2000000000, gender: 'female' },
    ])

    const { data: conflicts, error: confErr } = await rider.rpc('route_seat_adjacency_conflicts', {
      p_route_id: PK_ROUTE_PESHAWAR_KHI, p_travel_date: travelDate, p_direction: 'outbound',
    })
    expect(confErr).toBeFalsy()
    const pairs = (conflicts as { seat_number: number; other_seat_number: number }[]).map((c) => [c.seat_number, c.other_seat_number].sort((x, y) => x - y).join('-'))

    // True positive: two different single-traveller bookings, adjacent, opposite gender.
    expect(pairs).toContain(`${SEAT_A}-${SEAT_B}`)
    // False-positive guard: the same booking's own two adjacent mixed-gender seats are never flagged.
    expect(pairs).not.toContain(`${SEAT_C}-${SEAT_D}`)
  } finally {
    for (const id of bookingIds) {
      await admin.from('ride_booking_seat_numbers').delete().eq('ride_booking_id', id)
      await admin.from('ride_bookings').delete().eq('id', id)
    }
  }
})
