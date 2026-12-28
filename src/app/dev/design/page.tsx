'use client'

import { useState } from 'react'
import { Plus } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { TripStatusPill } from '@/components/ui/TripStatusPill'
import { STATUS_MAP, type StatusCode } from '@/lib/status'
import { Icon, ICON_MEANING, type IconMeaning } from '@/components/ui/Icon'
import { TrButton } from '@/components/transport/TrButton'
import { KpiCard } from '@/components/transport/KpiCard'
import { RouteLabel } from '@/components/transport/RouteLabel'
import { EmptyState } from '@/components/ui/EmptyState'
import { Skeleton } from '@/components/ui/Skeleton'

// Design order Stage 1 (docs/design-order-dec28.md, section 2.5): "show
// them all on an internal page /dev/design". Not gated behind admin
// auth -- no real data here, only component demos -- and deliberately
// not wrapped in any app shell, so it's a clean swatch sheet rather
// than a styled screen. Stage 1 is still in progress (see the note at
// the bottom): this page grows as each remaining component lands,
// rather than being rebuilt once everything exists.
const TOKEN_SWATCHES: { label: string; cssVar: string }[] = [
  { label: 'tr-accent', cssVar: '--color-tr-accent' },
  { label: 'tr-accent-pressed', cssVar: '--color-tr-accent-pressed' },
  { label: 'tr-gold', cssVar: '--color-tr-gold' },
  { label: 'tr-page-bg', cssVar: '--color-tr-page-bg' },
  { label: 'tr-surface', cssVar: '--color-tr-surface' },
  { label: 'tr-surface-2', cssVar: '--color-tr-surface-2' },
  { label: 'tr-border', cssVar: '--color-tr-border' },
  { label: 'tr-text', cssVar: '--color-tr-text' },
  { label: 'tr-text-muted', cssVar: '--color-tr-text-muted' },
  { label: 'tr-text-faint', cssVar: '--color-tr-text-faint' },
]

const STATUS_TINTS = [
  { label: 'success', bg: '--color-tr-success-bg', fg: '--color-tr-success-fg' },
  { label: 'warning', bg: '--color-tr-warning-bg', fg: '--color-tr-warning-fg' },
  { label: 'danger', bg: '--color-tr-danger-bg', fg: '--color-tr-danger-fg' },
  { label: 'info', bg: '--color-tr-info-bg', fg: '--color-tr-info-fg' },
  { label: 'neutral', bg: '--color-tr-neutral-bg', fg: '--color-tr-neutral-fg' },
  { label: 'ladies', bg: '--color-tr-ladies-bg', fg: '--color-tr-ladies-fg' },
]

function Section({ title, children }: { title: string; children: React.ReactNode }) {
  return (
    <section className="flex flex-col gap-3">
      <h2 className="font-sans text-[15px] font-bold text-tr-text border-b pb-2" style={{ borderColor: 'var(--color-tr-border)' }}>{title}</h2>
      {children}
    </section>
  )
}

