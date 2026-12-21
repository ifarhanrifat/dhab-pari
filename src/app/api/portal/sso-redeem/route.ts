import { NextRequest, NextResponse } from 'next/server'
import { createAdminClient } from '@/lib/supabase/admin'
import { createClient } from '@/lib/supabase/server'

const HANDOFF_TTL_MS = 90_000

// Redeems a token minted by /api/portal/sso-handoff — see migration
// 1121's comment. Visited directly by the system browser (a plain GET
// navigation, not a fetch), so there's no CORS/origin check here; the
// token itself is what's trusted, and it's single-use.
function isSafeNext(next: string | null): next is string {
  if (!next) return false
  try {
    const u = new URL(next)
    return u.protocol === 'https:' && (u.hostname === 'dhabpari.com' || u.hostname.endsWith('.dhabpari.com'))
  } catch {
    return false
  }
}

export async function GET(req: NextRequest) {
  const token = req.nextUrl.searchParams.get('token')
  const next = req.nextUrl.searchParams.get('next')
  const fallback = isSafeNext(next) ? next : 'https://www.dhabpari.com/portal'

  if (!token) return NextResponse.redirect(fallback)

  const admin = createAdminClient()
  const cutoff = new Date(Date.now() - HANDOFF_TTL_MS).toISOString()
  const { data: claimed } = await admin.from('portal_sso_handoffs')
    .update({ used_at: new Date().toISOString() })
    .eq('id', token)
    .is('used_at', null)
    .gt('created_at', cutoff)
    .select('hashed_token')
    .maybeSingle()

  if (!claimed) return NextResponse.redirect(fallback)

  const supabase = await createClient()
  const { error } = await supabase.auth.verifyOtp({ token_hash: claimed.hashed_token, type: 'magiclink' })
  if (error) return NextResponse.redirect(fallback)

  return NextResponse.redirect(fallback)
}
