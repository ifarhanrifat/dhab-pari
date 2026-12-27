import { NextRequest, NextResponse } from 'next/server'
import { createAdminClient } from '@/lib/supabase/admin'
import { getClientIp, isTransportTrackRateLimited, logTransportTrackAttempt } from '@/lib/transportTrackRateLimit'
import { issueVerificationCode } from '@/lib/verificationCodes'
import { sendEmail } from '@/lib/email/resend'

// A2, Dec 27 deep retest: cancel_ride_booking_by_ticket used to be
// reachable by anyone who could compute a ticket number and guess a
// mobile number (both now harder after migrations 1295/1296, but
// mobile numbers are still often known in a village). Cancelling now
// needs a one-time code too. Every ride_bookings row has a NOT NULL
// portal_user_id (even a no-login "book as guest" ticket is still
// placed by a real portal_user account under the hood), so the code
// goes to that account's own registered email -- same
// issueVerificationCode library as the signed-in reset/change flows,
// purpose 'ticket_cancel'.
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
  await logTransportTrackAttempt(admin, ticketNo, ip, 'cancel')

  // Generic "we've sent a code if that's valid" response either way,
  // below — never reveal whether the ticket/mobile pair exists.
  const { data: booking } = await admin.from('ride_bookings')
    .select('id, portal_user_id, status, boarded_at')
    .eq('ticket_no', ticketNo).eq('passenger_mobile', mobile)
    .maybeSingle()

  if (booking && booking.status !== 'cancelled' && booking.status !== 'rejected' && !booking.boarded_at) {
    const { data: portalUser } = await admin.from('portal_users').select('email').eq('id', booking.portal_user_id).maybeSingle()
    if (portalUser?.email) {
      const code = await issueVerificationCode(admin, 'ticket_cancel', 'portal_user', booking.portal_user_id, ip)
      if (code) {
        try {
          await sendEmail({
            to: portalUser.email,
            subject: `Your dhab-pari cancellation code: ${code}`,
            html: `<p>Use this code to cancel ticket <strong>${ticketNo}</strong>:</p><p style="font-size:24px;font-weight:bold;letter-spacing:4px;">${code}</p><p>This code expires in 15 minutes. If you didn't request this, you can ignore this email.</p>`,
          })
        } catch (err) {
          console.error('request-cancel-code: email send failed', err)
        }
      }
    }
  }

  return NextResponse.json({ success: true })
}
