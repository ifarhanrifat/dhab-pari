// One KPI tile — owner/fleet-manager and admin Transport overviews lay
// these out 2x2 on phone, one row on desktop (grid-cols-2 md:grid-cols-4
// at the call site; this component is just the tile). Figures use Inter
// with tabular-nums (font-mono-numeric isn't a thing here — .ltr-num,
// already used elsewhere in the app for exactly this, does the job) so a
// column of them lines up instead of each digit taking its own width.

import type { LucideIcon } from 'lucide-react'

interface KpiCardProps {
  label: string
  value: string
  icon?: LucideIcon
  tone?: 'default' | 'warning' | 'error'
}

const TONE_COLOR: Record<NonNullable<KpiCardProps['tone']>, string> = {
  default: 'var(--color-tr-text)',
  warning: '#92400e',
  error: '#b91c1c',
}

export function KpiCard({ label, value, icon: Icon, tone = 'default' }: KpiCardProps) {
  return (
    <div className="bg-white rounded-xl p-4 border flex flex-col gap-2 min-h-[88px]" style={{ borderColor: 'var(--color-tr-border)' }}>
      <div className="flex items-center justify-between gap-2">
        <span className="font-sans text-[12px]" style={{ color: 'var(--color-tr-text-muted)' }}>{label}</span>
        {Icon && <Icon size={20} strokeWidth={2} style={{ color: 'var(--color-tr-text-muted)' }} />}
      </div>
      <span className="ltr-num tabular-nums font-sans text-[22px] font-bold leading-none" style={{ color: TONE_COLOR[tone] }}>{value}</span>
    </div>
  )
}
