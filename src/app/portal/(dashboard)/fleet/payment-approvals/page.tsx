'use client'

// Fix-list, 2026-12-23, item 6: "the driver never verifies payments."
// A bank/Easypaisa transfer claim (announced_proof_url) used to be
// approvable by any vehicle manager, including the driver, with no
// actual review of the proof screenshot. This screen is the new,
// narrower home for that approval — owner or accountant only
// (enforced server-side in fleet_pending_payment_claims and the
// accept/reject RPCs below, not just by this page existing), with a
// countdown to the 2-hour (capped at 3-hours-before-departure) hold
// that releases the seat automatically if nobody acts in time.
//
// Job 8, 2026-12-24: re-skinned onto the shared Transport design
// system (src/components/transport/*, already reviewed and proven on
// /admin/transport-preview and the fleet departures board) — KPI row,
// a needs-attention panel for claims nearest expiry and unconfirmed
// driver handovers, and the claims list as a real ResponsiveTable
// instead of ad-hoc cards. today's-collections and pending-handovers
// come from fleet_collection_channels/fleet_pending_driver_handovers,
// both already used by the Cash tab — no new RPC needed. There's no
// existing "payment history with resolved status" ledger RPC, so the
// recent-payments table below is exactly what fleet_pending_payment_
// claims already returns (every currently-pending claim); a true
// approved/rejected history is a follow-up RPC, not something this
// pass invents.

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { ChevronLeft, ShieldCheck, Clock, Wallet, HandCoins, Bell, X } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { formatUrduTime12 } from '@/lib/urduFormat'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { KpiCard, KpiCardSkeleton } from '@/components/transport/KpiCard'
import { NeedsAttentionPanel, type NeedsAttentionItem } from '@/components/transport/NeedsAttentionPanel'
import { ResponsiveTable, ResponsiveTableSkeleton, type ResponsiveTableColumn } from '@/components/transport/ResponsiveTable'
import { ActionConfirmSheet } from '@/components/transport/ActionConfirmSheet'
import { MobilityBottomSheet } from '@/components/mobility/MobilityBottomSheet'
import { RouteLabel } from '@/components/transport/RouteLabel'
import { FleetNoAccess } from '@/components/portal/FleetPanel'

interface Claim {
  kind: 'ride_booking' | 'monthly_subscription'
  id: string; passenger_name: string; passenger_mobile: string | null
  payment_method: string | null; amount_pkr: number | null; proof_url: string | null
  payment_hold_expires_at: string | null; origin: string; destination: string; travel_date: string | null; seats: number
}
interface PendingHandover { id: string; amount_pkr: number; travel_date: string; direction: string; note: string | null; route_label: string; vehicle_number: string | null; driver_name: string | null; counter_label: string | null }
interface PendingRemittance { id: string; amount_pkr: number; note: string | null; created_at: string; counter_label: string; recorded_by_name: string | null }
// 3.4, Dec 24 review: "approved/declined, amount, method, decider,
// time" -- fleet_payment_claims_history returns exactly this, reading
// off the same fleet_audit_log entries accept/decline_ride_booking_seat
// and confirm/reject_monthly_subscription now write.
interface ClaimHistoryItem {
  id: string; decider_name: string | null; action: 'payment_claim_approved' | 'payment_claim_rejected'
  details: { amount_pkr: number; method: string; route_label: string; reason?: string | null; passenger_name?: string | null; ticket_no?: string | null; seats?: number | null; travel_date?: string | null }
  created_at: string
}

// B18, Dec 29 fix order: ~40 identical history rows with no way to
// tell one claim from another needed real columns, not just a wider
// date format -- date stays English per the house rule, only the
// time-of-day portion gets the Urdu day-period treatment.
function fmtHistoryTime(iso: string, isUrdu: boolean) {
  const d = new Date(iso)
  const datePart = d.toLocaleDateString(undefined, { day: '2-digit', month: 'short' })
  const time24 = d.toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit', hour12: false })
  return `${datePart}, ${isUrdu ? formatUrduTime12(time24) : d.toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' })}`
}

