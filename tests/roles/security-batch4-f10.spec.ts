import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// F10, Dec 27 fix order: "Rider reschedule with first change free
// above an owner-set cutoff." Same direct-Supabase sign-in technique
// as the other security spec files (this file duplicates the small
// helper on purpose, matching the rest of this test suite's own
// precedent rather than introducing a shared lib).

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-batch4-f10: ${name} is not set — run via "npm run test:roles".`)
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
    if (auErr || !authUser?.user?.email) throw new Error(`security-batch4-f10: could not resolve auth email for ${authUserId}: ${auErr?.message}`)
    const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
    if (linkErr || !link?.properties?.hashed_token) throw new Error(`security-batch4-f10: generateLink failed for ${authUserId}: ${linkErr?.message}`)
    const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
    if (verifyErr || !verified?.session) throw new Error(`security-batch4-f10: verifyOtp failed for ${authUserId}: ${verifyErr?.message}`)
    const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    await client.auth.setSession(verified.session)
    return client
  })()
  clientCache.set(authUserId, promise)
  return promise
}

async function clientForPortalUsername(username: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('portal_users').select('auth_user_id').ilike('username', username).maybeSingle()
  if (error || !row) throw new Error(`security-batch4-f10: portal_users "${username}" not found: ${error?.message}`)
  return clientForAuthUser(row.auth_user_id)
}

const PK_ROUTE_PESHAWAR_KHI = '6ffbb14e-ff87-4087-b9ad-d97928c3a8a4'

// Dates on this route's own days_of_week (Sun/Tue/Thu/Sat = 0,2,4,6),
// scanned forward from a safe +3 days so every candidate's 14:00
// departure is comfortably more than the route's default 24h
// reschedule_cutoff_hours away from "now," regardless of what time of
// day this suite happens to run.
async function nextRunDates(count: number): Promise<string[]> {
  const { data: route } = await admin.from('vehicle_routes').select('days_of_week').eq('id', PK_ROUTE_PESHAWAR_KHI).single()
  const daysOfWeek: number[] = route!.days_of_week
  const dates: string[] = []
  for (let offset = 3; dates.length < count && offset < 30; offset++) {
    const d = new Date(Date.now() + offset * 86400000)
    if (daysOfWeek.includes(d.getDay())) dates.push(d.toISOString().slice(0, 10))
  }
  if (dates.length < count) throw new Error('security-batch4-f10: could not find enough run dates')
  return dates
}

test('F10: the first reschedule is free when made well before the cutoff, and a second reschedule carries a fee', async () => {
  const rider = await clientForPortalUsername('qatestrider')
  const { data: riderRow } = await admin.from('portal_users').select('id').ilike('username', 'qatestrider').single()
  const { data: route } = await admin.from('vehicle_routes').select('fare_per_seat_pkr, reschedule_fee_pkr').eq('id', PK_ROUTE_PESHAWAR_KHI).single()
  const baseFare = Number(route!.fare_per_seat_pkr)
  const feePkr = Number(route!.reschedule_fee_pkr)

  const [originalDate, newDate1, newDate2] = await nextRunDates(3)

  const { data: booking, error: insertErr } = await admin.from('ride_bookings').insert({
    route_id: PK_ROUTE_PESHAWAR_KHI, portal_user_id: riderRow!.id, travel_date: originalDate,
    seats: 1, total_amount_pkr: baseFare, status: 'confirmed', direction: 'outbound',
  }).select('id').single()
  expect(insertErr).toBeFalsy()
  const bookingId = booking!.id

  try {
    const { data: first, error: firstErr } = await rider.rpc('reschedule_ride_booking', { p_booking_id: bookingId, p_new_travel_date: newDate1 })
    expect(firstErr).toBeFalsy()
    expect(first.is_free).toBe(true)
    expect(Number(first.fee_pkr)).toBe(0)
    expect(first.reschedule_count).toBe(1)
    expect(Number(first.total_amount_pkr)).toBe(baseFare)

    const { data: second, error: secondErr } = await rider.rpc('reschedule_ride_booking', { p_booking_id: bookingId, p_new_travel_date: newDate2 })
    expect(secondErr).toBeFalsy()
    expect(second.is_free).toBe(false)
    expect(Number(second.fee_pkr)).toBe(feePkr)
    expect(second.reschedule_count).toBe(2)
    expect(Number(second.total_amount_pkr)).toBe(baseFare + feePkr)

    const { data: row } = await admin.from('ride_bookings').select('travel_date, reschedule_count, total_amount_pkr').eq('id', bookingId).single()
    expect(row!.travel_date).toBe(newDate2)
    expect(row!.reschedule_count).toBe(2)
    expect(Number(row!.total_amount_pkr)).toBe(baseFare + feePkr)
  } finally {
    await admin.from('ride_booking_seat_numbers').delete().eq('ride_booking_id', bookingId)
    await admin.from('ride_bookings').delete().eq('id', bookingId)
  }
})
