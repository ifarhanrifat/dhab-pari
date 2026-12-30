'use client'

// 860: Cash Settlements tab — the existing per-counter cash position
// cards + remittance recording (855's fleet_counter_cash_positions/
// record_counter_remittance), moved off the single long fleet page into
// its own tab, unchanged logic.
//
// 864: added a second "Driver cash" section — ride_bookings paid cash
// (every regular app booking and every mid-route "catch" booking) had
// zero connection to any remittance system, a real unprotected gap.
// Mirrors the counter section's own cards/remit-form shape exactly.

import Link from 'next/link'
import { useEffect, useRef, useState } from 'react'
import { Wallet, Bus, Building2, Receipt, Plus, HandCoins, Landmark, Bell, Printer } from 'lucide-react'
import { FleetPanel, FleetPanelHead, FleetPanelBody, FleetStat, FleetFormGrid, FleetFormField, FleetStatusPill, FleetNoAccess } from '@/components/portal/FleetPanel'
import { ActionConfirmSheet } from '@/components/transport/ActionConfirmSheet'
import { MobilityBottomSheet } from '@/components/mobility/MobilityBottomSheet'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { printNodeInPopup } from '@/lib/receiptExport'
import { formatUrduDateShort, formatPkr } from '@/lib/urduFormat'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'

interface CounterCash { counter_id: string; city: string; city_ur: string | null; name: string | null; name_ur: string | null; total_collected_pkr: number; total_remitted_pkr: number; cash_in_hand_pkr: number }
interface VehicleCash { vehicle_id: string; owner_name: string; vehicle_type: string | null; vehicle_number: string | null; total_collected_pkr: number; total_remitted_pkr: number; cash_in_hand_pkr: number }
interface Channels { online_pkr: number; terminal_pkr: number; driver_pkr: number; total_pkr: number }
interface PendingHandover { id: string; amount_pkr: number; travel_date: string; direction: string; note: string | null; route_label: string; vehicle_number: string | null; driver_name: string | null; counter_label: string | null }
// 3.6, Dec 24 review: "advances need owner approval" -- flagged for
// review rather than blocking the driver's stop-close, so this is a
// queue, same as pendingHandovers/pendingRemittances above.
interface PendingAdvance { id: string; amount_pkr: number; note: string | null; route_label: string; travel_date: string; closed_by_name: string | null }
interface CashReceiver { portal_user_id: string; full_name: string; role: string }
interface PendingRemittance { id: string; amount_pkr: number; note: string | null; created_at: string; counter_label: string; recorded_by_name: string | null }
// 2026-12-26: real QA report -- a terminal staff member who sends a
// remittance had no page anywhere to look back at what they sent and
// when (pendingRemittances above only ever shows status='pending' rows,
// and only to the receiver/owner/accountant, never the sender). This
// covers both statuses, visible to whoever sent or received each one.
interface RemittanceHistoryRow { id: string; amount_pkr: number; note: string | null; status: string; created_at: string; confirmed_at: string | null; counter_label: string; recorded_by_name: string | null; received_by_name: string | null; confirmed_by_name: string | null }
// 2026-12-26: real QA report -- there was no way to record a cost
// incurred AT a terminal itself (rent, electricity, a sweeper's wage),
// only per-vehicle fuel/maintenance (fleet/expenses, which explicitly
// blocks terminal_staff). New fleet_counter_expenses, gated by the same
// per-role 'expenses' permission 885 built for cash/bookings/schedule.
interface CounterExpense { id: string; category: string; amount_pkr: number; note: string | null; expense_date: string; created_at: string; counter_label: string; recorded_by_name: string | null }
interface FleetPaymentInfo {
  name: string; logo_url: string | null; bank_account_title: string | null; bank_name: string | null; bank_account_number: string | null
  easypaisa_number: string | null; easypaisa_account_title: string | null; jazzcash_number: string | null; jazzcash_account_title: string | null
}

function fmt(n: number) {
  return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 })
}