function fmt(n: number | null) { return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 }) }

const HISTORY_PAGE_SIZE = 20

function holdCountdown(expiresAt: string | null) {
  if (!expiresAt) return null
  const ms = new Date(expiresAt).getTime() - Date.now()
  if (ms <= 0) return 'expiring'
  const mins = Math.round(ms / 60000)
  if (mins < 60) return `${mins}m`
  return `${Math.floor(mins / 60)}h ${mins % 60}m`
}

export default function FleetPaymentApprovalsPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [fleetId, setFleetId] = useState<string | null>(null)
  const [canReview, setCanReview] = useState(false)
  const [claims, setClaims] = useState<Claim[]>([])
  const [todaysCollections, setTodaysCollections] = useState(0)
  const [pendingHandovers, setPendingHandovers] = useState<PendingHandover[]>([])
  const [pendingRemittances, setPendingRemittances] = useState<PendingRemittance[]>([])
  const [claimsHistory, setClaimsHistory] = useState<ClaimHistoryItem[]>([])
  const [historyHasMore, setHistoryHasMore] = useState(false)
  const [historyLoadingMore, setHistoryLoadingMore] = useState(false)
  // Quick-filter tabs are one exclusive selection, not ANDed (house rule).
  const [historyFilter, setHistoryFilter] = useState<'all' | 'payment_claim_approved' | 'payment_claim_rejected'>('all')
  const [actingId, setActingId] = useState<string | null>(null)
  // H3, overnight order Dec 28: Approve/Reject used to fire straight off
  // the click — this holds the pending choice until the confirm sheet's
  // own button is pressed.
  const [pendingAction, setPendingAction] = useState<{ claim: Claim; approve: boolean } | null>(null)
  // Design order Stage 10, item 6 ("no confirm()"): the proof link used
  // to be a bare <a target="_blank"> -- functional, but AC-2 explicitly
  // asks for a tap-to-enlarge thumbnail, not a new-tab navigation away
  // from the approval screen.
  const [enlargedProofUrl, setEnlargedProofUrl] = useState<string | null>(null)
  // Same Stage 10 rule: the zero-amount override used to fall back to a
  // bare window.prompt() for the required reason. Real sheet instead,
  // same shape the Late Start reason sheet (drive/page.tsx) already uses.
  const [zeroAmountReasonFor, setZeroAmountReasonFor] = useState<Claim | null>(null)
  const [zeroAmountReasonInput, setZeroAmountReasonInput] = useState('')

  const load = async () => {
    const { data: mine } = await supabase.rpc('my_managed_fleet')
    const f = mine as { fleet_id: string; is_owner: boolean; role: string | null; can_edit_cash: boolean } | null
    // Item 11, 2026-12-24: this used to gate on can_edit_cash, which is
    // true for ANY role granted the 'cash' module permission (e.g.
    // terminal staff handing over their own counter, per Phase 1/S3) --
    // not the same thing as "owner or accountant," which is what
    // fleet_pending_payment_claims actually enforces server-side
    // (fleet_viewer_is_owner_or_accountant). A cash-permitted terminal
    // staffer used to pass this check, hit the RPC, get it rejected, and
    // see zero KPIs plus an error toast instead of the real no-access
    // hint below. Matched to the server-side predicate now.
    const isReviewer = !!f?.is_owner || f?.role === 'accountant'
    setFleetId(f?.fleet_id ?? null)
    setCanReview(isReviewer)
    if (f?.fleet_id && isReviewer) {
      const [{ data: claimsData, error }, { data: chData }, { data: handoverData }, { data: historyData }, { data: remittanceData }] = await Promise.all([
        supabase.rpc('fleet_pending_payment_claims', { p_fleet_id: f.fleet_id }),
        supabase.rpc('fleet_collection_channels', { p_fleet_id: f.fleet_id }),
        supabase.rpc('fleet_pending_driver_handovers', { p_fleet_id: f.fleet_id }),
        supabase.rpc('fleet_payment_claims_history', { p_fleet_id: f.fleet_id, p_limit: HISTORY_PAGE_SIZE + 1, p_offset: 0 }),
        // Item 17, 2026-12-27: this page's "needs your attention" queue
        // skipped pending counter remittances (bank/JazzCash/EasyPaisa
        // deposits awaiting the owner/accountant's confirmation) entirely
        // -- they only showed up on the Cash tab, so the two pages
        // disagreed on how much is actually still pending. Same RPC the
        // Cash tab already uses, just also surfaced here.
        supabase.rpc('fleet_pending_counter_remittances', { p_fleet_id: f.fleet_id }),
      ])
      if (error) { toast.error(friendlyError(error, undefined, isUrdu)); setLoading(false); return }
      setClaims((claimsData ?? []) as Claim[])
      setTodaysCollections((chData as { total_pkr: number } | null)?.total_pkr ?? 0)
      setPendingHandovers((handoverData ?? []) as PendingHandover[])
      const historyPage = (historyData ?? []) as ClaimHistoryItem[]
      setHistoryHasMore(historyPage.length > HISTORY_PAGE_SIZE)
      setClaimsHistory(historyPage.slice(0, HISTORY_PAGE_SIZE))
      setPendingRemittances((remittanceData ?? []) as PendingRemittance[])
    }
    setLoading(false)
  }

  useEffect(() => {
    if (!user) return
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  const loadMoreHistory = async () => {
    if (!fleetId) return
    setHistoryLoadingMore(true)
    const { data, error } = await supabase.rpc('fleet_payment_claims_history', {
      p_fleet_id: fleetId, p_limit: HISTORY_PAGE_SIZE + 1, p_offset: claimsHistory.length,
    })
    setHistoryLoadingMore(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    const nextPage = (data ?? []) as ClaimHistoryItem[]
    setHistoryHasMore(nextPage.length > HISTORY_PAGE_SIZE)
    setClaimsHistory((prev) => [...prev, ...nextPage.slice(0, HISTORY_PAGE_SIZE)])
  }

  const act = async (claim: Claim, approve: boolean) => {
    setActingId(claim.id)
    const fn = claim.kind === 'ride_booking'
      ? (approve ? 'accept_ride_booking_seat' : 'decline_ride_booking_seat')
      : (approve ? 'confirm_monthly_subscription' : 'reject_monthly_subscription')
    const params = claim.kind === 'ride_booking' ? { p_booking_id: claim.id } : { p_subscription_id: claim.id }
    const { error } = await supabase.rpc(fn, params)
    // G3, Dec 27 fix order: accept_ride_booking_seat refuses a bare
    // approve on a ₨0 claim and asks for a reason. Design order Stage
    // 10, item 6 ("no confirm()"): opens the real reason sheet below
    // instead of a window.prompt.
    if (error && fn === 'accept_ride_booking_seat' && /enter a reason before approving/i.test(error.message)) {
      setActingId(null)
      setZeroAmountReasonInput('')
      setZeroAmountReasonFor(claim)
      return
    }
    setActingId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(approve ? t('pa.approvedToast') : t('pa.rejectedToast'))
    load()
  }

  const submitZeroAmountReason = async () => {
    if (!zeroAmountReasonFor || !zeroAmountReasonInput.trim()) return
    setActingId(zeroAmountReasonFor.id)
    const { error } = await supabase.rpc('accept_ride_booking_seat', { p_booking_id: zeroAmountReasonFor.id, p_reason: zeroAmountReasonInput.trim() })
    setActingId(null)
    setZeroAmountReasonFor(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('pa.approvedToast'))
    load()
  }

  if (userLoading) return <div className="text-center py-12"><LoadingDots /></div>

  if (!userLoading && !loading && !fleetId) return <p className="text-center py-12 font-sans text-[13px] text-[#64748b]">{t('mv.notFleetOwnerHint')}</p>

  const header = (
    <div className="flex items-center justify-between gap-2">
      <div className="flex items-center gap-2">
        <Link href="/portal/fleet" className="p-1 -ms-1 text-[#64748b]"><ChevronLeft size={18} className={isUrdu ? 'rotate-180' : ''} /></Link>
        <h1 className="font-bold text-[18px] text-dp-primary flex items-center gap-2"><ShieldCheck size={17} /> {t('pa.pageHeading')}</h1>
      </div>
      {/* Item 14, 2026-12-24: same pattern departures/page.tsx already
          uses — once this page carries its own bell, the shared
          MobilityHeader above it can drop out at lg+ instead of
          showing an otherwise-empty green bar. */}
      <Link href="/portal/marketplace/notifications" aria-label={t('g.notifications')} className="hidden lg:flex shrink-0 w-9 h-9 rounded-full bg-[#166534] text-white items-center justify-center">
        <Bell size={15} />
      </Link>
    </div>
  )

  if (!loading && !canReview) {
    return (
      <div className="tr-shell flex flex-col gap-3">
        {header}
        <FleetNoAccess heading={t('mv.noAccessHeading')} reason={t('pa.ownerAccountantOnlyHint')} backLabel={t('mv.backToBoardBtn')} />
      </div>
    )
  }

  // Needs-attention: claims under hold, soonest-expiring first, then
  // unconfirmed driver handovers — same triage shape as the admin
  // Transport overview's own panel, scoped to this fleet.
  const sortedClaims = [...claims].sort((a, b) => {
    const ea = a.payment_hold_expires_at ? new Date(a.payment_hold_expires_at).getTime() : Infinity
    const eb = b.payment_hold_expires_at ? new Date(b.payment_hold_expires_at).getTime() : Infinity
    return ea - eb
  })
  const needsAttention: NeedsAttentionItem[] = [
    ...sortedClaims.filter((c) => c.payment_hold_expires_at).map((c) => {
      const countdown = holdCountdown(c.payment_hold_expires_at)
      return {
        id: `claim-${c.id}`,
        icon: Clock,
        text: t('pa.naClaimText').replace('{name}', c.passenger_name).replace('{amount}', fmt(c.amount_pkr)).replace('{t}', countdown ?? '—'),
        href: '#recent-payments',
        tone: (countdown === 'expiring' ? 'error' : 'warning') as 'error' | 'warning',
      }
    }),
    ...pendingHandovers.map((h) => ({
      id: `handover-${h.id}`,
      icon: HandCoins,
      text: t('pa.naHandoverText').replace('{amount}', fmt(h.amount_pkr)).replace('{driver}', h.driver_name ?? h.vehicle_number ?? '—'),
      href: '/portal/fleet/cash',
      tone: 'warning' as const,
    })),
    ...pendingRemittances.map((r) => ({
      id: `remittance-${r.id}`,
      icon: HandCoins,
      text: t('pa.naRemittanceText').replace('{amount}', fmt(r.amount_pkr)).replace('{counter}', r.counter_label),
      href: '/portal/fleet/cash',
      tone: 'warning' as const,
    })),
  ]

  const columns: ResponsiveTableColumn<Claim>[] = [
    {
      key: 'passenger',
      label: t('pa.passengerColumnLabel'),
      isTitle: true,
      render: (c) => (
        <div className="min-w-0">
          <span className="truncate">{c.passenger_name}</span>
          <div className="tr-text-label mt-0.5 truncate" style={{ color: 'var(--color-tr-text-muted)' }}>
            <RouteLabel from={c.origin} to={c.destination} />{c.travel_date ? ` · ${c.travel_date}` : ''}
          </div>
        </div>
      ),
    },
    { key: 'amount', label: t('pa.amountColumnLabel'), render: (c) => <span className="ltr-num font-bold text-dp-secondary">₨{fmt(c.amount_pkr)}</span> },
    { key: 'method', label: t('pa.methodColumnLabel'), render: (c) => <span>{t(`pp.method.${c.payment_method}`) || c.payment_method}</span> },
    {
      key: 'status',
      label: t('pa.statusColumnLabel'),
      render: (c) => {
        const countdown = holdCountdown(c.payment_hold_expires_at)
        const expiring = countdown === 'expiring'
        return (
          <span className={expiring ? 'status-pill status-pill-error' : 'status-pill status-pill-warning'}>
            {expiring ? t('pa.statusExpiringLabel') : t('pa.statusPendingLabel')}
          </span>
        )
      },
    },
    {
      key: 'action',
      label: t('pa.actionColumnLabel'),
      render: (c) => (
        <div className="flex items-center gap-1.5">
          {c.proof_url && (
            <button type="button" onClick={() => setEnlargedProofUrl(c.proof_url)} aria-label={t('pa.viewProofLink')} className="shrink-0 w-9 h-9 rounded-lg border overflow-hidden cursor-pointer" style={{ borderColor: 'var(--color-tr-border)' }}>
              <img src={c.proof_url} alt="" className="w-full h-full object-cover" />
            </button>
          )}
          <button onClick={() => setPendingAction({ claim: c, approve: false })} disabled={actingId === c.id} className="px-2.5 min-h-[36px] rounded-lg font-sans text-[12px] font-semibold cursor-pointer disabled:opacity-50" style={{ background: '#fef2f2', color: '#b91c1c' }}>
            {t('pa.rejectBtn')}
          </button>
          <button onClick={() => setPendingAction({ claim: c, approve: true })} disabled={actingId === c.id} className="px-2.5 min-h-[36px] rounded-lg font-sans text-[12px] font-bold cursor-pointer disabled:opacity-50" style={{ background: '#166534', color: '#fff' }}>
            {actingId === c.id ? t('action.loading') : t('pa.approveBtn')}
          </button>
        </div>
      ),
    },
  ]

  const filteredHistory = historyFilter === 'all' ? claimsHistory : claimsHistory.filter((h) => h.action === historyFilter)

  const historyColumns: ResponsiveTableColumn<ClaimHistoryItem>[] = [
    {
      key: 'decision',
      label: t('pa.decisionColumnLabel'),
      isTitle: true,
      render: (h) => (
        <div className="min-w-0">
          <span className={h.action === 'payment_claim_approved' ? 'status-pill status-pill-success' : 'status-pill status-pill-error'}>
            {h.action === 'payment_claim_approved' ? t('pa.statusApprovedLabel') : t('pa.statusDeclinedLabel')}
          </span>
          <div className="tr-text-label mt-0.5 truncate" style={{ color: 'var(--color-tr-text-muted)' }}>{h.details.route_label}</div>
        </div>
      ),
    },
    {
      key: 'passenger',
      label: t('pa.passengerColumnLabel'),
      render: (h) => (
        <div className="min-w-0">
          <span className="truncate block">{h.details.passenger_name ?? '—'}</span>
          {h.details.ticket_no && <span className="ltr-num tr-text-label block" style={{ color: 'var(--color-tr-text-muted)' }}>#{h.details.ticket_no}</span>}
        </div>
      ),
    },
    { key: 'amount', label: t('pa.amountColumnLabel'), render: (h) => <span className="ltr-num font-bold text-dp-secondary">₨{fmt(h.details.amount_pkr)}</span> },
    { key: 'method', label: t('pa.methodColumnLabel'), render: (h) => <span>{t(`pp.method.${h.details.method}`) || h.details.method}</span> },
    {
      key: 'seatsAndTravel',
      label: t('pa.seatsTravelColumnLabel'),
      render: (h) => (
        <span className="ltr-num tr-text-label" style={{ color: 'var(--color-tr-text-muted)' }}>
          {h.details.seats ? `${h.details.seats} × ` : ''}{h.details.travel_date ? new Date(h.details.travel_date).toLocaleDateString(undefined, { day: '2-digit', month: 'short' }) : '—'}
        </span>
      ),
    },
    { key: 'decider', label: t('pa.deciderColumnLabel'), render: (h) => <span className="truncate">{h.decider_name ?? '—'}</span> },
    { key: 'time', label: t('pa.timeColumnLabel'), render: (h) => <span className="ltr-num tr-text-label" style={{ color: 'var(--color-tr-text-muted)' }}>{fmtHistoryTime(h.created_at, isUrdu)}</span> },
  ]

  return (
    <div className="tr-shell flex flex-col gap-4">
      {header}
      <p className="font-sans tr-text-label" style={{ color: 'var(--color-tr-text-muted)' }}>{t('pa.pageHint')}</p>

      {loading ? (
        <>
          <div className="grid grid-cols-2 md:grid-cols-3 gap-3">
            <KpiCardSkeleton /><KpiCardSkeleton /><KpiCardSkeleton />
          </div>
          <ResponsiveTableSkeleton rows={3} />
        </>
      ) : (
        <>
          <section className="grid grid-cols-2 md:grid-cols-3 gap-3">
            <KpiCard label={t('pa.kpiWaitingLabel')} value={String(claims.length)} icon={ShieldCheck} tone={claims.length > 0 ? 'warning' : 'default'} />
            <KpiCard label={t('pa.kpiCollectionsLabel')} value={`₨${fmt(todaysCollections)}`} icon={Wallet} tone="accent" />
            <KpiCard label={t('pa.kpiHandoversLabel')} value={String(pendingHandovers.length)} icon={HandCoins} tone={pendingHandovers.length > 0 ? 'warning' : 'default'} />
            <KpiCard label={t('pa.kpiRemittancesLabel')} value={String(pendingRemittances.length)} icon={HandCoins} tone={pendingRemittances.length > 0 ? 'warning' : 'default'} />
          </section>

          {needsAttention.length > 0 && (
            <section className="space-y-2">
              <h2 className="font-sans tr-text-label font-bold" style={{ color: 'var(--color-tr-text)' }}>{t('pa.needsAttentionHeading')}</h2>
              <NeedsAttentionPanel items={needsAttention} />
            </section>
          )}

          <section id="recent-payments" className="space-y-2">
            <h2 className="font-sans tr-text-label font-bold" style={{ color: 'var(--color-tr-text)' }}>{t('pa.recentPaymentsHeading')}</h2>
            <ResponsiveTable columns={columns} rows={sortedClaims} rowKey={(c) => c.id} emptyMessage={t('pa.noClaimsHint')} />
          </section>

          {/* 3.4, Dec 24 review: a decided claim used to leave no trace
              anywhere -- who decided, when, for how much. B18, Dec 29
              fix order: ~40 identical rows with no way to tell one
              claim from another also needed a status filter and real
              paging, not just a flat always-50 list. */}
          <section className="space-y-2">
            <div className="flex items-center justify-between gap-2 flex-wrap">
              <h2 className="font-sans tr-text-label font-bold" style={{ color: 'var(--color-tr-text)' }}>{t('pa.claimsHistoryHeading')}</h2>
              <div className="flex gap-1.5">
                {(['all', 'payment_claim_approved', 'payment_claim_rejected'] as const).map((f) => (
                  <button
                    key={f}
                    onClick={() => setHistoryFilter(f)}
                    className="px-2.5 py-1 rounded-lg font-sans text-[12px] font-semibold cursor-pointer border"
                    style={historyFilter === f
                      ? { background: 'var(--color-tr-accent)', color: '#fff', borderColor: 'var(--color-tr-accent)' }
                      : { background: 'transparent', color: 'var(--color-tr-text-muted)', borderColor: 'var(--color-tr-border)' }}
                  >
                    {f === 'all' ? t('pa.historyFilterAll') : f === 'payment_claim_approved' ? t('pa.statusApprovedLabel') : t('pa.statusDeclinedLabel')}
                  </button>
                ))}
              </div>
            </div>
            <ResponsiveTable
              columns={historyColumns}
              rows={filteredHistory}
              rowKey={(h) => h.id}
              emptyMessage={t('pa.noHistoryHint')}
            />
            {historyHasMore && (
              <button
                onClick={loadMoreHistory}
                disabled={historyLoadingMore}
                className="w-full py-2 rounded-lg font-sans text-[12px] font-semibold cursor-pointer border disabled:opacity-50"
                style={{ borderColor: 'var(--color-tr-border)', color: 'var(--color-tr-text-muted)' }}
              >
                {historyLoadingMore ? t('action.loading') : t('pa.loadMoreHistoryBtn')}
              </button>
            )}
          </section>
        </>
      )}

      <ActionConfirmSheet
        open={!!pendingAction}
        title={pendingAction?.approve ? t('pa.confirmApproveTitle') : t('pa.confirmRejectTitle')}
        fields={pendingAction ? [
          { label: t('pa.confirmFieldPassenger'), value: pendingAction.claim.passenger_name },
          { label: t('pa.confirmFieldAmount'), value: `₨${fmt(pendingAction.claim.amount_pkr)}` },
          { label: t('pa.confirmFieldRoute'), value: `${pendingAction.claim.origin} → ${pendingAction.claim.destination}` },
        ] : []}
        resultText={pendingAction?.approve ? t('pa.confirmApproveResult') : t('pa.confirmRejectResult')}
        confirmLabel={pendingAction?.approve ? t('pa.approveBtn') : t('pa.rejectBtn')}
        confirmTone={pendingAction?.approve ? 'success' : 'danger'}
        busy={!!pendingAction && actingId === pendingAction.claim.id}
        onCancel={() => setPendingAction(null)}
        onConfirm={() => {
          if (!pendingAction) return
          const { claim, approve } = pendingAction
          setPendingAction(null)
          act(claim, approve)
        }}
      />

      {enlargedProofUrl && (
        <div className="fixed inset-0 bg-black/80 z-[110] flex items-center justify-center p-4" onClick={() => setEnlargedProofUrl(null)}>
          <button type="button" onClick={() => setEnlargedProofUrl(null)} aria-label={t('action.close')} className="absolute top-4 end-4 w-9 h-9 rounded-full bg-white/15 text-white flex items-center justify-center cursor-pointer"><X size={18} /></button>
          <img src={enlargedProofUrl} alt="" className="max-w-full max-h-full rounded-lg object-contain" onClick={(e) => e.stopPropagation()} />
        </div>
      )}

      {zeroAmountReasonFor && (
        <MobilityBottomSheet title={t('pa.confirmApproveTitle')} onClose={() => setZeroAmountReasonFor(null)}>
          <div className="p-3.5 flex flex-col gap-3">
            <p className="font-sans text-[13px] text-[#64748b]">{t('pa.zeroAmountReasonPrompt')}</p>
            <textarea value={zeroAmountReasonInput} onChange={(e) => setZeroAmountReasonInput(e.target.value)} rows={3} className="px-3 py-2.5 rounded-xl font-sans text-[13px]" style={{ background: '#F9F9F6', border: '1px solid #e2ded0' }} autoFocus />
            <button type="button" onClick={submitZeroAmountReason} disabled={!zeroAmountReasonInput.trim() || actingId === zeroAmountReasonFor.id} className="py-2.5 rounded-xl font-sans text-[13px] font-bold text-white cursor-pointer disabled:opacity-50" style={{ background: '#166534' }}>
              {actingId === zeroAmountReasonFor.id ? t('action.loading') : t('pa.approveBtn')}
            </button>
          </div>
        </MobilityBottomSheet>
      )}
    </div>
  )
}
