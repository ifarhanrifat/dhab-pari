import { NextRequest, NextResponse } from 'next/server'
import { createAdminClient } from '@/lib/supabase/admin'
import { getClientIp, isTransportTrackRateLimited, logTransportTrackAttempt } from '@/lib/transportTrackRateLimit'

// Server-side wrapper around lookup_ride_booking_by_ticket (1257) so the
// request has a real IP to rate-limit against -- a direct browser-to-
// Postgres RPC call has no IP visibility inside the function itself.
export async function POST(req: NextRequest) {
  let body: { ticket_no?: string; mobile?: string }
  try {
    body = await req.json()
  } catch {
    return NextResponse.json({ error: 'Invalid request.' }, { status: 400 })
  }

  const ticketNo = body.ticket_no?.trim()
  const mobile = body.mobile?.trim()
  if (!ticketNo || !mobile) {
    return NextResponse.json({ error: 'Invalid request.' }, { status: 400 })
  }

  const admin = createAdminClient()
  const ip = getClientIp(req)

  if (await isTransportTrackRateLimited(admin, ticketNo, ip)) {
    return NextResponse.json({ error: 'Too many attempts. Please wait a while and try again.' }, { status: 429 })
  }
  await logTransportTrackAttempt(admin, ticketNo, ip, 'lookup')

  const { data, error } = await admin.rpc('lookup_ride_booking_by_ticket', { p_ticket_no: ticketNo, p_mobile: mobile })
  if (error) {
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
  return NextResponse.json({ data })
}
