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

import { useState } from 'react'
import { Home, Ticket, Wallet, BarChart3, AlertTriangle, ShieldAlert, UserX } from 'lucide-react'
import { toast } from 'sonner'
import { TransportShell } from '@/components/transport/TransportShell'
import { TransportTopBar } from '@/components/transport/TransportTopBar'
import { KpiCard } from '@/components/transport/KpiCard'
import { NeedsAttentionPanel } from '@/components/transport/NeedsAttentionPanel'
import { ResponsiveTable, type ResponsiveTableColumn } from '@/components/transport/ResponsiveTable'
import { EmptyState } from '@/components/ui/EmptyState'
import { CardSkeleton, StatCardSkeleton } from '@/components/ui/Skeleton'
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
  route: string
  driver: string
  status: 'confirmed' | 'cancelled' | 'pending'
  amount: string
}

const sampleBookings: SampleBooking[] = [
  { ticket: '1000000053', route: 'کراچی → پشاور', driver: 'ریاض احمد', status: 'confirmed', amount: '₨3,500' },
  { ticket: '1000000054', route: 'راولپنڈی → کراچی', driver: 'سلیم خان', status: 'pending', amount: '₨2,800' },
  { ticket: '1000000055', route: 'کراچی → پشاور', driver: 'ریاض احمد', status: 'cancelled', amount: '₨3,500' },
]

const STATUS_PILL: Record<SampleBooking['status'], { cls: string; label: string }> = {
  confirmed: { cls: 'status-pill status-pill-success', label: 'تصدیق شدہ' },
  pending: { cls: 'status-pill status-pill-warning', label: 'زیر التوا' },
  cancelled: { cls: 'status-pill status-pill-error', label: 'منسوخ شدہ' },
}

const bookingColumns: ResponsiveTableColumn<SampleBooking>[] = [
  { key: 'ticket', label: 'ٹکٹ نمبر', isTitle: true, render: (r) => <span className="ltr-num">{r.ticket}</span> },
  { key: 'route', label: 'روٹ', render: (r) => r.route },
  { key: 'driver', label: 'ڈرائیور', render: (r) => r.driver },
  { key: 'status', label: 'حیثیت', render: (r) => <span className={STATUS_PILL[r.status].cls}>{STATUS_PILL[r.status].label}</span> },
  { key: 'amount', label: 'رقم', render: (r) => <span className="ltr-num">{r.amount}</span> },
]

