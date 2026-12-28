'use client'

// F2, Dec 27 fix order: "Booking lookup without an account (ticket
// number + mobile shows ticket, allows cancel with refund tier
// shown)." A rider who booked without logging in, or just doesn't want
// to sign in again, has no other way to see or cancel their booking.
// Backed by lookup_ride_booking_by_ticket / cancel_ride_booking_by_
// ticket (1257) -- exact ticket_no + passenger_mobile match is the
// authorization here, there being no portal session to check instead.

import { useState } from 'react'
import { toast } from 'sonner'
import { Ticket, Loader2, Search } from 'lucide-react'
import { friendlyError } from '@/lib/errors'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { formatUrduTime12 } from '@/lib/urduFormat'
import { RouteLabel } from '@/components/transport/RouteLabel'

interface LookupResult {
  booking_id: string; ticket_no: string; status: string; direction: string
  origin: string; origin_ur: string | null; destination: string; destination_ur: string | null
  departure_time: string | null; travel_date: string; seats: number; amount_pkr: number
  passenger_name: string | null; boarded_at: string | null; dropped_off_at: string | null
  can_cancel: boolean; refund_pct_if_cancelled_now: number | null
  refund_pct: number | null; refund_amount_pkr: number | null; cancellation_reason: string | null
}

function fmt(n: number) { return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 }) }
// Section 4, Dec 28 design pass: this ticket lookup showed the raw
// time-column string ("08:00:00"), seconds included.
function fmtTimeEn(t: string | null) {
  if (!t) return null
  const [h, m] = t.split(':')
  const hour = Number(h)
  const ampm = hour >= 12 ? 'PM' : 'AM'
  const h12 = hour % 12 === 0 ? 12 : hour % 12
  return `${h12}:${m} ${ampm}`
}
function fmtTime(t: string | null, isUrdu: boolean) {
  if (!t) return null
  return isUrdu ? formatUrduTime12(t) : fmtTimeEn(t)
}

