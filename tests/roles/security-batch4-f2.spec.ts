import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// Dec 27 fix order, batch 4, F2: "Booking lookup without an account
// (ticket number + mobile shows ticket, allows cancel with refund
// tier shown)." Same direct-Supabase sign-in technique as the other
// security spec files.

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-batch4-f2: ${name} is not set — run via "npm run test:roles".`)
  return v
}

const SUPABASE_URL = requireEnv('NEXT_PUBLIC_SUPABASE_URL')
const ANON_KEY = requireEnv('NEXT_PUBLIC_SUPABASE_ANON_KEY')
const SERVICE_ROLE_KEY = requireEnv('SUPABASE_SERVICE_ROLE_KEY')

const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
const anon = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })

const clientCache = new Map<string, Promise<SupabaseClient>>()

async function clientForAuthUser(authUserId: string): Promise<SupabaseClient> {
  const cached = clientCache.get(authUserId)
  if (cached) return cached
  const promise = (async () => {
    const { data: authUser, error: auErr } = await admin.auth.admin.getUserById(authUserId)
    if (auErr || !authUser?.user?.email) throw new Error(`security-batch4-f2: could not resolve auth email for ${authUserId}: ${auErr?.message}`)
    const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
    if (linkErr || !link?.properties?.hashed_token) throw new Error(`security-batch4-f2: generateLink failed for ${authUserId}: ${linkErr?.message}`)
    const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
    if (verifyErr || !verified?.session) throw new Error(`security-batch4-f2: verifyOtp failed for ${authUserId}: ${verifyErr?.message}`)
    const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    await client.auth.setSession(verified.session)
    return client
  })()
  clientCache.set(authUserId, promise)
  return promise
}

async function clientForPortalUsername(username: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('portal_users').select('auth_user_id').ilike('username', username).maybeSingle()
  if (error || !row) throw new Error(`security-batch4-f2: portal_users "${username}" not found: ${error?.message}`)
  return clientForAuthUser(row.auth_user_id)
}

// QA Peshawar-Karachi Coaches fixtures (real, long-standing QA fleet).
// PK_ROUTE_RWP_KHI runs every day of the week with no route_refund_
// tiers of its own, so "tomorrow" (always >2h before its 08:00
// departure, at any time of day this suite runs) deterministically
// hits the flat 100%-refund branch of cancel_ride_booking_by_ticket.
const PK_VEHICLE_A = '328512ec-3c53-4c71-96f4-063ba9e36a3c'
const PK_ROUTE_RWP_KHI = '1004334c-33d6-4847-a7b7-4d884ee6d4de'
const tomorrow = new Date(Date.now() + 86400000).toISOString().slice(0, 10)
const TEST_MOBILE = '03001112222'

async function withPerOrderCommission<T>(vehicleId: string, fn: () => Promise<T>): Promise<T> {
  const { data: before } = await admin.from('vehicles').select('commission_mode').eq('id', vehicleId).single()
  await admin.from('vehicles').update({ commission_mode: 'per_order' }).eq('id', vehicleId)
  try {
    return await fn()
  } finally {
    await admin.from('vehicles').update({ commission_mode: before!.commission_mode }).eq('id', vehicleId)
  }
}

test('F2: a ticket lookup with the wrong mobile number is rejected', async () => {
  await withPerOrderCommission(PK_VEHICLE_A, async () => {
    const acctId = (await admin.rpc('ensure_vehicle_account', { p_vehicle_id: PK_VEHICLE_A })).data as string
    const { data: acctBefore } = await admin.from('accounts').select('opening_balance').eq('id', acctId).single()
    await admin.from('accounts').update({ opening_balance: 1000000 }).eq('id', acctId)
    try {
      const rider = await clientForPortalUsername('qatestrider')
      const { data: result, error } = await rider.rpc('place_ride_booking', {
        p_route_id: PK_ROUTE_RWP_KHI, p_travel_date: tomorrow, p_seats: 1,
        p_method: 'pay_at_boarding', p_proof_url: null, p_seat_numbers: [11],
        p_passenger_mobile: TEST_MOBILE,
      })
      expect(error).toBeFalsy()
      const bookingId = (result as { booking_id: string }).booking_id
      try {
        const { data: row } = await admin.from('ride_bookings').select('ticket_no').eq('id', bookingId).single()
        const { error: lookupErr } = await anon.rpc('lookup_ride_booking_by_ticket', { p_ticket_no: row!.ticket_no, p_mobile: '03009998888' })
        expect(lookupErr).toBeTruthy()
        expect(lookupErr?.message).toMatch(/no booking found/i)
        const { error: cancelErr } = await anon.rpc('cancel_ride_booking_by_ticket', { p_ticket_no: row!.ticket_no, p_mobile: '03009998888', p_reason: null })
        expect(cancelErr).toBeTruthy()
        expect(cancelErr?.message).toMatch(/no booking found/i)
      } finally {
        const { data: v } = await admin.from('ride_bookings').select('commission_voucher_id').eq('id', bookingId).single()
        if (v?.commission_voucher_id) await admin.from('vouchers').delete().eq('id', v.commission_voucher_id)
        await admin.from('ride_booking_seat_numbers').delete().eq('ride_booking_id', bookingId)
        await admin.from('ride_bookings').delete().eq('id', bookingId)
      }
    } finally {
      await admin.from('accounts').update({ opening_balance: acctBefore!.opening_balance }).eq('id', acctId)
    }
  })
})

test('F2: a correct ticket+mobile lookup shows the booking, and cancelling it applies the real refund tier', async () => {
  await withPerOrderCommission(PK_VEHICLE_A, async () => {
    const acctId = (await admin.rpc('ensure_vehicle_account', { p_vehicle_id: PK_VEHICLE_A })).data as string
    const { data: acctBefore } = await admin.from('accounts').select('opening_balance').eq('id', acctId).single()
    await admin.from('accounts').update({ opening_balance: 1000000 }).eq('id', acctId)
    try {
      const rider = await clientForPortalUsername('qatestrider')
      const { data: result, error } = await rider.rpc('place_ride_booking', {
        p_route_id: PK_ROUTE_RWP_KHI, p_travel_date: tomorrow, p_seats: 1,
        p_method: 'pay_at_boarding', p_proof_url: null, p_seat_numbers: [12],
        p_passenger_mobile: TEST_MOBILE,
      })
      expect(error).toBeFalsy()
      expect((result as { status: string }).status).toBe('confirmed')
      const bookingId = (result as { booking_id: string }).booking_id
      try {
        const { data: row } = await admin.from('ride_bookings').select('ticket_no, total_amount_pkr').eq('id', bookingId).single()
        // Mark the fare as already collected so cancel_ride_booking_by_
        // ticket's v_had_payment is true and refund_pct actually lands
        // on the row (mirrors cancel_ride_booking's own "nothing paid
        // yet, nothing to refund" gate) -- same setup-only admin write
        // pattern the M4/M5 tests in security-batch3b.spec.ts already use.
        await admin.from('ride_bookings').update({ fare_collected_at: new Date().toISOString() }).eq('id', bookingId)

        const { data: lookupData, error: lookupErr } = await anon.rpc('lookup_ride_booking_by_ticket', { p_ticket_no: row!.ticket_no, p_mobile: TEST_MOBILE })
        expect(lookupErr).toBeFalsy()
        const looked = lookupData as { status: string; can_cancel: boolean; refund_pct_if_cancelled_now: number; seats: number }
        expect(looked.status).toBe('confirmed')
        expect(looked.can_cancel).toBe(true)
        expect(looked.seats).toBe(1)
        // PK_ROUTE_RWP_KHI has no route_refund_tiers of its own and
        // "tomorrow" is always >2h before its 08:00 departure -- the
        // flat-fallback branch of the policy is 100%.
        expect(looked.refund_pct_if_cancelled_now).toBe(100)

        const { data: cancelData, error: cancelErr } = await anon.rpc('cancel_ride_booking_by_ticket', { p_ticket_no: row!.ticket_no, p_mobile: TEST_MOBILE, p_reason: 'F2 test cancel' })
        expect(cancelErr).toBeFalsy()
        expect((cancelData as { refund_pct: number }).refund_pct).toBe(100)

        const { data: after } = await admin.from('ride_bookings').select('status, refund_pct, refund_amount_pkr, cancellation_reason').eq('id', bookingId).single()
        expect(after?.status).toBe('cancelled')
        expect(Number(after?.refund_pct)).toBe(100)
        expect(Number(after?.refund_amount_pkr)).toBe(Number(row!.total_amount_pkr))
        expect(after?.cancellation_reason).toBe('F2 test cancel')

        // Already cancelled -- a second lookup must say so, not re-offer cancel.
        const { data: secondLookup } = await anon.rpc('lookup_ride_booking_by_ticket', { p_ticket_no: row!.ticket_no, p_mobile: TEST_MOBILE })
        expect((secondLookup as { can_cancel: boolean }).can_cancel).toBe(false)
      } finally {
        const { data: v } = await admin.from('ride_bookings').select('commission_voucher_id, gross_voucher_id').eq('id', bookingId).single()
        const originalIds = [v?.commission_voucher_id, v?.gross_voucher_id].filter((x): x is string => !!x)
        // ride_bookings references the original vouchers, and a reversal
        // voucher cross-references its original via reverses_voucher_id/
        // reversed_by_voucher_id -- delete the booking first (drops the
        // outside reference), then null the vouchers' own cross-links
        // before deleting them, so no FK ever points at a row mid-delete.
        await admin.from('ride_booking_seat_numbers').delete().eq('ride_booking_id', bookingId)
        await admin.from('ride_bookings').delete().eq('id', bookingId)
        if (originalIds.length > 0) {
          const { data: reversals } = await admin.from('vouchers').select('id').in('reverses_voucher_id', originalIds)
          const allIds = [...originalIds, ...(reversals ?? []).map((r) => r.id)]
          await admin.from('vouchers').update({ reverses_voucher_id: null, reversed_by_voucher_id: null }).in('id', allIds)
          await admin.from('vouchers').delete().in('id', allIds)
        }
      }
    } finally {
      await admin.from('accounts').update({ opening_balance: acctBefore!.opening_balance }).eq('id', acctId)
    }
  })
})