export default function TransportPreviewPage() {
  const [confirmOpen, setConfirmOpen] = useState(false)
  const [sheetOpen, setSheetOpen] = useState(false)
  const [showSkeletons, setShowSkeletons] = useState(true)

  return (
    <TransportShell navItems={navItems} roleLabel="پری ویو" userName="ڈیزائن سسٹم" onLogout={() => toast('یہ صرف ایک پری ویو ہے')}>
      <TransportTopBar
        title="ٹرانسپورٹ ڈیزائن پری ویو"
        right={
          <button
            onClick={() => window.location.reload()}
            className="shrink-0 px-3 py-1.5 rounded-lg text-[12px] font-sans font-semibold cursor-pointer"
            style={{ background: '#fee2e2', color: '#b91c1c' }}
          >
            SOS نمونہ
          </button>
        }
      />

      <main className="p-4 md:p-6 max-w-[1100px] mx-auto space-y-6" dir="rtl">
        {/* KPI row — 2x2 on phone, one row on desktop */}
        <section className="grid grid-cols-2 md:grid-cols-4 gap-3">
          <KpiCard label="آج کی آمدنی" value="₨45,800" icon={Wallet} />
          <KpiCard label="فعال بسیں" value="12" icon={Home} />
          <KpiCard label="آج کی بکنگز" value="86" icon={Ticket} />
          <KpiCard label="واجب الادا" value="₨12,000" icon={AlertTriangle} tone="warning" />
        </section>

        {/* Needs attention */}
        <section className="space-y-2">
          <h2 className="font-sans text-[13.5px] font-bold" style={{ color: 'var(--color-tr-text)' }}>توجہ درکار</h2>
          <NeedsAttentionPanel
            items={[
              { id: '1', icon: ShieldAlert, text: 'گاڑی ABC-123 کا بیمہ ختم ہو چکا ہے', href: '#', tone: 'error' },
              { id: '2', icon: UserX, text: 'گاڑی XYZ-789 کو کوئی ڈرائیور تفویض نہیں', href: '#', tone: 'warning' },
            ]}
          />
        </section>

        {/* Responsive table */}
        <section className="space-y-2">
          <h2 className="font-sans text-[13.5px] font-bold" style={{ color: 'var(--color-tr-text)' }}>بکنگز (جدول → کارڈز)</h2>
          <ResponsiveTable columns={bookingColumns} rows={sampleBookings} rowKey={(r) => r.ticket} emptyMessage="کوئی بکنگ نہیں ملی" />
        </section>

        {/* Status pills on their own */}
        <section className="space-y-2">
          <h2 className="font-sans text-[13.5px] font-bold" style={{ color: 'var(--color-tr-text)' }}>سٹیٹس پِلز</h2>
          <div className="flex flex-wrap gap-2">
            <span className="status-pill status-pill-success">تصدیق شدہ</span>
            <span className="status-pill status-pill-warning">زیر التوا</span>
            <span className="status-pill status-pill-error">منسوخ شدہ</span>
            <span className="status-pill status-pill-neutral">غیر فعال</span>
          </div>
        </section>

        {/* Empty state */}
        <section className="space-y-2">
          <h2 className="font-sans text-[13.5px] font-bold" style={{ color: 'var(--color-tr-text)' }}>خالی حالت</h2>
          <EmptyState message="ابھی کوئی ریکارڈ موجود نہیں ہے" />
        </section>

        {/* Skeletons */}
        <section className="space-y-2">
          <div className="flex items-center justify-between">
            <h2 className="font-sans text-[13.5px] font-bold" style={{ color: 'var(--color-tr-text)' }}>سکیلیٹن</h2>
            <button onClick={() => setShowSkeletons((v) => !v)} className="font-sans text-[12px] underline cursor-pointer" style={{ color: 'var(--color-tr-accent)' }}>
              {showSkeletons ? 'چھپائیں' : 'دکھائیں'}
            </button>
          </div>
          {showSkeletons && (
            <div className="grid grid-cols-2 md:grid-cols-4 gap-3">
              <StatCardSkeleton />
              <StatCardSkeleton />
              <CardSkeleton />
            </div>
          )}
        </section>

        {/* Confirm dialog + bottom sheet + toast triggers */}
        <section className="space-y-2">
          <h2 className="font-sans text-[13.5px] font-bold" style={{ color: 'var(--color-tr-text)' }}>مکالمے اور پیغام</h2>
          <div className="flex flex-wrap gap-3">
            <button
              onClick={() => toast.success('محفوظ ہو گیا')}
              className="px-4 py-2.5 rounded-xl font-sans text-[13px] font-semibold text-white cursor-pointer min-h-[48px]"
              style={{ background: 'var(--color-tr-accent)' }}
            >
              ٹوسٹ دکھائیں
            </button>
            <button
              onClick={() => setConfirmOpen(true)}
              className="px-4 py-2.5 rounded-xl font-sans text-[13px] font-semibold cursor-pointer min-h-[48px] border"
              style={{ borderColor: 'var(--color-tr-border)', color: 'var(--color-tr-text)' }}
            >
              تصدیقی ڈائیلاگ کھولیں
            </button>
            <button
              onClick={() => setSheetOpen(true)}
              className="px-4 py-2.5 rounded-xl font-sans text-[13px] font-semibold cursor-pointer min-h-[48px] border"
              style={{ borderColor: 'var(--color-tr-border)', color: 'var(--color-tr-text)' }}
            >
              بوٹم شیٹ کھولیں
            </button>
          </div>
        </section>
      </main>

      <ConfirmDialog
        open={confirmOpen}
        title="بکنگ منسوخ کریں؟"
        message="یہ عمل واپس نہیں ہو سکتا۔"
        confirmLabel="منسوخ کریں"
        onConfirm={() => { setConfirmOpen(false); toast.success('منسوخ کر دیا گیا') }}
        onCancel={() => setConfirmOpen(false)}
      />

      {sheetOpen && (
        <BottomSheet2 title="روانگی کی تصدیق" onClose={() => setSheetOpen(false)}>
          <div className="space-y-3 font-sans text-[13.5px]" dir="rtl">
            <div className="flex justify-between"><span className="text-slate-500">مسافر</span><span className="font-bold">8</span></div>
            <div className="flex justify-between"><span className="text-slate-500">نقدی وصول</span><span className="ltr-num font-bold">₨28,000</span></div>
            <button
              onClick={() => { setSheetOpen(false); toast.success('محفوظ ہو گیا') }}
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
