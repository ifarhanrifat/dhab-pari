'use client'

// Internal preview of the Transport design system (2026-12-23 design
// brief, step 0) — every shared piece (shell, top bar, KPI card,
// responsive table, status pills, confirm dialog, bottom sheet,
// skeleton, empty state, needs-attention panel) on one page so it can be
// checked at 390px and 1440px before any real screen is built on top of
// it. Admin-only by virtue of living under /admin (proxy.ts gates every
// /admin/* route to a logged-in admin_users row already) — deliberately
// OUTSIDE the admin/(dashboard) route group so it renders this new
// TransportShell full-bleed instead of nested inside AdminSidebar's own
// chrome (same double-chrome bug class fixed for MobilityHeader
// elsewhere in the app).
//
// Sample data only — this page doesn't read or write anything real, and
// isn't linked from anywhere else in the app.
//
// Revision 2026-12-23: fixes from Claude Duet's first review at 390px/
// 1440px — see the individual comments below for what each one was.

import { useState } from 'react'
import { Home, Ticket, Wallet, BarChart3, AlertTriangle, ShieldAlert, UserX, PackageSearch, Eye } from 'lucide-react'
import { trToast } from '@/lib/transportToast'
import { TransportShell } from '@/components/transport/TransportShell'
import { TransportTopBar, type TransportDateRange } from '@/components/transport/TransportTopBar'
import { KpiCard, KpiCardSkeleton } from '@/components/transport/KpiCard'
import { NeedsAttentionPanel } from '@/components/transport/NeedsAttentionPanel'
import { ResponsiveTable, ResponsiveTableSkeleton, type ResponsiveTableColumn } from '@/components/transport/ResponsiveTable'
import { RouteLabel } from '@/components/transport/RouteLabel'
import { EmptyState } from '@/components/ui/EmptyState'
import { ConfirmDialog } from '@/components/admin/ConfirmDialog'
import { BottomSheet2 } from '@/components/design2/BottomSheet2'

const navItems = [
  { href: '/admin/transport-preview', label: 'ہوم', icon: Home },
  { href: '/admin/transport-preview#bookings', label: 'بکنگز', icon: Ticket, badge: 3 },
  { href: '/admin/transport-preview#cash', label: 'نقدی', icon: Wallet },
  { href: '/admin/transport-preview#reports', label: 'رپورٹس', icon: BarChart3 },
]

interface SampleBooking {
  ticket: string
  from: string
  to: string
  status: 'confirmed' | 'cancelled' | 'pending'
  amount: string
}

// Claude Duet's review, item 6: the route was a single string with a
// literal '→' baked in ("کراچی → پشاور"), which points the wrong way
// once embedded in an RTL run. from/to kept separate so RouteLabel can
// place a real direction-aware arrow between them instead.
const sampleBookings: SampleBooking[] = [
  { ticket: '1000000053', from: 'کراچی', to: 'پشاور', status: 'confirmed', amount: '₨3,500' },
  { ticket: '1000000054', from: 'راولپنڈی', to: 'کراچی', status: 'pending', amount: '₨2,800' },
  { ticket: '1000000055', from: 'کراچی', to: 'پشاور', status: 'cancelled', amount: '₨3,500' },
]

const STATUS_PILL: Record<SampleBooking['status'], { cls: string; label: string }> = {
  confirmed: { cls: 'status-pill status-pill-success', label: 'تصدیق شدہ' },
  pending: { cls: 'status-pill status-pill-warning', label: 'زیر التوا' },
  cancelled: { cls: 'status-pill status-pill-error', label: 'منسوخ شدہ' },
}

