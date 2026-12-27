import { NextRequest, NextResponse } from 'next/server'
import { createAdminClient } from '@/lib/supabase/admin'
import { getClientIp, isTransportTrackRateLimited, logTransportTrackAttempt } from '@/lib/transportTrackRateLimit'
import { verifyAndConsumeCode } from '@/lib/verificationCodes'

// Server-side wrapper around cancel_ride_booking_by_ticket (1257), same
// reasoning and shared rate-limit windows as /api/transport/track/lookup
// -- a wrong-mobile guess against a cancel attempt counts against the
// same per-ticket/per-IP caps as a lookup guess would.
//
// A2, Dec 27 deep retest: ticket_no + mobile alone used to be enough to
// cancel someone else's booking (a village mobile number is often
// known or guessable). Now also requires the one-time code from
// /api/transport/track/request-cancel-code, sent to the booking's own
// portal_user account's registered email.
export async function POST(req: NextRequest) {
  let body: { ticket_no?: string; mobile?: string; reason?: string | null; code?: string }
  try {
    body = await req.json()
  } catch {
    return NextResponse.json({ error: 'Invalid request.' }, { status: 400 })
  }

  const ticketNo = body.ticket_no?.trim()
  const mobile = body.mobile?.trim()
  const reason = body.reason?.trim() || null
  const code = body.code?.trim()
  if (!ticketNo || !mobile || !code) {
    return NextResponse.json({ error: 'Invalid request.' }, { status: 400 })
  }

  const admin = createAdminClient()
  const ip = getClientIp(req)

  if (await isTransportTrackRateLimited(admin, ticketNo, ip)) {
    return NextResponse.json({ error: 'Too many attempts. Please wait a while and try again.' }, { status: 429 })
  }
  await logTransportTrackAttempt(admin, ticketNo, ip, 'cancel')

  const { data: booking } = await admin.from('ride_bookings').select('portal_user_id').eq('ticket_no', ticketNo).eq('passenger_mobile', mobile).maybeSingle()
  if (!booking) {
    return NextResponse.json({ error: 'No booking found for that ticket number and mobile number.' }, { status: 400 })
  }
  const codeOk = await verifyAndConsumeCode(admin, 'ticket_cancel', 'portal_user', booking.portal_user_id, code)
  if (!codeOk) {
    return NextResponse.json({ error: 'That code is wrong or has expired. Request a new one.' }, { status: 400 })
  }

  const { data, error } = await admin.rpc('cancel_ride_booking_by_ticket', { p_ticket_no: ticketNo, p_mobile: mobile, p_reason: reason })
  if (error) {
    // error.message is either our own RAISE EXCEPTION text (human-
    // written, safe to show) or raw Postgres machinery -- the client's
    // friendlyError() already tells the two apart and sanitizes the
    // latter, same as every other RPC call site in this codebase.
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
  return NextResponse.json({ data })
}
