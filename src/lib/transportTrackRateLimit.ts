import type { SupabaseClient } from '@supabase/supabase-js'

// Shared by /api/transport/track/lookup and /api/transport/track/cancel
// (F2's no-account ticket lookup/cancel). Two separate sliding windows,
// same two-window shape as /api/qa-login/request-code's account+IP
// caps: one keyed by ticket_no (someone guessing mobile numbers against
// ONE ticket), one keyed by IP (someone scanning many tickets). Picked
// loose enough that a real visitor re-checking their own ticket a few
// times never trips it -- this is about stopping automated guessing,
// not normal retries.
const MAX_ATTEMPTS_PER_TICKET_WINDOW = 8
const TICKET_WINDOW_MS = 15 * 60_000
const MAX_ATTEMPTS_PER_IP_WINDOW = 30
const IP_WINDOW_MS = 60 * 60_000

export function getClientIp(req: Request): string {
  return req.headers.get('x-forwarded-for')?.split(',')[0].trim() ?? req.headers.get('x-real-ip') ?? 'unknown'
}

// Returns true when the request is allowed to proceed. Checked BEFORE
// logAttempt -- a rejected request is never logged, so a caller already
// over the cap can't extend their own window by retrying.
export async function isTransportTrackRateLimited(admin: SupabaseClient, ticketNo: string, ip: string): Promise<boolean> {
  const ticketWindowStart = new Date(Date.now() - TICKET_WINDOW_MS).toISOString()
  const { count: ticketCount } = await admin.from('transport_track_attempts')
    .select('id', { count: 'exact', head: true })
    .eq('ticket_no', ticketNo).gte('created_at', ticketWindowStart)
  if ((ticketCount ?? 0) >= MAX_ATTEMPTS_PER_TICKET_WINDOW) return true

  const ipWindowStart = new Date(Date.now() - IP_WINDOW_MS).toISOString()
  const { count: ipCount } = await admin.from('transport_track_attempts')
    .select('id', { count: 'exact', head: true })
    .eq('request_ip', ip).gte('created_at', ipWindowStart)
  if ((ipCount ?? 0) >= MAX_ATTEMPTS_PER_IP_WINDOW) return true

  return false
}

export async function logTransportTrackAttempt(admin: SupabaseClient, ticketNo: string, ip: string, action: 'lookup' | 'cancel') {
  await admin.from('transport_track_attempts').insert({ ticket_no: ticketNo, request_ip: ip, action })
}
