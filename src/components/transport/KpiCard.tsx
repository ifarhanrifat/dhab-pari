// One KPI tile — owner/fleet-manager and admin Transport overviews lay
// these out 2x2 on phone, one row on desktop (grid-cols-2 md:grid-cols-4
// at the call site; this component is just the tile). Figures use Inter
// with tabular-nums (font-mono-numeric isn't a thing here — .ltr-num,
// already used elsewhere in the app for exactly this, does the job) so a
// column of them lines up instead of each digit taking its own width.

import { ArrowUp, ArrowDown } from 'lucide-react'
import type { LucideIcon } from 'lucide-react'
import { Skeleton } from '@/components/ui/Skeleton'

interface KpiCardProps {
  label: string
  value: string
  icon?: LucideIcon
  tone?: 'default' | 'warning' | 'error' | 'accent'
  // Change since yesterday, as a signed percentage (Claude Duet's step 0
  // review, item 2) — e.g. 12 renders a green "12%" with an up arrow,
  // -4 a red "4%" with a down arrow. Omit when there's no prior-day
  // figure to compare against (a brand-new counter, a freshly added bus).
  changePct?: number
}

const TONE_COLOR: Record<NonNullable<KpiCardProps['tone']>, string> = {
  default: 'var(--color-tr-text)',
  warning: '#92400e',
  error: '#b91c1c',
  accent: '#fff',
}

export function KpiCard({ label, value, icon: Icon, tone = 'default', changePct }: KpiCardProps) {
  const accent = tone === 'accent'
  const muted = accent ? 'rgba(255,255,255,0.8)' : 'var(--color-tr-text-muted)'
  return (
    <div
      className="rounded-xl p-4 flex flex-col gap-2 min-h-[96px]"
      style={accent ? { background: 'var(--color-tr-accent)' } : { background: '#fff', border: '1px solid var(--color-tr-border)' }}
    >
      <div className="flex items-center justify-between gap-2">
        <span className="tr-text-label" style={{ color: muted }}>{label}</span>
        {Icon && <Icon size={20} strokeWidth={2} style={{ color: muted }} />}
      </div>
      <div className="flex items-end justify-between gap-2">
        <span className="ltr-num tabular-nums font-sans tr-text-kpi" style={{ color: TONE_COLOR[tone] }}>{value}</span>
        {typeof changePct === 'number' && (
          <span
            className="ltr-num tabular-nums tr-text-label font-semibold inline-flex items-center gap-0.5 shrink-0 mb-0.5"
            style={{ color: accent ? '#fff' : changePct >= 0 ? '#047857' : '#b91c1c' }}
          >
            {changePct >= 0 ? <ArrowUp size={14} strokeWidth={2.5} /> : <ArrowDown size={14} strokeWidth={2.5} />}
            {Math.abs(changePct)}%
          </span>
        )}
      </div>
    </div>
  )
}

// Matches KpiCard's exact DOM shape (same padding, same min-height, same
// two-row layout) so a loading grid doesn't visually jump when the real
// cards swap in — Claude Duet's step 0 review flagged the previous
// demo's generic StatCardSkeleton/CardSkeleton mix as "uneven" because
// neither actually matched this card's own proportions.
export function KpiCardSkeleton() {
  return (
    <div className="bg-white rounded-xl p-4 border flex flex-col gap-2 min-h-[96px]" style={{ borderColor: 'var(--color-tr-border)' }}>
      <div className="flex items-center justify-between gap-2">
        <Skeleton className="h-3.5 w-16" />
        <Skeleton className="h-5 w-5 rounded" />
      </div>
      <Skeleton className="h-7 w-24" />
    </div>
  )
}
