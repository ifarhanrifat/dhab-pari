import { NextRequest, NextResponse } from 'next/server'
import { randomBytes } from 'crypto'
import { createAdminClient } from '@/lib/supabase/admin'
import { createClient } from '@/lib/supabase/server'

// Mints a short-lived, single-use token GupShup can hand to the system
// browser so a signed-in buyer reaches a portal link already logged in —
// see migration 1121's comment for the full why. Scoped to this one
// trusted origin exactly like /api/portal/login's own corsHeaders, since
// this mints something that can log someone in.
const GUPSHUP_ORIGIN = 'https://gupshup.dhabpari.com'

function corsHeaders(req: NextRequest): HeadersInit {
  const origin = req.headers.get('origin')
  if (origin !== GUPSHUP_ORIGIN) return {}
  return { 'Access-Control-Allow-Origin': GUPSHUP_ORIGIN, 'Access-Control-Allow-Credentials': 'true', 'Vary': 'Origin' }
}

export async function OPTIONS(req: NextRequest) {
  return new NextResponse(null, {
    status: 204,
    headers: { ...corsHeaders(req), 'Access-Control-Allow-Methods': 'POST, OPTIONS', 'Access-Control-Allow-Headers': 'Content-Type' },
  })
}

export async function POST(req: NextRequest) {
  const cors = corsHeaders(req)
  const json = (body: unknown, init?: ResponseInit) =>
    NextResponse.json(body, { ...init, headers: { ...(init?.headers ?? {}), ...cors } })

  // Caller's own GupShup session cookie (Domain=.dhabpari.com) rides
  // along on this fetch — this is what proves who's asking, not anything
  // in the request body.
  const supabase = await createClient()
  const { data: { user } } = await supabase.auth.getUser()
  if (!user?.email) {
    return json({ error: 'Sign in first.' }, { status: 401 })
  }

  const admin = createAdminClient()
  const { data: linkData, error: linkError } = await admin.auth.admin.generateLink({ type: 'magiclink', email: user.email })
  if (linkError || !linkData?.properties?.hashed_token) {
    return json({ error: 'Could not prepare handoff.' }, { status: 500 })
  }

  const token = randomBytes(24).toString('base64url')
  const { error: insertError } = await admin.from('portal_sso_handoffs').insert({ id: token, hashed_token: linkData.properties.hashed_token })
  if (insertError) {
    return json({ error: 'Could not prepare handoff.' }, { status: 500 })
  }

  return json({ token }, { status: 200 })
}
