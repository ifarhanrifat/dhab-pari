// 2026-11-16: shared presentational shells for the Fleet admin screens —
// the SAFAR-reference "panel / panel-head / panel-body", "stat", and
// "status pill" patterns, in dhab-pari's own green/cream theme. Purely
// visual: no data, no RPCs, no state. Every fleet page wraps its
// existing content in these so the section head (icon chip + title +
// one-line muted description + optional action), the divider and the
// body padding look identical across Dashboard, Counters, Staff,
// Drivers, Vehicles, Bookings, Chalan, Expenses, Cash, Reports, Routes.

import type { ReactNode } from 'react'
import Link from 'next/link'
import { Search, ShieldAlert } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'

type Tone = 'default' | 'danger' | 'warning'

const PANEL_BORDER: Record<Tone, string> = {
  default: 'border-[#e5e2d0]',
  danger: 'border-[#fecaca]',
  warning: 'border-[#fde68a]',
}

export function FleetPanel({ children, className = '', tone = 'default', id }: { children: ReactNode; className?: string; tone?: Tone; id?: string }) {
  return <div id={id} className={`bg-white border ${PANEL_BORDER[tone]} rounded-2xl overflow-hidden ${className}`}>{children}</div>
}

const HEAD_ICON: Record<Tone, string> = {
  default: 'bg-[#F0FDF4] text-[#166534]',
  danger: 'bg-[#FEF2F2] text-[#b91c1c]',
  warning: 'bg-[#FFFBEB] text-[#b45309]',
}
const HEAD_TITLE: Record<Tone, string> = {
  default: 'text-[#1e293b]',
  danger: 'text-[#b91c1c]',
  warning: 'text-[#92400e]',
}

export function FleetPanelHead({ icon, title, description, action, tone = 'default' }: {
  icon?: ReactNode; title: ReactNode; description?: ReactNode; action?: ReactNode; tone?: Tone
}) {
  return (
    <div className="flex items-center justify-between gap-2 px-3.5 py-2.5 border-b border-[#f1f5f9]">
      <div className="min-w-0 flex items-center gap-2">
        {icon && <span className={`w-7 h-7 rounded-lg flex items-center justify-center shrink-0 ${HEAD_ICON[tone]}`}>{icon}</span>}
        <div className="min-w-0">
          <p className={`t-card-title leading-tight ${HEAD_TITLE[tone]}`}>{title}</p>
          {description && <p className="t-card-sub leading-snug mt-0.5 truncate">{description}</p>}
        </div>
      </div>
      {action && <div className="shrink-0 flex items-center gap-1.5">{action}</div>}
    </div>
  )
}

/** `className` replaces the default `p-3.5` padding entirely when given. */
export function FleetPanelBody({ children, className }: { children: ReactNode; className?: string }) {
  return <div className={className ?? 'p-3.5'}>{children}</div>
}

/** Thin uppercase column-label strip for card lists that read as a table. */
export function FleetColumnLabels({ labels, className = '' }: { labels: ReactNode[]; className?: string }) {
  return (
    <div className={`flex items-center justify-between gap-2 px-3.5 py-1.5 bg-[#F9F9F6] border-b border-[#f1f5f9] ${className}`}>
      {labels.map((l, i) => (
        <span key={i} className={`t-help font-bold ${i === 0 ? 'min-w-0 truncate' : 'shrink-0 text-end'}`}>{l}</span>
      ))}
    </div>
  )
}

/** Stat tile: label top-start, icon chip top-end, big value, muted footnote. */
export function FleetStat({ label, value, icon, foot, valueClassName = 'text-[#166534]', className = '', href }: {
  label: ReactNode; value: ReactNode; icon?: ReactNode; foot?: ReactNode; valueClassName?: string; className?: string; href?: string
}) {
  const body = <>
    <div className="flex items-center justify-between gap-1">
      <span className="t-kpi-label font-bold truncate">{label}</span>
      {icon && <span className="w-6 h-6 rounded-lg bg-[#F0FDF4] flex items-center justify-center text-[#166534] font-bold text-[11px] shrink-0">{icon}</span>}
    </div>
    <p className={`t-kpi mt-1.5 ltr-num ${valueClassName}`}>{value}</p>
    {foot && <p className="t-help mt-0.5">{foot}</p>}
  </>
  // Round 6 live check, item 5 (dead taps): owner-overview stat cards
  // had no href at all -- this is the shared shell every one of them
  // renders through, so adding it once here wires all of them.
  if (href) return <Link href={href} className={`block bg-white border border-[#e5e2d0] rounded-xl p-3 min-w-0 ${className}`}>{body}</Link>
  return (
    <div className={`bg-white border border-[#e5e2d0] rounded-xl p-3 min-w-0 ${className}`}>
      {body}
    </div>
  )
}

/** 2-column field grid for create/add/record forms (SAFAR-reference `.form-grid`). */
export function FleetFormGrid({ children, className = '' }: { children: ReactNode; className?: string }) {
  return <div className={`grid grid-cols-2 gap-2.5 ${className}`}>{children}</div>
}