export default function TrackTicketPage() {
  const { t, isUrdu } = useLocale()
  const nm = (en: string, ur: string | null) => (isUrdu && ur ? ur : en)

  const [ticketNo, setTicketNo] = useState('')
  const [mobile, setMobile] = useState('')
  const [looking, setLooking] = useState(false)
  const [result, setResult] = useState<LookupResult | null>(null)
  const [confirming, setConfirming] = useState(false)
  const [reason, setReason] = useState('')
  const [cancelling, setCancelling] = useState(false)
  const [codeRequested, setCodeRequested] = useState(false)
  const [requestingCode, setRequestingCode] = useState(false)
  const [cancelCode, setCancelCode] = useState('')

  const lookup = async () => {
    if (!ticketNo.trim() || !mobile.trim()) return
    setLooking(true)
    const res = await fetch('/api/transport/track/lookup', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ ticket_no: ticketNo.trim(), mobile: mobile.trim() }),
    })
    const body = await res.json()
    setLooking(false)
    if (!res.ok) { toast.error(friendlyError({ message: body.error }, undefined, isUrdu)); setResult(null); return }
    setResult(body.data as LookupResult)
    setConfirming(false)
  }

  const requestCancelCode = async () => {
    if (!result) return
    setRequestingCode(true)
    await fetch('/api/transport/track/request-cancel-code', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ ticket_no: result.ticket_no, mobile: mobile.trim() }),
    })
    setRequestingCode(false)
    setCodeRequested(true)
    toast.success(t('tl.cancelCodeSentToast'))
  }

  const cancel = async () => {
    if (!result) return
    setCancelling(true)
    const res = await fetch('/api/transport/track/cancel', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ ticket_no: result.ticket_no, mobile: mobile.trim(), reason: reason.trim() || null, code: cancelCode.trim() }),
    })
    const body = await res.json()
    setCancelling(false)
    if (!res.ok) { toast.error(friendlyError({ message: body.error }, undefined, isUrdu)); return }
    const result_ = body.data as { refund_pct: number | null }
    toast.success(t('tl.cancelSuccessTitle'))
    setConfirming(false); setCodeRequested(false); setCancelCode('')
    setResult((prev) => (prev ? { ...prev, status: 'cancelled', refund_pct: result_.refund_pct, can_cancel: false } : prev))
  }

  return (
    <div className="max-w-2xl mx-auto px-4 py-8" dir={isUrdu ? 'rtl' : 'ltr'}>
      <h1 className="font-heading text-[22px] font-bold text-dp-primary flex items-center gap-2 mb-1"><Ticket size={22} /> {t('tl.pageTitle')}</h1>
      <p className="font-sans text-[13.5px] text-dp-on-surface-variant mb-5">{t('tl.pageSubtitle')}</p>

      {!result && (
        <div className="bg-white border border-dp-outline-variant rounded-xl p-4 flex flex-col gap-2.5">
          <div>
            <label className="block font-sans text-[12px] font-semibold text-dp-on-surface-variant mb-1">{t('tl.ticketNoLabel')}</label>
            <input value={ticketNo} onChange={(e) => setTicketNo(e.target.value)} placeholder={t('tl.ticketNoPlaceholder')} className="input-field w-full ltr-num" />
          </div>
          <div>
            <label className="block font-sans text-[12px] font-semibold text-dp-on-surface-variant mb-1">{t('tl.mobileLabel')}</label>
            <input value={mobile} onChange={(e) => setMobile(e.target.value)} placeholder={t('tl.mobilePlaceholder')} className="input-field w-full ltr-num" />
          </div>
          <button onClick={lookup} disabled={looking || !ticketNo.trim() || !mobile.trim()}
            className="flex items-center justify-center gap-1.5 px-4 py-2.5 bg-dp-secondary disabled:bg-dp-secondary/40 text-white rounded-lg font-sans text-[13px] font-bold cursor-pointer disabled:cursor-not-allowed">
            {looking ? <Loader2 size={14} className="animate-spin" /> : <Search size={14} />} {looking ? t('tl.lookingUp') : t('tl.lookupBtn')}
          </button>
        </div>
      )}

      {result && (
        <div className="bg-white border border-dp-outline-variant rounded-xl p-4 flex flex-col gap-2.5 mt-1">
          <p className="font-sans text-[14px] font-bold text-dp-on-surface"><RouteLabel from={nm(result.origin, result.origin_ur)} to={nm(result.destination, result.destination_ur)} /></p>
          <p className="font-sans text-[12.5px] text-dp-on-surface-variant ltr-num">{result.ticket_no} · {result.travel_date}{result.departure_time ? ` · ${fmtTime(result.departure_time, isUrdu)}` : ''}</p>

          <div className="grid grid-cols-2 gap-2 mt-1">
            <div><p className="font-sans text-[11px] text-dp-on-surface-variant">{t('tl.statusLabel')}</p><p className="font-sans text-[13px] font-semibold capitalize">{result.status}</p></div>
            <div><p className="font-sans text-[11px] text-dp-on-surface-variant">{t('tl.seatsLabel')}</p><p className="font-sans text-[13px] font-semibold ltr-num">{result.seats}</p></div>
            <div><p className="font-sans text-[11px] text-dp-on-surface-variant">{t('tl.amountLabel')}</p><p className="font-sans text-[13px] font-semibold ltr-num">₨{fmt(result.amount_pkr)}</p></div>
            {result.passenger_name && <div><p className="font-sans text-[11px] text-dp-on-surface-variant">{t('tl.passengerLabel')}</p><p className="font-sans text-[13px] font-semibold"><bdi>{result.passenger_name}</bdi></p></div>}
          </div>

          {result.status === 'cancelled' && (
            <p className="font-sans text-[12.5px] text-dp-on-surface-variant bg-[#f1f5f9] rounded-lg px-3 py-2 mt-1">
              {result.refund_pct == null ? t('tl.alreadyCancelled') : result.refund_pct <= 0 ? t('mb.refundNone')
                : result.refund_pct >= 100 ? t('mb.refundFull').replace('{amount}', fmt(result.refund_amount_pkr ?? 0))
                : t('mb.refundPartial').replace('{pct}', String(Math.round(result.refund_pct))).replace('{amount}', fmt(result.refund_amount_pkr ?? 0))}
            </p>
          )}
          {result.status === 'rejected' && <p className="font-sans text-[12.5px] text-dp-on-surface-variant bg-[#f1f5f9] rounded-lg px-3 py-2 mt-1">{t('tl.alreadyDeclined')}</p>}
          {result.boarded_at && !result.dropped_off_at && <p className="font-sans text-[12.5px] text-dp-on-surface-variant bg-[#f1f5f9] rounded-lg px-3 py-2 mt-1">{t('tl.boardedNote')}</p>}
          {result.dropped_off_at && <p className="font-sans text-[12.5px] text-dp-on-surface-variant bg-[#f1f5f9] rounded-lg px-3 py-2 mt-1">{t('tl.completedNote')}</p>}

          {result.can_cancel && result.status === 'confirmed' && result.refund_pct_if_cancelled_now != null && (
            <p className="font-sans text-[12.5px] text-amber-800 bg-amber-50 border border-amber-200 rounded-lg px-3 py-2 mt-1">
              {result.refund_pct_if_cancelled_now <= 0 ? t('tl.refundIfCancelledNowNone')
                : result.refund_pct_if_cancelled_now >= 100 ? t('tl.refundIfCancelledNowFull')
                : t('tl.refundIfCancelledNow').replace('{pct}', String(Math.round(result.refund_pct_if_cancelled_now))).replace('{amount}', fmt(Math.round(result.amount_pkr * result.refund_pct_if_cancelled_now / 100)))}
            </p>
          )}

          {result.can_cancel && !confirming && (
            <button onClick={() => setConfirming(true)} className="w-full mt-2 border border-dp-error text-dp-error py-2.5 rounded-lg font-sans text-[13px] font-bold cursor-pointer">{t('tl.cancelBtn')}</button>
          )}

          {result.can_cancel && confirming && !codeRequested && (
            <div className="border border-dp-outline-variant rounded-lg p-3 mt-2 flex flex-col gap-2">
              <p className="font-sans text-[12.5px] text-dp-on-surface-variant">{t('tl.cancelCodeExplain')}</p>
              <div className="flex gap-2">
                <button onClick={() => setConfirming(false)} className="flex-1 border border-dp-outline-variant py-2 rounded-lg font-sans text-[12.5px] font-semibold cursor-pointer">{t('tl.cancelBackBtn')}</button>
                <button onClick={requestCancelCode} disabled={requestingCode} className="flex-1 bg-dp-error disabled:opacity-50 text-white py-2 rounded-lg font-sans text-[12.5px] font-bold cursor-pointer">
                  {requestingCode ? t('tl.cancelling') : t('tl.cancelSendCodeBtn')}
                </button>
              </div>
            </div>
          )}

          {result.can_cancel && confirming && codeRequested && (
            <div className="border border-dp-outline-variant rounded-lg p-3 mt-2 flex flex-col gap-2">
              <p className="font-sans text-[13px] font-bold">{t('tl.cancelConfirmTitle')}</p>
              <div>
                <label className="block font-sans text-[12px] font-semibold text-dp-on-surface-variant mb-1">{t('tl.cancelCodeLabel')}</label>
                <input value={cancelCode} onChange={(e) => setCancelCode(e.target.value)} placeholder={t('tl.cancelCodePlaceholder')} className="input-field w-full" inputMode="numeric" />
              </div>
              <div>
                <label className="block font-sans text-[12px] font-semibold text-dp-on-surface-variant mb-1">{t('tl.cancelReasonLabel')}</label>
                <input value={reason} onChange={(e) => setReason(e.target.value)} placeholder={t('tl.cancelReasonPlaceholder')} className="input-field w-full" />
              </div>
              <div className="flex gap-2">
                <button onClick={() => { setConfirming(false); setCodeRequested(false); setCancelCode('') }} className="flex-1 border border-dp-outline-variant py-2 rounded-lg font-sans text-[12.5px] font-semibold cursor-pointer">{t('tl.cancelBackBtn')}</button>
                <button onClick={cancel} disabled={cancelling || !cancelCode.trim()} className="flex-1 bg-dp-error disabled:opacity-50 text-white py-2 rounded-lg font-sans text-[12.5px] font-bold cursor-pointer">
                  {cancelling ? t('tl.cancelling') : t('tl.cancelConfirmBtn')}
                </button>
              </div>
            </div>
          )}

          <button onClick={() => { setResult(null); setTicketNo(''); setMobile(''); setReason('') }} className="font-sans text-[12.5px] font-semibold text-dp-secondary hover:underline mt-1 cursor-pointer self-start">
            {t('tl.searchAnotherBtn')}
          </button>
        </div>
      )}
    </div>
  )
}
