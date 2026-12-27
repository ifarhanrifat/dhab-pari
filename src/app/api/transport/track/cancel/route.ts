import { NextRequest, NextResponse } from 'next/server'
import { createAdminClient } from '@/lib/supabase/admin'
import { getClientIp, isTransportTrackRateLimited, logTransportTrackAttempt } from '@/lib/transportTrackRateLimit'

// Server-side wrapper around cancel_ride_booking_by_ticket (1257), same
// reasoning and shared rate-limit windows as /api/transport/track/lookup
// -- a wrong-mobile guess against a cancel attempt counts against the
// same per-ticket/per-IP caps as a lookup guess would.
export async function POST(req: NextRequest) {
  let body: { ticket_no?: string; mobile?: string; reason?: string | null }
  try {
    body = await req.json()
  } catch {
    return NextResponse.json({ error: 'Invalid request.' }, { status: 400 })
  }

  const ticketNo = body.ticket_no?.trim()
  const mobile = body.mobile?.trim()
  const reason = body.reason?.trim() || null
  if (!ticketNo || !mobile) {
    return NextResponse.json({ error: 'Invalid request.' }, { status: 400 })
  }

  const admin = createAdminClient()
  const ip = getClientIp(req)

  if (await isTransportTrackRateLimited(admin, ticketNo, ip)) {
    return NextResponse.json({ error: 'Too many attempts. Please wait a while and try again.' }, { status: 429 })
  }
  await logTransportTrackAttempt(admin, ticketNo, ip, 'cancel')

  const { data, error } = await admin.rpc('cancel_ride_booking_by_ticket', { p_ticket_no: ticketNo, p_mobile: mobile, p_reason: reason })
  if (error) {
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
  return NextResponse.json({ data })
}
