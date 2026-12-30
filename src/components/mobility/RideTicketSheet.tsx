'use client'

// Real gap reported live, 2026-11-22: "where is my ticket number and
// QR code which I need to give to the terminal during onboard?" — a
// self-service app booking (ride_bookings) never had one at all;
// ticket_no only existed for counter-sold manual tickets. Migration
// 948 gives every ride_bookings row a ticket_no from the same shared
// sequence; this is the rider-facing view of it — a light, dismissible
// sheet (not a blocking "waiting" screen, nothing to wait on here),
// shown right after booking and reachable again any time from "My
// Bookings" so it can be pulled back up at the terminal.
//
// 2026-11-22, same day: real ask after seeing this in use — "until the
// driver starts his route, tapping the floating button should only
// show the ticket and a message that the bus will depart, plus (if
// unconfirmed) a real payment-confirmation button, not the whole route
// browsing page." This is that whole pre-departure view now: ticket +
// departure line + (if unconfirmed) a Pay Now flow that shows the bus
// service's own bank/EasyPaisa details (950) and takes a payment
// screenshot, reusing submit_booking_payment_proof (870) exactly as
// the old RequestWaitingSheet did — just inside this lighter sheet
// instead of a modal that looked like a live, waiting-on-a-stranger
// dispatch request.

import { useEffect, useState } from 'react'
import QRCode from 'qrcode'
import { Ticket as TicketIcon, X, Landmark, CreditCard, Lock, Copy } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { useSite } from '@/components/layout/SiteProvider'
import { DonationReceiptUpload } from '@/components/public/DonationReceiptUpload'
import { FleetStatusPill } from '@/components/portal/FleetPanel'
import { TrackBusSheet } from '@/components/mobility/TrackBusSheet'
import { RateAndReport } from '@/components/portal/RateAndReport'
import { FarePolicyCard } from '@/components/mobility/FarePolicyCard'
import { formatUrduTime12, formatTime12, formatMinutesDuration } from '@/lib/urduFormat'
import { RouteLabel } from '@/components/transport/RouteLabel'
import { Chip, ChipRow } from '@/components/ui/Chip'

export interface RideTicketInfo {
  bookingId: string
  vehicleId: string
  ticketNo: string
  origin: string
  destination: string
  travelDate: string
  departureTime?: string | null
  seats: number
  seatNumbers?: number[] | null
  amountPkr: number
  boardLabel?: string | null
  // H7, overnight order Dec 28: the "From → To" line always showed the
  // route's own destination even when the rider picked a shorter
  // alight stop -- alightLabel mirrors boardLabel's own optional-field
  // convention (only populated where the caller already has the stop
  // list on hand). The ticket's company name/help number were already
  // covered by this sheet's own payInfo strip below; vehicleNumber
  // (the bus's own number) was the one genuinely missing piece, folded
  // into that same strip rather than a second, separate line.
  vehicleNumber?: string | null
  alightLabel?: string | null
  // Only populated on the ticket shown right after booking (this
  // sheet's other two callers, trips/page.tsx and FloatingBookingsHub,
  // don't select passenger_name/mobile from their own list queries
  // yet) -- a real but smaller follow-up than showing it at all.
  passengerName?: string | null
  paymentConfirmed: boolean
  isPerOrder: boolean
  delayMinutes?: number | null
  delayNote?: string | null
  delayAutoDetected?: boolean
  // 2026-11-26 (968): a real incident — a trip that had already boarded
  // and completed hours earlier still showed this sheet's generic
  // "waiting to board" state, because none of this ever reached the
  // ticket at all. boardedAt/droppedOffAt reflect what actually
  // happened; neverDeparted flags the specific "scheduled departure
  // passed, no run ever started" case the ghost-departure sweep catches
  // — distinct from delayMinutes alone, which can also mean "running
  // behind but still on its way."
  boardedAt?: string | null
  droppedOffAt?: string | null
  neverDeparted?: boolean
  // Real ask, 2026-12-22: cancelling one leg of a round trip silently
  // cancelled only that leg with no mention of the other half at all.
  // When set, this booking is linked to another leg via trip_group_id
  // -- cancelMySeat offers a scope choice instead of cancelling right
  // away. Left undefined by any caller that doesn't select the column.
  tripGroupId?: string | null
  // Only populated where the caller's own query already has it
  // (trips/page.tsx) — gates the "Track bus" button below, which opens
  // TrackBusSheet; left undefined elsewhere just hides that button.
  routeId?: string | null
  // 4.6, Dec 24 review: a real preference the rider picked when
  // booking (window/aisle/ladies), stored on ride_bookings.seat_type.
  // Left undefined/null for any booking placed before this existed,
  // or where no preference was given -- both just hide the row.
  seatType?: string | null
  // payment_hold_expires_at already existed (1148) with a countdown
  // on the fleet's own payment-approvals page -- this is that same
  // value, just reaching the rider's own ticket for the first time.
  // Only a genuine hold (bank/Easypaisa transfer awaiting approval,
  // reachable today via the mid-route "catch" flow) ever sets this;
  // every ordinary pay-at-boarding booking leaves it null.
  paymentHoldExpiresAt?: string | null
  // 4.7, Dec 24 review: mirrors mark_route_not_run's own route_day_
  // delays row for this booking's (route_id, travel_date, direction)
  // -- offers cancel-for-refund or move-to-next-departure right here,
  // instead of only in the one-time notification.
  notRun?: boolean
  notRunReason?: string | null
  // L8, Dec 27 fix order: the ticket never showed an arrival time or
  // journey duration at all. Only populated by callers that already
  // have the route's route_duration_min on hand (RouteDetailPanel) --
  // left undefined elsewhere just hides this row, same pattern as the
  // other optional fields above.
  durationMin?: number | null
  // F7, Dec 27 fix order: boarding rules the ticket never mentioned at
  // all -- luggage allowance, how early to report, and whether a CNIC
  // is required. Same optional-field convention as durationMin above.
  luggageAllowance?: string | null
  reportingMinutes?: number | null
  cnicRequired?: boolean | null
  // F3, Dec 27 fix order: until proof is sent there is no
  // paymentHoldExpiresAt yet at all (place_ride_booking only sets one
  // once proof exists) -- createdAt + the same
  // ride_booking_response_minutes run_ride_booking_response_sweep
  // reads is what actually governs this seat, so that's what the
  // "pay within X" countdown here needs instead. proofUrl gates it off
  // once sent (payInfo's own countdown takes over at that point).
  createdAt?: string | null
  proofUrl?: string | null
  // Real ask reported live: viewing/printing a cancelled booking's
  // ticket from My Bookings' "past" tab showed no indication it was
  // cancelled at all -- trips/page.tsx used to exclude a cancelled
  // booking from ever getting a ticket object built in the first
  // place, so tapping one fell through to the generic route-browse
  // sheet instead. Now built same as any other ticket, with this flag
  // gating a CANCELLED stamp and hiding every pay/cancel/track action.
  isCancelled?: boolean
  refundPct?: number | null
  refundAmountPkr?: number | null
  // H1, overnight order Dec 28: a pay-at-boarding seat (A1/1287-1291)
  // starts as ride_bookings.status='reserved_unpaid' -- paymentConfirmed
  // is already false for it (same as an ordinary unconfirmed cash
  // booking), but the two need different copy: this one was never
  // "sent to the driver to confirm" at all, it's a hold that
  // auto-releases 30 minutes before departure unless staff mark the
  // cash collected (mark_fare_collected_at_boarding) or the rider pays
  // online first.
  isReservedUnpaid?: boolean
}