export default function DevDesignPage() {
  const { isUrdu, setLocale } = useLocale()
  const [loading, setLoading] = useState(false)

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'} className="tr-shell min-h-screen p-6 flex flex-col gap-8 max-w-[1000px] mx-auto" style={{ background: 'var(--color-tr-page-bg)' }}>
      <header className="flex items-center justify-between gap-3">
        <h1 className="font-sans text-[20px] font-bold text-tr-text">Dec 28 design system — /dev/design</h1>
        <TrButton variant="secondary" onClick={() => setLocale(isUrdu ? 'en' : 'ur')}>{isUrdu ? 'EN' : 'اردو'}</TrButton>
      </header>

      <Section title="2.1 Color tokens">
        <div className="grid grid-cols-2 sm:grid-cols-5 gap-3">
          {TOKEN_SWATCHES.map((s) => (
            <div key={s.label} className="flex flex-col gap-1.5">
              <div className="h-12 rounded-lg border" style={{ background: `var(${s.cssVar})`, borderColor: 'var(--color-tr-border)' }} />
              <span className="font-sans text-[11px] text-tr-text-muted ltr-num">{s.label}</span>
            </div>
          ))}
        </div>
        <div className="grid grid-cols-3 sm:grid-cols-6 gap-3">
          {STATUS_TINTS.map((s) => (
            <div key={s.label} className="h-12 rounded-lg flex items-center justify-center font-sans text-[12px] font-semibold" style={{ background: `var(${s.bg})`, color: `var(${s.fg})` }}>
              {s.label}
            </div>
          ))}
        </div>
      </Section>

      <Section title="D0.2 Status map (src/lib/status.ts)">
        <div className="flex flex-wrap gap-2">
          {(Object.keys(STATUS_MAP) as StatusCode[]).map((code) => (
            <TripStatusPill key={code} code={code} isUrdu={isUrdu} />
          ))}
        </div>
      </Section>

      <Section title="D0.5 Icon meaning map (src/components/ui/Icon.tsx)">
        <div className="grid grid-cols-4 sm:grid-cols-8 gap-3">
          {(Object.keys(ICON_MEANING) as IconMeaning[]).map((m) => (
            <div key={m} className="flex flex-col items-center gap-1">
              <Icon meaning={m} size={20} className="text-tr-text" />
              <span className="font-sans text-[10px] text-tr-text-muted">{m}</span>
            </div>
          ))}
        </div>
      </Section>

      <Section title="D1.1 Buttons (src/components/transport/TrButton.tsx)">
        <div className="flex flex-wrap items-center gap-3">
          <TrButton variant="primary" icon={<Plus size={20} />}>Primary</TrButton>
          <TrButton variant="secondary">Secondary</TrButton>
          <TrButton variant="tertiary">Tertiary</TrButton>
          <TrButton variant="danger">Danger (inside a confirm sheet only)</TrButton>
          <TrButton variant="icon" aria-label="شامل کریں"><Plus size={20} /></TrButton>
          <TrButton variant="primary" loading={loading} onClick={() => { setLoading(true); setTimeout(() => setLoading(false), 1500) }}>Loading demo</TrButton>
          <TrButton variant="primary" disabled>Disabled (saving)</TrButton>
        </div>
      </Section>

      <Section title="D1.10 Route line (src/components/transport/RouteLabel.tsx)">
        <div className="flex flex-col gap-2">
          <RouteLabel from="Peshawar" to="Karachi" />
          <RouteLabel from="پشاور" to="کراچی" />
        </div>
      </Section>

      <Section title="D1.11 KPI card (src/components/transport/KpiCard.tsx)">
        <div className="grid grid-cols-2 sm:grid-cols-4 gap-3">
          <KpiCard label="آج کی بکنگز" value="18" changePct={12} />
          <KpiCard label="آج کی وصولی" value="₨59,900" changePct={-4} />
          <KpiCard label="سڑک پر بسیں" value="5/8" tone="accent" />
          <KpiCard label="نشستیں بھری" value="68%" />
        </div>
      </Section>

      <Section title="D1.9 Empty state / Skeleton (src/components/ui/{EmptyState,Skeleton}.tsx)">
        <div className="grid grid-cols-2 gap-3">
          <EmptyState icon={ICON_MEANING.ticket} message="ابھی کوئی بکنگ نہیں" />
          <div className="flex flex-col gap-2">
            <Skeleton className="h-16 w-full rounded-lg" />
            <Skeleton className="h-16 w-full rounded-lg" />
          </div>
        </div>
      </Section>

      <Section title="Still open (Stage 1, not on this page yet)">
        <ul className="font-sans text-[13px] text-tr-text-muted list-disc ps-5 flex flex-col gap-1">
          <li>D1.2 form-never-grey rule</li>
          <li>D1.3 phone/numeric inputs, textarea, search field</li>
          <li>D1.4 picker sheet (replacing native &lt;select&gt;)</li>
          <li>D1.5 date chips + calendar sheet, stepper, segmented control, chips</li>
          <li>D1.7 badge rule (Badge component itself, count semantics)</li>
          <li>D1.11 RowCard, DataTable (ResponsiveTable exists, needs the row-card/sticky-header pass)</li>
          <li>D1.12 BookingPill (replacing FloatingBookingsHub)</li>
          <li>D1.13 MapCard (reuse trip-replay map)</li>
          <li>D1.14 Logo (no public/brand/ assets exist yet)</li>
          <li>D1.15 Seat map consolidation (currently scattered across VehicleCatalogForm/BusDetailView/RiderBusProfileView)</li>
        </ul>
      </Section>
    </div>
  )
}
