'use client'

// Design order D1.12 (docs/design-order-dec28.md, section 2.5): the
// ONE floating element a rider should ever see, replacing the bigger
// card FloatingBookingsHub.tsx currently shows. This component is
// presentational only — it takes bookings as props and calls back on
// tap, it doesn't fetch anything itself. Wiring it in to replace
// FloatingBookingsHub across the ~10 pages that mount it today is a
// separate, carefully-reviewed pass (that file also coordinates with
// FloatingWhatsAppButton/FloatingDockContext for the same screen
// corner, which this component knows nothing about yet) — not done
// here.
//
// Countdown text is deliberately its own small formatter rather than
// urduFormat.ts's formatMinutesDuration: that one can combine two
// units ("1 دن 2 گھنٹے"), but the brief's own examples ("2 دن"/
// "5 گھنٹے"/"40 منٹ") are always a single unit. Reuses that file's
// dr.daysUnit/hoursUnit/minUnit i18n keys for the word itself so this
// isn't a second source of the same three words.

import { useEffect, useState } from 'react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { Icon } from '@/components/ui/Icon'
import { formatUrduDateShort, formatUrduTime12, formatTime12 } from '@/lib/urduFormat'
import { MobilityBottomSheet } from '@/components/mobility/MobilityBottomSheet'

export interface BookingPillItem {
  id: string
  routeLabel: string
  departureAt: string // ISO
  isPaid: boolean
}

interface BookingPillProps {
  bookings: BookingPillItem[]
  onOpenBooking: (id: string) => void
  hidden?: boolean
}

function useNowTicking() {
  const [now, setNow] = useState(() => Date.now())
  useEffect(() => {
    const iv = setInterval(() => setNow(Date.now()), 30_000)
    return () => clearInterval(iv)
  }, [])
  return now
}

function formatCountdown(targetMs: number, now: number, t: (key: string, fallback?: string) => string): string {
  const minutes = Math.max(0, Math.round((targetMs - now) / 60_000))
  if (minutes >= 1440) return `${Math.round(minutes / 1440)} ${t('dr.daysUnit')}`
  if (minutes >= 60) return `${Math.round(minutes / 60)} ${t('dr.hoursUnit')}`
  return `${minutes} ${t('dr.minUnit')}`
}

function dateTimeLabel(iso: string, isUrdu: boolean): string {
  const d = new Date(iso)
  const time = String(d.getHours()).padStart(2, '0') + ':' + String(d.getMinutes()).padStart(2, '0')
  const datePart = formatUrduDateShort(d, true)
  const timePart = isUrdu ? formatUrduTime12(time) : formatTime12(d)
  return `${datePart} · ${timePart}`
}

export function BookingPill({ bookings, onOpenBooking, hidden }: BookingPillProps) {
  const { t, isUrdu } = useLocale()
  const now = useNowTicking()
  const [listOpen, setListOpen] = useState(false)

  if (hidden || bookings.length === 0) return null

  const sorted = [...bookings].sort((a, b) => new Date(a.departureAt).getTime() - new Date(b.departureAt).getTime())
  const first = sorted[0]
  const unpaid = !first.isPaid
  const multi = sorted.length > 1

  const pill = (
    <button
      type="button"
      dir={isUrdu ? 'rtl' : 'ltr'}
      onClick={() => (multi ? setListOpen(true) : onOpenBooking(first.id))}
      className="fixed bottom-[calc(76px+env(safe-area-inset-bottom))] end-4 z-[90] h-11 px-4 rounded-full shadow-lg flex items-center gap-2 font-sans text-[13px] font-bold text-white cursor-pointer"
      style={{ background: unpaid ? 'var(--color-tr-warning-fg)' : 'var(--color-tr-accent-pressed)' }}
    >
      <Icon meaning="bus" size={18} className="text-white shrink-0" />
      {multi ? (
        <span>{isUrdu ? `${sorted.length} سفر` : `${sorted.length} trips`}</span>
      ) : (
        <>
          <span className="ltr-num">{dateTimeLabel(first.departureAt, isUrdu)}</span>
          <span className="ltr-num">· {formatCountdown(new Date(first.departureAt).getTime(), now, t)}</span>
          {unpaid && <span>· {isUrdu ? 'ادائیگی باقی' : 'Payment due'}</span>}
        </>
      )}
    </button>
  )

  return (
    <>
      {pill}
      {listOpen && (
        <MobilityBottomSheet title={isUrdu ? 'آپ کے سفر' : 'Your trips'} onClose={() => setListOpen(false)}>
          <div className="flex flex-col gap-2">
            {sorted.map((b) => (
              <button
                key={b.id}
                type="button"
                onClick={() => { setListOpen(false); onOpenBooking(b.id) }}
                className="flex items-center justify-between gap-3 px-3 py-2.5 rounded-xl border text-start cursor-pointer"
                style={{ borderColor: 'var(--color-tr-border)' }}
              >
                <span className="flex flex-col gap-0.5 min-w-0">
                  <span className="font-sans text-[13px] font-bold truncate" style={{ color: 'var(--color-tr-text)' }}>{b.routeLabel}</span>
                  <span className="font-sans text-[11.5px] ltr-num" style={{ color: 'var(--color-tr-text-muted)' }}>{dateTimeLabel(b.departureAt, isUrdu)}</span>
                </span>
                <span className="font-sans text-[11.5px] font-semibold ltr-num shrink-0" style={{ color: !b.isPaid ? 'var(--color-tr-warning-fg)' : 'var(--color-tr-text-muted)' }}>
                  {!b.isPaid ? (isUrdu ? 'ادائیگی باقی' : 'Payment due') : formatCountdown(new Date(b.departureAt).getTime(), now, t)}
                </span>
              </button>
            ))}
          </div>
        </MobilityBottomSheet>
      )}
    </>
  )
}
