'use client'

// 874: the printable ticket the booking officer hands (or re-prints) for a
// counter-sold seat — ticket number + QR (so boarding can be checked in by
// a scan, not just typing the number) plus everything the rider needs to
// board and everything the driver/other officer needs to verify them.

import { useEffect, useState } from 'react'
import QRCode from 'qrcode'
import { DocumentFooter } from '@/components/admin/DocumentFooter'
import { fetchBrandingSettings } from '@/lib/branding'
import { dt, type Lang } from '@/lib/docTranslations'
import { formatUrduTime12 } from '@/lib/urduFormat'
import { useSite } from '@/components/layout/SiteProvider'

export interface ManualTicketLeg {
  ticketNo: string
  origin: string
  destination: string
  // Dec 29 round-4-retest leftover 0.1: the ticket always printed the
  // English city name even when lang === 'ur'.
  originUr?: string | null
  destinationUr?: string | null
  travelDate: string
  departureTime: string | null
  seats: number
  seatNumbers: number[] | null
  amountPkr?: number
  discountPct?: number
  discountValue?: number
  estimatedDurationMinutes?: number | null
  // F7, Dec 27 fix order: same optional-field convention as
  // estimatedDurationMinutes above -- left unset just hides the row.
  luggageAllowance?: string | null
  reportingMinutes?: number | null
  cnicRequired?: boolean
}

export interface ManualTicketData {
  ticketNo: string
  passengerName: string
  passengerMobile: string | null
  emergencyContactPhone: string | null
  origin: string
  destination: string
  originUr?: string | null
  destinationUr?: string | null
  travelDate: string
  departureTime: string | null
  seats: number
  seatNumbers: number[] | null
  amountPkr: number
  ownerName: string
  vehicleNumber: string | null
  serviceCode: string | null
  // Company identity/help-number/terminal, added once migration 1201's
  // confirmed-only help numbers existed to show safely — populated by
  // vehicle_payment_info, the same RPC RideTicketSheet already used.
  serviceName?: string | null
  serviceNameUr?: string | null
  logoUrl?: string | null
  mainHelpNumber?: string | null
  boardingTerminal?: { address: string | null; address_ur: string | null; phone: string | null } | null
  boardStopLabel: string | null
  boardStopLabelUr?: string | null
  paymentMethod: string
  // 2026-11-17: booking wizard Phase B's data, wired onto the ticket
  // itself — a map-pickup pin needs the GPS/map link and a pending-
  // approval note to travel with the ticket, same as the
  // SAFAR_Admin_Dashboard_Professional_Booking-4.html reference does.
  bookedAtTerminal?: string | null
  pickupApprovalPending?: boolean
  pickupLat?: number | null
  pickupLng?: number | null
  discountPct?: number
  discountValue?: number
  estimatedDurationMinutes?: number | null
  // F7, Dec 27 fix order: same optional-field convention as
  // estimatedDurationMinutes above -- left unset just hides the row.
  luggageAllowance?: string | null
  reportingMinutes?: number | null
  cnicRequired?: boolean
  returnLeg?: ManualTicketLeg | null
}

function discountLabel(lang: Lang, pct?: number, value?: number) {
  if (!pct && !value) return null
  const parts: string[] = []
  if (pct) parts.push(`${pct}%`)
  if (value) parts.push(`₨${fmt(value)}`)
  return parts.join(' + ') + (lang === 'ur' ? ' کم' : ' off')
}

function fmt(n: number) {
  return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 })
}

// route_duration_min already existed (road-path-derived, same field the
// public marketplace's bus-browse page already showed) -- just wasn't
// on this ticket yet. Null means no map path was ever drawn for this
// route, so omit the field entirely rather than printing a guess.
function durationLabel(lang: Lang, minutes?: number | null) {
  if (!minutes) return null
  const h = Math.floor(minutes / 60); const m = minutes % 60
  const parts: string[] = []
  if (h) parts.push(lang === 'ur' ? `${h} گھنٹے` : `${h}h`)
  if (m) parts.push(lang === 'ur' ? `${m} منٹ` : `${m}m`)
  return parts.join(' ')
}

// F7, Dec 27 fix order: reporting time printed as a derived "report by"
// clock time, mirroring departureTime's own formatUrduTime12 call
// above (this document calls it regardless of lang, an existing
// pre-F7 pattern, not something this feature changes).
function reportByLabel(departureTime: string | null, reportingMin?: number | null): string | null {
  if (!departureTime || reportingMin == null) return null
  const [h, m] = departureTime.slice(0, 5).split(':').map(Number)
  const total = (((h * 60 + m - reportingMin) % (24 * 60)) + 24 * 60) % (24 * 60)
  const hhmm = `${String(Math.floor(total / 60)).padStart(2, '0')}:${String(total % 60).padStart(2, '0')}`
  return formatUrduTime12(hhmm)
}