export default function FleetCashPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [fleetId, setFleetId] = useState<string | null>(null)
  const [isOwner, setIsOwner] = useState(false)
  const [canEditCash, setCanEditCash] = useState(false)
  // 1160: owner/accountant see every counter + driver cash + the payment
  // banner; anyone else with cash permission (terminal_staff) only ever
  // sees their own counter -- fleet_counter_cash_positions already
  // filters server-side, this just decides which sections/RPCs to show
  // or call at all so a terminal_staff account isn't shown an access
  // error for parts of the page that were never theirs to see.
  const [role, setRole] = useState<string | null>(null)
  const [paymentInfo, setPaymentInfo] = useState<FleetPaymentInfo | null>(null)
  const [counterCash, setCounterCash] = useState<CounterCash[]>([])
  const [remitCounterId, setRemitCounterId] = useState<string | null>(null)
  const [remitAmount, setRemitAmount] = useState('')
  const [remitting, setRemitting] = useState(false)
  // S5 fix, 2026-12-24: handing over counter cash used to just log an
  // amount with no record of who physically received it, and no
  // confirmation step — unlike the driver-handover flow right above.
  const [cashReceivers, setCashReceivers] = useState<CashReceiver[]>([])
  const [remitReceiverId, setRemitReceiverId] = useState('')
  // Part E Stage E2, D4.5: "'حوالگی درج کریں' sheet: amount (labelled),
  // to whom..., note, then receipt preview with number and 'پرنٹ کریں'"
  // -- record_counter_remittance (1162) already takes a p_note param
  // the form never passed, and already returns the new row's id, which
  // this receipt preview uses as its reference code (no separate
  // receipt-numbering scheme exists for counter remittances the way
  // the driver-handover flow's confirm step has one -- not inventing a
  // new sequence here, just showing what's actually there, clearly
  // labelled as a reference, not a formal voucher number).
  const [remitNote, setRemitNote] = useState('')
  const [remittedReceipt, setRemittedReceipt] = useState<{ id: string; amount: number; receiverName: string; counterLabel: string; at: Date } | null>(null)
  const remittanceReceiptRef = useRef<HTMLDivElement>(null)
  const [pendingRemittances, setPendingRemittances] = useState<PendingRemittance[]>([])
  const [confirmingRemittanceId, setConfirmingRemittanceId] = useState<string | null>(null)
  const [vehicleCash, setVehicleCash] = useState<VehicleCash[]>([])
  const [cashKpis, setCashKpis] = useState<{ counter_cash_pkr: number; driver_cash_pkr: number; today_collected_pkr: number; month_expenses_pkr: number } | null>(null)
  const [remitVehicleId, setRemitVehicleId] = useState<string | null>(null)
  const [remitVehicleAmount, setRemitVehicleAmount] = useState('')
  const [remittingVehicle, setRemittingVehicle] = useState(false)
  const [channels, setChannels] = useState<Channels | null>(null)
  const [pendingHandovers, setPendingHandovers] = useState<PendingHandover[]>([])
  const [confirmingHandoverId, setConfirmingHandoverId] = useState<string | null>(null)
  const [pendingAdvances, setPendingAdvances] = useState<PendingAdvance[]>([])
  const [reviewingAdvanceId, setReviewingAdvanceId] = useState<string | null>(null)
  // H3, overnight order Dec 28: none of these three money/record actions
  // fired on click anymore — each now opens a confirm sheet first.
  const [pendingHandoverConfirm, setPendingHandoverConfirm] = useState<PendingHandover | null>(null)
  const [pendingAdvanceReview, setPendingAdvanceReview] = useState<{ advance: PendingAdvance; approve: boolean; note: string | null } | null>(null)
  // Part E Stage E10 (design checklist item 6, "no confirm()"):
  // window.prompt() for the flag note replaced with a real sheet --
  // same two-step pattern payment-approvals' zero-amount-reason sheet
  // already uses, feeding into this page's own existing
  // ActionConfirmSheet (pendingAdvanceReview) rather than a second one.
  const [flaggingAdvance, setFlaggingAdvance] = useState<PendingAdvance | null>(null)
  const [flagNoteInput, setFlagNoteInput] = useState('')
  const [pendingRemittanceConfirm, setPendingRemittanceConfirm] = useState<PendingRemittance | null>(null)
  const [canEditExpenses, setCanEditExpenses] = useState(false)
  const [remittanceHistory, setRemittanceHistory] = useState<RemittanceHistoryRow[]>([])
  const [counterExpenses, setCounterExpenses] = useState<CounterExpense[]>([])
  const [expenseCounterId, setExpenseCounterId] = useState<string | null>(null)
  const [expenseCategory, setExpenseCategory] = useState('rent')
  const [expenseAmount, setExpenseAmount] = useState('')
  const [expenseNote, setExpenseNote] = useState('')
  const [loggingExpense, setLoggingExpense] = useState(false)

  const load = async () => {
    const { data: mine } = await supabase.rpc('my_managed_fleet')
    const f = mine as { fleet_id: string; is_owner: boolean; can_edit_cash: boolean; can_edit_expenses: boolean; role: string | null } | null
    setFleetId(f?.fleet_id ?? null)
    setIsOwner(f?.is_owner ?? false)
    setCanEditCash(f?.can_edit_cash ?? false)
    setCanEditExpenses(f?.can_edit_expenses ?? false)
    setRole(f?.role ?? null)
    if (f?.can_edit_cash) {
      // 1160: fleet_vehicle_cash_positions and fleet_payment_info now
      // reject anyone but owner/accountant server-side -- skip calling
      // them at all for anyone else instead of letting a terminal_staff
      // account trigger (harmless but noisy) 400s on every load.
      const isFullView = f.is_owner || f.role === 'accountant'
      const skip = Promise.resolve({ data: null, error: null })
      const [{ data: cashData }, { data: vehData }, { data: chData }, { data: handoverData }, { data: pay }, { data: receiversData }, { data: remittancesData }, { data: advancesData }, { data: remitHistoryData }, { data: expenseHistoryData }, { data: kpiData }] = await Promise.all([
        supabase.rpc('fleet_counter_cash_positions', { p_fleet_id: f.fleet_id }),
        isFullView ? supabase.rpc('fleet_vehicle_cash_positions', { p_fleet_id: f.fleet_id }) : skip,
        supabase.rpc('fleet_collection_channels', { p_fleet_id: f.fleet_id }),
        supabase.rpc('fleet_pending_driver_handovers', { p_fleet_id: f.fleet_id }),
        isFullView ? supabase.rpc('fleet_payment_info', { p_fleet_id: f.fleet_id }) : skip,
        supabase.rpc('fleet_cash_receivers', { p_fleet_id: f.fleet_id }),
        supabase.rpc('fleet_pending_counter_remittances', { p_fleet_id: f.fleet_id }),
        isFullView ? supabase.rpc('fleet_pending_driver_advances', { p_fleet_id: f.fleet_id }) : skip,
        supabase.rpc('fleet_counter_remittance_history', { p_fleet_id: f.fleet_id }),
        supabase.rpc('fleet_counter_expense_history', { p_fleet_id: f.fleet_id }),
        isFullView ? supabase.rpc('fleet_cash_summary_kpis', { p_fleet_id: f.fleet_id }) : skip,
      ])
      setCounterCash((cashData ?? []) as CounterCash[])
      setVehicleCash((vehData ?? []) as VehicleCash[])
      setCashKpis(kpiData as { counter_cash_pkr: number; driver_cash_pkr: number; today_collected_pkr: number; month_expenses_pkr: number } | null)
      setChannels((chData ?? null) as Channels | null)
      setPendingHandovers((handoverData ?? []) as PendingHandover[])
      setCashReceivers((receiversData ?? []) as CashReceiver[])
      setPendingRemittances((remittancesData ?? []) as PendingRemittance[])
      setPaymentInfo(pay as FleetPaymentInfo | null)
      setPendingAdvances((advancesData ?? []) as PendingAdvance[])
      setRemittanceHistory((remitHistoryData ?? []) as RemittanceHistoryRow[])
      const expenseRows = (expenseHistoryData ?? []) as CounterExpense[]
      setCounterExpenses(expenseRows)
      const myCounterId = (cashData as CounterCash[] | null)?.[0]?.counter_id ?? null
      if (!isFullView) setExpenseCounterId((prev) => prev ?? myCounterId)
    }
    setLoading(false)
  }

  const reviewAdvance = async (id: string, approve: boolean, note: string | null = null) => {
    setReviewingAdvanceId(id)
    const { error } = approve
      ? await supabase.rpc('approve_driver_advance', { p_id: id })
      : await supabase.rpc('flag_driver_advance', { p_id: id, p_note: note })
    setReviewingAdvanceId(null)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(approve ? t('mv.advanceApprovedToast') : t('mv.advanceFlaggedToast'))
    load()
  }

  const confirmHandover = async (id: string) => {
    setConfirmingHandoverId(id)
    const { data: receiptNo, error } = await supabase.rpc('confirm_route_driver_handover', { p_id: id })
    setConfirmingHandoverId(null)
    if (error) { toast.error(friendlyError(error)); return }
    // 3.6, Dec 24 review: a confirmed handover now gets a receipt
    // number -- shown right in the toast so staff can write it down.
    toast.success(`${t('mv.handoverConfirmedToast')} · ${receiptNo as string}`)
    load()
  }

  useEffect(() => {
    if (!user) return
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  const recordRemittance = async () => {
    if (!remitCounterId || !remitAmount) return
    if (!remitReceiverId) { toast.error(t('mv.pickReceiverError')); return }
    setRemitting(true)
    const { data, error } = await supabase.rpc('record_counter_remittance', { p_counter_id: remitCounterId, p_amount_pkr: Number(remitAmount), p_received_by: remitReceiverId, p_note: remitNote.trim() || null })
    setRemitting(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.remittanceRecordedToast'))
    const receiver = cashReceivers.find((r) => r.portal_user_id === remitReceiverId)
    const rc = counterCash.find((c) => c.counter_id === remitCounterId)
    setRemittedReceipt({
      id: data as string, amount: Number(remitAmount), receiverName: receiver?.full_name ?? '',
      counterLabel: rc ? (isUrdu && rc.city_ur ? rc.city_ur : rc.city) : '', at: new Date(),
    })
    setRemitCounterId(null); setRemitAmount(''); setRemitReceiverId(''); setRemitNote('')
    load()
  }

  const confirmRemittance = async (id: string) => {
    setConfirmingRemittanceId(id)
    const { error } = await supabase.rpc('confirm_counter_remittance', { p_id: id })
    setConfirmingRemittanceId(null)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.remittanceConfirmedToast'))
    load()
  }

  const recordVehicleRemittance = async () => {
    if (!remitVehicleId || !remitVehicleAmount) return
    setRemittingVehicle(true)
    const { error } = await supabase.rpc('record_vehicle_cash_remittance', { p_vehicle_id: remitVehicleId, p_amount_pkr: Number(remitVehicleAmount) })
    setRemittingVehicle(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.remittanceRecordedToast'))
    setRemitVehicleId(null); setRemitVehicleAmount('')
    load()
  }

  const logCounterExpense = async () => {
    if (!expenseCounterId || !expenseAmount) return
    setLoggingExpense(true)
    const { error } = await supabase.rpc('record_counter_expense', {
      p_counter_id: expenseCounterId, p_category: expenseCategory, p_amount_pkr: Number(expenseAmount), p_note: expenseNote || null,
    })
    setLoggingExpense(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.expenseLoggedToast'))
    setExpenseAmount(''); setExpenseNote('')
    load()
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (!fleetId) return <p className="font-sans text-[13px] text-[#64748b] text-center py-12">{t('mv.noFleetYetHint')}</p>
  {/* H10, overnight order Dec 28 (item 7): a fleet_manager (no cash
      permission) hitting this page directly got a bare, unstyled line
      of text with no heading, icon or way back -- every other
      role-gated fleet page already uses the shared FleetNoAccess
      layout for exactly this. */}
  if (!canEditCash) return <FleetNoAccess heading={t('mv.noAccessHeading')} reason={t('mv.ownerOnlySectionHint')} backLabel={t('mv.backToBoardBtn')} />

  // 1160: only the owner or an accountant get the fleet-wide view
  // (every counter, driver cash, the payment banner); anyone else with
  // cash permission (terminal_staff) only ever sees their own counter,
  // already the only row fleet_counter_cash_positions returns them.
  const isFullView = isOwner || role === 'accountant'

  return (
    <div className="flex flex-col gap-3">
      <div className="flex items-center justify-between gap-2">
        <h1 className="t-title text-dp-primary flex items-center gap-2 truncate"><Wallet size={19} /> {t('mv.fleetCashHeading')}</h1>
        {/* 2026-11-18: real gap from the button-by-button audit — the
            mockup puts "+Record expense" right on this screen's header;
            the real feature already exists (fleet/expenses), just one
            sidebar nav-hop away until now. 1160: terminal_staff can't
            log expenses at all any more, so this is a dead end for them. */}
        {isFullView && (
          <Link href="/portal/fleet/expenses" className="shrink-0 flex items-center gap-1 px-2.5 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11px] font-bold">
            <Plus size={12} /> {t('mv.logExpenseBtn')}
          </Link>
        )}
        {/* Item 14, 2026-12-24: same pattern departures/page.tsx already
            uses — once this page carries its own bell, the shared
            MobilityHeader above it can drop out at lg+ instead of
            showing an otherwise-empty green bar. */}
        <Link href="/portal/marketplace/notifications" aria-label={t('g.notifications')} className="hidden lg:flex shrink-0 w-9 h-9 rounded-full bg-[#166534] text-white items-center justify-center">
          <Bell size={15} />
        </Link>
      </div>

      {/* P5, 2026-12-24: a terminal_staff member (own-counter view) used
          to get the same "every counter/driver" subtitle as the owner's
          fleet-wide view, which doesn't describe what they're looking at. */}
      <p className="font-sans text-[11px] text-[#64748b] -mt-1">{t(isFullView ? 'mv.panelDesc.cash' : 'mv.panelDesc.cashOwnCounter')}</p>

      {/* Part E Stage E7, D7.1 (AC-1): "KPI 2x2 ... each with its
          scope line." fleet_cash_summary_kpis (1406) sums the same
          per-counter/per-vehicle cash-in-hand this page already lists
          below -- this strip is a summary of it, not a second source
          of truth. No period chip row: cash-in-hand is a running
          balance, not something "این ہفتہ"/"اس مہینہ" can meaningfully
          re-slice; the two numbers that ARE naturally period-scoped
          (today's collections, this month's expenses) already carry a
          fixed scope line instead of a togglable one. */}
      {isFullView && cashKpis && (
        <div className="grid grid-cols-2 gap-2">
          <FleetStat label={t('mv.counterCashHeading')} icon={<Building2 size={12} />} value={`₨${fmt(cashKpis.counter_cash_pkr)}`} foot={t('mv.kpiScopeAllCounters')} />
          <FleetStat label={t('mv.driverCashHeading')} icon={<Bus size={12} />} value={`₨${fmt(cashKpis.driver_cash_pkr)}`} foot={t('mv.kpiScopeAllDrivers')} />
          <FleetStat label={t('mv.kpiTodayCollectedLabel')} icon={<HandCoins size={12} />} value={`₨${fmt(cashKpis.today_collected_pkr)}`} foot={t('mv.kpiScopeToday')} />
          <FleetStat label={t('mv.kpiMonthExpensesLabel')} icon={<Receipt size={12} />} value={`₨${fmt(cashKpis.month_expenses_pkr)}`} foot={t('mv.kpiScopeThisMonth')} />
        </div>
      )}

      {/* Real gap named directly, 2026-11-22: a rider paying for their
          seat had nowhere to see WHERE to actually send the money, or
          any brand identity to go with it — this had simply never been
          collected. Owner-only edit, same discipline as every other
          identity-level (not day-to-day cash operation) write in this
          codebase. Riders read this back via vehicle_payment_info.
          1160: owner/accountant only -- terminal_staff never saw this
          card for a reason tied to their own counter, just rode in on
          the same broad cash-permission grant. */}
      {/* 3.3, Dec 24 review: the editor itself (+ JazzCash fields) moved
          to its own Settings page — identity-level edits don't belong
          mixed in with day-to-day cash operations. This stays a
          read-only summary so an accountant can still see where money
          goes without being able to change it. */}
      {isFullView && (
      <FleetPanel>
        <FleetPanelHead icon={<Landmark size={14} />} title={t('mv.paymentDetailsHeading')} description={t('mv.panelDesc.paymentDetails')}
          action={isOwner ? <Link href="/portal/fleet/settings" className="font-sans text-[11px] font-bold text-[#166534] cursor-pointer">{t('mv.manageLink')}</Link> : undefined} />
        <FleetPanelBody className="flex flex-col gap-2.5">
          <div className="flex items-start gap-3">
            {paymentInfo?.logo_url ? (
              <img src={paymentInfo.logo_url} alt="" className="w-12 h-12 rounded-xl object-cover border border-[#e5e2d0] shrink-0" />
            ) : (
              <span className="w-12 h-12 rounded-xl bg-[#f1f5f9] flex items-center justify-center shrink-0"><Landmark size={18} className="text-[#94a3b8]" /></span>
            )}
            <div className="min-w-0 flex-1 flex flex-col gap-1">
              <p className="font-sans text-[13.5px] font-bold text-[#1e293b] truncate">{paymentInfo?.name}</p>
              {paymentInfo?.bank_account_number ? (
                <p className="font-sans text-[12px] text-[#64748b]">{paymentInfo.bank_name} · <span className="ltr-num">{paymentInfo.bank_account_number}</span> · {paymentInfo.bank_account_title}</p>
              ) : null}
              {paymentInfo?.easypaisa_number ? (
                <p className="font-sans text-[12px] text-[#64748b]">{t('mv.easypaisaLabel')} · <span className="ltr-num">{paymentInfo.easypaisa_number}</span> · {paymentInfo.easypaisa_account_title}</p>
              ) : null}
              {paymentInfo?.jazzcash_number ? (
                <p className="font-sans text-[12px] text-[#64748b]">{t('mv.jazzcashLabel')} · <span className="ltr-num">{paymentInfo.jazzcash_number}</span> · {paymentInfo.jazzcash_account_title}</p>
              ) : null}
              {!paymentInfo?.bank_account_number && !paymentInfo?.easypaisa_number && !paymentInfo?.jazzcash_number && (
                <p className="font-sans text-[12px] text-amber-700">{t('mv.noPaymentInfoYetHint')}</p>
              )}
            </div>
          </div>
        </FleetPanelBody>
      </FleetPanel>
      )}

      {/* 2026-11-18: Cash & accounts unification — this page already had
          real counter/vehicle cash positions + remittance actions
          (functionally the mockup's own "cash reconciliation queue",
          just framed per-entity instead of per-handover-row), but was
          missing the top-level kpi-row and the Collection Channels
          panel the Dashboard's own "Details" link already promised
          landing here — a real dead-end link until now. Both reuse
          fleet_collection_channels (902), already fetched elsewhere. */}
      {/* 2026-12-24: these two "cash in hand" tiles are all-time running
          balances, unrelated to channels.total_pkr (today's flow) — used
          to be gated on today's total being non-zero, which hid a real
          non-zero balance on any day with no fresh bookings yet. Shown
          whenever channels has loaded at all, regardless of today's
          total. */}
      {channels && (
        <div className="grid grid-cols-2 gap-2">
          <FleetStat label={t('mv.grossTodayLabel')} value={`₨${fmt(channels.total_pkr)}`} />
          <FleetStat label={t('mv.channelOnlineLabel')} value={`₨${fmt(channels.online_pkr)}`} />
          {/* H6, overnight order Dec 28: this tile's own number is an
              unremitted running balance, but it sits right beside the
              Collection Channels panel's "Terminal" percentage bar,
              which is today's revenue flow -- two different kinds of
              number that happened to look comparable with nothing to
              tell them apart. A short foot caption, no logic change. */}
          {/* Round 6 live check, item 5 (dead taps): link each rollup to
              its own detail panel further down this same page. */}
          <FleetStat href={counterCash.length > 0 ? '#counter-cash-panel' : undefined} label={t('mv.cashWithTerminalsLabel')} value={`₨${fmt(counterCash.reduce((s, c) => s + Number(c.cash_in_hand_pkr), 0))}`} foot={t('mv.cashBalanceNotTodayHint')} />
          <FleetStat href={vehicleCash.length > 0 ? '#vehicle-cash-panel' : undefined} label={t('mv.cashWithDriversLabel')} value={`₨${fmt(vehicleCash.reduce((s, v) => s + Number(v.cash_in_hand_pkr), 0))}`} valueClassName="text-[#b45309]" foot={t('mv.cashBalanceNotTodayHint')} />
        </div>
      )}

      {channels && channels.total_pkr > 0 && (
        <FleetPanel>
          <FleetPanelHead icon={<Receipt size={14} />} title={t('mv.collectionChannelsHeading')} description={t('mv.panelDesc.collectionChannels')} />
          <FleetPanelBody className="flex flex-col gap-2.5">
            <p className="font-sans text-[20px] font-extrabold text-dp-primary ltr-num">₨{fmt(channels.total_pkr)}</p>
            {[
              { label: t('mv.channelOnlineLabel'), val: channels.online_pkr, color: '#166534' },
              { label: t('mv.channelTerminalLabel'), val: channels.terminal_pkr, color: '#d97706' },
              { label: t('mv.channelDriverLabel'), val: channels.driver_pkr, color: '#2563eb' },
            ].map((c) => {
              const pct = channels.total_pkr > 0 ? Math.round((c.val / channels.total_pkr) * 100) : 0
              return (
                <div key={c.label}>
                  <div className="flex items-center justify-between font-sans text-[11px] text-[#64748b] mb-1">
                    <span>{c.label}</span><span className="font-bold text-[#1e293b] ltr-num">{pct}% · ₨{fmt(c.val)}</span>
                  </div>
                  <div className="h-1.5 rounded-full bg-[#F1F5F9] overflow-hidden"><span className="block h-full rounded-full" style={{ width: `${pct}%`, background: c.color }} /></div>
                </div>
              )
            })}
          </FleetPanelBody>
        </FleetPanel>
      )}

      {/* Real gap closed, 2026-11-22: a driver submitting a cash
          handover (from /portal/drive) had no counterpart anywhere to
          confirm it — it sat 'pending' forever and never counted as
          settled cash. This is that missing confirm step, now open to
          the owner and to whichever role(s) the owner granted 'cash'
          permission to (e.g. accountant), not the owner alone. */}
      {pendingHandovers.length > 0 && (
        <FleetPanel>
          <FleetPanelHead icon={<HandCoins size={14} />} title={t('mv.pendingHandoversHeading')}
            action={<span className="font-sans text-[11px] font-bold text-amber-700">{pendingHandovers.length}</span>} />
          <FleetPanelBody className="flex flex-col divide-y divide-[#f1f5f9]">
            {pendingHandovers.map((h) => (
              <div key={h.id} className="px-3.5 py-3 flex items-center justify-between gap-2">
                <div className="min-w-0">
                  <p className="font-sans text-[13px] font-bold text-[#1e293b] truncate">{h.driver_name ?? '—'} · <span className="ltr-num">₨{fmt(h.amount_pkr)}</span></p>
                  <p className="font-sans text-[10.5px] text-[#94a3b8] truncate">
                    {h.route_label}{h.vehicle_number ? ` · ${h.vehicle_number}` : ''}{h.counter_label ? ` · → ${h.counter_label}` : ''} · <span className="ltr-num">{h.travel_date}</span>
                  </p>
                  {h.note && <p className="font-sans text-[10.5px] text-[#94a3b8] italic truncate">{h.note}</p>}
                </div>
                <button onClick={() => setPendingHandoverConfirm(h)} disabled={confirmingHandoverId === h.id}
                  className="shrink-0 px-3 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">
                  {confirmingHandoverId === h.id ? t('action.loading') : t('mv.confirmHandoverBtn')}
                </button>
              </div>
            ))}
          </FleetPanelBody>
        </FleetPanel>
      )}

      {/* 3.6, Dec 24 review: "advances need owner approval" -- a driver
          advance was recorded instantly with zero oversight when
          closing a stop. Flagged here for the owner/accountant to
          approve or flag afterward, rather than blocking the close. */}
      {pendingAdvances.length > 0 && (
        <FleetPanel>
          <FleetPanelHead icon={<HandCoins size={14} />} title={t('mv.pendingAdvancesHeading')}
            action={<span className="font-sans text-[11px] font-bold text-amber-700">{pendingAdvances.length}</span>} />
          <FleetPanelBody className="flex flex-col divide-y divide-[#f1f5f9]">
            {pendingAdvances.map((a) => (
              <div key={a.id} className="px-3.5 py-3 flex items-center justify-between gap-2">
                <div className="min-w-0">
                  <p className="font-sans text-[13px] font-bold text-[#1e293b] truncate">{a.closed_by_name ?? '—'} · <span className="ltr-num">₨{fmt(a.amount_pkr)}</span></p>
                  <p className="font-sans text-[10.5px] text-[#94a3b8] truncate">{a.route_label} · <span className="ltr-num">{a.travel_date}</span></p>
                  {a.note && <p className="font-sans text-[10.5px] text-[#94a3b8] italic truncate">{a.note}</p>}
                </div>
                <div className="shrink-0 flex items-center gap-1.5">
                  <button
                    onClick={() => { setFlagNoteInput(''); setFlaggingAdvance(a) }}
                    disabled={reviewingAdvanceId === a.id}
                    className="px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#b91c1c] cursor-pointer disabled:opacity-50">
                    {t('mv.flagAdvanceBtn')}
                  </button>
                  <button onClick={() => setPendingAdvanceReview({ advance: a, approve: true, note: null })} disabled={reviewingAdvanceId === a.id}
                    className="px-3 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">
                    {reviewingAdvanceId === a.id ? t('action.loading') : t('mv.approveAdvanceBtn')}
                  </button>
                </div>
              </div>
            ))}
          </FleetPanelBody>
        </FleetPanel>
      )}

      <FleetPanel id="counter-cash-panel">
        <FleetPanelHead icon={<Building2 size={14} />} title={t('mv.counterCashHeading')}
          action={counterCash.length > 0 ? <span className="font-sans text-[12px] font-extrabold text-[#166534] ltr-num">₨{fmt(counterCash.reduce((s, c) => s + Number(c.cash_in_hand_pkr), 0))}</span> : undefined} />
        {counterCash.length === 0 ? (
          <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noCountersYetHint')}</p>
        ) : (
          <>
            <div className="flex flex-col divide-y divide-[#f1f5f9]">
              {counterCash.map((c) => (
                <div key={c.counter_id} className="px-3.5 py-3">
                  <div className="flex items-center justify-between gap-2">
                    <span className="font-sans text-[13.5px] font-bold text-[#1e293b] truncate min-w-0">{isUrdu && c.city_ur ? c.city_ur : c.city}{c.name ? ` · ${isUrdu && c.name_ur ? c.name_ur : c.name}` : ''}</span>
                    {c.cash_in_hand_pkr > 0 && <span className="shrink-0 px-2 py-0.5 rounded-full bg-[#FFFBEB] text-[#b45309] font-sans text-[10px] font-bold">{t('mv.pendingDepositBadge')}</span>}
                  </div>
                  {/* 3.2, Dec 24 review: was one big balance number plus a
                      terse "Collected X · Remitted Y" caption -- now three
                      equally-weighted labeled columns, so received/
                      deposited/balance are each named, not inferred. */}
                  <div className="grid grid-cols-3 gap-2 mt-2">
                    <div>
                      <p className="font-sans text-[10px] text-[#94a3b8] uppercase tracking-[0.04em]">{t('mv.receivedColumnLabel')}</p>
                      <p className="font-sans text-[14px] font-bold text-[#1e293b] ltr-num mt-0.5">₨{fmt(c.total_collected_pkr)}</p>
                    </div>
                    <div>
                      <p className="font-sans text-[10px] text-[#94a3b8] uppercase tracking-[0.04em]">{t('mv.depositedColumnLabel')}</p>
                      <p className="font-sans text-[14px] font-bold text-[#1e293b] ltr-num mt-0.5">₨{fmt(c.total_remitted_pkr)}</p>
                    </div>
                    <div>
                      <p className="font-sans text-[10px] text-[#94a3b8] uppercase tracking-[0.04em]">{t('mv.balanceColumnLabel')}</p>
                      <p className="font-sans text-[14px] font-extrabold ltr-num mt-0.5" style={{ color: c.cash_in_hand_pkr < 0 ? '#b91c1c' : '#166534' }}>{formatPkr(c.cash_in_hand_pkr)}</p>
                    </div>
                  </div>
                  <div className="flex justify-end mt-2 pt-2 border-t border-dashed border-[#f1f5f9]">
                    <button onClick={() => { setRemitCounterId(c.counter_id); setRemitAmount(''); setRemitReceiverId('') }} className="shrink-0 px-2.5 py-1 rounded-lg border border-[#e5e2d0] font-sans text-[11px] font-bold text-[#166534] cursor-pointer">{t('mv.recordRemittanceBtn')}</button>
                  </div>
                </div>
              ))}
            </div>
          </>
        )}
      </FleetPanel>

      {remitCounterId && (
        <FleetPanel>
          <FleetPanelHead icon={<Wallet size={14} />} title={t('mv.recordRemittanceBtn')} description={(() => { const rc = counterCash.find((c) => c.counter_id === remitCounterId); return rc ? (isUrdu && rc.city_ur ? rc.city_ur : rc.city) : undefined })()} />
          <FleetPanelBody>
          <div className="flex flex-col gap-2">
            {/* D4.5: "amount (labelled), to whom..., note" -- the
                amount box only ever had a placeholder (and the wrong
                one, borrowed from the expense form), which disappears
                the moment a clerk starts typing; a real label stays
                on screen. Note field was simply missing even though
                record_counter_remittance (1162) already takes one. */}
            <div>
              <label className="block font-sans text-[11px] font-bold text-[#64748b] mb-1">{t('mv.remittanceAmountLabel')}</label>
              <input type="number" value={remitAmount} onChange={(e) => setRemitAmount(e.target.value)} placeholder=""
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </div>
            <select value={remitReceiverId} onChange={(e) => setRemitReceiverId(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
              <option value="">{t('mv.remittanceReceiverLabel')}</option>
              {cashReceivers.map((r) => <option key={r.portal_user_id} value={r.portal_user_id}>{r.full_name} · {t(r.role === 'owner' ? 'mv.role.fleet_owner' : 'mv.role.accountant')}</option>)}
            </select>
            <label className="block font-sans text-[11px] font-bold text-[#64748b] mb-1">{t('mv.remittanceNotePlaceholder')}</label>
            <input value={remitNote} onChange={(e) => setRemitNote(e.target.value)} placeholder=""
              className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            <div className="flex gap-2">
              <button onClick={recordRemittance} disabled={remitting} className="flex-1 px-4 py-2 rounded-lg bg-[#166534] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">
                {remitting ? t('action.loading') : t('action.save')}
              </button>
              <button onClick={() => setRemitCounterId(null)} className="shrink-0 px-3 py-2 rounded-lg border border-[#e5e2d0] font-sans text-[12.5px] font-semibold cursor-pointer">{t('action.cancel')}</button>
            </div>
          </div>
          </FleetPanelBody>
        </FleetPanel>
      )}

      {/* D4.5: "receipt preview with number and 'پرنٹ کریں'" -- shown
          right after recordRemittance succeeds. */}
      {remittedReceipt && (
        <MobilityBottomSheet title={t('mv.remittanceReceiptHeading')} onClose={() => setRemittedReceipt(null)}>
          <div className="flex flex-col gap-3">
            <div ref={remittanceReceiptRef} className="border border-dashed border-[#e5e2d0] rounded-xl p-4 flex flex-col gap-2 text-center">
              <Receipt size={22} className="mx-auto text-[#166534]" />
              <p className="font-sans text-[20px] font-extrabold text-[#166534] ltr-num">{formatPkr(remittedReceipt.amount)}</p>
              <p className="font-sans text-[12.5px] text-[#1e293b]">{remittedReceipt.counterLabel}</p>
              <p className="font-sans text-[12px] text-[#64748b]">{t('mv.remittanceReceiverLabel')}: {remittedReceipt.receiverName}</p>
              <p className="font-sans text-[11px] text-[#94a3b8] ltr-num">{remittedReceipt.at.toLocaleString('en-GB')}</p>
              <p className="font-sans text-[10.5px] text-[#94a3b8] border-t border-dashed border-[#e5e2d0] pt-2 mt-1">{t('mv.receiptReferenceLabel')}: <bdi dir="ltr" className="ltr-num font-mono">{remittedReceipt.id.slice(0, 8).toUpperCase()}</bdi></p>
            </div>
            <div className="flex gap-2">
              <button onClick={() => remittanceReceiptRef.current && printNodeInPopup(remittanceReceiptRef.current, t('mv.remittanceReceiptHeading'))}
                className="flex-1 flex items-center justify-center gap-1.5 py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[13px] font-bold cursor-pointer">
                <Printer size={14} /> {t('action.print')}
              </button>
              <button onClick={() => setRemittedReceipt(null)} className="flex-1 py-2.5 rounded-xl border border-[#e5e2d0] font-sans text-[13px] font-bold cursor-pointer">{t('action.close')}</button>
            </div>
          </div>
        </MobilityBottomSheet>
      )}

      {/* S5 fix, 2026-12-24: a counter remittance now names who it was
          handed to and sits 'pending' until that person (or the
          owner/accountant) confirms it — mirrors the driver-handover
          panel above exactly. */}
      {pendingRemittances.length > 0 && (
        <FleetPanel>
          <FleetPanelHead icon={<HandCoins size={14} />} title={t('mv.pendingRemittancesHeading')}
            action={<span className="font-sans text-[11px] font-bold text-amber-700">{pendingRemittances.length}</span>} />
          <FleetPanelBody className="flex flex-col divide-y divide-[#f1f5f9]">
            {pendingRemittances.map((r) => (
              <div key={r.id} className="px-3.5 py-3 flex items-center justify-between gap-2">
                <div className="min-w-0">
                  <p className="font-sans text-[13px] font-bold text-[#1e293b] truncate">{r.recorded_by_name ?? '—'} · <span className="ltr-num">₨{fmt(r.amount_pkr)}</span></p>
                  <p className="font-sans text-[10.5px] text-[#94a3b8] truncate">{r.counter_label} · <span className="ltr-num">{formatUrduDateShort(new Date(r.created_at), false, true)}</span></p>
                  {r.note && <p className="font-sans text-[10.5px] text-[#94a3b8] italic truncate">{r.note}</p>}
                </div>
                <button onClick={() => setPendingRemittanceConfirm(r)} disabled={confirmingRemittanceId === r.id}
                  className="shrink-0 px-3 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">
                  {confirmingRemittanceId === r.id ? t('action.loading') : t('mv.confirmRemittanceBtn')}
                </button>
              </div>
            ))}
          </FleetPanelBody>
        </FleetPanel>
      )}

      {/* 2026-12-26: real QA report -- the sender of a remittance had no
          way to look back at what they'd sent and when, pending or
          confirmed. Shows every remittance the viewer sent, received,
          or (owner/accountant) any at all for the fleet. */}
      {remittanceHistory.length > 0 && (
        <FleetPanel>
          <FleetPanelHead icon={<HandCoins size={14} />} title={t('mv.remittanceHistoryHeading')} />
          <FleetPanelBody className="flex flex-col divide-y divide-[#f1f5f9]">
            {remittanceHistory.map((r) => (
              <div key={r.id} className="px-3.5 py-3 flex items-center justify-between gap-2">
                <div className="min-w-0">
                  <p className="font-sans text-[13px] font-bold text-[#1e293b] truncate"><span className="ltr-num">₨{fmt(r.amount_pkr)}</span> · {r.counter_label}</p>
                  <p className="font-sans text-[10.5px] text-[#94a3b8] truncate"><span className="ltr-num">{formatUrduDateShort(new Date(r.created_at), false, true)}</span> · {t('mv.recordedByLabel')}: {r.recorded_by_name ?? '—'}{r.status === 'confirmed' ? ` · ${t('mv.confirmedByLabel')}: ${r.confirmed_by_name ?? '—'}` : ''}</p>
                  {r.note && <p className="font-sans text-[10.5px] text-[#94a3b8] italic truncate">{r.note}</p>}
                </div>
                <FleetStatusPill tone={r.status === 'confirmed' ? 'green' : 'amber'} className="shrink-0">
                  {t(r.status === 'confirmed' ? 'mv.confirmedLabel' : 'mv.unconfirmedLabel')}
                </FleetStatusPill>
              </div>
            ))}
          </FleetPanelBody>
        </FleetPanel>
      )}

      {/* 2026-12-26: real QA report -- no way to record a cost incurred
          AT a terminal itself (rent, electricity, a sweeper's wage),
          only per-vehicle expenses, and terminal_staff was explicitly
          blocked from those. Gated by the 'expenses' permission module
          885's matrix now also carries; a terminal_staff member only
          ever logs against their own counter, same as remittances. */}
      {canEditExpenses && (
        <FleetPanel>
          <FleetPanelHead icon={<Receipt size={14} />} title={t('mv.counterExpensesHeading')} description={t('mv.panelDesc.counterExpenses')} />
          <FleetPanelBody className="flex flex-col gap-2.5">
            <FleetFormGrid>
              {isFullView && (
                <FleetFormField label={t('mv.counterLabel')}>
                  <select value={expenseCounterId ?? ''} onChange={(e) => setExpenseCounterId(e.target.value || null)}
                    className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                    <option value="">{t('mv.counterLabel')}</option>
                    {counterCash.map((c) => <option key={c.counter_id} value={c.counter_id}>{isUrdu && c.city_ur ? c.city_ur : c.city}{c.name ? ` · ${isUrdu && c.name_ur ? c.name_ur : c.name}` : ''}</option>)}
                  </select>
                </FleetFormField>
              )}
              <FleetFormField label={t('cm.categoryLabel')}>
                <select value={expenseCategory} onChange={(e) => setExpenseCategory(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                  <option value="rent">{t('mv.counterExpenseCategoryRent')}</option>
                  <option value="electricity">{t('mv.counterExpenseCategoryElectricity')}</option>
                  <option value="cleaning">{t('mv.counterExpenseCategoryCleaning')}</option>
                  <option value="security">{t('mv.counterExpenseCategorySecurity')}</option>
                  <option value="staff">{t('mv.counterExpenseCategoryStaff')}</option>
                  <option value="maintenance">{t('mv.counterExpenseCategoryMaintenance')}</option>
                  <option value="other">{t('mv.counterExpenseCategoryOther')}</option>
                </select>
              </FleetFormField>
              <FleetFormField label={t('mv.expenseAmountPlaceholder')}>
                <input type="number" value={expenseAmount} onChange={(e) => setExpenseAmount(e.target.value)} placeholder=""
                  className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
              </FleetFormField>
              <FleetFormField label={t('mv.expenseNotePlaceholder')} optional full>
                <input value={expenseNote} onChange={(e) => setExpenseNote(e.target.value)} placeholder=""
                  className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
              </FleetFormField>
            </FleetFormGrid>
            <button onClick={logCounterExpense} disabled={loggingExpense || !expenseAmount || !expenseCounterId}
              className="self-start px-4 py-2 rounded-lg bg-[#166534] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">
              {loggingExpense ? t('action.loading') : t('mv.logExpenseBtn')}
            </button>
            {counterExpenses.length > 0 && (
              <div className="flex flex-col divide-y divide-[#f1f5f9] mt-1">
                {counterExpenses.map((e) => (
                  <div key={e.id} className="py-2.5">
                    <p className="font-sans text-[12.5px] font-semibold text-[#1e293b]">
                      {t(`mv.counterExpenseCategory${e.category.charAt(0).toUpperCase()}${e.category.slice(1)}`)} · <span className="ltr-num">₨{fmt(e.amount_pkr)}</span>
                      {e.note ? <span className="text-[#94a3b8] font-normal"> · {e.note}</span> : null}
                    </p>
                    <p className="font-sans text-[10.5px] text-[#94a3b8]">{e.counter_label} · <span className="ltr-num">{formatUrduDateShort(new Date(e.expense_date), false, true)}</span>{e.recorded_by_name ? ` · ${e.recorded_by_name}` : ''}</p>
                  </div>
                ))}
              </div>
            )}
          </FleetPanelBody>
        </FleetPanel>
      )}

      {/* 1160: owner/accountant only -- terminal_staff's cash permission
          was only ever meant to cover their own counter, never every
          driver fleet-wide. */}
      {isFullView && (
      <FleetPanel id="vehicle-cash-panel">
        <FleetPanelHead icon={<Bus size={14} />} title={t('mv.driverCashHeading')}
          action={vehicleCash.length > 0 ? <span className="font-sans text-[12px] font-extrabold text-[#166534] ltr-num">₨{fmt(vehicleCash.reduce((s, v) => s + Number(v.cash_in_hand_pkr), 0))}</span> : undefined} />
        {vehicleCash.length === 0 ? (
          <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noVehiclesYetHint')}</p>
        ) : (
          <>
            <div className="flex flex-col divide-y divide-[#f1f5f9]">
              {vehicleCash.map((v) => (
                <div key={v.vehicle_id} className="px-3.5 py-3">
                  <div className="flex items-center justify-between gap-2">
                    <div className="min-w-0">
                      <p className="font-sans text-[13.5px] font-bold text-[#1e293b] ltr-num truncate">{v.vehicle_number || v.vehicle_type || v.owner_name}</p>
                      <p className="font-sans text-[10.5px] text-[#94a3b8]">{v.vehicle_type} · {v.owner_name}</p>
                    </div>
                    {v.cash_in_hand_pkr > 0 && <span className="shrink-0 px-2 py-0.5 rounded-full bg-[#FFFBEB] text-[#b45309] font-sans text-[10px] font-bold">{t('mv.pendingDepositBadge')}</span>}
                  </div>
                  <div className="grid grid-cols-3 gap-2 mt-2">
                    <div>
                      <p className="font-sans text-[10px] text-[#94a3b8] uppercase tracking-[0.04em]">{t('mv.receivedColumnLabel')}</p>
                      <p className="font-sans text-[14px] font-bold text-[#1e293b] ltr-num mt-0.5">₨{fmt(v.total_collected_pkr)}</p>
                    </div>
                    <div>
                      <p className="font-sans text-[10px] text-[#94a3b8] uppercase tracking-[0.04em]">{t('mv.depositedColumnLabel')}</p>
                      <p className="font-sans text-[14px] font-bold text-[#1e293b] ltr-num mt-0.5">₨{fmt(v.total_remitted_pkr)}</p>
                    </div>
                    <div>
                      <p className="font-sans text-[10px] text-[#94a3b8] uppercase tracking-[0.04em]">{t('mv.balanceColumnLabel')}</p>
                      <p className="font-sans text-[14px] font-extrabold ltr-num mt-0.5" style={{ color: v.cash_in_hand_pkr < 0 ? '#b91c1c' : '#166534' }}>{formatPkr(v.cash_in_hand_pkr)}</p>
                    </div>
                  </div>
                  <div className="flex justify-end mt-2 pt-2 border-t border-dashed border-[#f1f5f9]">
                    <button onClick={() => { setRemitVehicleId(v.vehicle_id); setRemitVehicleAmount('') }} className="shrink-0 px-2.5 py-1 rounded-lg border border-[#e5e2d0] font-sans text-[11px] font-bold text-[#166534] cursor-pointer">{t('mv.recordRemittanceBtn')}</button>
                  </div>
                </div>
              ))}
            </div>
          </>
        )}
      </FleetPanel>
      )}

      {remitVehicleId && (
        <FleetPanel>
          <FleetPanelHead icon={<Wallet size={14} />} title={t('mv.recordRemittanceBtn')} description={vehicleCash.find((v) => v.vehicle_id === remitVehicleId)?.vehicle_number ?? undefined} />
          <FleetPanelBody>
          <div className="flex gap-2 items-end">
            <div className="flex-1">
              <label className="block font-sans text-[11px] font-bold text-[#64748b] mb-1">{t('mv.expenseAmountPlaceholder')}</label>
              <input type="number" value={remitVehicleAmount} onChange={(e) => setRemitVehicleAmount(e.target.value)} placeholder=""
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </div>
            <button onClick={recordVehicleRemittance} disabled={remittingVehicle} className="shrink-0 px-4 py-2 rounded-lg bg-[#166534] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">
              {remittingVehicle ? t('action.loading') : t('action.save')}
            </button>
            <button onClick={() => setRemitVehicleId(null)} className="shrink-0 px-3 py-2 rounded-lg border border-[#e5e2d0] font-sans text-[12.5px] font-semibold cursor-pointer">{t('action.cancel')}</button>
          </div>
          </FleetPanelBody>
        </FleetPanel>
      )}

      <ActionConfirmSheet
        open={!!pendingHandoverConfirm}
        title={t('mv.confirmReceiveHandoverTitle')}
        fields={pendingHandoverConfirm ? [
          { label: t('mv.confirmFieldDriver'), value: pendingHandoverConfirm.driver_name ?? '—' },
          { label: t('mv.confirmFieldAmount'), value: `₨${fmt(pendingHandoverConfirm.amount_pkr)}` },
          { label: t('mv.confirmFieldRoute'), value: pendingHandoverConfirm.route_label },
        ] : []}
        resultText={t('mv.confirmReceiveHandoverResult')}
        confirmLabel={t('mv.confirmHandoverBtn')}
        confirmTone="success"
        busy={!!pendingHandoverConfirm && confirmingHandoverId === pendingHandoverConfirm.id}
        onCancel={() => setPendingHandoverConfirm(null)}
        onConfirm={() => {
          if (!pendingHandoverConfirm) return
          const h = pendingHandoverConfirm
          setPendingHandoverConfirm(null)
          confirmHandover(h.id)
        }}
      />

      {flaggingAdvance && (
        <MobilityBottomSheet title={t('mv.confirmFlagAdvanceTitle')} onClose={() => setFlaggingAdvance(null)}>
          <p className="font-sans text-[12px] text-[#64748b] mb-2">{t('mv.flagAdvanceNotePrompt')}</p>
          <textarea value={flagNoteInput} onChange={(e) => setFlagNoteInput(e.target.value)} rows={3}
            className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] mb-3" />
          <button
            onClick={() => { setPendingAdvanceReview({ advance: flaggingAdvance, approve: false, note: flagNoteInput.trim() || null }); setFlaggingAdvance(null) }}
            className="w-full py-2.5 rounded-lg bg-[#166534] text-white font-sans text-[13px] font-bold cursor-pointer">
            {t('action.next')}
          </button>
        </MobilityBottomSheet>
      )}

      <ActionConfirmSheet
        open={!!pendingAdvanceReview}
        title={pendingAdvanceReview?.approve ? t('mv.confirmApproveAdvanceTitle') : t('mv.confirmFlagAdvanceTitle')}
        fields={pendingAdvanceReview ? [
          { label: t('mv.confirmFieldDriver'), value: pendingAdvanceReview.advance.closed_by_name ?? '—' },
          { label: t('mv.confirmFieldAmount'), value: `₨${fmt(pendingAdvanceReview.advance.amount_pkr)}` },
          { label: t('mv.confirmFieldRoute'), value: pendingAdvanceReview.advance.route_label },
          ...(pendingAdvanceReview.note ? [{ label: t('mv.flagAdvanceBtn'), value: pendingAdvanceReview.note }] : []),
        ] : []}
        resultText={pendingAdvanceReview?.approve ? t('mv.confirmApproveAdvanceResult') : t('mv.confirmFlagAdvanceResult')}
        confirmLabel={pendingAdvanceReview?.approve ? t('mv.approveAdvanceBtn') : t('mv.flagAdvanceBtn')}
        confirmTone={pendingAdvanceReview?.approve ? 'success' : 'danger'}
        busy={!!pendingAdvanceReview && reviewingAdvanceId === pendingAdvanceReview.advance.id}
        onCancel={() => setPendingAdvanceReview(null)}
        onConfirm={() => {
          if (!pendingAdvanceReview) return
          const { advance, approve, note } = pendingAdvanceReview
          setPendingAdvanceReview(null)
          reviewAdvance(advance.id, approve, note)
        }}
      />

      <ActionConfirmSheet
        open={!!pendingRemittanceConfirm}
        title={t('mv.confirmReceiveRemittanceTitle')}
        fields={pendingRemittanceConfirm ? [
          { label: t('mv.confirmFieldFrom'), value: pendingRemittanceConfirm.recorded_by_name ?? '—' },
          { label: t('mv.confirmFieldAmount'), value: `₨${fmt(pendingRemittanceConfirm.amount_pkr)}` },
          { label: t('mv.confirmFieldCounter'), value: pendingRemittanceConfirm.counter_label },
        ] : []}
        resultText={t('mv.confirmReceiveRemittanceResult')}
        confirmLabel={t('mv.confirmRemittanceBtn')}
        confirmTone="success"
        busy={!!pendingRemittanceConfirm && confirmingRemittanceId === pendingRemittanceConfirm.id}
        onCancel={() => setPendingRemittanceConfirm(null)}
        onConfirm={() => {
          if (!pendingRemittanceConfirm) return
          const r = pendingRemittanceConfirm
          setPendingRemittanceConfirm(null)
          confirmRemittance(r.id)
        }}
      />
    </div>
  )
}
