// Design order D1.11 (docs/design-order-dec28.md, section 2.5): the
// phone-width row shape for a booking/trip/departure list — a smaller,
// fixed-shape sibling to ResponsiveTable's own generic stacked card
// (that one is driven by an arbitrary columns[] array; this one has an
// opinionated 2-3 line shape with a status pill fixed to the title
// line, matching the brief's exact layout rather than a generic table
// row forced into a card).
import type { ReactNode } from 'react'
import { ChevronLeft, ChevronRight } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'

interface RowCardAction {
  label: string
  onClick: () => void
}

interface RowCardChevron {
  chevron: true
  onClick: () => void
}

interface RowCardProps {
  title: ReactNode
  statusPill?: ReactNode
  meta?: ReactNode
  moneyOrWarning?: ReactNode
  action?: RowCardAction | RowCardChevron
  className?: string
}

export function RowCard({ title, statusPill, meta, moneyOrWarning, action, className = '' }: RowCardProps) {
  const { isUrdu } = useLocale()
  const Chevron = isUrdu ? ChevronLeft : ChevronRight
  const isChevron = action && 'chevron' in action
  return (
    <div className={`rounded-2xl p-3.5 flex items-center gap-3 min-h-[72px] ${className}`} style={{ background: 'var(--color-tr-surface)', border: '1px solid var(--color-tr-border)' }}>
      <div className="min-w-0 flex-1 flex flex-col gap-1">
        <div className="flex items-center justify-between gap-2">
          <span className="font-sans tr-text-title font-bold truncate" style={{ color: 'var(--color-tr-text)' }}>{title}</span>
          {statusPill && <span className="shrink-0">{statusPill}</span>}
        </div>
        {meta && <span className="font-sans tr-text-label truncate" style={{ color: 'var(--color-tr-text-muted)' }}>{meta}</span>}
        {moneyOrWarning && <span className="font-sans tr-text-label font-semibold">{moneyOrWarning}</span>}
      </div>
      {action && (
        isChevron ? (
          <button type="button" onClick={action.onClick} aria-label="" className="shrink-0 p-1 cursor-pointer" style={{ color: 'var(--color-tr-text-muted)' }}>
            <Chevron size={20} />
          </button>
        ) : (
          <button
            type="button"
            onClick={action.onClick}
            className="shrink-0 h-10 px-3 rounded-xl font-sans text-[13px] font-semibold cursor-pointer"
            style={{ background: 'var(--color-tr-surface)', border: '1px solid color-mix(in srgb, var(--color-tr-accent) 40%, transparent)', color: 'var(--color-tr-accent)' }}
          >
            {action.label}
          </button>
        )
      )}
    </div>
  )
}
