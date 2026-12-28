'use client'

import type { ReactNode } from 'react'

// Dec 28 design order, D2.2: "page header component and spacing (no
// blank bands)." The actual blank-band bug (My bookings floating
// centered in empty space) and the decorative green top bar were both
// separate, already-fixed problems (see MobilityLayout's isListPage
// comment and PortalHeader.tsx's D2.1 comment) — this is the leftover
// piece: a shared heading shape new pages can reach for instead of
// each hand-rolling its own <h1> + icon + subtitle spacing, which is
// how the inconsistent spacing crept in across the app in the first
// place. Not retrofitted onto every existing page's heading in one
// pass — that's a large, low-risk-reduction churn for a cosmetic
// match; new pages adopt it going forward.
interface PageHeaderProps {
  title: string
  icon?: ReactNode
  subtitle?: string
  action?: ReactNode
}

export function PageHeader({ title, icon, subtitle, action }: PageHeaderProps) {
  return (
    <div className="flex items-start justify-between gap-3 mb-4">
      <div className="min-w-0">
        <h1 className="font-bold text-[20px] sm:text-[22px] text-dp2-text-ink flex items-center gap-2">
          {icon}{title}
        </h1>
        {subtitle && <p className="text-[12.5px] text-dp2-text-muted mt-0.5">{subtitle}</p>}
      </div>
      {action && <div className="shrink-0">{action}</div>}
    </div>
  )
}
