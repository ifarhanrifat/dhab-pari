'use client'

// 864: real ask — "reporting should be real like when admin or user
// will select any report then that report will be appeared like we did
// in water supply and donor accounts... only adjust the reporting
// section for now" (visual redesign explicitly deferred to a future
// pass). Rebuilt on the exact same shape as admin/(dashboard)/reports/
// page.tsx and the donor statement: a report-type selector + a date
// range, ONE report rendered at a time (not every section stacked on
// one scrolling page, which is what 862 built and what prompted this),
// a real letterhead/signature footer via the same DocumentHeader/
// DocumentFooter every other real report in this app already uses, and
// the same printNodeInPopup + overflow-unclip print pattern.

import { useEffect, useMemo, useRef, useState } from 'react'
import { useRouter } from 'next/navigation'
import { Printer, BarChart3, SlidersHorizontal, Ticket, Download } from 'lucide-react'
import { FleetPanel, FleetPanelHead, FleetPanelBody, FleetStat, FleetNoAccess } from '@/components/portal/FleetPanel'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { printNodeInPopup } from '@/lib/receiptExport'
import { DocumentHeader } from '@/components/admin/DocumentHeader'
import { DocumentFooter } from '@/components/admin/DocumentFooter'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { today as pktToday, monthStart as pktMonthStart } from '@/lib/dateRangePresets'
import { formatPkr } from '@/lib/urduFormat'

type ReportType = 'pl' | 'bookings' | 'occupancy' | 'expenses' | 'commission' | 'remittances' | 'salaries'

interface FleetVehicleSummary {
  vehicle_id: string; owner_name: string; vehicle_type: string; vehicle_number: string | null
  today_earnings_pkr: number; today_expenses_pkr: number; today_commission_pkr: number; today_profit_pkr: number
  month_earnings_pkr: number; month_expenses_pkr: number; month_commission_pkr: number; month_profit_pkr: number
  wallet_balance_pkr: number
}
interface ExpenseTxn { txn_no: string; id: string; expense_date: string; owner_name: string; category: string; note: string | null; amount_pkr: number }
interface SalaryTxn { txn_no: string; id: string; paid_on: string; full_name: string; note: string | null; amount_pkr: number }
interface LedgerTxn { txn_no: string | null; id: string; entry_date: string; owner_name: string; particular: string; debit: number; credit: number }
interface RemittanceTxn { id: string; created_at: string; amount_pkr: number; note: string | null; fleet_counters: { city: string; name: string | null } | null }
interface BookingSummaryRow {
  travel_date: string; manual_count: number; manual_amount_pkr: number
  online_confirmed_count: number; online_confirmed_amount_pkr: number; online_unconfirmed_count: number; online_unconfirmed_amount_pkr: number
}
interface OccupancyRow {
  route_id: string; origin: string; origin_ur: string | null; destination: string; destination_ur: string | null
  travel_date: string; total_seats: number; booked_seats: number; occupancy_pct: number | null
}

function fmt(n: number) {
  return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 })
}
function fmtDate(iso: string) {
  return new Date(iso).toLocaleDateString('en-GB')
}
function monthStart() { return pktMonthStart() }
function today() { return pktToday() }