export default function TransportPreviewPage() {
  const [confirmOpen, setConfirmOpen] = useState(false)
  const [sheetOpen, setSheetOpen] = useState(false)
  const [showSkeletons, setShowSkeletons] = useState(true)
  const [search, setSearch] = useState('')
  const [dateRange, setDateRange] = useState<TransportDateRange>('today')

  // Claude Duet's review, item 7: a phone card should show one title
  // (route or passenger), the ticket number small, one status pill, one
  // action button — not every column from the table repeated as
  // label/value rows. Folding ticket+amount into the title column's own
  // render gives both renderings (table row, stacked card) that same
  // minimal shape for free, since ResponsiveTable builds both from the
  // same columns.
  const bookingColumns: ResponsiveTableColumn<SampleBooking>[] = [
    {
      key: 'route',
      label: 'روٹ',
      isTitle: true,
      render: (r) => (
        <div className="min-w-0">
          <RouteLabel from={r.from} to={r.to} className="font-bold" />
          <div className="tr-text-label mt-0.5 flex items-center gap-1.5" style={{ color: 'var(--color-tr-text-muted)' }}>
            <span className="ltr-num">{r.ticket}</span>
            <span>·</span>
            <span className="ltr-num">{r.amount}</span>
          </div>
        </div>
      ),
    },
    { key: 'status', label: 'حیثیت', render: (r) => <span className={STATUS_PILL[r.status].cls}>{STATUS_PILL[r.status].label}</span> },
    {
      key: 'action',
      label: 'عمل',
      render: () => (
        <button
          onClick={() => trToast.info('یہ صرف ایک پری ویو ہے')}
          className="inline-flex items-center gap-1.5 px-3 min-h-[44px] md:min-h-[36px] rounded-lg font-sans tr-text-label font-semibold cursor-pointer border"
          style={{ borderColor: 'var(--color-tr-border)', color: 'var(--color-tr-accent)' }}
        >
          <Eye size={15} /> تفصیل
        </button>
      ),
    },
  ]

  return (
    <TransportShell navItems={navItems} roleLabel="پری ویو" userName="ڈیزائن سسٹم" onLogout={() => trToast.info('یہ صرف ایک پری ویو ہے')}>
      <TransportTopBar
        title="ٹرانسپورٹ ڈیزائن پری ویو"
        search={{ value: search, onChange: setSearch, placeholder: 'تلاش کریں' }}
        dateRange={{ value: dateRange, onChange: setDateRange }}
        notificationCount={5}
        onNotificationsClick={() => trToast.info('کوئی نئی اطلاع نہیں')}
        right={
          <button
            onClick={() => window.location.reload()}
            className="shrink-0 px-3 min-h-[44px] rounded-lg font-sans tr-text-label font-semibold cursor-pointer"
            style={{ background: '#fee2e2', color: '#b91c1c' }}
          >
            SOS نمونہ
          </button>
        }
      />

      <main className="p-4 md:p-6 max-w-[1100px] mx-auto space-y-6" dir="rtl">
        {/* KPI row — 2x2 on phone, one row on desktop. One tile on the
            brand colour, every figure with a since-yesterday change
            arrow (Claude Duet's review, item 2). */}
        <section className="grid grid-cols-2 md:grid-cols-4 gap-3">
          <KpiCard label="آج کی آمدنی" value="₨45,800" icon={Wallet} tone="accent" changePct={12} />
          <KpiCard label="فعال بسیں" value="12" icon={Home} changePct={0} />
          <KpiCard label="آج کی بکنگز" value="86" icon={Ticket} changePct={8} />
          <KpiCard label="واجب الادا" value="₨12,000" icon={AlertTriangle} tone="warning" changePct={-5} />
        </section>

        {/* Needs attention */}
        <section className="space-y-2">
          <h2 className="font-sans tr-text-label font-bold" style={{ color: 'var(--color-tr-text)' }}>توجہ درکار</h2>
          <NeedsAttentionPanel
            items={[
              { id: '1', icon: ShieldAlert, text: 'گاڑی ABC-123 کا بیمہ ختم ہو چکا ہے', href: '#', tone: 'error' },
              { id: '2', icon: UserX, text: 'گاڑی XYZ-789 کو کوئی ڈرائیور تفویض نہیں', href: '#', tone: 'warning' },
            ]}
          />
        </section>

        {/* Responsive table */}
        <section className="space-y-2">
          <h2 className="font-sans tr-text-label font-bold" style={{ color: 'var(--color-tr-text)' }}>بکنگز (جدول → کارڈز)</h2>
          <ResponsiveTable columns={bookingColumns} rows={sampleBookings} rowKey={(r) => r.ticket} emptyMessage="کوئی بکنگ نہیں ملی" />
        </section>

        {/* Status pills on their own */}
        <section className="space-y-2">
          <h2 className="font-sans tr-text-label font-bold" style={{ color: 'var(--color-tr-text)' }}>سٹیٹس پِلز</h2>
          <div className="flex flex-wrap gap-2">
            <span className="status-pill status-pill-success">تصدیق شدہ</span>
            <span className="status-pill status-pill-warning">زیر التوا</span>
            <span className="status-pill status-pill-error">منسوخ شدہ</span>
            <span className="status-pill status-pill-neutral">غیر فعال</span>
          </div>
        </section>

        {/* Empty state — icon instead of emoji (no emoji per the design
            tokens), body-size text, one action button (Claude Duet's
            review, item 10). */}
        <section className="space-y-2">
          <h2 className="font-sans tr-text-label font-bold" style={{ color: 'var(--color-tr-text)' }}>خالی حالت</h2>
          <EmptyState
            icon={PackageSearch}
            message="ابھی کوئی ریکارڈ موجود نہیں ہے"
            textClassName="font-sans tr-text-body"
            action={
              <button
                onClick={() => trToast.info('یہ صرف ایک پری ویو ہے')}
                className="mt-1 px-4 min-h-[48px] rounded-xl font-sans tr-text-label font-semibold text-white cursor-pointer"
                style={{ background: 'var(--color-tr-accent)' }}
              >
                نیا ریکارڈ شامل کریں
              </button>
            }
          />
        </section>

        {/* Skeletons — now matched to the real KPI/card shapes instead of
            the shared admin skeletons' own unrelated proportions
            (Claude Duet's review, item 11). */}
        <section className="space-y-2">
          <div className="flex items-center justify-between">
            <h2 className="font-sans tr-text-label font-bold" style={{ color: 'var(--color-tr-text)' }}>سکیلیٹن</h2>
            <button
              onClick={() => setShowSkeletons((v) => !v)}
              className="font-sans tr-text-label font-semibold cursor-pointer min-h-[44px] px-4 rounded-lg border inline-flex items-center"
              style={{ color: 'var(--color-tr-accent)', borderColor: 'var(--color-tr-border)' }}
            >
              {showSkeletons ? 'چھپائیں' : 'دکھائیں'}
            </button>
          </div>
          {showSkeletons && (
            <div className="space-y-3">
              <div className="grid grid-cols-2 md:grid-cols-4 gap-3">
                <KpiCardSkeleton />
                <KpiCardSkeleton />
                <KpiCardSkeleton />
                <KpiCardSkeleton />
              </div>
              <ResponsiveTableSkeleton rows={2} />
            </div>
          )}
        </section>

        {/* Confirm dialog + bottom sheet + toast triggers */}
        <section className="space-y-2">
          <h2 className="font-sans tr-text-label font-bold" style={{ color: 'var(--color-tr-text)' }}>مکالمے اور پیغام</h2>
          <div className="flex flex-wrap gap-3">
            <button
              onClick={() => trToast.success('محفوظ ہو گیا')}
              className="px-4 py-2.5 rounded-xl font-sans tr-text-label font-semibold text-white cursor-pointer min-h-[48px]"
              style={{ background: 'var(--color-tr-accent)' }}
            >
              ٹوسٹ دکھائیں
            </button>
            <button
              onClick={() => setConfirmOpen(true)}
              className="px-4 py-2.5 rounded-xl font-sans tr-text-label font-semibold cursor-pointer min-h-[48px] border"
              style={{ borderColor: 'var(--color-tr-border)', color: 'var(--color-tr-text)' }}
            >
              تصدیقی ڈائیلاگ کھولیں
            </button>
            <button
              onClick={() => setSheetOpen(true)}
              className="px-4 py-2.5 rounded-xl font-sans tr-text-label font-semibold cursor-pointer min-h-[48px] border"
              style={{ borderColor: 'var(--color-tr-border)', color: 'var(--color-tr-text)' }}
            >
              بوٹم شیٹ کھولیں
            </button>
          </div>
        </section>
      </main>

      {/* Claude Duet's review, item 4: both buttons read "منسوخ کریں" —
          the dismiss button now says "واپس جائیں" (go back), distinct
          from the destructive "بکنگ منسوخ کریں" (cancel the booking,
          already red via ConfirmDialog's own confirm-button styling). */}
      <ConfirmDialog
        open={confirmOpen}
        title="بکنگ منسوخ کریں؟"
        message="یہ عمل واپس نہیں ہو سکتا۔"
        cancelLabel="واپس جائیں"
        confirmLabel="بکنگ منسوخ کریں"
        onConfirm={() => { setConfirmOpen(false); trToast.success('منسوخ کر دیا گیا') }}
        onCancel={() => setConfirmOpen(false)}
      />

      {sheetOpen && (
        <BottomSheet2 title="روانگی کی تصدیق" onClose={() => setSheetOpen(false)}>
          <div className="space-y-3 font-sans tr-text-body" dir="rtl">
            <div className="flex justify-between"><span style={{ color: 'var(--color-tr-text-muted)' }}>مسافر</span><span className="font-bold ltr-num">8</span></div>
            <div className="flex justify-between"><span style={{ color: 'var(--color-tr-text-muted)' }}>نقدی وصول</span><span className="ltr-num font-bold">₨28,000</span></div>
            <button
              onClick={() => { setSheetOpen(false); trToast.success('محفوظ ہو گیا') }}
              className="w-full mt-2 py-3 rounded-xl text-white font-bold min-h-[48px]"
              style={{ background: 'var(--color-tr-accent)' }}
            >
              روانگی کی تصدیق کریں
            </button>
          </div>
        </BottomSheet2>
      )}
    </TransportShell>
  )
}
