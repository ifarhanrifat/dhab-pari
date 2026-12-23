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

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { ChevronLeft, ShieldCheck, Image as ImageIcon } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'

interface Claim {
  kind: 'ride_booking' | 'monthly_subscription'
  id: string; passenger_name: string; passenger_mobile: string | null
  payment_method: string | null; amount_pkr: number | null; proof_url: string | null
  payment_hold_expires_at: string | null; origin: string; destination: string; travel_date: string | null; seats: number
}

function fmt(n: number | null) { return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 }) }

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
  const [actingId, setActingId] = useState<string | null>(null)

  const load = async () => {
    const { data: mine } = await supabase.rpc('my_managed_fleet')
    const f = mine as { fleet_id: string; is_owner: boolean; can_edit_cash: boolean } | null
    setFleetId(f?.fleet_id ?? null)
    setCanReview(!!f?.is_owner || !!f?.can_edit_cash)
    if (f?.fleet_id && (f.is_owner || f.can_edit_cash)) {
      const { data, error } = await supabase.rpc('fleet_pending_payment_claims', { p_fleet_id: f.fleet_id })
      if (error) { toast.error(friendlyError(error, undefined, isUrdu)); setLoading(false); return }
      setClaims((data ?? []) as Claim[])
    }
    setLoading(false)
  }

  useEffect(() => {
    if (!user) return
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  const act = async (claim: Claim, approve: boolean) => {
    setActingId(claim.id)
    const fn = claim.kind === 'ride_booking'
      ? (approve ? 'accept_ride_booking_seat' : 'decline_ride_booking_seat')
      : (approve ? 'confirm_monthly_subscription' : 'reject_monthly_subscription')
    const params = claim.kind === 'ride_booking' ? { p_booking_id: claim.id } : { p_subscription_id: claim.id }
    const { error } = await supabase.rpc(fn, params)
    setActingId(null)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(approve ? t('pa.approvedToast') : t('pa.rejectedToast'))
    load()
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>

  if (!fleetId) return <p className="text-center py-12 font-sans text-[13px] text-[#64748b]">{t('mv.notFleetOwnerHint')}</p>

  if (!canReview) {
    return (
      <div className="flex flex-col gap-3">
        <div className="flex items-center gap-2">
          <Link href="/portal/fleet" className="p-1 -ms-1 text-[#64748b]"><ChevronLeft size={18} className={isUrdu ? 'rotate-180' : ''} /></Link>
          <h1 className="font-bold text-[18px] text-dp-primary flex items-center gap-2"><ShieldCheck size={17} /> {t('pa.pageHeading')}</h1>
        </div>
        <p className="font-sans text-[13px] text-[#64748b] text-center py-8">{t('pa.ownerAccountantOnlyHint')}</p>
      </div>
    )
  }

  return (
    <div className="flex flex-col gap-3">
      <div className="flex items-center gap-2">
        <Link href="/portal/fleet" className="p-1 -ms-1 text-[#64748b]"><ChevronLeft size={18} className={isUrdu ? 'rotate-180' : ''} /></Link>
        <h1 className="font-bold text-[18px] text-dp-primary flex items-center gap-2"><ShieldCheck size={17} /> {t('pa.pageHeading')}</h1>
      </div>
      <p className="font-sans text-[11.5px] text-[#64748b]">{t('pa.pageHint')}</p>

      {claims.length === 0 ? (
        <p className="font-sans text-[12px] text-[#94a3b8] text-center py-10">{t('pa.noClaimsHint')}</p>
      ) : (
        <div className="flex flex-col gap-2">
          {claims.map((c) => {
            const countdown = holdCountdown(c.payment_hold_expires_at)
            return (
              <div key={c.id} className="bg-white border border-[#e5e2d0] rounded-2xl p-3.5 flex flex-col gap-2">
                <div className="flex items-center justify-between gap-2">
                  <span className="font-sans text-[13px] font-semibold text-[#1e293b] truncate">{c.passenger_name}</span>
                  {countdown && (
                    <span className="shrink-0 rounded-full px-2.5 py-1 font-sans text-[10.5px] font-bold ltr-num" style={{ background: countdown === 'expiring' ? '#fef2f2' : '#fbf2de', color: countdown === 'expiring' ? '#b91c1c' : '#b8862f' }}>
                      {t('pa.holdExpiresInLabel').replace('{t}', countdown)}
                    </span>
                  )}
                </div>
                <p className="font-sans text-[12px] text-[#64748b] ltr-num">
                  {c.origin} → {c.destination}{c.travel_date ? ` · ${c.travel_date}` : ''} · {t('rw.seats').replace('{n}', String(c.seats))}
                </p>
                <div className="flex items-center justify-between">
                  <span className="font-sans text-[13px] font-bold text-dp-secondary ltr-num">₨{fmt(c.amount_pkr)}</span>
                  <span className="font-sans text-[11px] font-semibold text-[#64748b]">{t(`pp.method.${c.payment_method}`) || c.payment_method}</span>
                </div>
                {c.proof_url && (
                  <a href={c.proof_url} target="_blank" rel="noreferrer" className="flex items-center gap-1.5 font-sans text-[11.5px] font-semibold text-dp-primary underline">
                    <ImageIcon size={13} /> {t('pa.viewProofLink')}
                  </a>
                )}
                <div className="grid grid-cols-2 gap-2 mt-1">
                  <button onClick={() => act(c, false)} disabled={actingId === c.id} className="py-2 rounded-full font-sans text-[12.5px] font-semibold cursor-pointer disabled:opacity-50" style={{ background: '#fef2f2', color: '#b91c1c' }}>
                    {t('pa.rejectBtn')}
                  </button>
                  <button onClick={() => act(c, true)} disabled={actingId === c.id} className="py-2 rounded-full font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50" style={{ background: '#166534', color: '#fff' }}>
                    {actingId === c.id ? t('action.loading') : t('pa.approveBtn')}
                  </button>
                </div>
              </div>
            )
          })}
        </div>
      )}
    </div>
  )
}