export default function FleetReportsPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()
  const router = useRouter()
  const printRef = useRef<HTMLDivElement>(null)
  const lang: 'en' | 'ur' = isUrdu ? 'ur' : 'en'

  const [loading, setLoading] = useState(true)
  const [fleetId, setFleetId] = useState<string | null>(null)
  const [fleetName, setFleetName] = useState('')
  const [isOwner, setIsOwner] = useState(false)
  const [role, setRole] = useState<string | null>(null)
  // 2026-12-23: reports/P&L were readable by any fleet_staff role (fixed
  // server-side in migration 1136) — this mirrors that same owner-or-
  // accountant rule client-side so the page shows a clear message instead
  // of a raw RPC error for every other role.
  const canSeeReports = isOwner || role === 'accountant'
  const [reportType, setReportType] = useState<ReportType>('pl')
  const [from, setFrom] = useState(monthStart())
  const [to, setTo] = useState(today())

  const [pl, setPl] = useState<{
    vehicles: FleetVehicleSummary[]; fleet_today_profit_pkr: number; fleet_month_profit_pkr: number
    cash_in_counters_pkr?: number; cash_with_drivers_pkr?: number
    staff_commission_month_pkr?: number; salary_paid_month_pkr?: number
  } | null>(null)
  const [expenses, setExpenses] = useState<ExpenseTxn[]>([])
  const [salaries, setSalaries] = useState<SalaryTxn[]>([])
  const [ledgerLines, setLedgerLines] = useState<LedgerTxn[]>([])
  const [remittances, setRemittances] = useState<RemittanceTxn[]>([])
  const [bookingSummary, setBookingSummary] = useState<BookingSummaryRow[]>([])
  const [occupancy, setOccupancy] = useState<OccupancyRow[]>([])

  useEffect(() => {
    if (!user) return
    (async () => {
      const { data: mine } = await supabase.rpc('my_managed_fleet')
      const f = mine as { fleet_id: string; name: string; is_owner: boolean; role: string | null } | null
      setFleetId(f?.fleet_id ?? null)
      setFleetName(f?.name ?? '')
      setIsOwner(f?.is_owner ?? false)
      setRole(f?.role ?? null)
      if (f && (f.is_owner || f.role === 'accountant')) {
        const [{ data: plData }, { data: exp }, { data: ledger }] = await Promise.all([
          supabase.rpc('fleet_pl_report', { p_fleet_id: f.fleet_id }),
          supabase.rpc('fleet_expense_transactions', { p_fleet_id: f.fleet_id }),
          supabase.rpc('fleet_commission_ledger_lines', { p_fleet_id: f.fleet_id }),
        ])
        setPl(plData as typeof pl)
        setExpenses((exp ?? []) as ExpenseTxn[])
        setLedgerLines((ledger ?? []) as LedgerTxn[])
        if (f.is_owner) {
          const { data: counterIds } = await supabase.rpc('my_fleet_counters', { p_fleet_id: f.fleet_id })
          const ids = ((counterIds ?? []) as { id: string }[]).map((c) => c.id)
          const [{ data: sal }, { data: rem }] = await Promise.all([
            supabase.rpc('fleet_salary_payment_transactions', { p_fleet_id: f.fleet_id }),
            ids.length > 0
              ? supabase.from('fleet_counter_remittances').select('id, created_at, amount_pkr, note, fleet_counters(city, name)').in('counter_id', ids).order('created_at', { ascending: false })
              : Promise.resolve({ data: [] }),
          ])
          setSalaries((sal ?? []) as SalaryTxn[])
          setRemittances((rem ?? []) as unknown as RemittanceTxn[])
        }
      }
      setLoading(false)
    })()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  useEffect(() => {
    if (!fleetId || reportType !== 'bookings' || !canSeeReports) return
    supabase.rpc('fleet_booking_summary', { p_fleet_id: fleetId, p_from: from, p_to: to }).then(({ data }) => setBookingSummary((data ?? []) as BookingSummaryRow[]))
  }, [fleetId, reportType, from, to, canSeeReports]) // eslint-disable-line react-hooks/exhaustive-deps

  useEffect(() => {
    if (!fleetId || reportType !== 'occupancy' || !canSeeReports) return
    supabase.rpc('fleet_occupancy_report', { p_fleet_id: fleetId, p_from: from, p_to: to }).then(({ data }) => setOccupancy((data ?? []) as OccupancyRow[]))
  }, [fleetId, reportType, from, to, canSeeReports]) // eslint-disable-line react-hooks/exhaustive-deps

  const inRange = (iso: string) => iso >= from && iso <= to
  const visibleExpenses = useMemo(() => expenses.filter((e) => inRange(e.expense_date)), [expenses, from, to])
  const visibleSalaries = useMemo(() => salaries.filter((s) => inRange(s.paid_on)), [salaries, from, to])
  const visibleLedger = useMemo(() => ledgerLines.filter((l) => inRange(l.entry_date)), [ledgerLines, from, to])
  const visibleRemittances = useMemo(() => remittances.filter((r) => inRange(r.created_at.slice(0, 10))), [remittances, from, to])

  const reportTitles: Record<ReportType, string> = {
    pl: t('mv.fleetPLHeading'), bookings: t('mv.bookingSummaryHeading'), occupancy: t('mv.occupancyReportHeading'), expenses: t('mv.vehicleExpensesHeading'), commission: t('mv.commissionSettlementsHeading'),
    remittances: t('mv.remittanceHistoryHeading'), salaries: t('mv.staffSalariesHeading'),
  }

  // Part E Stage E7, D7.3 (AC-3): "'ایکسل' and 'PDF' buttons" on every
  // report. "پرنٹ کریں" already covers PDF in substance (the browser's
  // own print dialog offers "Save as PDF"); Excel/CSV export did not
  // exist anywhere on this page. Builds rows from whichever report's
  // own already-loaded array is active -- no new RPC, same data the
  // table on screen already renders.
  const handleExportCsv = () => {
    type Row = Record<string, string | number>
    let rows: Row[] = []
    if (reportType === 'pl') rows = (pl?.vehicles ?? []).map((v) => ({ vehicle: v.vehicle_number || v.vehicle_type, owner: v.owner_name, today_profit_pkr: v.today_profit_pkr, month_profit_pkr: v.month_profit_pkr, wallet_balance_pkr: v.wallet_balance_pkr }))
    else if (reportType === 'expenses') rows = expenses.map((e) => ({ date: fmtDate(e.expense_date), owner: e.owner_name, category: e.category, note: e.note ?? '', amount_pkr: e.amount_pkr }))
    else if (reportType === 'salaries') rows = salaries.map((s) => ({ date: fmtDate(s.paid_on), name: s.full_name, note: s.note ?? '', amount_pkr: s.amount_pkr }))
    else if (reportType === 'commission') rows = ledgerLines.map((l) => ({ date: fmtDate(l.entry_date), owner: l.owner_name, particular: l.particular, debit: l.debit, credit: l.credit }))
    else if (reportType === 'remittances') rows = remittances.map((r) => ({ date: fmtDate(r.created_at), counter: r.fleet_counters?.name || r.fleet_counters?.city || '', note: r.note ?? '', amount_pkr: r.amount_pkr }))
    else if (reportType === 'bookings') rows = bookingSummary.map((b) => ({ date: fmtDate(b.travel_date), manual_count: b.manual_count, manual_amount_pkr: b.manual_amount_pkr, online_confirmed_count: b.online_confirmed_count, online_confirmed_amount_pkr: b.online_confirmed_amount_pkr, online_unconfirmed_count: b.online_unconfirmed_count, online_unconfirmed_amount_pkr: b.online_unconfirmed_amount_pkr }))
    else if (reportType === 'occupancy') rows = occupancy.map((o) => ({ date: fmtDate(o.travel_date), route: `${o.origin} -> ${o.destination}`, total_seats: o.total_seats, booked_seats: o.booked_seats, occupancy_pct: o.occupancy_pct ?? '' }))
    if (rows.length === 0) { toast.error(t('mv.noDataToExportHint')); return }
    const headers = Object.keys(rows[0])
    const esc = (v: string | number) => { const s = String(v); return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s }
    const csv = [headers.join(','), ...rows.map((r) => headers.map((h) => esc(r[h])).join(','))].join('\n')
    const blob = new Blob(['\uFEFF' + csv], { type: 'text/csv;charset=utf-8;' })
    const url = URL.createObjectURL(blob)
    const a = document.createElement('a')
    a.href = url
    a.download = `${reportType}-${fleetName}-${today()}.csv`
    a.click()
    URL.revokeObjectURL(url)
  }

  const handlePrint = () => {
    if (!printRef.current) return
    const scrollers = Array.from(printRef.current.querySelectorAll<HTMLElement>('.overflow-x-auto'))
    const prevOverflow = scrollers.map((el) => el.style.overflow)
    scrollers.forEach((el) => { el.style.overflow = 'visible' })
    try {
      const ok = printNodeInPopup(printRef.current, `${reportTitles[reportType]} — ${fleetName}`)
      if (!ok) toast.error(t('mv.allowPopupsToPrintHint'))
    } finally {
      scrollers.forEach((el, i) => { el.style.overflow = prevOverflow[i] })
    }
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (!fleetId) return <p className="font-sans text-[13px] text-[#64748b] text-center py-12">{t('mv.noFleetYetHint')}</p>
  if (!canSeeReports) return <FleetNoAccess heading={t('mv.noAccessHeading')} reason={t('mv.reportsOwnerAccountantOnlyHint')} backLabel={t('mv.backToBoardBtn')} />

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'} className="flex flex-col gap-3">
      {/* Item 4.7, Dec 28: dropped the tagline under this heading -- see chalan/page.tsx's note. */}
      <div className="flex items-center justify-between gap-3 flex-wrap">
        <h1 className="font-bold text-[20px] sm:text-[22px] text-dp-primary flex items-center gap-2"><BarChart3 size={19} /> {t('mv.fleetReportsHeading')}</h1>
        <div className="flex items-center gap-2">
          <button onClick={handleExportCsv} className="flex items-center gap-1.5 px-3 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[12px] font-semibold text-[#166534] cursor-pointer">
            <Download size={14} /> {t('mv.exportExcelBtn')}
          </button>
          <button onClick={handlePrint} className="flex items-center gap-1.5 px-3 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[12px] font-semibold text-[#166534] cursor-pointer">
            <Printer size={14} /> {t('mv.printReportBtn')}
          </button>
        </div>
      </div>

      {/* 2026-11-18: real gap found re-reading the mockup's "Reports &
          profitability" view in full — a persistent kpi-row above the
          report picker (Gross revenue/Operating costs/Trip
          contribution). All three are real month-to-date totals
          already in `pl`, just never surfaced at this level before.
          The mockup's 4th tile ("Seat occupancy") and its revenue-
          trend chart + profitability watchlist are deliberately
          skipped — no real fleet-wide occupancy aggregate exists, and
          the mockup's own chart/watchlist numbers are sample/
          placeholder figures with nothing to honestly reproduce. */}
      <div className="grid grid-cols-3 gap-2">
        <FleetStat label={t('mv.grossRevenueLabel')} value={`₨${fmt((pl?.vehicles ?? []).reduce((s, v) => s + Number(v.month_earnings_pkr), 0))}`} />
        {/* H6, overnight order Dec 28: this used to total only
            month_expenses_pkr (vehicle_expenses), so Gross − this tile
            never equalled Trip contribution next to it -- fleet_pl_
            report's own profit figure (true source of Trip contribution)
            also deducts each vehicle's marketplace commission plus the
            fleet-level staff commission and salary payouts, none of
            which this tile ever counted. Now the same three deductions,
            so these three tiles are arithmetically consistent. */}
        <FleetStat label={t('mv.operatingCostsLabel')} value={`₨${fmt(
          (pl?.vehicles ?? []).reduce((s, v) => s + Number(v.month_expenses_pkr) + Number(v.month_commission_pkr ?? 0), 0)
          + Number(pl?.staff_commission_month_pkr ?? 0) + Number(pl?.salary_paid_month_pkr ?? 0)
        )}`} />
        {/* P17, 2026-12-24: "Trip contribution" and "Wallet" below were
            unexplained jargon -- a title tooltip, same minimal fix on
            both, no layout change. */}
        <FleetStat label={t('mv.tripContributionLabel')} value={`₨${fmt(pl?.fleet_month_profit_pkr ?? 0)}`} valueClassName={(pl?.fleet_month_profit_pkr ?? 0) >= 0 ? 'text-[#166534]' : 'text-[#b91c1c]'} foot={t('mv.tripContributionExplainer')} />
      </div>

      {/* 2026-11-17: SAFAR's reference shows a "report catalogue" —
          a grid of named cards you pick from, not just a dropdown.
          Additive: the select below still works exactly as before,
          this is just a second, more visual way to set the same
          `reportType` state. Deliberately only the reports this app can
          actually back with real data (Trip P&L ≈ pl, Booking channel ≈
          bookings, Vehicle expenses, Driver settlement ≈ commission+
          salaries, Terminal cash ≈ remittances). "Seat occupancy"
          (Part J, overnight order Dec 28) joined this list once
          fleet_occupancy_report (1308) gave it a real aggregate to back
          it with — route_seats_available's own booked-seat counting,
          reused rather than reinvented. "Rental profitability" still
          isn't included — no rental-revenue breakdown exists anywhere
          in this app yet; faking that card would show a report with
          nothing real behind it. */}
      <FleetPanel>
        <FleetPanelHead icon={<BarChart3 size={14} />} title={t('mv.reportCatalogueHeading')} description={t('mv.reportCatalogueDesc')} />
        <FleetPanelBody className="grid grid-cols-2 sm:grid-cols-3 gap-2">
          {([
            ['pl', t('mv.fleetPLHeading'), t('mv.reportDesc.pl')],
            ['bookings', t('mv.bookingSummaryHeading'), t('mv.reportDesc.bookings')],
            ['occupancy', t('mv.occupancyReportHeading'), t('mv.reportDesc.occupancy')],
            ['expenses', t('mv.vehicleExpensesHeading'), t('mv.reportDesc.expenses')],
            ['commission', t('mv.commissionSettlementsHeading'), t('mv.reportDesc.commission')],
            ...(isOwner ? [['remittances', t('mv.remittanceHistoryHeading'), t('mv.reportDesc.remittances')] as [ReportType, string, string]] : []),
            ...(isOwner ? [['salaries', t('mv.staffSalariesHeading'), t('mv.reportDesc.salaries')] as [ReportType, string, string]] : []),
          ] as [ReportType, string, string][]).map(([key, title, desc]) => (
            <button key={key} type="button" onClick={() => setReportType(key)}
              className={`text-start p-2.5 rounded-xl border cursor-pointer transition-colors ${reportType === key ? 'bg-[#F0FDF4] border-[#166534]' : 'bg-white border-[#e5e2d0] hover:bg-[#F9F9F6]'}`}>
              <p className={`font-sans text-[11.5px] font-bold ${reportType === key ? 'text-[#166534]' : 'text-[#1e293b]'}`}>{title}</p>
              <p className="font-sans text-[9.5px] text-[#94a3b8] mt-0.5 leading-snug">{desc}</p>
            </button>
          ))}
        </FleetPanelBody>
      </FleetPanel>

      {/* Report selector + date range — same shape as the admin Reports
          hub and the donor statement: pick a report, it appears below. */}
      <FleetPanel>
        <FleetPanelHead icon={<SlidersHorizontal size={14} />} title={t('mv.reportTypeLabel')} description={t('mv.panelDesc.reportPicker')} />
        <FleetPanelBody className="p-3.5 flex flex-wrap items-end gap-3">
        <div className="flex-1 min-w-[180px]">
          <label className="block font-sans text-[11.5px] font-bold text-[#64748b] mb-1">{t('mv.reportTypeLabel')}</label>
          <select value={reportType} onChange={(e) => setReportType(e.target.value as ReportType)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
            <option value="pl">{t('mv.fleetPLHeading')}</option>
            <option value="bookings">{t('mv.bookingSummaryHeading')}</option>
            <option value="occupancy">{t('mv.occupancyReportHeading')}</option>
            <option value="expenses">{t('mv.vehicleExpensesHeading')}</option>
            <option value="commission">{t('mv.commissionSettlementsHeading')}</option>
            {isOwner && <option value="remittances">{t('mv.remittanceHistoryHeading')}</option>}
            {isOwner && <option value="salaries">{t('mv.staffSalariesHeading')}</option>}
          </select>
        </div>
        {reportType !== 'pl' && (
          <>
            <div className="flex-1 min-w-[140px]">
              <label className="block font-sans text-[11.5px] font-bold text-[#64748b] mb-1">{t('a.from')}</label>
              <input type="date" value={from} onChange={(e) => setFrom(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </div>
            <div className="flex-1 min-w-[140px]">
              <label className="block font-sans text-[11.5px] font-bold text-[#64748b] mb-1">{t('rp.to')}</label>
              <input type="date" value={to} onChange={(e) => setTo(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </div>
          </>
        )}
        </FleetPanelBody>
      </FleetPanel>

      <div ref={printRef} dir={isUrdu ? 'rtl' : 'ltr'} style={isUrdu ? { fontFamily: 'var(--font-urdu-ui)' } : undefined}>
        <DocumentHeader title={reportTitles[reportType]} subtitle={fleetName} className="hidden print:block" lang={lang} />

        {reportType === 'pl' && (
          <FleetPanel>
            <FleetPanelHead icon={<BarChart3 size={14} />} title={t('mv.fleetPLHeading')} description={fleetName} />
            <div className="grid grid-cols-2 gap-2 p-2.5 border-b border-[#f1f5f9] bg-[#F9F9F6]">
              {/* Round 6 live check, item 2 (money): FleetStat's default
                  valueClassName is the green token -- a negative profit
                  needs the red one instead, same fix as the owner
                  overview's own copy of these two stats. */}
              <FleetStat label={t('mv.todayProfitLabel')} icon="₨" value={`₨${fmt(pl?.fleet_today_profit_pkr ?? 0)}`} valueClassName={(pl?.fleet_today_profit_pkr ?? 0) >= 0 ? 'text-[#166534]' : 'text-[#b91c1c]'} />
              <FleetStat label={t('mv.monthProfitLabel')} icon="₨" value={`₨${fmt(pl?.fleet_month_profit_pkr ?? 0)}`} valueClassName={(pl?.fleet_month_profit_pkr ?? 0) >= 0 ? 'text-[#166534]' : 'text-[#b91c1c]'}
                foot={pl && pl.vehicles.length > 0 ? (() => {
                  const earnings = pl.vehicles.reduce((s, v) => s + v.month_earnings_pkr, 0)
                  const exp = pl.vehicles.reduce((s, v) => s + v.month_expenses_pkr, 0)
                  const comm = pl.vehicles.reduce((s, v) => s + v.month_commission_pkr, 0)
                  return `₨${fmt(earnings)} - ₨${fmt(exp)} - ₨${fmt(comm)}`
                })() : undefined} />
              {/* Fix-list, 2026-12-22: "P&L shows ₨0 while counters hold
                  ₨14,500" -- today/month profit is correctly a flow
                  metric (revenue recognized IN that period) and a
                  counter's uncollected cash from an earlier period
                  rightly doesn't count as this period's profit; the
                  real gap was that balance being invisible anywhere on
                  this same report. These two are a running balance, not
                  a flow -- shown here, clearly separate, not folded
                  into the profit figures above. */}
              <FleetStat label={t('mv.cashWithTerminalsLabel')} icon="₨" value={`₨${fmt(pl?.cash_in_counters_pkr ?? 0)}`} valueClassName={(pl?.cash_in_counters_pkr ?? 0) > 0 ? 'text-[#b45309]' : undefined} />
              <FleetStat label={t('mv.cashWithDriversLabel')} icon="₨" value={`₨${fmt(pl?.cash_with_drivers_pkr ?? 0)}`} valueClassName={(pl?.cash_with_drivers_pkr ?? 0) > 0 ? 'text-[#b45309]' : undefined} />
            </div>
            {/* Part E Stage E7, D7.3 (AC-3): "Every total shows how
                it's made: '₨66,900 = کاؤنٹر ₨59,900 + ڈرائیور
                ₨7,000'." Both numbers in this breakdown were already
                loaded above for the two stat cards -- just adding up
                and labelling, no new data. */}
            {((pl?.cash_in_counters_pkr ?? 0) > 0 || (pl?.cash_with_drivers_pkr ?? 0) > 0) && (
              <p className="px-3.5 py-2 font-sans text-[11px] text-[#64748b] border-b border-[#f1f5f9] bg-[#F9F9F6]">
                <span className="ltr-num">₨{fmt((pl?.cash_in_counters_pkr ?? 0) + (pl?.cash_with_drivers_pkr ?? 0))}</span>
                {' = '}{t('mv.cashWithTerminalsLabel')} <span className="ltr-num">₨{fmt(pl?.cash_in_counters_pkr ?? 0)}</span>
                {' + '}{t('mv.cashWithDriversLabel')} <span className="ltr-num">₨{fmt(pl?.cash_with_drivers_pkr ?? 0)}</span>
              </p>
            )}
            <div className="overflow-x-auto">
              <table className="w-full text-start border-collapse">
                <thead>
                  <tr className="text-[#94a3b8] text-[9.5px] font-sans font-bold uppercase tracking-[0.05em] border-b border-[#f1f5f9] bg-[#F9F9F6]">
                    <th className="px-3.5 py-2 text-start">{t('mv.vehicleColumnLabel')}</th>
                    <th className="px-3.5 py-2 text-end">{t('mv.todayLabel')}</th>
                    <th className="px-3.5 py-2 text-end">{t('mv.monthLabel')}</th>
                    <th className="px-3.5 py-2 text-end" title={t('mv.walletColumnExplainer')}>{t('mv.walletLabel')}</th>
                  </tr>
                </thead>
                <tbody className="font-sans text-[12.5px]">
                  {(pl?.vehicles ?? []).length === 0 && <tr><td colSpan={4} className="p-6 text-center text-[#94a3b8]">{t('mv.noFleetYetHint')}</td></tr>}
                  {(pl?.vehicles ?? []).map((v) => (
                    // Round 6 live check, item 5 (dead taps): P&L rows
                    // opened nothing -- each goes to that vehicle's own
                    // detail page, same destination as the dashboard
                    // watch-list rows.
                    <tr key={v.vehicle_id} onClick={() => router.push(`/portal/fleet/bus/${v.vehicle_id}`)} className="border-t border-[#f1f5f9] cursor-pointer hover:bg-[#F9F9F6]">
                      <td className="px-3.5 py-2.5"><span className="ltr-num font-semibold text-[#1e293b]">{v.vehicle_number || v.vehicle_type}</span><span className="text-[#94a3b8]"> · {v.owner_name}</span></td>
                      <td className={`px-3.5 py-2.5 text-end ${v.today_profit_pkr < 0 ? 'text-[#b91c1c]' : ''}`}><span className="ltr-num">{formatPkr(v.today_profit_pkr)}</span></td>
                      <td className={`px-3.5 py-2.5 text-end font-bold ${v.month_profit_pkr >= 0 ? 'text-[#166534]' : 'text-[#b91c1c]'}`}><span className="ltr-num">{formatPkr(v.month_profit_pkr)}</span></td>
                      <td className="px-3.5 py-2.5 text-end text-[#94a3b8]"><span className="ltr-num">{formatPkr(v.wallet_balance_pkr)}</span></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </FleetPanel>
        )}

        {reportType === 'bookings' && (() => {
          // P17, 2026-12-24: a day with no bookings at all used to get
          // its own all-zero row -- 24 of them in a typical month,
          // drowning the days that actually had activity.
          const nonZeroDays = bookingSummary.filter((r) => r.manual_count || r.online_confirmed_count || r.online_unconfirmed_count)
          const totals = bookingSummary.reduce((s, r) => ({
            manual: s.manual + r.manual_count, manualAmt: s.manualAmt + Number(r.manual_amount_pkr),
            onlineConfirmed: s.onlineConfirmed + r.online_confirmed_count, onlineConfirmedAmt: s.onlineConfirmedAmt + Number(r.online_confirmed_amount_pkr),
            onlineUnconfirmed: s.onlineUnconfirmed + r.online_unconfirmed_count, onlineUnconfirmedAmt: s.onlineUnconfirmedAmt + Number(r.online_unconfirmed_amount_pkr),
          }), { manual: 0, manualAmt: 0, onlineConfirmed: 0, onlineConfirmedAmt: 0, onlineUnconfirmed: 0, onlineUnconfirmedAmt: 0 })
          return (
            <FleetPanel>
              <FleetPanelHead icon={<Ticket size={14} />} title={t('mv.bookingSummaryHeading')} description={<span className="ltr-num">{fmtDate(from)} – {fmtDate(to)}</span>} />
              <div className="grid grid-cols-3 gap-2 p-2.5 border-b border-[#f1f5f9] bg-[#F9F9F6]">
                <FleetStat label={t('mv.sourceManualLabel')} value={totals.manual} valueClassName="text-[#1e293b]" foot={`₨${fmt(totals.manualAmt)}`} />
                <FleetStat label={t('mv.confirmedLabel')} value={totals.onlineConfirmed} foot={`₨${fmt(totals.onlineConfirmedAmt)}`} />
                <FleetStat label={t('mv.unconfirmedLabel')} value={totals.onlineUnconfirmed} valueClassName="text-[#92400e]" foot={`₨${fmt(totals.onlineUnconfirmedAmt)}`} />
              </div>
              {nonZeroDays.length === 0 ? (
                <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noBookingsFoundHint')}</p>
              ) : (
                <div className="overflow-x-auto">
                  <table className="w-full text-start border-collapse">
                    <thead>
                      <tr className="text-[#94a3b8] text-[9.5px] font-sans font-bold uppercase tracking-[0.05em] border-b border-[#f1f5f9] bg-[#F9F9F6]">
                        <th className="px-3.5 py-2 text-start">{t('w.date')}</th>
                        <th className="px-3.5 py-2 text-end">{t('mv.sourceManualLabel')}</th>
                        <th className="px-3.5 py-2 text-end">{t('mv.confirmedLabel')}</th>
                        <th className="px-3.5 py-2 text-end">{t('mv.unconfirmedLabel')}</th>
                      </tr>
                    </thead>
                    <tbody className="font-sans text-[12.5px]">
                      {nonZeroDays.map((r) => (
                        <tr key={r.travel_date} className="border-t border-[#f1f5f9]">
                          <td className="px-3.5 py-2.5 text-[#94a3b8]"><span className="ltr-num">{fmtDate(r.travel_date)}</span></td>
                          <td className="px-3.5 py-2.5 text-end"><span className="ltr-num">{r.manual_count}</span></td>
                          <td className="px-3.5 py-2.5 text-end text-[#166534] font-bold"><span className="ltr-num">{r.online_confirmed_count}</span></td>
                          <td className="px-3.5 py-2.5 text-end text-[#92400e]"><span className="ltr-num">{r.online_unconfirmed_count}</span></td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </FleetPanel>
          )
        })()}

        {reportType === 'occupancy' && (() => {
          const avgPct = occupancy.length > 0
            ? occupancy.reduce((s, r) => s + (r.occupancy_pct ?? 0), 0) / occupancy.length
            : null
          const totalBooked = occupancy.reduce((s, r) => s + r.booked_seats, 0)
          return (
            <FleetPanel>
              <FleetPanelHead icon={<Ticket size={14} />} title={t('mv.occupancyReportHeading')} description={<span className="ltr-num">{fmtDate(from)} – {fmtDate(to)}</span>} />
              <div className="grid grid-cols-2 gap-2 p-2.5 border-b border-[#f1f5f9] bg-[#F9F9F6]">
                <FleetStat label={t('mv.occupancyAvgLabel')} value={avgPct != null ? `${Math.round(avgPct)}%` : '—'} valueClassName="text-[#166534]" />
                <FleetStat label={t('mv.occupancySeatsLabel')} value={totalBooked} />
              </div>
              {occupancy.length === 0 ? (
                <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noOccupancyDataHint')}</p>
              ) : (
                <div className="overflow-x-auto">
                  <table className="w-full text-start border-collapse">
                    <thead>
                      <tr className="text-[#94a3b8] text-[9.5px] font-sans font-bold uppercase tracking-[0.05em] border-b border-[#f1f5f9] bg-[#F9F9F6]">
                        <th className="px-3.5 py-2 text-start">{t('w.date')}</th>
                        <th className="px-3.5 py-2 text-start">{t('mv.routeLabel')}</th>
                        <th className="px-3.5 py-2 text-end">{t('mv.occupancySeatsLabel')}</th>
                        <th className="px-3.5 py-2 text-end">{t('mv.occupancyReportHeading')}</th>
                      </tr>
                    </thead>
                    <tbody className="font-sans text-[12.5px]">
                      {occupancy.map((r, i) => (
                        <tr key={`${r.route_id}-${r.travel_date}-${i}`} className="border-t border-[#f1f5f9]">
                          <td className="px-3.5 py-2.5 text-[#94a3b8]"><span className="ltr-num">{fmtDate(r.travel_date)}</span></td>
                          <td className="px-3.5 py-2.5"><bdi>{isUrdu && r.origin_ur ? r.origin_ur : r.origin}</bdi> → <bdi>{isUrdu && r.destination_ur ? r.destination_ur : r.destination}</bdi></td>
                          <td className="px-3.5 py-2.5 text-end"><span className="ltr-num">{r.booked_seats} / {r.total_seats}</span></td>
                          <td className="px-3.5 py-2.5 text-end font-bold ltr-num" style={{ color: (r.occupancy_pct ?? 0) >= 70 ? '#166534' : (r.occupancy_pct ?? 0) >= 40 ? '#92400e' : '#b91c1c' }}>
                            {r.occupancy_pct != null ? `${r.occupancy_pct}%` : '—'}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </FleetPanel>
          )
        })()}

        {reportType === 'expenses' && (
          <ReportTable emptyHint={t('mv.noExpensesYetHint')} totalLabel={t('mv.totalLabel')} total={visibleExpenses.reduce((s, e) => s + Number(e.amount_pkr), 0)}
            columns={[t('mv.txnNoLabel'), t('w.date'), t('mv.vehicleColumnLabel'), t('w.particular'), t('w.amount')]}
            rows={visibleExpenses.map((e) => [e.txn_no, fmtDate(e.expense_date), e.owner_name, `${t(`mv.expenseCategory${e.category.charAt(0).toUpperCase()}${e.category.slice(1)}`)}${e.note ? ` — ${e.note}` : ''}`, `₨${fmt(e.amount_pkr)}`])} />
        )}

        {reportType === 'commission' && (
          <ReportTable emptyHint={t('mv.noCommissionHistoryHint')} totalLabel={t('mv.totalCommissionSettledLabel')} total={visibleLedger.reduce((s, l) => s + Number(l.debit), 0)}
            columns={[t('mv.txnNoLabel'), t('w.date'), t('mv.vehicleColumnLabel'), t('w.particular'), t('w.amount')]}
            rows={visibleLedger.map((l) => [l.txn_no ?? '—', fmtDate(l.entry_date), l.owner_name, l.particular, Number(l.debit) > 0 ? `−₨${fmt(l.debit)}` : `+₨${fmt(l.credit)}`])} />
        )}

        {reportType === 'remittances' && isOwner && (
          <ReportTable emptyHint={t('mv.noRemittanceHistoryHint')} totalLabel={t('mv.totalLabel')} total={visibleRemittances.reduce((s, r) => s + Number(r.amount_pkr), 0)}
            columns={[t('w.date'), t('mv.counterColumnLabel'), t('w.particular'), t('w.amount')]}
            rows={visibleRemittances.map((r) => [fmtDate(r.created_at), `${r.fleet_counters?.city ?? ''}${r.fleet_counters?.name ? ` · ${r.fleet_counters.name}` : ''}`, r.note ?? t('mv.recordRemittanceBtn'), `₨${fmt(r.amount_pkr)}`])} />
        )}

        {reportType === 'salaries' && isOwner && (
          <ReportTable emptyHint={t('mv.noStaffYetHint')} totalLabel={t('mv.totalLabel')} total={visibleSalaries.reduce((s, e) => s + Number(e.amount_pkr), 0)}
            columns={[t('mv.txnNoLabel'), t('w.date'), t('mv.staffColumnLabel'), t('w.particular'), t('w.amount')]}
            rows={visibleSalaries.map((s) => [s.txn_no, fmtDate(s.paid_on), s.full_name, s.note ?? '—', `₨${fmt(s.amount_pkr)}`])} />
        )}

        <DocumentFooter lang={lang} />
      </div>
    </div>
  )
}

function ReportTable({ emptyHint, columns, rows, totalLabel, total }: {
  emptyHint: string; columns: string[]; rows: string[][]; totalLabel: string; total: number
}) {
  return (
    <div className="bg-white border border-[#e5e2d0] rounded-2xl overflow-hidden">
      {rows.length === 0 ? (
        <p className="font-sans text-[12px] text-[#94a3b8] p-6 text-center">{emptyHint}</p>
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full text-start border-collapse">
            <thead>
              <tr className="text-[#94a3b8] text-[9.5px] font-sans font-bold uppercase tracking-[0.05em] bg-[#F9F9F6] border-b border-[#f1f5f9]">
                {columns.map((c, i) => <th key={i} className={`p-3 ${i === columns.length - 1 ? 'text-end' : 'text-start'}`}>{c}</th>)}
              </tr>
            </thead>
            <tbody className="font-sans text-[12.5px]">
              {rows.map((r, i) => (
                <tr key={i} className="border-t border-[#f1f5f9]">
                  {r.map((cell, j) => (
                    <td key={j} className={`p-3 ${j === r.length - 1 ? 'text-end font-bold' : j === 0 ? 'text-[#94a3b8]' : ''}`}>
                      {j === r.length - 1 || j === 0 ? <span className="ltr-num">{cell}</span> : cell}
                    </td>
                  ))}
                </tr>
              ))}
            </tbody>
            <tfoot>
              <tr className="border-t-2 border-[#e5e2d0] bg-[#F9F9F6]">
                <td colSpan={columns.length - 1} className="p-3 font-sans text-[11.5px] font-bold text-[#64748b]">{totalLabel}</td>
                <td className="p-3 text-end font-sans text-[13px] font-extrabold text-[#166534]"><span className="ltr-num">₨{fmt(total)}</span></td>
              </tr>
            </tfoot>
          </table>
        </div>
      )}
    </div>
  )
}
