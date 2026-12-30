'use client'

// Fix-list, 2026-12-22, section 9.5: "Payments & payouts screen on the
// Marketplace ledgers" — the Transport admin menu had Bookings
// (trip-history's own search tab, admin_search_bookings) but nothing
// framed around the money itself: how much came in today, through
// which channel, and which of it is still cash in a driver's pocket
// vs already reconciled. Reuses admin_search_bookings (1144) rather
// than a new RPC — same data trip-history's Bookings tab already
// shows, just summarized and framed as a payments ledger instead of a
// per-ticket operations list.
//
// This fleet owns its own fare collection (a rider pays the fleet
// directly, by whichever channel); the platform never holds that
// money, so there's no balance here to transfer out to an owner —
// "payouts" in the literal bank-transfer sense doesn't exist yet.
// Once the bank/Easypaisa-transfer approval queue (fix-list item 6)
// ships, bookings awaiting owner/accountant approval will surface on
// this same page as their own tab — that's the real "payout
// decision" this screen is for; until then this is the oversight/
// search half only.

import { useEffect, useState } from 'react'
import { Wallet, Search, Banknote, Landmark, Smartphone, CircleDollarSign, Percent, ClipboardList } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { useSystemAccess } from '@/hooks/useSystemAccess'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { formatPkr } from '@/lib/urduFormat'
import { RouteLabel } from '@/components/transport/RouteLabel'

interface BookingRow {
  id: string; source: 'app' | 'counter'; ticket_no: string | null; passenger_name: string; passenger_mobile: string | null
  status: string; travel_date: string; seats: number; total_amount_pkr: number; payment_method: string | null
  origin: string; destination: string; owner_name: string
}

// 3.8, Dec 24 review (AD9): "Admin payments says ₨0 and that no
// approval queue exists, commission shows 0." admin_marketplace_
// overview already computes unpaid commission correctly, platform-
// wide; this breaks it down per fleet instead. The approval queue
// below is the same fleet_pending_payment_claims/fleet_pending_
// driver_advances queues every fleet owner already has, unioned
// across all fleets for admin -- read-only, since acting on one stays
// the fleet owner's decision, not admin's.
interface FleetCommission { fleet_id: string; fleet_name: string; vehicle_count: number; commission_owed_pkr: number; wallet_balance_pkr: number }
interface ApprovalQueueItem {
  kind: 'payment_claim' | 'driver_advance'; id: string; fleet_name: string; passenger_name: string | null
  payment_method: string | null; amount_pkr: number; route_label: string; travel_date: string | null; waiting_since: string | null
}

const METHOD_ICON: Record<string, typeof Banknote> = {
  cash: Banknote, bank: Landmark, easypaisa: Smartphone, jazzcash: Smartphone, direct: CircleDollarSign,
}

function today() { return new Date().toISOString().slice(0, 10) }

