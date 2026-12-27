import { test, expect } from '@playwright/test'
import { createClient } from '@supabase/supabase-js'

// Migration 1159 revoked EXECUTE from PUBLIC/anon project-wide for
// every function not on its deliberate allowlist
// (scripts/public-function-allowlist.json), since a bare CREATE
// FUNCTION always defaults to PUBLIC execute. Several of this
// session's DROP-and-recreate migrations (1240, 1268, 1283, 1284)
// silently undid that for the functions they touched, since a fresh
// CREATE FUNCTION resets the grant. Migration 1286 restores the 1159
// rule for all four. None of these four are on the allowlist, and
// none should ever be callable without a real signed-in session.

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-anon-grants: ${name} is not set — run via "npm run test:roles".`)
  return v
}

const SUPABASE_URL = requireEnv('NEXT_PUBLIC_SUPABASE_URL')
const ANON_KEY = requireEnv('NEXT_PUBLIC_SUPABASE_ANON_KEY')

const anon = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })

test('anon cannot call place_ride_booking at all', async () => {
  const { data, error } = await anon.rpc('place_ride_booking', {
    p_route_id: '00000000-0000-0000-0000-000000000000', p_travel_date: '2027-01-01', p_seats: 1,
    p_method: 'pay_at_boarding', p_proof_url: null, p_board_stop_id: null, p_alight_stop_id: null,
    p_seat_numbers: null, p_board_lat: null, p_board_lng: null, p_passenger_name: null,
    p_passenger_mobile: null, p_trip_group_id: null, p_seat_type: null, p_passenger_genders: null,
  })
  expect(data).toBeFalsy()
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/permission denied/i)
})

test('anon cannot call book_standalone_return_seat at all', async () => {
  const { data, error } = await anon.rpc('book_standalone_return_seat', {
    p_route_id: '00000000-0000-0000-0000-000000000000', p_travel_date: '2027-01-01', p_board_stop_id: null,
    p_method: 'pay_at_boarding', p_proof_url: null, p_seat_number: 1, p_passenger_name: null,
    p_passenger_mobile: null, p_trip_group_id: null, p_passenger_gender: null,
  })
  expect(data).toBeFalsy()
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/permission denied/i)
})

test('anon cannot call record_manual_return_booking at all', async () => {
  const { data, error } = await anon.rpc('record_manual_return_booking', {
    p_route_id: '00000000-0000-0000-0000-000000000000', p_travel_date: '2027-01-01', p_seats: 1,
    p_passenger_name: 'x', p_total_amount_pkr: 1, p_counter_id: '00000000-0000-0000-0000-000000000000',
    p_passenger_mobile: '03000000000', p_payment_method: 'cash', p_board_stop_id: null,
    p_seat_numbers: null, p_emergency_contact_phone: null, p_passengers: null, p_outbound_leg_of: null,
    p_discount_pct: null, p_discount_value: null, p_override_reason: null,
  })
  expect(data).toBeFalsy()
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/permission denied/i)
})

test('anon cannot call reschedule_ride_booking at all', async () => {
  const { data, error } = await anon.rpc('reschedule_ride_booking', {
    p_booking_id: '00000000-0000-0000-0000-000000000000', p_new_travel_date: '2027-01-01',
    p_board_stop_id: null, p_alight_stop_id: null, p_clear_stops: false, p_seat_numbers: null,
  })
  expect(data).toBeFalsy()
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/permission denied/i)
})
