import { NextRequest, NextResponse } from 'next/server'
import { createAdminClient } from '@/lib/supabase/admin'
import { getEasyPaisaConfig, verifyReturnedFields } from '@/lib/payments/easypaisa'

// EasyPaisa's own redirect back (postBackURL above) — mirrors
// /api/webhooks/jazzcash exactly, including the gateway_events atomic
// idempotency guard (see that file's own comment for the full
// reasoning, including why the hash check runs before the insert — a
// forged callback must never be able to claim the real event_key).
// No admin session exists here, so this writes directly via the
// service-role client, with the verified hash as the real
// authorization boundary.
async function handleReturn(fields: Record<string, string>) {
  const config = getEasyPaisaConfig()
  const origin = `https://${process.env.NEXT_PUBLIC_DOMAIN?.trim() || 'dhabpari.com'}`
  const redirectTo = (status: 'success' | 'failed' | 'error') => NextResponse.redirect(`${origin}/admin/subscription?payment=${status}`)

  if (!config) return redirectTo('error')

  const txnRefNo = fields.orderRefNum
  if (!txnRefNo) return redirectTo('error')

  if (!verifyReturnedFields(fields, config.hashKey)) {
    console.error('easypaisa webhook: hash verification failed', txnRefNo)
    return redirectTo('error')
  }

  const admin = createAdminClient()

  const { error: insertError } = await admin.from('gateway_events').insert({
    provider: 'easypaisa', event_key: txnRefNo, raw_payload: fields,
  })
  if (insertError) {
    if (insertError.code === '23505') {
      const { data: existing } = await admin.from('gateway_events')
        .select('outcome').eq('provider', 'easypaisa').eq('event_key', txnRefNo).maybeSingle()
      if (existing?.outcome === 'paid' || existing?.outcome === 'already_paid') return redirectTo('success')
      if (existing?.outcome === 'failed') return redirectTo('failed')
      return redirectTo('error')
    }
    console.error('easypaisa webhook: failed to record gateway event', insertError)
    return redirectTo('error')
  }
  const markOutcome = (outcome: string, invoiceId?: string) =>
    admin.from('gateway_events').update({ processed_at: new Date().toISOString(), outcome, invoice_id: invoiceId ?? null })
      .eq('provider', 'easypaisa').eq('event_key', txnRefNo)

  const responseCode = fields.responseCode ?? fields.status

  const { data: invoice } = await admin.from('platform_invoices')
    .select('id, status, tenant_id')
    .eq('invoice_number', txnRefNo)
    .maybeSingle()
  if (!invoice) {
    console.error('easypaisa webhook: no invoice for orderRefNum', txnRefNo)
    await markOutcome('invoice_not_found')
    return redirectTo('error')
  }

  if (invoice.status === 'paid') {
    await markOutcome('already_paid', invoice.id)
    return redirectTo('success')
  }

  // '0000'/'00' is the commonly documented EasyPaisa success code family —
  // same caveat as jazzcash.ts: verify against live docs once real
  // credentials exist.
  if (responseCode !== '0000' && responseCode !== '00') {
    await markOutcome('failed', invoice.id)
    return redirectTo('failed')
  }

  await admin.from('platform_invoices').update({
    status: 'paid',
    paid_at: new Date().toISOString(),
    gateway_provider: 'easypaisa',
    gateway_reference: fields.transactionId || fields.orderRefNum,
  }).eq('id', invoice.id)

  await admin.from('platform_audit_log').insert({
    actor_platform_admin_id: null,
    actor_name: 'EasyPaisa (automated)',
    action: 'invoice_marked_paid',
    target_tenant_id: invoice.tenant_id,
    details: { invoice_id: invoice.id, gateway: 'easypaisa', reference: fields.transactionId || null },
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