interface CompanyCounter { id?: string; city: string; city_ur: string | null; name: string; name_ur: string | null; address: string | null; address_ur: string | null; phone: string | null; opening_hours: string | null }
interface PaymentInfo {
  service_name: string; service_name_ur: string | null; logo_url: string | null; bank_account_title: string | null; bank_name: string | null; bank_account_number: string | null
  easypaisa_number: string | null; easypaisa_account_title: string | null; jazzcash_number: string | null; jazzcash_account_title: string | null; has_payment_info: boolean
  main_help_number: string | null; counters: CompanyCounter[]
}

function fmt(n: number) { return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 }) }

// Mirrors fleet/payment-approvals/page.tsx's own holdCountdown exactly
// (house style here duplicates small formatting helpers rather than
// sharing them) -- this is that same countdown, just reaching the
// rider's own ticket for the first time (4.6, Dec 24 review).
function holdCountdown(expiresAt: string | null | undefined) {
  if (!expiresAt) return null
  const ms = new Date(expiresAt).getTime() - Date.now()
  if (ms <= 0) return 'expiring'
  const mins = Math.round(ms / 60000)
  if (mins < 60) return `${mins}m`
  const hours = Math.floor(mins / 60)
  // H7, overnight order Dec 28: this capped at "Nh Mm" with no days --
  // a mid-route catch's bank/Easypaisa hold (reachable days ahead of
  // the actual trip) showed as e.g. "51h 20m" instead of "2d 3h".
  if (hours < 24) return `${hours}h ${mins % 60}m`
  return `${Math.floor(hours / 24)}d ${hours % 24}h`
}

// Live finding, 2026-12-29: 'expiring' is a sentinel holdCountdown
// returns once the hold has already lapsed (the sweep just hasn't
// run yet) -- payment-approvals/page.tsx's own copy of this function
// already translates it at the display layer instead of showing the
// raw English word; this sheet's two render sites were the one place
// that still interpolated it directly.
function displayCountdown(countdown: string | null, t: (k: string) => string) {
  return countdown === 'expiring' ? t('mv.ticketHoldExpiringLabel') : countdown
}

// L8, Dec 27 fix order: journey duration and arrival time, mirroring
// TravelResultsPanel's own arrivalTime()/dayOffset logic -- the ticket
// never showed either at all.
function arrivalFromDeparture(departureTime: string, durationMin: number, isUrdu: boolean): { time: string; dayOffset: number } {
  const [h, m] = departureTime.slice(0, 5).split(':').map(Number)
  const totalMin = h * 60 + m + durationMin
  const dayOffset = Math.floor(totalMin / (24 * 60))
  const total = totalMin % (24 * 60)
  const hhmm = `${String(Math.floor(total / 60)).padStart(2, '0')}:${String(total % 60).padStart(2, '0')}`
  return { time: isUrdu ? formatUrduTime12(hhmm) : formatTime12(new Date(`2000-01-01T${hhmm}`)), dayOffset }
}

// F7, Dec 27 fix order: reporting time is a derived "arrive by" clock
// time, the same subtraction mv.reportByLabel implies -- mirrors
// arrivalFromDeparture's day-math exactly, just going backwards.
function reportByFromDeparture(departureTime: string, reportingMin: number, isUrdu: boolean): string {
  const [h, m] = departureTime.slice(0, 5).split(':').map(Number)
  const total = (((h * 60 + m - reportingMin) % (24 * 60)) + 24 * 60) % (24 * 60)
  const hhmm = `${String(Math.floor(total / 60)).padStart(2, '0')}:${String(total % 60).padStart(2, '0')}`
  return isUrdu ? formatUrduTime12(hhmm) : formatTime12(new Date(`2000-01-01T${hhmm}`))
}

// Mirrors ghost_departure_escalation_minutes' seeded default (968) —
// display-only wording hint, never the authority on whether a
// cancellation is actually penalty-free (cancel_ride_booking re-checks
// the real, live site_settings value server-side regardless of what
// this sheet shows).
const GHOST_ESCALATION_HINT_MIN = 45

