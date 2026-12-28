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
import { Input, PhoneInput, NumericInput, Textarea, SearchField } from '@/components/ui/Input'
import { Chip, ChipRow } from '@/components/ui/Chip'
import { Stepper } from '@/components/ui/Stepper'
import { SegmentedControl } from '@/components/ui/SegmentedControl'
import { DateChips } from '@/components/ui/DateChips'
import { PickerSheet } from '@/components/ui/PickerSheet'
import { Badge } from '@/components/ui/Badge'
import { RowCard } from '@/components/ui/RowCard'
import { DataTable } from '@/components/ui/DataTable'
import { BookingPill } from '@/components/ui/BookingPill'
import { MapCard } from '@/components/transport/MapCard'
import { formatMinutesDuration } from '@/lib/urduFormat'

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
  const { t, isUrdu, setLocale } = useLocale()
  const [loading, setLoading] = useState(false)
  const [phone, setPhone] = useState('')
  const [search, setSearch] = useState('')
  const [count, setCount] = useState(1)
  const [segment, setSegment] = useState('cash')
  const [dateIso, setDateIso] = useState('')
  const [pickerOpen, setPickerOpen] = useState(false)
  const [city, setCity] = useState<string | null>(null)
  const [now] = useState(() => Date.now())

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

      <Section title="D1.3 Inputs (src/components/ui/Input.tsx)">
        <div className="grid grid-cols-1 sm:grid-cols-2 gap-4 max-w-[640px]">
          <Input label="نام" placeholder="مثلاً احمد علی" />
          <Input label="موبائل نمبر" error="موبائل نمبر 11 ہندسوں کا ہونا چاہیے" placeholder="03XX XXXXXXX" />
          <PhoneInput label="فون نمبر" value={phone} onChange={setPhone} />
          <NumericInput label="کرایہ" placeholder="3500" />
          <Textarea label="نوٹ" placeholder="تفصیل لکھیں..." wrapperClassName="sm:col-span-2" />
          <SearchField value={search} onChange={setSearch} placeholder="تلاش کریں..." />
        </div>
      </Section>

      <Section title="D1.5 Chips, stepper, segmented control, date chips">
        <div className="flex flex-col gap-4">
          <ChipRow>
            <Chip selected>اے سی</Chip>
            <Chip>سلیپر</Chip>
            <Chip>کمپنی</Chip>
            <Chip>سب سے سستا</Chip>
            <Chip>سب سے تیز</Chip>
          </ChipRow>
          <div className="flex items-center gap-6 flex-wrap">
            <Stepper value={count} onChange={setCount} min={1} max={4} />
            <SegmentedControl
              options={[{ value: 'cash', label: 'نقد' }, { value: 'jazzcash', label: 'جاز کیش' }, { value: 'bank', label: 'بینک' }]}
              value={segment}
              onChange={setSegment}
            />
          </div>
          <DateChips value={dateIso} onChange={setDateIso} datesWithTrips={new Set([new Date().toISOString().slice(0, 10)])} />
        </div>
      </Section>

      <Section title="D1.4 Picker sheet (replaces native <select> on phone)">
        <TrButton variant="secondary" onClick={() => setPickerOpen(true)}>{city ?? 'شہر منتخب کریں'}</TrButton>
        <PickerSheet
          open={pickerOpen}
          onClose={() => setPickerOpen(false)}
          title="شہر منتخب کریں"
          value={city}
          onSelect={setCity}
          options={[
            { value: 'peshawar', label: 'پشاور', sublabel: '3 ٹرمینل' },
            { value: 'karachi', label: 'کراچی', sublabel: '5 ٹرمینل' },
            { value: 'lahore', label: 'لاہور', sublabel: '4 ٹرمینل' },
            { value: 'multan', label: 'ملتان' },
            { value: 'quetta', label: 'کوئٹہ' },
            { value: 'faisalabad', label: 'فیصل آباد' },
            { value: 'rawalpindi', label: 'راولپنڈی' },
            { value: 'islamabad', label: 'اسلام آباد' },
            { value: 'sialkot', label: 'سیالکوٹ' },
          ]}
        />
      </Section>

      <Section title="D1.7 Badge (src/components/ui/Badge.tsx)">
        <div className="flex items-center gap-6 flex-wrap">
          <div className="flex items-center gap-2"><div className="relative inline-flex p-1"><Icon meaning="ticket" size={22} /><span className="absolute top-0 end-0"><Badge count={3} /></span></div><span className="font-sans text-[11px] text-tr-text-muted">count=3</span></div>
          <div className="flex items-center gap-2"><div className="relative inline-flex p-1"><Icon meaning="ticket" size={22} /><span className="absolute top-0 end-0"><Badge count={13} /></span></div><span className="font-sans text-[11px] text-tr-text-muted">count=13 → &quot;9+&quot;</span></div>
          <div className="flex items-center gap-2"><div className="relative inline-flex p-1"><Icon meaning="ticket" size={22} /><span className="absolute top-0 end-0"><Badge count={0} /></span></div><span className="font-sans text-[11px] text-tr-text-muted">count=0 → hidden</span></div>
        </div>
      </Section>

      <Section title="D1.11 RowCard and DataTable">
        <div className="flex flex-col gap-2 max-w-[480px]">
          <RowCard
            title="رات 9:00 · پشاور ← کراچی"
            statusPill={<TripStatusPill code="confirmed" isUrdu={isUrdu} />}
            meta="LEA-4521 · 32 نشستیں · احمد خان"
            action={{ label: 'دیکھیں', onClick: () => {} }}
          />
          <RowCard
            title="شام 6:30 · لاہور ← ملتان"
            statusPill={<TripStatusPill code="trip_late" isUrdu={isUrdu} />}
            meta="LEB-1187 · 40 نشستیں · عمران شاہ"
            moneyOrWarning={`${formatMinutesDuration(775, t)} کی تاخیر`}
            action={{ chevron: true, onClick: () => {} }}
          />
        </div>
        <DataTable
          columns={[
            { key: 'time', label: 'وقت', render: (r: { id: string; time: string; route: string; status: StatusCode }) => <span className="ltr-num">{r.time}</span> },
            { key: 'route', label: 'روٹ', render: (r) => r.route },
            { key: 'status', label: 'حالت', render: (r) => <TripStatusPill code={r.status} isUrdu={isUrdu} /> },
          ]}
          rows={[
            { id: '1', time: '9:00 PM', route: 'پشاور ← کراچی', status: 'confirmed' as StatusCode },
            { id: '2', time: '6:30 PM', route: 'لاہور ← ملتان', status: 'trip_late' as StatusCode },
          ]}
          rowKey={(r) => r.id}
          emptyMessage="کوئی ریکارڈ نہیں"
          onMoreClick={() => {}}
        />
      </Section>

      <Section title="D1.12 Booking pill (fixed, bottom reading-end corner — scroll to see it)">
        <p className="font-sans text-[12px] text-tr-text-muted">کئی سفر ہوں تو شمار دکھاتا ہے؛ ایک ہو تو تاریخ، وقت اور گنتی۔</p>
        <BookingPill
          bookings={[
            { id: 'a', routeLabel: 'پشاور ← کراچی', departureAt: new Date(now + 5 * 3600_000).toISOString(), isPaid: false },
            { id: 'b', routeLabel: 'لاہور ← ملتان', departureAt: new Date(now + 26 * 3600_000).toISOString(), isPaid: true },
          ]}
          onOpenBooking={() => {}}
        />
      </Section>

      <Section title="D1.13 Map card (src/components/transport/MapCard.tsx)">
        <MapCard
          buses={[{ id: '1', plate: 'LEA-4521', lat: 31.52, lng: 74.35, status: 'moving' }, { id: '2', plate: 'LEB-1187', lat: 34.0, lng: 71.5, status: 'offline', lastSeenLabel: 'آخری بار 2 گھنٹے پہلے' }]}
          routes={[{ id: 'r1', points: [[34.0, 71.5], [31.52, 74.35], [24.86, 67.0]] }]}
          terminals={[{ id: 't1', name: 'جی ٹی روڈ ٹرمینل', lat: 34.0, lng: 71.5 }]}
        />
      </Section>

      <Section title="Bug check, 2026-12-28: duration + Urdu words in one ltr-num span">
        <p className="font-sans text-[12px] text-tr-text-muted mb-2">
          Rizwan reported the fleet overview&apos;s delay badge breaking up in Urdu mode (&quot;12 گھنٹے 55 منٹ تاخیر&quot; rendering wrong).
          Root cause: `.ltr-num` forces Geist Mono, which has no Urdu glyph coverage, onto the whole mixed string. Fixed in
          globals.css by adding Noto Nastaliq as a font-family fallback so Urdu characters in a `.ltr-num` span still shape
          correctly. This is the exact live markup from fleet/page.tsx, reproduced here:
        </p>
        <span className="px-2 py-0.5 rounded-full bg-[#FEF2F2] text-[#b91c1c] font-sans text-[9.5px] font-bold ltr-num">
          {`{dur} کی تاخیر`.replace('{dur}', formatMinutesDuration(775, t))}
        </span>
      </Section>

      <Section title="Still open (Stage 1)">
        <ul className="font-sans text-[13px] text-tr-text-muted list-disc ps-5 flex flex-col gap-1">
          <li>D1.14 Logo (no public/brand/ assets exist yet — needs a real artwork decision, not delegated blind)</li>
          <li>D1.15 Seat map consolidation (currently scattered across VehicleCatalogForm/BusDetailView/RiderBusProfileView — booking-critical, needs its own careful pass)</li>
          <li>D1.4&apos;s picker sheet exists but no real &lt;select&gt; call site has been converted to it yet (separate pass)</li>
          <li>D1.12&apos;s booking pill exists standalone but FloatingBookingsHub.tsx hasn&apos;t been swapped for it yet (high blast radius — root layout + ~10 pages)</li>
        </ul>
      </Section>
    </div>
  )
}
