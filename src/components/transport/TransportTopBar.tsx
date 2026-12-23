'use client'

// Per-screen top bar for the Transport re-skin — sits inside each
// screen's own content (not baked into TransportShell), since the brief
// treats "app shell" and "top bar" as two separate shared pieces and a
// couple of screens need a right-side action the others don't (the
// driver's SOS button, section 5: "SOS as a red top-bar button" — a
// fixed, always-reachable button belongs in chrome the user never has to
// scroll past, not floating over the page content it sits above).
//
// search/dateRange/notificationCount (desktop-only, Claude Duet's step 0
// review, item 9) are presentational props with no fetch logic of their
// own — each real screen decides what real count/filter to wire up later;
// this component only renders what it's given. Sample values only on the
// demo preview page.

import { useState } from 'react'
import { Menu, ChevronLeft, ChevronRight, Search, Bell } from 'lucide-react'
import Link from 'next/link'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { useTransportDrawer } from './TransportShell'

export type TransportDateRange = 'today' | 'week' | 'month'

const DATE_RANGE_LABEL: Record<TransportDateRange, string> = {
  today: 'آج',
  week: 'اس ہفتے',
  month: 'اس مہینے',
}

interface TransportTopBarProps {
  title: string
  backHref?: string
  right?: React.ReactNode
  search?: { value: string; onChange: (value: string) => void; placeholder?: string }
  dateRange?: { value: TransportDateRange; onChange: (value: TransportDateRange) => void }
  notificationCount?: number
  onNotificationsClick?: () => void
}

export function TransportTopBar({ title, backHref, right, search, dateRange, notificationCount, onNotificationsClick }: TransportTopBarProps) {
  const { isUrdu } = useLocale()
  const openDrawer = useTransportDrawer()
  const BackIcon = isUrdu ? ChevronRight : ChevronLeft
  const [localSearch, setLocalSearch] = useState('')
  const searchValue = search?.value ?? localSearch

  return (
    <header
      className="sticky top-0 z-20 bg-white border-b flex items-center gap-2 px-4"
      style={{ borderColor: 'var(--color-tr-border)', paddingTop: 'calc(env(safe-area-inset-top, 0px) + 12px)', paddingBottom: '12px' }}
    >
      {backHref ? (
        <Link href={backHref} aria-label="پیچھے" className="shrink-0 min-w-[48px] min-h-[48px] -ms-2 flex items-center justify-center" style={{ color: 'var(--color-tr-text)' }}>
          <BackIcon size={20} />
        </Link>
      ) : (
        openDrawer && (
          <button onClick={openDrawer} aria-label="مینو" className="md:hidden shrink-0 min-w-[48px] min-h-[48px] -ms-2 flex items-center justify-center cursor-pointer" style={{ color: 'var(--color-tr-text)' }}>
            <Menu size={20} />
          </button>
        )
      )}
      <h1 className="min-w-0 truncate font-sans tr-text-title font-bold flex-1" style={{ color: 'var(--color-tr-text)' }}>{title}</h1>

      {search && (
        <div className="hidden md:flex items-center gap-2 px-3 h-10 rounded-lg border w-[220px]" style={{ borderColor: 'var(--color-tr-border)' }}>
          <Search size={16} style={{ color: 'var(--color-tr-text-muted)' }} className="shrink-0" />
          <input
            value={searchValue}
            onChange={(e) => { setLocalSearch(e.target.value); search.onChange(e.target.value) }}
            placeholder={search.placeholder}
            className="w-full bg-transparent outline-none font-sans tr-text-label"
            style={{ color: 'var(--color-tr-text)' }}
          />
        </div>
      )}

      {dateRange && (
        <div className="hidden md:flex items-center rounded-lg border p-0.5 shrink-0" style={{ borderColor: 'var(--color-tr-border)' }}>
          {(['today', 'week', 'month'] as const).map((r) => (
            <button
              key={r}
              onClick={() => dateRange.onChange(r)}
              className="px-2.5 h-8 rounded-md font-sans tr-text-label font-semibold cursor-pointer whitespace-nowrap"
              style={dateRange.value === r ? { background: 'var(--color-tr-accent)', color: '#fff' } : { color: 'var(--color-tr-text-muted)' }}
            >
              {DATE_RANGE_LABEL[r]}
            </button>
          ))}
        </div>
      )}

      {typeof notificationCount === 'number' && (
        <button
          onClick={onNotificationsClick}
          aria-label="اطلاعات"
          className="hidden md:flex shrink-0 relative min-w-[44px] min-h-[44px] items-center justify-center rounded-lg cursor-pointer"
          style={{ color: 'var(--color-tr-text)' }}
        >
          <Bell size={20} />
          {notificationCount > 0 && (
            <span className="absolute top-1.5 end-1.5 bg-red-600 text-white text-[10px] font-bold rounded-full min-w-[16px] h-4 px-1 flex items-center justify-center">
              {notificationCount > 99 ? '99+' : notificationCount}
            </span>
          )}
        </button>
      )}

      {right}
    </header>
  )
}
