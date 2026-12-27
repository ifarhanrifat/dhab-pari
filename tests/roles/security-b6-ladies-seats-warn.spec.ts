import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// B6, Dec 27 deep retest, relayed back after a context compaction:
// migration 1298 added owner-configurable ladies-only seats as a hard
// rejection; 1299 flips that to warn-not-block (Rizwan's standing rule
// for gender seating) -- the booking still goes through, and the RPC
// response carries ladies_seat_warning_seats for the frontend to toast
// immediately, plus a staff notice (same shape as the F4 adjacency
// notice). This verifies both halves with a real call: the seat still
// gets booked, and the warning only fires for the wrong gender.

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-b6-ladies-seats-warn: ${name} is not set — run via "npm run test:roles".`)
  return v
}

const SUPABASE_URL = requireEnv('NEXT_PUBLIC_SUPABASE_URL')
const ANON_KEY = requireEnv('NEXT_PUBLIC_SUPABASE_ANON_KEY')
const SERVICE_ROLE_KEY = requireEnv('SUPABASE_SERVICE_ROLE_KEY')

const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, { auth: { autoRefreshToken: false, persistSession: false } })

const clientCache = new Map<string, Promise<SupabaseClient>>()

async function clientForPortalUsername(username: string): Promise<SupabaseClient> {
  const cached = clientCache.get(username)
  if (cached) return cached
  const promise = (async () => {
    const { data: row, error } = await admin.from('portal_users').select('auth_user_id').ilike('username', username).maybeSingle()
    if (error || !row) throw new Error(`security-b6-ladies-seats-warn: portal_users "${username}" not found: ${error?.message}`)
    const { data: authUser, error: auErr } = await admin.auth.admin.getUserById(row.auth_user_id)
    if (auErr || !authUser?.user?.email) throw new Error(`security-b6-ladies-seats-warn: could not resolve auth email: ${auErr?.message}`)
    const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
    if (linkErr || !link?.properties?.hashed_token) throw new Error(`security-b6-ladies-seats-warn: generateLink failed: ${linkErr?.message}`)
    const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
    if (verifyErr || !verified?.session) throw new Error(`security-b6-ladies-seats-warn: verifyOtp failed: ${verifyErr?.message}`)
    const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    await client.auth.setSession(verified.session)
    return client
  })()
  clientCache.set(username, promise)
  return promise
}

const QA_BUS_01 = '7c87a90e-bc71-42dc-b059-c0c54d1946b8'
const QA_BUS_01_ROUTE = 'e3a42546-0b37-4944-b200-ea798cf0267c' // Peshawar -> Karachi, days_of_week [0,2,4,6]
const QASTAFFPESHAWAR_COUNTER_ID = 'e4e151c3-1dc0-4ba6-9f7a-339237492fac'
const LADIES_SEAT = 5

// Dec 29 2026 is a Tuesday (dow=2), one of this route's actual running days.
const travelDate = '2026-12-29'

test.describe('B6 warn-not-block: owner-configured ladies seats', () => {
  test.afterEach(async () => {
    await admin.from('vehicles').update({ ladies_seat_numbers: null }).eq('id', QA_BUS_01)
  })

  test('owner RPC sets the ladies-only seat list', async () => {
    const owner = await clientForPortalUsername('qadriverbus1')
    const { error } = await owner.rpc('set_vehicle_ladies_seats', { p_vehicle_id: QA_BUS_01, p_seat_numbers: [LADIES_SEAT] })
    expect(error).toBeFalsy()
    const { data: row } = await admin.from('vehicles').select('ladies_seat_numbers').eq('id', QA_BUS_01).single()
    expect(row!.ladies_seat_numbers).toEqual([LADIES_SEAT])
  })

  test('booking the ladies seat for a man still succeeds, but warns', async () => {
    await admin.from('vehicles').update({ ladies_seat_numbers: [LADIES_SEAT] }).eq('id', QA_BUS_01)
    const staff = await clientForPortalUsername('qastaffpeshawar')
    const { data, error } = await staff.rpc('record_manual_booking', {
      p_route_id: QA_BUS_01_ROUTE, p_travel_date: travelDate, p_seats: 1, p_passenger_name: 'B6 warn test (male on ladies seat)',
      p_total_amount_pkr: 3500, p_counter_id: QASTAFFPESHAWAR_COUNTER_ID, p_seat_numbers: [LADIES_SEAT],
      p_passengers: [{ full_name: 'B6 Warn Test', gender: 'male', is_free_child: false }],
      p_override_reason: 'B6 warn-not-block test',
    })
    try {
      // The real point of 1299: NOT rejected.
      expect(error).toBeFalsy()
      expect(data).toBeTruthy()
      const result = data as { id: string; ladies_seat_warning_seats?: number[] }
      expect(result.ladies_seat_warning_seats).toEqual([LADIES_SEAT])
      const { data: notice } = await admin.from('portal_notifications').select('id').eq('event_type', 'ladies_seat_warning').order('created_at', { ascending: false }).limit(1).maybeSingle()
      expect(notice).toBeTruthy()
    } finally {
      if (data) {
        const id = (data as { id: string }).id
        await admin.from('manual_ride_booking_passengers').delete().eq('manual_ride_booking_id', id)
        await admin.from('ride_booking_seat_numbers').delete().eq('manual_ride_booking_id', id)
        await admin.from('manual_ride_bookings').delete().eq('id', id)
      }
    }
  })

  test('booking the ladies seat for a woman succeeds with no warning', async () => {
    await admin.from('vehicles').update({ ladies_seat_numbers: [LADIES_SEAT] }).eq('id', QA_BUS_01)
    const staff = await clientForPortalUsername('qastaffpeshawar')
    const { data, error } = await staff.rpc('record_manual_booking', {
      p_route_id: QA_BUS_01_ROUTE, p_travel_date: travelDate, p_seats: 1, p_passenger_name: 'B6 warn test (female on ladies seat)',
      p_total_amount_pkr: 3500, p_counter_id: QASTAFFPESHAWAR_COUNTER_ID, p_seat_numbers: [LADIES_SEAT],
      p_passengers: [{ full_name: 'B6 No-Warn Test', gender: 'female', is_free_child: false }],
      p_override_reason: 'B6 warn-not-block test',
    })
    try {
      expect(error).toBeFalsy()
      const result = data as { id: string; ladies_seat_warning_seats?: number[] }
      expect(result.ladies_seat_warning_seats ?? []).toEqual([])
    } finally {
      if (data) {
        const id = (data as { id: string }).id
        await admin.from('manual_ride_booking_passengers').delete().eq('manual_ride_booking_id', id)
        await admin.from('ride_booking_seat_numbers').delete().eq('manual_ride_booking_id', id)
        await admin.from('manual_ride_bookings').delete().eq('id', id)
      }
    }
  })
})
