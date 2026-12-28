import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// B1, Dec 27 deep retest: "Late or departed trips still sellable" --
// migration 1297 closes the gap where record_manual_booking/
// record_manual_return_booking had no guard once today's run had
// actually completed (started_at + ended_at both set); the existing
// 1165 guards only covered "still mid-run" and "never started but
// overdue".

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-b1-sales-cutoff: ${name} is not set — run via "npm run test:roles".`)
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
    if (error || !row) throw new Error(`security-b1-sales-cutoff: portal_users "${username}" not found: ${error?.message}`)
    const { data: authUser, error: auErr } = await admin.auth.admin.getUserById(row.auth_user_id)
    if (auErr || !authUser?.user?.email) throw new Error(`security-b1-sales-cutoff: could not resolve auth email: ${auErr?.message}`)
    const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
    if (linkErr || !link?.properties?.hashed_token) throw new Error(`security-b1-sales-cutoff: generateLink failed: ${linkErr?.message}`)
    const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
    if (verifyErr || !verified?.session) throw new Error(`security-b1-sales-cutoff: verifyOtp failed: ${verifyErr?.message}`)
    const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    await client.auth.setSession(verified.session)
    return client
  })()
  clientCache.set(username, promise)
  return promise
}

const PK_ROUTE_RWP_KHI = '1004334c-33d6-4847-a7b7-4d884ee6d4de' // one-way, van, 08:00
const QASTAFFPESHAWAR_COUNTER_ID = 'e4e151c3-1dc0-4ba6-9f7a-339237492fac' // GT Road Terminal
// QA Lahore-Multan Express -- a different fleet from PK_ROUTE_RWP_KHI,
// so the two tests don't collide. Its real return_days_of_week
// ([0,2,4,6]) does NOT cover every day (this test caught that the hard
// way on a Monday) -- the return-leg test below temporarily widens it
// to include whatever "today" actually is, then restores it.
const LHE_MULTAN_ROUTE = '522b4fbc-9d6b-47dd-a9db-b88b74b5f53e'
const QAMULTANTERMINAL_COUNTER_ID = 'd05869cb-ba89-4af8-9acf-e28e0a4324da'
const today = new Date().toISOString().slice(0, 10)

test('B1: a counter sale is refused once today\'s outbound run has already completed', async () => {
  const staff = await clientForPortalUsername('qastaffpeshawar')
  // The real ghost-departure sweep may have already marked today's
  // 08:00 run as not_run (a different, equally valid rejection) if
  // nothing drove it for hours -- clear that first so this test
  // actually exercises the new completed-run guard, then restore it.
  const { data: existingDelay } = await admin.from('route_day_delays').select('*').eq('route_id', PK_ROUTE_RWP_KHI).eq('direction', 'outbound').eq('travel_date', today).maybeSingle()
  if (existingDelay) await admin.from('route_day_delays').delete().eq('route_id', PK_ROUTE_RWP_KHI).eq('direction', 'outbound').eq('travel_date', today)
  const { data: run, error: runErr } = await admin.from('route_runs').insert({
    route_id: PK_ROUTE_RWP_KHI, direction: 'outbound',
    started_at: new Date(Date.now() - 6 * 3600000).toISOString(), ended_at: new Date(Date.now() - 3600000).toISOString(),
  }).select('id').single()
  expect(runErr).toBeFalsy()
  try {
    const { data, error } = await staff.rpc('record_manual_booking', {
      p_route_id: PK_ROUTE_RWP_KHI, p_travel_date: today, p_seats: 1, p_passenger_name: 'B1 completed-run test',
      p_total_amount_pkr: 100, p_counter_id: QASTAFFPESHAWAR_COUNTER_ID, p_seat_numbers: [20], p_override_reason: 'B1 test',
    })
    expect(data).toBeFalsy()
    expect(error?.message).toMatch(/already completed today/i)
  } finally {
    await admin.from('route_runs').delete().eq('id', run!.id)
    if (existingDelay) await admin.from('route_day_delays').insert(existingDelay)
  }
})

test('B1: a counter return-leg sale is refused once today\'s return run has already completed', async () => {
  const staff = await clientForPortalUsername('qamultanterminal')
  const { data: existingDelay } = await admin.from('route_day_delays').select('*').eq('route_id', LHE_MULTAN_ROUTE).eq('direction', 'return').eq('travel_date', today).maybeSingle()
  if (existingDelay) await admin.from('route_day_delays').delete().eq('route_id', LHE_MULTAN_ROUTE).eq('direction', 'return').eq('travel_date', today)
  // The route's real return_days_of_week may not include today -- widen
  // it for the duration of this test so the completed-run guard this
  // test targets is actually what fires, not an unrelated day-of-week
  // rejection, then put the original array back.
  const todayDow = new Date().getDay()
  const { data: routeRow } = await admin.from('vehicle_routes').select('return_days_of_week').eq('id', LHE_MULTAN_ROUTE).single()
  const originalReturnDays: number[] = routeRow!.return_days_of_week
  if (!originalReturnDays.includes(todayDow)) {
    await admin.from('vehicle_routes').update({ return_days_of_week: [...originalReturnDays, todayDow] }).eq('id', LHE_MULTAN_ROUTE)
  }
  const { data: run, error: runErr } = await admin.from('route_runs').insert({
    route_id: LHE_MULTAN_ROUTE, direction: 'return',
    started_at: new Date(Date.now() - 2 * 3600000).toISOString(), ended_at: new Date(Date.now() - 3600000).toISOString(),
  }).select('id').single()
  expect(runErr).toBeFalsy()
  try {
    const { data, error } = await staff.rpc('record_manual_return_booking', {
      p_route_id: LHE_MULTAN_ROUTE, p_travel_date: today, p_seats: 1, p_passenger_name: 'B1 completed-return test',
      p_total_amount_pkr: 100, p_counter_id: QAMULTANTERMINAL_COUNTER_ID, p_seat_numbers: [21], p_override_reason: 'B1 test',
    })
    expect(data).toBeFalsy()
    expect(error?.message).toMatch(/already completed today.*return/i)
  } finally {
    await admin.from('route_runs').delete().eq('id', run!.id)
    if (existingDelay) await admin.from('route_day_delays').insert(existingDelay)
    if (!originalReturnDays.includes(todayDow)) {
      await admin.from('vehicle_routes').update({ return_days_of_week: originalReturnDays }).eq('id', LHE_MULTAN_ROUTE)
    }
  }
})
