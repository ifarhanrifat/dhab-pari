import type { SupabaseClient } from '@supabase/supabase-js'
import { getRequestIp } from './clientIp'

// A5 of the Dec 27 security retest: /api/geocode (the server-side Photon
// proxy) had no rate limit at all. Same sliding-window-by-IP shape as
// transportTrackRateLimit.ts's IP window -- there's no second dimension to
// key on here (no ticket_no equivalent), just "this IP is hitting Photon
// too much." 30/min is loose enough for someone dragging a map pin around
// while typing an address, tight enough to stop scraping.
const MAX_ATTEMPTS_PER_IP_WINDOW = 30
const IP_WINDOW_MS = 60_000

export function getClientIp(req: Request): string {
  return getRequestIp(req) ?? 'unknown'
}

// Checked BEFORE logGeocodeAttempt -- a rejected request is never logged,
// so a caller already over the cap can't extend their own window by
// retrying.
export async function isGeocodeRateLimited(admin: SupabaseClient, ip: string): Promise<boolean> {
  const windowStart = new Date(Date.now() - IP_WINDOW_MS).toISOString()
  const { count } = await admin.from('geocode_proxy_attempts')
    .select('id', { count: 'exact', head: true })
    .eq('request_ip', ip).gte('created_at', windowStart)
  return (count ?? 0) >= MAX_ATTEMPTS_PER_IP_WINDOW
}

export async function logGeocodeAttempt(admin: SupabaseClient, ip: string, mode: 'search' | 'reverse') {
  await admin.from('geocode_proxy_attempts').insert({ request_ip: ip, mode })
}