export default function AdminPaymentsPayoutsPage() {
  const { t } = useLocale()
  const access = useSystemAccess()
  const supabase = createClient()

  const [date, setDate] = useState(today())
  const [query, setQuery] = useState('')
  const [bookings, setBookings] = useState<BookingRow[]>([])
  const [loading, setLoading] = useState(true)
  const [commissionByFleet, setCommissionByFleet] = useState<FleetCommission[]>([])
  const [approvalsQueue, setApprovalsQueue] = useState<ApprovalQueueItem[]>([])

  const load = async () => {
    setLoading(true)
    const [{ data, error }, { data: commissionData }, { data: queueData }] = await Promise.all([
      supabase.rpc('admin_search_bookings', { p_query: query.trim() || null, p_date: date || null, p_status: null }),
      supabase.rpc('admin_fleet_commission_summary'),
      supabase.rpc('admin_pending_approvals_queue'),
    ])
    setLoading(false)
    if (error) { toast.error(friendlyError(error)); return }
    setBookings((data ?? []) as BookingRow[])
    setCommissionByFleet((commissionData ?? []) as FleetCommission[])
    setApprovalsQueue((queueData ?? []) as ApprovalQueueItem[])
  }
  useEffect(() => { if (access.canDonorsProjects) load() }, [access.canDonorsProjects, date]) // eslint-disable-line react-hooks/exhaustive-deps

  if (access.loading) return <div className="text-center py-12 text-dp-on-surface-variant font-sans"><LoadingDots /></div>
  if (!access.canDonorsProjects) {
    return <div className="bg-white rounded-lg border border-dp-outline-variant p-8 text-center"><p className="font-sans text-[14px] text-dp-on-surface-variant">{t('fm.noAccessMessage')}</p></div>
  }

  // Cancelled/rejected/no-show rows never collected real money — only
  // a confirmed booking counts toward "what came in."
  const collected = bookings.filter((b) => b.status === 'confirmed')
  const totalPkr = collected.reduce((sum, b) => sum + Number(b.total_amount_pkr ?? 0), 0)
  const byMethod = collected.reduce((acc, b) => {
    const key = b.payment_method ?? 'cash'
    acc[key] = (acc[key] ?? 0) + Number(b.total_amount_pkr ?? 0)
    return acc
  }, {} as Record<string, number>)
  const methodEntries = Object.entries(byMethod).sort((a, b) => b[1] - a[1])

  return (
    <div className="shop-ink-theme">
      <div className="mb-6">
        <h1 className="font-heading text-[14px] font-bold text-dp-primary flex items-center gap-2"><Wallet size={15} /> {t('nav.paymentsPayouts')}</h1>
        <p className="font-sans text-[13.5px] text-dp-on-surface-variant mt-1">{t('pp.pageSubtitle')}</p>
      </div>

      <div className="flex flex-col sm:flex-row gap-2 mb-4">
        <label className="flex items-center gap-1.5 sm:max-w-[200px]">
          <span className="font-sans text-[11px] font-semibold text-dp-on-surface-variant whitespace-nowrap">{t('th.bookingDateLabel')}</span>
          <input type="date" value={date} onChange={(e) => setDate(e.target.value)} className="input-field ltr-num" />
        </label>
        <div className="relative flex-1">
          <Search size={14} className="absolute top-1/2 -translate-y-1/2 start-3 text-dp-on-surface-variant" />
          <input value={query} onChange={(e) => setQuery(e.target.value)} onKeyDown={(e) => e.key === 'Enter' && load()} placeholder={t('th.searchBookingsPlaceholder')} className="input-field ps-9" />
        </div>
        <button onClick={load} className="px-4 py-2 bg-dp-secondary text-white rounded-lg font-sans text-[12px] font-semibold cursor-pointer hover:bg-dp-primary whitespace-nowrap">{t('th.searchBtn')}</button>
      </div>

      {loading ? (
        <p className="font-sans text-[13.5px] text-dp-on-surface-variant"><LoadingDots /></p>
      ) : (
        <>
          <div className="grid grid-cols-2 sm:grid-cols-4 gap-2 mb-4">
            <div className="bg-[#F0FDF4] border border-[#bbf7d0] rounded-lg p-3 col-span-2 sm:col-span-1">
              <p className="font-sans text-[10px] font-bold uppercase tracking-[0.04em] text-[#166534]">{t('pp.totalCollectedLabel')}</p>
              <p className="font-sans text-[18px] font-extrabold text-[#166534] ltr-num mt-0.5">{formatPkr(totalPkr)}</p>
              <p className="font-sans text-[10.5px] text-[#166534]/70 mt-0.5"><bdi dir="ltr" className="ltr-num">{collected.length}</bdi> {t('pp.ticketsSuffix')}</p>
            </div>
            {methodEntries.map(([method, amount]) => {
              const Icon = METHOD_ICON[method] ?? CircleDollarSign
              return (
                <div key={method} className="bg-white border border-dp-outline-variant rounded-lg p-3">
                  <p className="font-sans text-[10px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant flex items-center gap-1"><Icon size={11} /> {t(`pp.method.${method}`, method)}</p>
                  <p className="font-sans text-[15px] font-bold text-dp-on-surface ltr-num mt-0.5">{formatPkr(amount)}</p>
                </div>
              )
            })}
          </div>

          {commissionByFleet.length > 0 && (
            <div className="mb-4">
              <p className="font-sans text-[12px] font-bold text-dp-on-surface mb-2 flex items-center gap-1.5"><Percent size={13} /> {t('pp.commissionByFleetHeading')}</p>
              <div className="bg-white border border-dp-outline-variant rounded-lg divide-y divide-dp-outline-variant">
                {commissionByFleet.map((f) => (
                  <div key={f.fleet_id} className="px-3.5 py-2.5 flex items-center justify-between gap-3">
                    <div className="min-w-0">
                      <p className="font-sans text-[13px] font-semibold text-dp-on-surface truncate">{f.fleet_name}</p>
                      <p className="font-sans text-[11px] text-dp-on-surface-variant"><bdi dir="ltr" className="ltr-num">{f.vehicle_count}</bdi> {t('pp.vehiclesSuffix')}</p>
                    </div>
                    <div className="shrink-0 text-end">
                      <p className={`font-sans text-[13.5px] font-bold ltr-num ${f.commission_owed_pkr > 0 ? 'text-[#b91c1c]' : 'text-dp-on-surface'}`}>{formatPkr(f.commission_owed_pkr)}</p>
                      <p className="font-sans text-[10px] text-dp-on-surface-variant">{f.commission_owed_pkr > 0 ? t('pp.commissionOwedLabel') : t('pp.commissionClearLabel')}</p>
                    </div>
                  </div>
                ))}
              </div>
            </div>
          )}

          <div className="mb-4">
            <p className="font-sans text-[12px] font-bold text-dp-on-surface mb-2 flex items-center gap-1.5"><ClipboardList size={13} /> {t('pp.approvalQueueHeading')}</p>
            {approvalsQueue.length === 0 ? (
              <p className="font-sans text-[11px] text-dp-on-surface-variant bg-[#F9F9F6] border border-dp-outline-variant rounded-lg px-3 py-2">{t('pp.approvalQueueEmptyHint')}</p>
            ) : (
              <div className="bg-white border border-dp-outline-variant rounded-lg divide-y divide-dp-outline-variant">
                {approvalsQueue.map((q) => (
                  <div key={`${q.kind}-${q.id}`} className="px-3.5 py-2.5 flex items-center justify-between gap-3">
                    <div className="min-w-0">
                      <p className="font-sans text-[13px] font-semibold text-dp-on-surface truncate">
                        {q.kind === 'driver_advance' ? t('pp.kindDriverAdvance') : t('pp.kindPaymentClaim')} · {q.fleet_name}
                      </p>
                      <p className="font-sans text-[11px] text-dp-on-surface-variant truncate">
                        {q.route_label}{q.passenger_name ? ` · ${q.passenger_name}` : ''}{q.payment_method ? ` · ${t(`pp.method.${q.payment_method}`, q.payment_method)}` : ''}
                      </p>
                    </div>
                    <p className="shrink-0 font-sans text-[13.5px] font-bold text-dp-on-surface ltr-num">{formatPkr(q.amount_pkr)}</p>
                  </div>
                ))}
              </div>
            )}
            <p className="font-sans text-[10.5px] text-dp-on-surface-variant mt-1.5">{t('pp.approvalQueueReadOnlyHint')}</p>
          </div>

          {bookings.length === 0 ? (
            <p className="font-sans text-[13.5px] text-dp-on-surface-variant">{t('th.noBookingsHint')}</p>
          ) : (
            <div className="space-y-2">
              {bookings.map((b) => (
                <div key={b.id} className="bg-white border border-dp-outline-variant rounded-lg p-3.5 flex items-center justify-between gap-3">
                  <div className="min-w-0">
                    <p className="font-sans text-[13.5px] font-semibold text-dp-on-surface truncate">
                      {b.passenger_name}{b.passenger_mobile ? <span className="font-normal text-dp-on-surface-variant ltr-num"> · {b.passenger_mobile}</span> : null}
                    </p>
                    <p className="font-sans text-[12px] text-dp-on-surface-variant truncate"><RouteLabel from={b.origin} to={b.destination} /> · {b.owner_name}</p>
                    <p className="font-sans text-[11px] text-dp-on-surface-variant">
                      {b.seats} {t('mk.seatsLabel')}{b.ticket_no ? <span className="ltr-num"> · #{b.ticket_no}</span> : null}
                    </p>
                  </div>
                  <div className="shrink-0 text-end">
                    <p className="font-sans text-[14px] font-bold text-dp-on-surface ltr-num">{formatPkr(b.total_amount_pkr)}</p>
                    <span className={`status-pill ${b.status === 'confirmed' ? 'status-pill-success' : b.status === 'cancelled' ? 'status-pill-error' : 'status-pill-neutral'}`}>
                      {b.payment_method ? `${t(`pp.method.${b.payment_method}`, b.payment_method)} · ` : ''}{b.status}
                    </span>
                  </div>
                </div>
              ))}
            </div>
          )}
        </>
      )}
    </div>
  )
}
