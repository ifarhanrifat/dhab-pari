'use client'

import { useMemo, useState } from 'react'
import { ChevronLeft, ChevronRight, CalendarDays } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { Chip, ChipRow } from '@/components/ui/Chip'
import { MobilityBottomSheet } from '@/components/mobility/MobilityBottomSheet'

// Design order D1.5: "a row of three chips (آج، کل، پرسوں) plus a
// 'تاریخ' chip that opens a month calendar sheet (week starts Monday,
// past days disabled, days with buses get a dot). Shows 29/12/2026."
//
// src/components/mobility/AvailabilityCalendarPicker.tsx already exists
// but is a poor fit to reuse here: it hard-requires a routeId and calls
// a specific live-availability RPC (route_seats_available_range) to
// color every cell, starts its week on Sunday not Monday, and has no
// way to just mark a plain optional set of dates with a dot. This is a
// smaller, generic sheet -- no RPC, an optional dot set the caller
// already has in hand.
function toISO(d: Date) { return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}` }
function startOfMonth(d: Date) { return new Date(d.getFullYear(), d.getMonth(), 1) }
function addMonths(d: Date, n: number) { return new Date(d.getFullYear(), d.getMonth() + n, 1) }
function addDays(d: Date, n: number) { const x = new Date(d); x.setDate(x.getDate() + n); return x }
// DD/MM/YYYY, always Latin digits -- this app's standing rule keeps
// dates in English even in Urdu mode (see feedback_dhabpari_dates_stay_
// english in project memory); do not localize this format.
function formatDMY(iso: string) { const [y, m, d] = iso.split('-'); return `${d}/${m}/${y}` }

interface CalendarSheetProps {
  value: string
  onChange: (iso: string) => void
  onClose: () => void
  datesWithTrips?: Set<string>
}

function CalendarSheet({ value, onChange, onClose, datesWithTrips }: CalendarSheetProps) {
  const { t, isUrdu } = useLocale()
  const todayIso = toISO(new Date())
  const [viewMonth, setViewMonth] = useState(() => startOfMonth(new Date(value || todayIso)))

  // Monday-start grid (brief: "week starts Monday"), always 42 cells
  // same as AvailabilityCalendarPicker's own spillover approach.
  const gridStart = useMemo(() => { const dow = (viewMonth.getDay() + 6) % 7; return addDays(viewMonth, -dow) }, [viewMonth])
  const gridDays = useMemo(() => Array.from({ length: 42 }, (_, i) => addDays(gridStart, i)), [gridStart])

  const weekdayLabels = isUrdu
    ? ['پیر', 'منگل', 'بدھ', 'جمعرات', 'جمعہ', 'ہفتہ', 'اتوار']
    : ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su']
  const monthLabel = viewMonth.toLocaleDateString(isUrdu ? 'ur' : 'en-US', { month: 'long', year: 'numeric' })
  const prevMonthLastDay = new Date(viewMonth.getFullYear(), viewMonth.getMonth(), 0)
  const canGoPrev = toISO(prevMonthLastDay) >= todayIso

  const pick = (iso: string) => { onChange(iso); onClose() }

  return (
    <MobilityBottomSheet title={t('mv.pickTravelDateHeading')} onClose={onClose}>
      <div className="flex items-center justify-between mb-2.5">
        <button type="button" onClick={() => setViewMonth((m) => addMonths(m, -1))} disabled={!canGoPrev}
          className="p-1.5 rounded-lg border cursor-pointer disabled:opacity-30 disabled:cursor-not-allowed" style={{ borderColor: 'var(--color-tr-border)', color: 'var(--color-tr-text)' }}>
          <ChevronLeft size={16} />
        </button>
        <p className="font-sans text-[13.5px] font-bold ltr-num" style={{ color: 'var(--color-tr-text)' }}>{monthLabel}</p>
        <button type="button" onClick={() => setViewMonth((m) => addMonths(m, 1))}
          className="p-1.5 rounded-lg border cursor-pointer" style={{ borderColor: 'var(--color-tr-border)', color: 'var(--color-tr-text)' }}>
          <ChevronRight size={16} />
        </button>
      </div>

      <div className="grid grid-cols-7 gap-1 mb-1">
        {weekdayLabels.map((w) => (
          <p key={w} className="font-sans text-[10px] font-bold text-center uppercase" style={{ color: 'var(--color-tr-text-muted)' }}>{w}</p>
        ))}
      </div>

      <div className="grid grid-cols-7 gap-1">
        {gridDays.map((d) => {
          const iso = toISO(d)
          const inMonth = d.getMonth() === viewMonth.getMonth()
          const isPast = iso < todayIso
          const isSelected = iso === value
          const hasTrips = datesWithTrips?.has(iso)
          return (
            <button key={iso} type="button" disabled={isPast} onClick={() => pick(iso)}
              className={`flex flex-col items-center justify-center gap-0.5 rounded-lg py-1.5 cursor-pointer disabled:cursor-not-allowed transition-colors ${
                isPast ? 'opacity-25' : !inMonth ? 'opacity-60' : ''
              }`}
              style={{
                background: isSelected ? 'var(--color-tr-accent)' : 'transparent',
                color: isSelected ? '#fff' : 'var(--color-tr-text)',
              }}
            >
              <span className="font-sans text-[12.5px] font-bold ltr-num">{d.getDate()}</span>
              {hasTrips && !isPast && (
                <span className="w-1 h-1 rounded-full" style={{ background: isSelected ? '#fff' : 'var(--color-tr-accent)' }} />
              )}
            </button>
          )
        })}
      </div>
    </MobilityBottomSheet>
  )
}

export function DateChips({ value, onChange, datesWithTrips, className = '' }: {
  value: string
  onChange: (iso: string) => void
  datesWithTrips?: Set<string>
  className?: string
}) {
  const { isUrdu } = useLocale()
  const [sheetOpen, setSheetOpen] = useState(false)
  const today = new Date()
  const quickDates = useMemo(() => [toISO(today), toISO(addDays(today, 1)), toISO(addDays(today, 2))], []) // eslint-disable-line react-hooks/exhaustive-deps
  const quickLabels = isUrdu ? ['آج', 'کل', 'پرسوں'] : ['Today', 'Tomorrow', 'Day after']
  const isCustom = !!value && !quickDates.includes(value)

  return (
    <>
      <ChipRow className={className}>
        {quickDates.map((iso, i) => (
          <Chip key={iso} selected={value === iso} onClick={() => onChange(iso)}>{quickLabels[i]}</Chip>
        ))}
        <Chip selected={isCustom} icon={<CalendarDays size={14} />} onClick={() => setSheetOpen(true)}>
          {isCustom ? <span className="ltr-num">{formatDMY(value)}</span> : (isUrdu ? 'تاریخ' : 'Date')}
        </Chip>
      </ChipRow>
      {sheetOpen && (
        <CalendarSheet value={value} onChange={onChange} onClose={() => setSheetOpen(false)} datesWithTrips={datesWithTrips} />
      )}
    </>
  )
}