// Item 8, 2026-12-24: the raw db value ("cash", "easypaisa"...) used to
// print verbatim, lowercase, in English regardless of the ticket's own
// language — same mapping pp.method.* already uses for the owner/staff
// UI, just via docTranslations since this is a printed document, not an
// app screen.
function paymentMethodLabel(lang: Lang, method: string): string {
  switch (method) {
    case 'cash': return dt(lang, 'ticketPaymentCash')
    case 'bank': return dt(lang, 'ticketPaymentBank')
    case 'easypaisa': return dt(lang, 'ticketPaymentEasypaisa')
    case 'jazzcash': return dt(lang, 'ticketPaymentJazzcash')
    case 'direct': return dt(lang, 'ticketPaymentDirect')
    default: return method
  }
}

export function ManualTicketDocument({ data }: { data: ManualTicketData }) {
  const site = useSite()
  const [qr, setQr] = useState('')
  const [returnQr, setReturnQr] = useState('')
  // Item 8, 2026-12-24: this document used to be hardcoded English no
  // matter what the committee's own display_language setting said —
  // every other printed slip here (ReceiptDocument, DocumentHeader/
  // Footer) already falls back to that setting; this one just never
  // read it.
  const [lang, setLang] = useState<Lang>('ur')

  useEffect(() => {
    QRCode.toDataURL(data.ticketNo, { margin: 1, width: 150 }).then(setQr)
    fetchBrandingSettings().then((b) => setLang(b.language === 'en' ? 'en' : 'ur'))
  }, [data.ticketNo])

  // 2026-11-27: real gap — the return leg already gets its own real
  // ticket number server-side (record_manual_return_booking generates
  // a distinct ticket_no), but this document never generated a QR for
  // it, so there was nothing to scan at return boarding except typing
  // the number by hand.
  useEffect(() => {
    if (!data.returnLeg) { setReturnQr(''); return }
    QRCode.toDataURL(data.returnLeg.ticketNo, { margin: 1, width: 150 }).then(setReturnQr)
  }, [data.returnLeg?.ticketNo]) // eslint-disable-line react-hooks/exhaustive-deps

  const mapUrl = data.pickupLat != null && data.pickupLng != null ? `https://www.google.com/maps?q=${data.pickupLat},${data.pickupLng}` : null

  return (
    <div className="p-5 max-w-[420px] mx-auto bg-white text-[#1e293b]" dir={lang === 'ur' ? 'rtl' : 'ltr'} style={lang === 'ur' ? { fontFamily: 'var(--font-urdu), serif' } : undefined}>
      {/* Real bug caught live, 2026-12-26: this used DocumentHeader, a
          shared component built for the platform committee's own
          documents (bills, receipts, reports) -- it fetches and shows
          the COMMITTEE's own name/logo, unrelated to the fleet whose
          bus this ticket is actually for. The fleet's own identity is
          the real letterhead here -- real feedback, 2026-12-27: it was
          rendering as a small afterthought below a generic title; a
          ticket should lead with whose bus it is, the way a real bus
          company's printed ticket does, then the "Bus Ticket" label
          underneath it as a plain subtitle. */}
      {(data.serviceName || data.serviceNameUr) && (
        <div className="flex items-center gap-3 mb-2">
          {data.logoUrl && <img src={data.logoUrl} alt="" className="w-14 h-14 rounded-lg object-cover shrink-0 border border-[#e5e2d0]" />}
          <div className="min-w-0">
            <p className="font-sans text-[16px] font-bold text-[#1e293b] truncate"><bdi>{lang === 'ur' ? (data.serviceNameUr || data.serviceName) : (data.serviceName || data.serviceNameUr)}</bdi></p>
            {data.serviceCode && <p className="font-sans text-[11px] text-[#64748b] ltr-num">{data.serviceCode}</p>}
          </div>
        </div>
      )}
      <div className="text-center mb-3 pb-3 border-b border-[#e5e2d0]">
        <p className="font-sans text-[11.5px] font-bold text-[#64748b] uppercase tracking-[0.08em]">{dt(lang, 'ticketTitle')}</p>
      </div>

      {/* Shared passenger info — one passenger, both legs */}
      <div className="grid grid-cols-2 gap-2.5 text-[12.5px] mb-3">
        <div><p className="text-[#64748b] text-[10.5px]">{dt(lang, 'ticketPassenger')}</p><p className="font-semibold">{data.passengerName}</p></div>
        <div><p className="text-[#64748b] text-[10.5px]">{dt(lang, 'mobile')}</p><p className="font-semibold ltr-num">{data.passengerMobile ?? '—'}</p></div>
        {/* Item 8, 2026-12-24: this used to show the owner/driver's name
            — the real complaint was staff and riders need the bus's own
            plate to match it against the vehicle at the terminal, not
            who it belongs to. */}
        <div><p className="text-[#64748b] text-[10.5px]">{dt(lang, 'ticketBus')}</p><p className="font-semibold ltr-num">{data.vehicleNumber ?? '—'}</p></div>
        <div><p className="text-[#64748b] text-[10.5px]">{dt(lang, 'ticketPayment')}</p><p className="font-semibold">{paymentMethodLabel(lang, data.paymentMethod)}</p></div>
        {data.bookedAtTerminal && (
          <div><p className="text-[#64748b] text-[10.5px]">{dt(lang, 'ticketBookedAt')}</p><p className="font-semibold">{data.bookedAtTerminal}</p></div>
        )}
        {data.emergencyContactPhone && (
          <div className="col-span-2"><p className="text-[#64748b] text-[10.5px]">{dt(lang, 'ticketEmergencyContact')}</p><p className="font-semibold ltr-num">{data.emergencyContactPhone}</p></div>
        )}
      </div>

      {/* Real ask, 2026-11-27: "the ticket print should have two
          separate sections, one for departure with qr code and one for
          the return with qr code" — each leg is now its own bordered
          block with its own ticket number, its own QR, and its own seat
          number, instead of one QR up top covering only the outbound
          half. */}
      <div className="mb-3 p-3 rounded-lg border-2 border-[#166534] bg-[#F0FDF4]">
        <div className="flex items-center justify-between mb-2">
          <p className="font-sans text-[10px] font-bold uppercase tracking-[0.08em] text-[#166534]">{dt(lang, 'ticketDeparture')} · #{data.ticketNo}</p>
          <span className={`font-sans text-[9px] font-bold uppercase tracking-[0.06em] px-2 py-0.5 rounded-full ${data.pickupApprovalPending ? 'bg-amber-100 text-amber-700' : 'bg-emerald-100 text-emerald-700'}`}>
            {data.pickupApprovalPending ? dt(lang, 'ticketPendingApproval') : dt(lang, 'ticketConfirmed')}
          </span>
        </div>
        {/* Real feedback, 2026-12-27: "no indication like this from and
            to destination" -- the route used to be buried as two small
            grid cells among seven other fields. This is the one thing
            a rider glances at the ticket to confirm. */}
        {/* L9, Dec 27 fix order: the per-city <bdi> tags only isolate
            each name's own internal letter order -- they don't stop
            an RTL document from reordering the three SIBLINGS (origin,
            arrow, destination) themselves, which is what actually
            flipped this to "Karachi → Peshawar" in Urdu. An explicit
            dir="ltr" on the row fixes the sibling order; the per-city
            bdi stays so an Urdu city name's own letters still render
            correctly within that fixed left-to-right slot. */}
        <p dir="ltr" className="flex items-center justify-center gap-2 font-sans text-[15px] font-bold mb-2">
          <bdi>{(lang === 'ur' ? data.boardStopLabelUr : null) ?? data.boardStopLabel ?? (lang === 'ur' ? data.originUr : null) ?? data.origin}</bdi> <span className="text-[#166534]">→</span> <bdi>{(lang === 'ur' ? data.destinationUr : null) ?? data.destination}</bdi>
        </p>
        <div className="flex items-start justify-between gap-3">
          <div className="grid grid-cols-2 gap-2 text-[12px] flex-1">
            {/* Item 8, 2026-12-24: departureTime used to print the raw
                "HH:MM:SS" db value straight through, seconds and all.
                travelDate itself stays in English/ISO form -- dates are
                deliberately not Urdu-ified anywhere in this app. */}
            <div><p className="text-[#64748b] text-[10px]">{dt(lang, 'ticketTravelDate')}</p><p className="font-semibold ltr-num">{data.travelDate}{data.departureTime ? ` · ${formatUrduTime12(data.departureTime)}` : ''}</p></div>
            <div><p className="text-[#64748b] text-[10px]">{dt(lang, 'ticketSeats')}</p><p className="font-semibold ltr-num">{data.seats}{data.seatNumbers?.length ? ` (#${data.seatNumbers.join(', ')})` : ''}</p></div>
            <div><p className="text-[#64748b] text-[10px]">{dt(lang, 'ticketFare')}</p><p className="font-semibold ltr-num">₨{fmt(data.amountPkr)}</p></div>
            {/* L9, Dec 27 fix order: durationLabel/discountLabel mix a
                digit run with an Urdu suffix word ("24 گھنٹے") in one
                string -- .ltr-num's unicode-bidi: embed alone let the
                browser's bidi algorithm auto-detect this as an RTL run
                (first strong char is Urdu) and flip it to "گھنٹے 24".
                An explicit dir="ltr" bdi forces the embedded run's own
                base direction instead of leaving it to auto-detection. */}
            {durationLabel(lang, data.estimatedDurationMinutes) && (
              <div><p className="text-[#64748b] text-[10px]">{dt(lang, 'ticketDuration')}</p><p className="font-semibold ltr-num"><bdi dir="ltr">{durationLabel(lang, data.estimatedDurationMinutes)}</bdi></p></div>
            )}
            {discountLabel(lang, data.discountPct, data.discountValue) && (
              <div><p className="text-[#64748b] text-[10px]">{dt(lang, 'discount')}</p><p className="font-semibold ltr-num"><bdi dir="ltr">{discountLabel(lang, data.discountPct, data.discountValue)}</bdi></p></div>
            )}
            {reportByLabel(data.departureTime, data.reportingMinutes) && (
              <div><p className="text-[#64748b] text-[10px]">{dt(lang, 'ticketReportBy')}</p><p className="font-semibold ltr-num">{reportByLabel(data.departureTime, data.reportingMinutes)}</p></div>
            )}
            {data.luggageAllowance && (
              <div><p className="text-[#64748b] text-[10px]">{dt(lang, 'ticketLuggage')}</p><p className="font-semibold"><bdi>{data.luggageAllowance}</bdi></p></div>
            )}
          </div>
          {qr && <img src={qr} alt="Departure QR" width={78} height={78} className="shrink-0" />}
        </div>
        {data.cnicRequired && (
          <p className="mt-2 pt-2 border-t border-[#166534]/20 font-sans text-[10.5px] font-semibold text-[#92400e]">{dt(lang, 'ticketCnicRequired')}</p>
        )}
        {mapUrl && (
          <div className="mt-2 pt-2 border-t border-[#166534]/20">
            <p className="text-[#64748b] text-[10px]">{dt(lang, 'ticketPickupGpsPin')}</p>
            <p className="font-semibold ltr-num text-[11.5px]">{data.pickupLat!.toFixed(5)}, {data.pickupLng!.toFixed(5)}</p>
            <a href={mapUrl} target="_blank" rel="noopener noreferrer" className="font-sans text-[10.5px] font-bold text-[#166534]">{dt(lang, 'ticketOpenPickupPinInMap')} ↗</a>
            {data.pickupApprovalPending && <p className="font-sans text-[10px] text-amber-700 mt-1">{dt(lang, 'ticketAwaitingApproval')}</p>}
          </div>
        )}
      </div>

      {data.returnLeg && (
        <div className="mb-3 p-3 rounded-lg border-2 border-[#1d4ed8] bg-[#EFF6FF]">
          <p className="font-sans text-[10px] font-bold uppercase tracking-[0.08em] text-[#1d4ed8] mb-2">{dt(lang, 'ticketReturn')} · #{data.returnLeg.ticketNo}</p>
          {/* L9, Dec 27 fix order: same sibling-order fix as the
              outbound route line above. */}
          <p dir="ltr" className="flex items-center justify-center gap-2 font-sans text-[15px] font-bold mb-2">
            <bdi>{(lang === 'ur' ? data.returnLeg.originUr : null) ?? data.returnLeg.origin}</bdi> <span className="text-[#1d4ed8]">→</span> <bdi>{(lang === 'ur' ? data.returnLeg.destinationUr : null) ?? data.returnLeg.destination}</bdi>
          </p>
          <div className="flex items-start justify-between gap-3">
            <div className="grid grid-cols-2 gap-2 text-[12px] flex-1">
              <div><p className="text-[#64748b] text-[10px]">{dt(lang, 'ticketTravelDate')}</p><p className="font-semibold ltr-num">{data.returnLeg.travelDate}{data.returnLeg.departureTime ? ` · ${formatUrduTime12(data.returnLeg.departureTime)}` : ''}</p></div>
              <div><p className="text-[#64748b] text-[10px]">{dt(lang, 'ticketSeats')}</p><p className="font-semibold ltr-num">{data.returnLeg.seats}{data.returnLeg.seatNumbers?.length ? ` (#${data.returnLeg.seatNumbers.join(', ')})` : ''}</p></div>
              {data.returnLeg.amountPkr != null && (
                <div><p className="text-[#64748b] text-[10px]">{dt(lang, 'ticketFare')}</p><p className="font-semibold ltr-num">₨{fmt(data.returnLeg.amountPkr)}</p></div>
              )}
              {durationLabel(lang, data.returnLeg.estimatedDurationMinutes) && (
                <div><p className="text-[#64748b] text-[10px]">{dt(lang, 'ticketDuration')}</p><p className="font-semibold ltr-num"><bdi dir="ltr">{durationLabel(lang, data.returnLeg.estimatedDurationMinutes)}</bdi></p></div>
              )}
              {discountLabel(lang, data.returnLeg.discountPct, data.returnLeg.discountValue) && (
                <div><p className="text-[#64748b] text-[10px]">{dt(lang, 'discount')}</p><p className="font-semibold ltr-num"><bdi dir="ltr">{discountLabel(lang, data.returnLeg.discountPct, data.returnLeg.discountValue)}</bdi></p></div>
              )}
              {reportByLabel(data.returnLeg.departureTime, data.returnLeg.reportingMinutes) && (
                <div><p className="text-[#64748b] text-[10px]">{dt(lang, 'ticketReportBy')}</p><p className="font-semibold ltr-num">{reportByLabel(data.returnLeg.departureTime, data.returnLeg.reportingMinutes)}</p></div>
              )}
              {data.returnLeg.luggageAllowance && (
                <div><p className="text-[#64748b] text-[10px]">{dt(lang, 'ticketLuggage')}</p><p className="font-semibold"><bdi>{data.returnLeg.luggageAllowance}</bdi></p></div>
              )}
            </div>
            {returnQr && <img src={returnQr} alt="Return QR" width={78} height={78} className="shrink-0" />}
          </div>
          {data.returnLeg.cnicRequired && (
            <p className="mt-2 pt-2 border-t border-[#1d4ed8]/20 font-sans text-[10.5px] font-semibold text-[#92400e]">{dt(lang, 'ticketCnicRequired')}</p>
          )}
          {/* 2026-11-19: real gap — "Fare Paid" above only ever showed
              the outbound leg's amount; the return leg's own fare sat
              right below it with no combined total anywhere on the
              ticket, so the passenger/officer had to add the two
              numbers themselves. */}
          {data.returnLeg.amountPkr != null && (
            <div className="flex items-center justify-between mt-2 pt-2 border-t border-[#1d4ed8]/20">
              <p className="font-sans text-[11.5px] font-bold text-[#1e293b]">{dt(lang, 'ticketTotalPaid')}</p>
              <p className="font-sans text-[14px] font-bold ltr-num text-[#166534]">₨{fmt(data.amountPkr + data.returnLeg.amountPkr)}</p>
            </div>
          )}
        </div>
      )}

      {data.boardingTerminal && (data.boardingTerminal.address || data.boardingTerminal.address_ur || data.boardingTerminal.phone) && (
        <p className="font-sans text-[11px] text-[#64748b]">
          <bdi>{lang === 'ur' ? (data.boardingTerminal.address_ur || data.boardingTerminal.address) : (data.boardingTerminal.address || data.boardingTerminal.address_ur)}</bdi>
          {data.boardingTerminal.phone && <> · <span className="ltr-num">{data.boardingTerminal.phone}</span></>}
        </p>
      )}
      {/* Item 8, 2026-12-24: this used to pull branding.helpline_numbers
          — a different, water-supply-era number from the one every other
          mobility screen shows (site.whatsapp). Falls back to that same
          site number only when this fleet has no confirmed help number
          of its own (Part 1, the 2026-12-25 post-Plan-5 follow-up). */}
      {(data.mainHelpNumber ?? site.whatsapp) && <p className="font-sans text-[11px] text-[#64748b]">{dt(lang, 'helplineGeneral')}<span className="ltr-num">{data.mainHelpNumber ?? site.whatsapp}</span></p>}
      <p className="font-sans text-[10.5px] text-[#94a3b8] mt-1">{dt(lang, 'ticketPresentHint')}</p>

      <DocumentFooter lang={lang} />
    </div>
  )
}