export function RideTicketSheet({ info, onClose, onPaid }: { info: RideTicketInfo; onClose: () => void; onPaid?: () => void }) {
  const { t, isUrdu } = useLocale()
  const site = useSite()
  const supabase = createClient()
  const [qr, setQr] = useState('')
  const [showPay, setShowPay] = useState(false)
  const [payInfo, setPayInfo] = useState<PaymentInfo | null>(null)
  // H6, overnight order Dec 28: this defaulted to 'bank' and the
  // dropdown below unconditionally offered bank/Easypaisa/JazzCash
  // regardless of whether the fleet had actually configured that
  // channel -- a rider could submit a "bank transfer" payment claim
  // against a fleet with no bank_account_number on file at all, the
  // exact ghost claim the owner's own Cash tab (mv.noPaymentInfoYetHint)
  // says doesn't exist. Now defaults to 'cash' (always real) and is
  // corrected to the first genuinely configured channel once payInfo
  // loads, below.
  const [payMethod, setPayMethod] = useState('cash')
  const [proofPath, setProofPath] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const [submitted, setSubmitted] = useState(false)
  const [cancelling, setCancelling] = useState(false)
  const [showCancelScopeChoice, setShowCancelScopeChoice] = useState(false)
  // B7, Dec 27 fix order: window.confirm + window.prompt (below)
  // replaced with this in-app sheet -- a raw browser dialog like this
  // can silently no-op inside the Capacitor WebView (confirm/prompt
  // support there is unreliable), which read live as "cancel does
  // nothing, the list never refreshes" when really nothing was ever
  // cancelled to refresh.
  const [showCancelForm, setShowCancelForm] = useState(false)
  const [cancelScope, setCancelScope] = useState<'this_leg' | 'both_legs' | undefined>(undefined)
  const [cancelReasonInput, setCancelReasonInput] = useState('')
  const [cancelReasonChip, setCancelReasonChip] = useState<string | null>(null)
  const [refundPctNow, setRefundPctNow] = useState<number | null>(null)
  const [showTrack, setShowTrack] = useState(false)

  // D3.8, Dec 28 design order: "cancel via confirm sheet with ... real
  // refund amount" -- the generic FarePolicyCard below only ever showed
  // the tier table, never a number computed for *this* booking. Fetched
  // only once the cancel form actually opens, not eagerly on mount.
  useEffect(() => {
    if (!showCancelForm) return
    supabase.rpc('ride_booking_refund_pct_now', { p_booking_id: info.bookingId }).then(({ data }) => setRefundPctNow(data as number | null))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [showCancelForm])

  useEffect(() => {
    QRCode.toDataURL(info.ticketNo, { margin: 1, width: 140 }).then(setQr)
  }, [info.ticketNo])

  // Loaded eagerly (not just when "pay now" is tapped) so the company
  // name/help-number strip above always has it ready.
  useEffect(() => {
    supabase.rpc('vehicle_payment_info', { p_vehicle_id: info.vehicleId }).then(({ data }) => {
      const p = data as PaymentInfo | null
      setPayInfo(p)
      if (p?.bank_account_number) setPayMethod('bank')
      else if (p?.easypaisa_number) setPayMethod('easypaisa')
      else if (p?.jazzcash_number) setPayMethod('jazzcash')
      else setPayMethod('cash')
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [info.vehicleId])

  // 4.6: ticks the hold countdown below while this sheet stays open,
  // so "expiring" doesn't just freeze at whatever it read on open.
  // F3, Dec 27 fix order: also ticks for the no-proof-yet seat-hold
  // countdown below, which has no paymentHoldExpiresAt to key off of.
  const [, setHoldTick] = useState(0)
  useEffect(() => {
    if (!info.paymentHoldExpiresAt && (info.proofUrl || !info.createdAt)) return
    const id = setInterval(() => setHoldTick((n) => n + 1), 30000)
    return () => clearInterval(id)
  }, [info.paymentHoldExpiresAt, info.proofUrl, info.createdAt])

  // F3: same setting run_ride_booking_response_sweep reads server-side
  // (994/1273) -- fetched once so this matches what will actually
  // cancel the booking.
  const [seatHoldMinutes, setSeatHoldMinutes] = useState(10)
  useEffect(() => {
    if (info.paymentHoldExpiresAt || info.proofUrl || !info.createdAt) return
    supabase.from('site_settings').select('value').eq('key', 'ride_booking_response_minutes').maybeSingle().then(({ data }) => {
      const n = parseInt(data?.value ?? '', 10)
      if (!Number.isNaN(n)) setSeatHoldMinutes(n)
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [info.paymentHoldExpiresAt, info.proofUrl, info.createdAt])
  const seatHoldCountdown = (!info.paymentHoldExpiresAt && !info.proofUrl && info.createdAt)
    ? holdCountdown(new Date(new Date(info.createdAt).getTime() + seatHoldMinutes * 60000).toISOString())
    : null

  const openPay = async () => {
    setShowPay(true)
  }

  const submitProof = async () => {
    if (!proofPath) { toast.error(t('g.uploadPaymentScreenshot')); return }
    if (
      (payMethod === 'bank' && !payInfo?.bank_account_number)
      || (payMethod === 'easypaisa' && !payInfo?.easypaisa_number)
      || (payMethod === 'jazzcash' && !payInfo?.jazzcash_number)
    ) { toast.error(t('mv.noPaymentInfoYetHint')); return }
    setSubmitting(true)
    const { error } = await supabase.rpc('submit_booking_payment_proof', { p_booking_id: info.bookingId, p_method: payMethod, p_proof_url: proofPath })
    setSubmitting(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('rw.paymentProofSentToast'))
    setSubmitted(true)
    setShowPay(false)
    onPaid?.()
  }

  const cancelGhostBooking = async () => {
    setCancelling(true)
    const { data, error } = await supabase.rpc('cancel_ride_booking', { p_booking_id: info.bookingId, p_reason: 'Bus never departed' })
    setCancelling(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    const reversed = (data as { reversed?: boolean } | null)?.reversed
    toast.success(reversed ? t('mv.ghostCancelReversedToast') : t('mv.ghostCancelToast'))
    onPaid?.()
    onClose()
  }

  // Real gap found live, 2026-12-05: this sheet (the one the floating
  // button and the Trips page now open for any booking with a
  // ticket_no — effectively every current booking) only ever had a
  // cancel action for the neverDeparted ghost-departure case above.
  // The ordinary "still waiting for the driver/fleet to confirm" state
  // had no cancel path anywhere reachable from here at all — only the
  // older, heavier RouteDetailPanel "My Bookings" card (reached via a
  // separate route-browse navigation) has cancel_ride_booking wired.
  // Same RPC, same confirm-hint copy RouteDetailPanel's own
  // cancelMyBooking already uses — just made reachable from this sheet
  // too, for both the unconfirmed and the already-confirmed-but-not-
  // yet-boarded cases.
  const cancelMySeat = (scope?: 'this_leg' | 'both_legs') => {
    // Real ask, 2026-12-22: a round-trip leg used to cancel silently
    // with no mention of the other half or its payment. Asking first,
    // rather than guessing, since "both" vs "this leg only" changes
    // what gets reversed.
    if (info.tripGroupId && !scope) { setShowCancelScopeChoice(true); return }
    setCancelScope(scope)
    setShowCancelScopeChoice(false)
    setCancelReasonInput('')
    setCancelReasonChip(null)
    setShowCancelForm(true)
  }

  const confirmCancelMySeat = async () => {
    setCancelling(true)
    const reason = cancelReasonInput.trim() || t('mp.riderCancelledReason')
    const { error } = info.tripGroupId
      ? await supabase.rpc('cancel_round_trip_leg', { p_booking_id: info.bookingId, p_reason: reason, p_scope: cancelScope })
      : await supabase.rpc('cancel_ride_booking', { p_booking_id: info.bookingId, p_reason: reason })
    setCancelling(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(cancelScope === 'both_legs' ? t('mp.bothLegsCancelledToast') : t('mp.bookingCancelledToast'))
    setShowCancelForm(false)
    onPaid?.()
    onClose()
  }

  // 4.7, Dec 24 review: the operator-cancelled (not_run) case used to
  // only ever point the rider at the plain "cancel, no penalty" button
  // below -- this is the second real choice mark_route_not_run's own
  // notification now also mentions: move to the next departure, same
  // price, same seat where possible, zero new booking to make.
  const [moving, setMoving] = useState(false)
  const moveToNextDate = async () => {
    setMoving(true)
    const { data, error } = await supabase.rpc('move_not_run_booking_to_next_date', { p_booking_id: info.bookingId })
    setMoving(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    const moved = data as { new_travel_date: string; ticket_no: string }
    toast.success(t('mv.seatMovedToast').replace('{date}', moved.new_travel_date))
    onPaid?.()
    onClose()
  }

  // L8, Dec 27 fix order: this used to splice the raw 24-hour
  // "HH:MM" straight into the message (showing "21:00") instead of
  // the 12-hour wording every other time display in the app uses.
  const departureTime12 = info.departureTime
    ? (isUrdu ? formatUrduTime12(info.departureTime.slice(0, 5)) : formatTime12(new Date(`2000-01-01T${info.departureTime.slice(0, 5)}`)))
    : null
  const departsLine = departureTime12
    ? t('mv.busDepartsMessage').replace('{destination}', info.destination).replace('{date}', info.travelDate).replace('{time}', departureTime12)
    : t('mv.busDepartsMessageNoTime').replace('{destination}', info.destination).replace('{date}', info.travelDate)
  const arrival = info.departureTime && info.durationMin != null ? arrivalFromDeparture(info.departureTime, info.durationMin, isUrdu) : null
  const reportBy = info.departureTime && info.reportingMinutes != null ? reportByFromDeparture(info.departureTime, info.reportingMinutes, isUrdu) : null
  // H1: mirrors run_unpaid_hold_release_sweep's own 30-minute cutoff
  // (1291/1305) -- that sweep has no stored expiry column to read, it's
  // always departure minus 30 minutes, computed the same way here.
  const heldUntilTime12 = info.isReservedUnpaid && info.departureTime ? reportByFromDeparture(info.departureTime, 30, isUrdu) : null

  return (
    <>
    <div className="fixed inset-0 bg-black/55 z-[100] flex items-end sm:items-center justify-center p-0 sm:p-4" onClick={onClose}>
      <div dir={isUrdu ? 'rtl' : 'ltr'} onClick={(e) => e.stopPropagation()}
        className="bg-white w-full sm:max-w-[400px] rounded-t-[28px] sm:rounded-[28px] overflow-hidden max-h-[94dvh] overflow-y-auto shadow-2xl">
        <div className="relative px-5 pt-7 pb-6 flex flex-col items-center text-center text-white" style={{ backgroundImage: 'linear-gradient(160deg,#0f3d2e,#166534)' }}>
          <button onClick={onClose} aria-label={t('action.close')} className="absolute top-3 end-3 w-8 h-8 rounded-full bg-white/15 flex items-center justify-center cursor-pointer"><X size={16} /></button>
          <TicketIcon size={26} />
          <p className="font-sans text-[16px] font-extrabold mt-2">{t('mv.ticketHeading')}</p>
          <p className="font-sans text-[11px] text-white/80 mt-1">{t('mv.ticketPresentHint')}</p>
        </div>

        <div className="px-5 pt-5 pb-[max(1.25rem,env(safe-area-inset-bottom))] flex flex-col gap-3.5">
          <div className="flex flex-col items-center gap-2">
            {/* D3.7/Part 4.1, Dec 28 design order: "QR hidden only for
                cancelled (shows 'منسوخ' stamp)... for reserved_unpaid the
                QR has a warning band under it 'ادائیگی باقی'" -- this used
                to also lock the QR behind any unconfirmed state at all
                (2026-12-22 fix, "scannable before the seat was ever
                actually confirmed"). That earlier fix never identified an
                actual backend consequence of showing it early (the QR
                only ever encodes ticketNo, a lookup value, not an action
                token) -- it read as the same "don't look done before it
                is" judgment call this later, more deliberate spec
                explicitly reconsiders and answers differently. Showing it
                for an unconfirmed cash/reserved booking also means
                terminal staff can actually look the booking up to confirm
                it, which the lock made harder, not safer. */}
            {!info.isCancelled ? (
              qr && <img src={qr} alt="QR" width={140} height={140} className="rounded-lg border border-[#e5e2d0]" />
            ) : (
              <div className="w-[140px] h-[140px] rounded-lg border border-dashed border-[#e5e2d0] bg-[#f8fafc] flex flex-col items-center justify-center gap-1.5 text-[#94a3b8]">
                <Lock size={22} />
                <p className="font-sans text-[10.5px] text-center px-2">{t('mv.ticketCancelledQrHint')}</p>
              </div>
            )}
            {info.isReservedUnpaid && !info.boardedAt && !info.droppedOffAt && (
              <p className="font-sans text-[11px] font-bold text-amber-700 bg-amber-50 border border-amber-200 rounded-full px-3 py-1">{t('mv.qrPaymentDueBand')}</p>
            )}
            {/* Part 4.1, Dec 28 design order: "ٹکٹ نمبر (Inter, copy icon)"
                -- same CopyRow convention BankAccountCard.tsx already uses. */}
            <div className="flex items-center gap-1.5">
              <p className="font-mono text-[20px] font-bold tracking-wide ltr-num">{info.ticketNo}</p>
              <button type="button" title={t('p.copy')} onClick={() => { navigator.clipboard.writeText(info.ticketNo); toast.success(t('p.copied')) }}
                className="shrink-0 w-6 h-6 rounded-full flex items-center justify-center text-[#64748b] hover:bg-[#f1f5f9] cursor-pointer">
                <Copy size={13} />
              </button>
            </div>
            {info.passengerName && <p className="font-sans text-[12px] text-[#64748b]">{info.passengerName}</p>}
            {info.seatType && (
              <p className="font-sans text-[11px] font-semibold text-dp-secondary bg-dp-secondary-container/40 rounded-full px-2.5 py-0.5">
                {t(`mv.seatType${info.seatType.charAt(0).toUpperCase()}${info.seatType.slice(1)}`)}
              </p>
            )}
            {/* 4.6, Dec 24 review: the hold-expiry countdown already
                shown to the fleet on payment-approvals now reaches the
                rider's own ticket too — only ever non-null while a
                bank/Easypaisa transfer claim is still awaiting review
                (paymentConfirmed false); once approved or expired, this
                simply stops rendering. */}
            {!info.isCancelled && !info.paymentConfirmed && info.paymentHoldExpiresAt && (
              <p className="font-sans text-[11.5px] font-bold text-amber-700 bg-amber-50 border border-amber-200 rounded-full px-3 py-1">
                ⏳ {t('mv.paymentHoldCountdownLabel')}: <bdi dir="ltr" className="ltr-num">{displayCountdown(holdCountdown(info.paymentHoldExpiresAt), t)}</bdi>
              </p>
            )}
            {/* F3, Dec 27 fix order: before proof is even sent, this is
                the countdown that actually governs the seat --
                run_ride_booking_response_sweep auto-cancels once
                createdAt + ride_booking_response_minutes passes. */}
            {!info.isCancelled && !info.paymentConfirmed && seatHoldCountdown && (
              <p className="font-sans text-[11.5px] font-bold text-amber-700 bg-amber-50 border border-amber-200 rounded-full px-3 py-1">
                ⏳ {t('mv.paymentHoldCountdownLabel')}: <bdi dir="ltr" className="ltr-num">{displayCountdown(seatHoldCountdown, t)}</bdi>
              </p>
            )}
            {/* H1: the pay-at-boarding hold's own "held until" line --
                no refresh-free countdown needed here, the clock time
                itself doesn't move. */}
            {!info.isCancelled && info.isReservedUnpaid && heldUntilTime12 && (
              <p className="font-sans text-[11.5px] font-bold text-amber-700 bg-amber-50 border border-amber-200 rounded-full px-3 py-1">
                ⏳ {t('mv.seatHeldUnpaidUntilLabel')}: <span className="ltr-num">{heldUntilTime12}</span>
              </p>
            )}
          </div>

          {/* Part 2, 2026-12-25 follow-up: company identity + help
              number always visible (not just inside the Pay Now flow
              below) — falls back to the site's own number only when
              this fleet has no confirmed help number of its own. */}
          {payInfo && (payInfo.service_name_ur || payInfo.main_help_number || site.whatsapp) && (
            <div className="flex items-center gap-2.5 px-3 py-2 rounded-xl bg-[#f8fafc] border border-[#e5e2d0]">
              {payInfo.logo_url && <img src={payInfo.logo_url} alt="" className="w-8 h-8 rounded-lg object-cover shrink-0" />}
              <div className="min-w-0 flex-1">
                {(payInfo.service_name_ur || payInfo.service_name) && (
                  <p className="font-sans text-[12px] font-bold text-[#1e293b] truncate">
                    <bdi>{isUrdu ? (payInfo.service_name_ur || payInfo.service_name) : (payInfo.service_name || payInfo.service_name_ur)}</bdi>
                    {/* H7, overnight order Dec 28: the ticket never showed
                        which actual bus this was -- same company/help
                        strip, just the one field it was missing. */}
                    {info.vehicleNumber && <span className="font-normal text-[#64748b] ltr-num"> · {info.vehicleNumber}</span>}
                  </p>
                )}
                {(() => {
                  const counter = payInfo.counters.find((c) => c.city === info.boardLabel || c.city === info.origin)
                  if (!counter || !(counter.address || counter.address_ur)) return null
                  const addressText = <bdi>{isUrdu ? (counter.address_ur || counter.address) : (counter.address || counter.address_ur)}</bdi>
                  // F8, Dec 27 fix order: this address was plain text
                  // with no way to reach the terminal's own page (map
                  // pin, phone, hours) -- now links there when the
                  // counter has an id (every counter does; left
                  // optional only for callers that pre-date this).
                  return counter.id ? (
                    <a href={`/transport/terminal/${counter.id}`} target="_blank" rel="noopener noreferrer"
                      className="font-sans text-[10.5px] text-[#64748b] truncate underline decoration-dotted">{addressText}</a>
                  ) : (
                    <p className="font-sans text-[10.5px] text-[#64748b] truncate">{addressText}</p>
                  )
                })()}
                {/* F7, Dec 27 fix order: the terminal's own phone number
                    (already returned by vehicle_payment_info alongside
                    its address) never actually reached the ticket. */}
                {(() => {
                  const counter = payInfo.counters.find((c) => c.city === info.boardLabel || c.city === info.origin)
                  return counter?.phone ? (
                    <p className="font-sans text-[10.5px] text-[#64748b]">{t('mv.boardingPhoneLabel')}: <span className="ltr-num">{counter.phone}</span></p>
                  ) : null
                })()}
                {/* H7, overnight order Dec 28: this matched a counter by
                    boarding city only -- the rider's drop-off terminal's
                    own phone (same counters[] list, just matched by
                    alightLabel/destination instead) never showed at all. */}
                {(() => {
                  const dropoffCity = info.alightLabel ?? info.destination
                  const boardCity = info.boardLabel ?? info.origin
                  if (dropoffCity === boardCity) return null
                  const counter = payInfo.counters.find((c) => c.city === dropoffCity)
                  return counter?.phone ? (
                    <p className="font-sans text-[10.5px] text-[#64748b]">{t('mv.dropoffPhoneLabel')}: <span className="ltr-num">{counter.phone}</span></p>
                  ) : null
                })()}
              </div>
              {(payInfo.main_help_number || site.whatsapp) && (
                <span className="font-sans text-[11px] font-semibold text-[#166534] shrink-0">{t('mv.helpNumberLabel')}: <bdi dir="ltr" className="ltr-num">{payInfo.main_help_number ?? site.whatsapp}</bdi></span>
              )}
            </div>
          )}

          {/* 2026-11-26 (968): trip-outcome banners take priority over the
              generic departs-line/pending-payment chrome below, which
              used to render unchanged regardless of what had actually
              happened to this booking. */}
          {info.isCancelled ? (
            <div className="flex flex-col gap-1.5">
              <p className="font-sans text-[13px] font-extrabold text-[#991b1b] text-center bg-[#fef2f2] border border-[#fecaca] rounded-xl px-3 py-2.5 uppercase tracking-[0.05em]">✕ {t('mv.ticketCancelledBanner')}</p>
              {info.refundPct != null && (
                <p className="font-sans text-[12px] font-semibold text-[#64748b] text-center">
                  {info.refundPct <= 0 ? t('mb.refundNone')
                    : info.refundPct >= 100 ? t('mb.refundFull').replace('{amount}', fmt(info.refundAmountPkr ?? 0))
                    : t('mb.refundPartial').replace('{pct}', String(Math.round(info.refundPct))).replace('{amount}', fmt(info.refundAmountPkr ?? 0))}
                </p>
              )}
            </div>
          ) : info.droppedOffAt ? (
            <p className="font-sans text-[13px] font-semibold text-[#166534] text-center bg-[#F0FDF4] border border-[#bbf7d0] rounded-xl px-3 py-2.5">✅ {t('mv.tripCompletedTicketNote')}</p>
          ) : info.boardedAt ? (
            <p className="font-sans text-[13px] font-semibold text-[#166534] text-center bg-[#F0FDF4] border border-[#bbf7d0] rounded-xl px-3 py-2.5">✅ {t('mv.youAreOnBoardBanner')}</p>
          ) : (
            <p className="font-sans text-[13px] font-semibold text-[#1e293b] text-center bg-[#F0FDF4] border border-[#bbf7d0] rounded-xl px-3 py-2.5"><bdi>{departsLine}</bdi></p>
          )}

          {/* 4.7, Dec 24 review: submit_rating already supported
              ref_type='ride_booking' (497) -- it just gated on
              status='confirmed' (true the instant an ordinary
              pay-at-boarding seat is booked) instead of the trip
              actually finishing, and RateAndReport (497/650, already
              wired into every other booking kind) never made it onto
              this one. Fixed server-side to gate on dropped_off_at;
              this is that same widget, finally reaching a bus ticket. */}
          {info.droppedOffAt && (
            <RateAndReport refType="ride_booking" refId={info.bookingId} againstPartyType="vehicle" againstPartyId={info.vehicleId} />
          )}

          {!info.isCancelled && !info.boardedAt && info.neverDeparted ? (
            <div className="bg-[#FEF2F2] border border-[#fecaca] rounded-xl px-3 py-2.5 text-center flex flex-col gap-2">
              <p className="font-sans text-[12.5px] font-bold text-[#b91c1c]">
                {t('mv.neverDepartedBadge').replace('{n}', String(info.delayMinutes ?? 0))}
              </p>
              <p className="font-sans text-[11px] text-[#991b1b]">{t('mv.neverDepartedHint')}</p>
              <button onClick={cancelGhostBooking} disabled={cancelling}
                className="h-[40px] rounded-xl bg-[#b91c1c] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">
                {cancelling ? t('action.loading') : (info.delayMinutes ?? 0) >= GHOST_ESCALATION_HINT_MIN ? t('mv.cancelNoPenaltyBtn') : t('mv.cancelMySeatBtn')}
              </button>
            </div>
          ) : !info.boardedAt && info.delayMinutes != null && (
            <div className="bg-[#FEF2F2] border border-[#fecaca] rounded-xl px-3 py-2.5 text-center">
              <p className="font-sans text-[12.5px] font-bold text-[#b91c1c]">
                {t('mv.delayedBadge').replace('{dur}', formatMinutesDuration(info.delayMinutes, t))}{info.delayAutoDetected ? ` · ${t('mv.delayAutoDetectedTag')}` : ''}
              </p>
              {info.delayNote && <p className="font-sans text-[11.5px] text-[#991b1b] mt-0.5"><bdi>{info.delayNote}</bdi></p>}
            </div>
          )}

          {!info.isCancelled && !info.boardedAt && !info.droppedOffAt && info.notRun && (
            <div className="bg-[#FEF2F2] border border-[#fecaca] rounded-xl px-3 py-2.5 text-center flex flex-col gap-2">
              <p className="font-sans text-[12.5px] font-bold text-[#b91c1c]">{t('mv.tripNotRunBadge')}</p>
              {info.notRunReason && <p className="font-sans text-[11px] text-[#991b1b]"><bdi>{info.notRunReason}</bdi></p>}
              <div className="flex gap-2">
                <button onClick={() => cancelMySeat()} disabled={cancelling || moving}
                  className="flex-1 h-[40px] rounded-xl border border-[#b91c1c] text-[#b91c1c] font-sans text-[12px] font-bold cursor-pointer disabled:opacity-50">
                  {cancelling ? t('action.loading') : t('mv.cancelForRefundBtn')}
                </button>
                <button onClick={moveToNextDate} disabled={cancelling || moving}
                  className="flex-1 h-[40px] rounded-xl bg-[#b91c1c] text-white font-sans text-[12px] font-bold cursor-pointer disabled:opacity-50">
                  {moving ? t('action.loading') : t('mv.moveToNextDepartureBtn')}
                </button>
              </div>
            </div>
          )}

          {!info.isCancelled && !info.droppedOffAt && (
            <FleetStatusPill tone={info.boardedAt || info.paymentConfirmed || submitted ? 'green' : 'amber'} className="self-center uppercase tracking-[0.05em]">
              {/* B5, Dec 27 deep retest: wrong key name ("mv.youAreOnBoard")
                  -- the real key is mv.youAreOnboardNote (note the
                  casing), so a boarded rider's badge fell through to a
                  missing-key fallback instead of this status. */}
              {info.boardedAt ? t('mv.youAreOnboardNote') : info.paymentConfirmed ? t('mv.seatConfirmedInGroupNote') : info.isReservedUnpaid ? t('mv.seatHeldUnpaidPillNote') : submitted ? t('rw.paymentProofSentHint') : t('mv.seatPendingDriverNote')}
            </FleetStatusPill>
          )}

          {!info.isCancelled && info.routeId && info.paymentConfirmed && !info.droppedOffAt && (
            <button type="button" onClick={() => setShowTrack(true)}
              className="h-[40px] rounded-xl border border-[#166534] text-[#166534] font-sans text-[12.5px] font-bold cursor-pointer">
              {t('mv.trackBusBtn')}
            </button>
          )}

          <div className="rounded-2xl border border-[#e5e2d0] p-3.5 grid grid-cols-2 gap-2.5 text-[12.5px]">
            {/* H7, overnight order Dec 28: this always showed the
                route's own destination, even when alightLabel (the
                rider's own chosen drop-off stop, often short of it) was
                on hand -- same optional-field pattern as boardLabel just
                below, which already got this right. */}
            <div className="col-span-2"><p className="text-[#64748b] text-[10.5px]">{t('mv.fromToLabel')}</p><p className="font-semibold"><RouteLabel from={info.boardLabel ?? info.origin} to={info.alightLabel ?? info.destination} /></p></div>
            {/* B4, Dec 27 deep retest: the raw ISO string ("2026-12-29")
                used to show as-is -- same DD/MM/YYYY format RouteGroupPanel
                already uses for the same field elsewhere. */}
            <div><p className="text-[#64748b] text-[10.5px]">{t('mv.travelDateLabel')}</p><p className="font-semibold ltr-num">{new Date(info.travelDate).toLocaleDateString('en-GB')}</p></div>
            <div><p className="text-[#64748b] text-[10.5px]">{t('mk.seatsLabel')}</p><p className="font-semibold ltr-num">{info.seats}{info.seatNumbers?.length ? ` (#${info.seatNumbers.join(', ')})` : ''}</p></div>
            {/* Part 4.1, Dec 28 design order: "بس" grid cell -- the plate
                number already reaches this sheet (shown in the company
                strip above), just missing from the main info grid. */}
            {info.vehicleNumber && <div><p className="text-[#64748b] text-[10.5px]">{t('mv.busLabel')}</p><p className="font-semibold ltr-num">{info.vehicleNumber}</p></div>}
            {arrival && (
              <div><p className="text-[#64748b] text-[10.5px]">{t('vp.arrivesLabel')}</p><p className="font-semibold">
                <bdi dir="ltr" className="ltr-num">{arrival.time}</bdi>
                {arrival.dayOffset > 0 ? (isUrdu ? <> +<bdi dir="ltr" className="ltr-num">{arrival.dayOffset}</bdi> دن</> : ` (+${arrival.dayOffset}d)`) : ''}
                {info.durationMin != null ? <> · {formatMinutesDuration(info.durationMin, t)}</> : ''}
              </p></div>
            )}
            {/* F7, Dec 27 fix order: luggage allowance, reporting time
                and the CNIC rule never appeared on the ticket at all. */}
            {reportBy && <div><p className="text-[#64748b] text-[10.5px]">{t('mv.reportByLabel')}</p><p className="font-semibold ltr-num">{reportBy}</p></div>}
            {info.luggageAllowance && <div><p className="text-[#64748b] text-[10.5px]">{t('mv.luggageLabel')}</p><p className="font-semibold"><bdi>{info.luggageAllowance}</bdi></p></div>}
            {info.cnicRequired && (
              <div className="col-span-2"><p className="font-sans text-[11px] font-semibold text-[#92400e] bg-[#FFFBEB] border border-[#fde68a] rounded-lg px-2.5 py-1.5">{t('mv.cnicRequiredNote')}</p></div>
            )}

            <div className="col-span-2 flex items-center justify-between pt-2 mt-1 border-t border-[#e5e2d0]">
              <p className="font-sans text-[12.5px] font-bold text-[#0f172a]">{t('mp.cartTotal')}</p>
              <p className="font-sans text-[15px] font-extrabold text-[#166534] ltr-num">₨{fmt(info.amountPkr)}</p>
            </div>
          </div>

          {!info.isCancelled && info.isReservedUnpaid && !info.boardedAt && !info.droppedOffAt && (
            <div className="rounded-2xl bg-[#FFFBEB] border border-[#fde68a] p-3.5">
              <p className="font-sans text-[12px] text-[#92400e]">{t('mv.seatHeldUnpaidPayAtBoardingNote')}</p>
            </div>
          )}

          {!info.isCancelled && !info.isReservedUnpaid && !info.paymentConfirmed && !submitted && !info.boardedAt && !info.droppedOffAt && (
            <div className="rounded-2xl bg-[#FFFBEB] border border-[#fde68a] p-3.5 flex flex-col gap-2.5">
              <p className="font-sans text-[12px] text-[#92400e]">{t('mv.seatNeedsDriverConfirmNote')}</p>
              {info.isPerOrder ? (
                <p className="font-sans text-[11.5px] text-[#92400e] bg-white/60 rounded-lg px-2.5 py-2">{t('mv.payDriverDirectlyNote')}</p>
              ) : !showPay ? (
                <button onClick={openPay} className="w-full flex items-center justify-center gap-1.5 py-2.5 rounded-xl bg-[#b45309] text-white font-sans text-[12.5px] font-bold cursor-pointer">
                  <CreditCard size={14} /> {t('rw.payNowToConfirmBtn')}
                </button>
              ) : (
                <div className="flex flex-col gap-2.5">
                  {!payInfo ? (
                    <p className="font-sans text-[12px] text-[#92400e]">{t('action.loading')}</p>
                  ) : !payInfo.has_payment_info ? (
                    <p className="font-sans text-[12px] text-[#92400e]">{t('mv.noPaymentInfoYetHint')}</p>
                  ) : (
                    <div className="bg-white rounded-xl border border-[#fde68a] p-3 flex items-center gap-2.5">
                      {payInfo.logo_url ? (
                        <img src={payInfo.logo_url} alt="" className="w-10 h-10 rounded-lg object-cover shrink-0" />
                      ) : (
                        <span className="w-10 h-10 rounded-lg bg-[#FFFBEB] flex items-center justify-center shrink-0"><Landmark size={16} className="text-[#b45309]" /></span>
                      )}
                      <div className="min-w-0 flex-1 flex flex-col gap-0.5">
                        <p className="font-sans text-[12.5px] font-bold text-[#1e293b] truncate"><bdi>{payInfo.service_name}</bdi></p>
                        {payInfo.bank_account_number && <p className="font-sans text-[11px] text-[#64748b]">{payInfo.bank_name} · <span className="ltr-num">{payInfo.bank_account_number}</span> · {payInfo.bank_account_title}</p>}
                        {payInfo.easypaisa_number && <p className="font-sans text-[11px] text-[#64748b]">{t('mv.easypaisaLabel')} · <span className="ltr-num">{payInfo.easypaisa_number}</span> · {payInfo.easypaisa_account_title}</p>}
                        {/* 3.3, Dec 24 review: a rider could already pick
                            "JazzCash" as their payment method below, but
                            this card -- the one place that shows where to
                            actually send the money -- never had a JazzCash
                            line, so picking it led nowhere real. */}
                        {payInfo.jazzcash_number && <p className="font-sans text-[11px] text-[#64748b]">{t('mv.jazzcashLabel')} · <span className="ltr-num">{payInfo.jazzcash_number}</span> · {payInfo.jazzcash_account_title}</p>}
                      </div>
                    </div>
                  )}
                  <div>
                    <label className="block font-sans text-[11px] font-semibold text-[#92400e] mb-1">{t('w.paymentMethod')}</label>
                    <select value={payMethod} onChange={(e) => setPayMethod(e.target.value)} className="input-field">
                      {payInfo?.bank_account_number && <option value="bank">{t('a.bank')}</option>}
                      {payInfo?.easypaisa_number && <option value="easypaisa">{t('w.easypaisa')}</option>}
                      {payInfo?.jazzcash_number && <option value="jazzcash">{t('w.jazzcash')}</option>}
                      <option value="cash">{t('w.cash')}</option>
                    </select>
                  </div>
                  <DonationReceiptUpload onUpload={setProofPath} />
                  <div className="flex gap-2">
                    <button onClick={submitProof} disabled={submitting} className="flex-1 py-2 rounded-lg bg-[#92400e] text-white font-sans text-[12px] font-bold cursor-pointer disabled:opacity-50">{submitting ? t('action.loading') : t('rw.submitPaymentProofBtn')}</button>
                    <button onClick={() => setShowPay(false)} className="flex-1 py-2 rounded-lg border border-[#fde68a] font-sans text-[12px] font-semibold text-[#92400e] cursor-pointer">{t('action.cancel')}</button>
                  </div>
                </div>
              )}
            </div>
          )}

          {showCancelScopeChoice && (
            <div className="bg-red-50 border border-[#fecaca] rounded-xl p-3 flex flex-col gap-2">
              <p className="font-sans text-[12.5px] font-bold text-[#991b1b]">{t('mp.cancelScopeHeading')}</p>
              <p className="font-sans text-[11.5px] text-[#991b1b]">{info.paymentConfirmed ? t('mp.cancelScopePaidHint') : t('mp.cancelScopeUnpaidHint')}</p>
              <div className="flex gap-2">
                <button onClick={() => cancelMySeat('this_leg')} disabled={cancelling} className="flex-1 py-2 rounded-lg border border-[#fecaca] bg-white font-sans text-[12px] font-bold text-[#b91c1c] cursor-pointer disabled:opacity-50">{t('mp.cancelThisLegOnlyBtn')}</button>
                <button onClick={() => cancelMySeat('both_legs')} disabled={cancelling} className="flex-1 py-2 rounded-lg bg-[#b91c1c] text-white font-sans text-[12px] font-bold cursor-pointer disabled:opacity-50">{t('mp.cancelBothLegsBtn')}</button>
              </div>
              <button onClick={() => setShowCancelScopeChoice(false)} className="font-sans text-[11.5px] font-semibold text-[#64748b] cursor-pointer">{t('action.cancel')}</button>
            </div>
          )}

          {showCancelForm && (
            <div className="bg-red-50 border border-[#fecaca] rounded-xl p-3 flex flex-col gap-2.5">
              <p className="font-sans text-[12.5px] font-bold text-[#991b1b]">{t('mp.cancelBookingBtn')}</p>
              <p className="font-sans text-[11.5px] text-[#991b1b]">{info.paymentConfirmed ? t('mp.confirmCancelMyConfirmedHint') : info.isReservedUnpaid ? t('mp.confirmCancelReservedUnpaidHint') : t('mp.confirmCancelAnnouncedHint')}</p>
              {refundPctNow != null && (
                <p className="font-sans text-[12px] font-bold text-amber-800 bg-amber-50 border border-amber-200 rounded-lg px-2.5 py-1.5">
                  {refundPctNow <= 0 ? t('tl.refundIfCancelledNowNone')
                    : refundPctNow >= 100 ? t('tl.refundIfCancelledNowFull')
                    : t('tl.refundIfCancelledNow').replace('{pct}', String(Math.round(refundPctNow))).replace('{amount}', fmt(Math.round(info.amountPkr * refundPctNow / 100)))}
                </p>
              )}
              {info.routeId && <FarePolicyCard service="seat" routeId={info.routeId} defaultOpen />}
              <div>
                <label className="block font-sans text-[11px] font-semibold text-[#991b1b] mb-1">{t('mp.cancelReasonPrompt')}</label>
                <ChipRow className="mb-1.5">
                  {(['plansChanged', 'foundAnother', 'bookedByMistake', 'other'] as const).map((k) => (
                    <Chip key={k} selected={cancelReasonChip === k}
                      onClick={() => { setCancelReasonChip(k); setCancelReasonInput(k === 'other' ? '' : t(`mp.cancelReasonChip.${k}`)) }}>
                      {t(`mp.cancelReasonChip.${k}`)}
                    </Chip>
                  ))}
                </ChipRow>
                {(cancelReasonChip === 'other' || cancelReasonChip === null) && (
                  <textarea value={cancelReasonInput} onChange={(e) => setCancelReasonInput(e.target.value)} rows={2}
                    className="w-full px-2.5 py-1.5 border border-[#fecaca] rounded-lg font-sans text-[12.5px] bg-white" />
                )}
              </div>
              <div className="flex gap-2">
                <button onClick={confirmCancelMySeat} disabled={cancelling}
                  className="flex-1 py-2 rounded-lg bg-[#b91c1c] text-white font-sans text-[12px] font-bold cursor-pointer disabled:opacity-50">
                  {cancelling ? t('action.loading') : t('mp.confirmCancelBtn')}
                </button>
                <button onClick={() => setShowCancelForm(false)} disabled={cancelling}
                  className="flex-1 py-2 rounded-lg border border-[#fecaca] bg-white font-sans text-[12px] font-semibold text-[#991b1b] cursor-pointer disabled:opacity-50">
                  {t('mp.keepMySeatBtn')}
                </button>
              </div>
            </div>
          )}

          {!info.isCancelled && !info.boardedAt && !info.droppedOffAt && !info.neverDeparted && !info.notRun && !showCancelScopeChoice && !showCancelForm && (
            <button onClick={() => cancelMySeat()} disabled={cancelling}
              className="h-[44px] rounded-2xl border border-[#fecaca] text-[#b91c1c] font-sans text-[13.5px] font-bold cursor-pointer disabled:opacity-50">
              {cancelling ? t('action.loading') : t('mp.cancelBookingBtn')}
            </button>
          )}

          <button onClick={onClose} className="h-[48px] rounded-2xl bg-[#166534] text-white font-sans text-[14px] font-bold cursor-pointer">{t('action.close')}</button>
        </div>
      </div>
    </div>
    {showTrack && <TrackBusSheet bookingId={info.bookingId} onClose={() => setShowTrack(false)} />}
    </>
  )
}
