import { NextRequest, NextResponse } from 'next/server'
import { createAdminClient } from '@/lib/supabase/admin'
import { getJazzCashConfig, verifyReturnedFields } from '@/lib/payments/jazzcash'

// JazzCash's own redirect back from the Hosted Checkout Page (pp_ReturnURL
// above) — no admin session exists here at all, so this bypasses the
// gated platform_mark_invoice_paid RPC entirely and writes directly via
// the service-role client. The verified pp_SecureHash (recomputed
// server-side with the integrity salt JazzCash never sees) is the real
// authorization boundary here, equivalent in spirit to is_platform_admin()
// for every other platform_* mutation.
//
// Idempotent, atomically: gateway_events.(provider, event_key) is
// unique, and the raw event is inserted there BEFORE anything else runs
// — a conflict means this exact callback was already handled, so this
// looks up what happened last time and returns that outcome instead of
// re-running the payment logic. The invoice.status==='paid' check below
// still exists as a second, independent guard (e.g. the invoice was
// marked paid some other way between two different txnRefNo callbacks),
// not as the only line of defense against a double-processed callback.
//
// The secure-hash check runs BEFORE that insert, not after: event_key
// is the real invoice's txnRefNo, so a forged callback that claimed it
// first would permanently block the real, validly-signed callback for
// the same invoice from ever being recorded. An unsigned/invalid
// callback is rejected without writing to gateway_events at all.
async function handleReturn(fields: Record<string, string>) {
  const config = getJazzCashConfig()
  if (!config) {
    return NextResponse.redirect('https://' + (process.env.NEXT_PUBLIC_DOMAIN?.trim() || 'dhabpari.com') + '/admin/subscription?payment=error')
  }

  const origin = `https://${process.env.NEXT_PUBLIC_DOMAIN?.trim() || 'dhabpari.com'}`
  const redirectTo = (status: 'success' | 'failed' | 'error') => NextResponse.redirect(`${origin}/admin/subscription?payment=${status}`)

  const txnRefNo = fields.pp_TxnRefNo
  if (!txnRefNo) return redirectTo('error')

  if (!verifyReturnedFields(fields, config.integritySalt)) {
    console.error('jazzcash webhook: secure hash verification failed', txnRefNo)
    return redirectTo('error')
  }

  const admin = createAdminClient()

  const { error: insertError } = await admin.from('gateway_events').insert({
    provider: 'jazzcash', event_key: txnRefNo, raw_payload: fields,
  })
  if (insertError) {
    if (insertError.code === '23505') {
      const { data: existing } = await admin.from('gateway_events')
        .select('outcome').eq('provider', 'jazzcash').eq('event_key', txnRefNo).maybeSingle()
      if (existing?.outcome === 'paid' || existing?.outcome === 'already_paid') return redirectTo('success')
      if (existing?.outcome === 'failed') return redirectTo('failed')
      return redirectTo('error')
    }
    console.error('jazzcash webhook: failed to record gateway event', insertError)
    return redirectTo('error')
  }
  const markOutcome = (outcome: string, invoiceId?: string) =>
    admin.from('gateway_events').update({ processed_at: new Date().toISOString(), outcome, invoice_id: invoiceId ?? null })
      .eq('provider', 'jazzcash').eq('event_key', txnRefNo)

  const responseCode = fields.pp_ResponseCode

  const { data: invoice } = await admin.from('platform_invoices')
    .select('id, status, tenant_id')
    .eq('invoice_number', txnRefNo)
    .maybeSingle()
  if (!invoice) {
    console.error('jazzcash webhook: no invoice for txnRefNo', txnRefNo)
    await markOutcome('invoice_not_found')
    return redirectTo('error')
  }

  // Already settled — most likely a duplicate callback. Treat as success
  // either way rather than erroring on something already resolved.
  if (invoice.status === 'paid') {
    await markOutcome('already_paid', invoice.id)
    return redirectTo('success')
  }

  // '000' is JazzCash's documented success code for this API.
  if (responseCode !== '000') {
    await markOutcome('failed', invoice.id)
    return redirectTo('failed')
  }

  await admin.from('platform_invoices').update({
    status: 'paid',
    paid_at: new Date().toISOString(),
    gateway_provider: 'jazzcash',
    gateway_reference: fields.pp_RetreivalReferenceNo || fields.pp_TxnRefNo,
  }).eq('id', invoice.id)

  await admin.from('platform_audit_log').insert({
    actor_platform_admin_id: null,
    actor_name: 'JazzCash (automated)',
    action: 'invoice_marked_paid',
    target_tenant_id: invoice.tenant_id,
    details: { invoice_id: invoice.id, gateway: 'jazzcash', reference: fields.pp_RetreivalReferenceNo || null },
  })

  await markOutcome('paid', invoice.id)
  return redirectTo('success')
}

export async function POST(req: NextRequest) {
  const form = await req.formData()
  const fields: Record<string, string> = {}
  form.forEach((value, key) => { fields[key] = String(value) })
  return handleReturn(fields)
}

export async function GET(req: NextRequest) {
  const fields: Record<string, string> = {}
  req.nextUrl.searchParams.forEach((value, key) => { fields[key] = value })
  return handleReturn(fields)
}