/** One stacked label + control cell inside `FleetFormGrid`; `full` spans both columns.
 * `optional` appends a small "optional" tag after the label instead of
 * callers writing "(اختیاری)"/"(optional)" into the label text itself
 * (Dec 30 fix order F4 change 2 / F5). `hint` renders one `.t-help`
 * line under the control for help text too long for a placeholder. */
export function FleetFormField({ label, full = false, optional = false, hint, children, className = '' }: {
  label: ReactNode; full?: boolean; optional?: boolean; hint?: ReactNode; children: ReactNode; className?: string
}) {
  const { t } = useLocale()
  return (
    <div className={`min-w-0 ${full ? 'col-span-2' : ''} ${className}`}>
      <label className="block t-label mb-1">{label}{optional && <span className="t-help ms-1">{t('action.optional')}</span>}</label>
      {children}
      {hint && <p className="t-help mt-1">{hint}</p>}
    </div>
  )
}

/** 2026-11-19: KPI grid wrapper — extracted from the identical raw
 * `grid grid-cols-2 gap-2.5` markup already copy-pasted on Vehicles/
 * Counters, so a new screen doesn't re-invent it a third time. */
export function FleetKpiRow({ children, cols = 2, className = '' }: { children: ReactNode; cols?: 2 | 3 | 4; className?: string }) {
  const colsClass = cols === 4 ? 'grid-cols-4' : cols === 3 ? 'grid-cols-3' : 'grid-cols-2'
  return <div className={`grid ${colsClass} gap-2.5 ${className}`}>{children}</div>
}

/** 2026-11-19: search(+filter) toolbar row — extracted from the
 * identical raw markup already copy-pasted on Vehicles/Counters
 * (absolutely-positioned search icon + input, optional trailing
 * filter control such as a `<select>`). */
export function FleetToolbar({ searchValue, onSearchChange, searchPlaceholder, filter, className = '' }: {
  searchValue: string; onSearchChange: (value: string) => void; searchPlaceholder: string; filter?: ReactNode; className?: string
}) {
  return (
    <div className={`flex gap-1.5 p-3 pb-0 ${className}`}>
      <div className="relative flex-1">
        <Search size={13} className="absolute top-1/2 -translate-y-1/2 start-2.5 text-[#94a3b8]" />
        <input value={searchValue} onChange={(e) => onSearchChange(e.target.value)} placeholder={searchPlaceholder}
          className="w-full ps-8 pe-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px]" />
      </div>
      {filter}
    </div>
  )
}

const PILL: Record<'green' | 'amber' | 'red' | 'blue' | 'gray', { bg: string; fg: string }> = {
  green: { bg: '#F0FDF4', fg: '#166534' },
  amber: { bg: '#FFFBEB', fg: '#b45309' },
  red: { bg: '#FEF2F2', fg: '#b91c1c' },
  blue: { bg: '#EFF6FF', fg: '#1d4ed8' },
  gray: { bg: '#F1F5F9', fg: '#64748b' },
}

export function FleetStatusPill({ tone, children, className = '' }: { tone: keyof typeof PILL; children: ReactNode; className?: string }) {
  return (
    <span className={`inline-flex items-center gap-1 px-2 py-0.5 rounded-full font-sans text-[11px] font-bold whitespace-nowrap ${className}`}
      style={{ background: PILL[tone].bg, color: PILL[tone].fg }}>
      <i className="w-1.5 h-1.5 rounded-full bg-current shrink-0" />{children}
    </span>
  )
}

/** P7, 2026-12-24: one shared "you can't see this" card — heading, a
 * reason, and a back-to-the-board button — replacing the separate
 * plain-text-only no-access copy that Expenses, Reports, Staff and
 * Payment Approvals had each written on their own (no heading, no way
 * back except the browser).
 * L26, Dec 27 fix order: every call site's backLabel reads "Back to
 * board" (mv.backToBoardBtn), but this default sent every role to
 * /portal/fleet/departures -- a specific sub-page, not the board, and
 * one some roles can't even open either. settings/page.tsx was the
 * only site passing the right backHref explicitly; this default now
 * matches what the label already promised everywhere else. */
export function FleetNoAccess({ heading, reason, backHref = '/portal/fleet', backLabel }: {
  heading: ReactNode; reason: ReactNode; backHref?: string; backLabel: ReactNode
}) {
  return (
    <div className="bg-white border border-[#e5e2d0] rounded-2xl flex flex-col items-center text-center gap-2 py-10 px-4">
      <span className="w-10 h-10 rounded-full bg-[#FEF2F2] text-[#b91c1c] flex items-center justify-center"><ShieldAlert size={18} /></span>
      <p className="font-sans text-[14px] font-bold text-[#1e293b]">{heading}</p>
      <p className="font-sans text-[12.5px] text-[#64748b] max-w-[320px]">{reason}</p>
      <Link href={backHref} className="mt-2 px-4 py-2 rounded-lg bg-[#166534] text-white font-sans text-[12px] font-bold">{backLabel}</Link>
    </div>
  )
}
