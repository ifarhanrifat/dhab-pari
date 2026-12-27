import { randomInt, createHash, timingSafeEqual } from 'crypto'
import type { SupabaseClient } from '@supabase/supabase-js'

// S4, Dec 27 security review: replaces the old portal_users/admin_users
// password_reset_code columns, which had no attempt limit at all -- a
// 6-digit code could be brute-forced within its own 15-minute expiry.
// Backed by the verification_codes table (migration 1213), same shape as
// the QA-login codes in migration 1212: hashed, attempt-capped,
// rate-limited per account and per IP.

const CODE_TTL_MS = 15 * 60_000
const MAX_ATTEMPTS = 5
const MAX_PER_ACCOUNT_WINDOW_MS = 15 * 60_000
const MAX_PER_ACCOUNT = 5
const MAX_PER_IP_WINDOW_MS = 60 * 60_000
const MAX_PER_IP = 20

export type VerificationAccountType = 'portal_user' | 'admin_user'

function hashCode(code: string) {
  return createHash('sha256').update(code).digest('hex')
}

function hashesEqual(a: string, b: string) {
  const bufA = Buffer.from(a, 'hex')
  const bufB = Buffer.from(b, 'hex')
  if (bufA.length !== bufB.length) return false
  return timingSafeEqual(bufA, bufB)
}

// Returns the plaintext code to send, or null if rate-limited (caller
// should still respond with a generic success either way).
export async function issueVerificationCode(
  admin: SupabaseClient,
  purpose: string,
  accountType: VerificationAccountType,
  accountId: string,
  requestIp: string | null
): Promise<string | null> {
  const sinceAccount = new Date(Date.now() - MAX_PER_ACCOUNT_WINDOW_MS).toISOString()
  const { count: accountCount } = await admin.from('verification_codes')
    .select('id', { count: 'exact', head: true })
    .eq('purpose', purpose).eq('account_type', accountType).eq('account_id', accountId)
    .gte('created_at', sinceAccount)
  if ((accountCount ?? 0) >= MAX_PER_ACCOUNT) return null

  if (requestIp) {
    const sinceIp = new Date(Date.now() - MAX_PER_IP_WINDOW_MS).toISOString()
    const { count: ipCount } = await admin.from('verification_codes')
      .select('id', { count: 'exact', head: true })
      .eq('purpose', purpose).eq('request_ip', requestIp)
      .gte('created_at', sinceIp)
    if ((ipCount ?? 0) >= MAX_PER_IP) return null
  }

  const code = String(randomInt(100000, 1000000))
  await admin.from('verification_codes').insert({
    purpose,
    account_type: accountType,
    account_id: accountId,
    code_hash: hashCode(code),
    request_ip: requestIp,
    expires_at: new Date(Date.now() + CODE_TTL_MS).toISOString(),
  })
  return code
}

export async function verifyAndConsumeCode(
  admin: SupabaseClient,
  purpose: string,
  accountType: VerificationAccountType,
  accountId: string,
  code: string
): Promise<boolean> {
  const { data: row } = await admin.from('verification_codes')
    .select('id, code_hash, attempts, expires_at')
    .eq('purpose', purpose).eq('account_type', accountType).eq('account_id', accountId)
    .is('used_at', null)
    .order('created_at', { ascending: false })
    .limit(1)
    .maybeSingle()

  if (!row) return false
  if (new Date(row.expires_at).getTime() < Date.now()) return false
  if (row.attempts >= MAX_ATTEMPTS) return false

  if (!hashesEqual(row.code_hash, hashCode(code))) {
    await admin.from('verification_codes').update({ attempts: row.attempts + 1 }).eq('id', row.id)
    return false
  }

  await admin.from('verification_codes').update({ used_at: new Date().toISOString() }).eq('id', row.id)
  return true
}
