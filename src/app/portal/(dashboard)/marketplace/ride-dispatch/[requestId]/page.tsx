'use client'

// One screen, two roles — the rider who sent a category-wise ride
// request (746) watches it go from "waiting for a driver" to
// "accepted" here; a driver who got the broadcast notification lands
// here from that notification's own link and sees an Accept button.
// First to call accept_ride_dispatch() wins (race-safe FOR UPDATE
// server-side) — everyone else just sees "someone else already
// accepted" if they're a beat too late.

import { useEffect, useState } from 'react'
import { useParams, useRouter } from 'next/navigation'
import { ArrowLeft, Loader2, CheckCircle2, XCircle, MapPin, Navigation } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useRealtimeRefresh } from '@/hooks/useRealtimeRefresh'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { RouteLabel } from '@/components/transport/RouteLabel'
import { TrustPill, type Trust } from '@/components/shared/TrustBadge'
import { RideLifecycleSheet } from '@/components/portal/RideLifecycleSheet'
import { nextEscalationMinutesRemaining } from '@/lib/rideEscalation'

interface RequestDetail {
  id: string; status: string; pickup_label: string; dropoff_label: string
  pickup_lat: number; pickup_lng: number
  distance_km: number; fare_pkr: number; reference_village_fare_pkr: number | null; created_at: string
  category_name: string; category_name_ur: string | null; category_emoji: string
  is_mine_as_rider: boolean; trip_offer_id: string | null
  tier_used: string | null; matched_tenant_name: string | null
  rider_trust: Trust | null; rider_tenant_name: string
  scheduled_for: string | null; activated_at: string | null
  is_out_of_city: boolean; escalation_count: number
}

function fmt(n: number) { return Number(n).toLocaleString(undefined, { maximumFractionDigits: 0 }) }

export default function RideDispatchPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const router = useRouter()
  const params = useParams()
  const requestId = params.requestId as string
  const supabase = createClient()

  const [req, setReq] = useState<RequestDetail | null>(null)
  const [loading, setLoading] = useState(true)
  const [accepting, setAccepting] = useState(false)
  const [bookingId, setBookingId] = useState<string | null>(null)
  const [sheetOpen, setSheetOpen] = useState(false)
  const [now, setNow] = useState(() => Date.now())

  useEffect(() => {
    if (req?.status !== 'open' || !req.activated_at) return
    const iv = setInterval(() => setNow(Date.now()), 1000)
    return () => clearInterval(iv)
  }, [req?.status, req?.activated_at])

  const reload = async () => {
    const { data } = await supabase.rpc('ride_dispatch_request_detail', { p_request_id: requestId })
    setReq((data as RequestDetail) ?? null)
    setLoading(false)
  }

  useEffect(() => { if (user) reload() }, [user]) // eslint-disable-line react-hooks/exhaustive-deps
  useRealtimeRefresh('ride_dispatch_requests', user && req?.status === 'open' ? requestId : null, reload, 15000)

  // Real bug found live, 2026-10-28: this used to only fetch the
  // booking for the rider (is_mine_as_rider) — a driver landing back on
  // this page had no bookingId at all, so no way to open the shared
  // ride-lifecycle popup. A ride-dispatch accept is always exactly one
  // booking on this trip offer, for either role.
  useEffect(() => {
    if (req?.status !== 'accepted' || !req.trip_offer_id) return
    supabase.from('vehicle_trip_bookings').select('id').eq('trip_offer_id', req.trip_offer_id).maybeSingle()
      .then(({ data }) => { if (data) setBookingId(data.id) })
  }, [req?.status, req?.trip_offer_id]) // eslint-disable-line react-hooks/exhaustive-deps

  const accept = async () => {
    setAccepting(true)
    const { data: tripOfferId, error } = await supabase.rpc('accept_ride_dispatch', { p_request_id: requestId })
    setAccepting(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); reload(); return }
    toast.success(t('mb.rideAcceptedToast'))
    reload()
    const { data: booking } = await supabase.from('vehicle_trip_bookings').select('id').eq('trip_offer_id', tripOfferId as string).maybeSingle()
    if (booking) { setBookingId(booking.id); setSheetOpen(true) }
  }

  const cancel = async () => {
    if (!window.confirm(t('mb.confirmCancelRideRequest'))) return
    const { error } = await supabase.rpc('cancel_ride_dispatch_request', { p_request_id: requestId })
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    reload()
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (!req) return <div className="text-center py-12 text-[#64748b] text-[14px]">{t('p.couldNotLoad')}</div>

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'} className="flex flex-col gap-3 max-w-lg mx-auto">
      <button onClick={() => router.back()} className="inline-flex items-center gap-1.5 text-[13px] font-semibold text-[#64748b] cursor-pointer w-fit">
        <ArrowLeft size={14} className={isUrdu ? 'rotate-180' : ''} /> {t('action.back')}
      </button>

      <div className="bg-gradient-to-r from-[#005A36] to-[#166534] rounded-2xl p-4 text-white">
        <p className="text-[12px] font-bold text-white/75 uppercase tracking-[0.05em]">{req.category_emoji} {isUrdu && req.category_name_ur ? req.category_name_ur : req.category_name}</p>
        <div className="flex items-center gap-1.5 mt-1 text-[14px] font-bold">
          <MapPin size={14} className="shrink-0" /> <RouteLabel from={req.pickup_label} to={req.dropoff_label} />
        </div>
        <p className="text-[12px] text-white/80 mt-1 ltr-num">{req.distance_km.toFixed(1)} km</p>
        <p className="font-extrabold text-[22px] mt-2 ltr-num">{fmt(req.fare_pkr)}</p>
      </div>

      {req.status === 'open' && req.is_mine_as_rider && !req.activated_at && req.scheduled_for ? (
        <div className="bg-white border border-[#e5e2d0] rounded-2xl p-5 text-center flex flex-col items-center gap-2">
          <span className="text-[28px]">🕑</span>
          <p className="font-bold text-[14px] text-[#1e293b]">{t('mb.rideScheduledHeading')}</p>
          <p className="text-[12.5px] text-[#64748b] ltr-num">{new Date(req.scheduled_for).toLocaleString(undefined, { weekday: 'short', hour: 'numeric', minute: '2-digit', month: 'short', day: 'numeric' })}</p>
          <p className="text-[11.5px] text-[#94a3b8]">{t('mb.rideScheduledHint')}</p>
          <button onClick={cancel} className="mt-2 text-[12.5px] font-semibold text-[#b91c1c] cursor-pointer">{t('mb.cancelRideRequestBtn')}</button>
        </div>
      ) : req.status === 'open' && req.is_mine_as_rider && (
        <div className="bg-white border border-[#e5e2d0] rounded-2xl p-5 text-center flex flex-col items-center gap-2">
          <div className="relative w-20 h-20 flex items-center justify-center">
            <span className="absolute inset-0 rounded-full border-2 border-[#166534]/30 animate-ping [animation-duration:2.2s]" />
            <span className="absolute inset-2 rounded-full border-2 border-[#166534]/25 animate-ping [animation-duration:2.2s] [animation-delay:.7s]" />
            <Loader2 size={28} className="relative animate-spin text-[#166534]" />
          </div>
          <p className="font-bold text-[14px] text-[#1e293b]">{t('mb.waitingForDriverHeading')}</p>
          <p className="text-[12.5px] text-[#64748b]">{t('mb.waitingForDriverHint')}</p>
          {req.activated_at && (() => {
            const elapsed = Math.max(0, Math.floor((now - new Date(req.activated_at!).getTime()) / 1000))
            const timer = `${Math.floor(elapsed / 60)}:${String(elapsed % 60).padStart(2, '0')}`
            const minsLeft = nextEscalationMinutesRemaining(req.activated_at, req.escalation_count, req.is_out_of_city, now)
            return (
              <>
                <span className="inline-flex items-center gap-1.5 bg-[#f1f5f9] px-3 py-1 rounded-full font-sans text-[12px] font-semibold text-[#334155] ltr-num">{timer}</span>
                <p className="text-[11.5px] text-[#94a3b8] max-w-[300px] leading-[1.6]">
                  {minsLeft != null ? t('mb.nextFareStepHint').replace('{minutes}', String(minsLeft)) : t('mb.maxFareReachedHint')}
                </p>
              </>
            )
          })()}
          <button onClick={cancel} className="mt-2 text-[12.5px] font-semibold text-[#b91c1c] cursor-pointer">{t('mb.cancelRideRequestBtn')}</button>
        </div>
      )}

      {req.status === 'open' && !req.is_mine_as_rider && (
        <div className="bg-white border border-[#e5e2d0] rounded-2xl p-4 flex flex-col gap-3">
          <div className="flex items-center justify-between gap-2 flex-wrap">
            <span className="text-[12.5px] font-semibold text-[#1e293b]">{t('mb.riderFromVillageLabel').replace('{village}', req.rider_tenant_name)}</span>
            <TrustPill trust={req.rider_trust} />
          </div>
          <p className="text-[12.5px] text-[#64748b]">{t('mb.acceptRideHint')}</p>
          <button onClick={accept} disabled={accepting} className="w-full bg-[#166534] text-white rounded-xl py-3 font-bold text-[14px] cursor-pointer disabled:opacity-50">
            {accepting ? t('action.saving') : t('mb.acceptRideBtn').replace('{price}', fmt(req.fare_pkr))}
          </button>
        </div>
      )}

      {req.status === 'accepted' && (
        <div className="bg-[#F0FDF4] border border-[#bbf7d0] rounded-2xl p-4 flex flex-col items-center gap-2 text-center">
          <CheckCircle2 size={28} className="text-[#166534]" />
          <p className="font-bold text-[14px] text-[#166534]">{req.is_mine_as_rider ? t('mb.rideAcceptedHeading') : t('mb.youAcceptedThisRideHeading')}</p>
          {req.is_mine_as_rider && req.tier_used?.endsWith('in_city') && req.reference_village_fare_pkr != null && req.reference_village_fare_pkr > req.fare_pkr && (
            <p className="text-[11.5px] font-semibold text-emerald-700 bg-emerald-50 rounded-full px-3 py-1">
              {t('mb.youSavedNote').replace('{amount}', fmt(req.reference_village_fare_pkr - req.fare_pkr))}
            </p>
          )}
          {/* Real ask, 2026-10-28: "we dont need external map... keep
              remaining in the app... the system works on popup rather
              then navigation screens" — one shared popup (both roles,
              live bilateral map, PIN-gated start, complete) instead of
              an external Google Maps link or a separate dead-end page.
              A driver who lands back here directly (e.g. re-opening the
              original push notification) gets the exact same opener. */}
          {bookingId && (
            <button onClick={() => setSheetOpen(true)}
              className="inline-flex items-center gap-1.5 px-4 py-2 bg-[#166534] text-white rounded-xl text-[13px] font-bold cursor-pointer mt-1">
              <Navigation size={14} /> {t('cm.openRideBtn')}
            </button>
          )}
        </div>
      )}

      {(req.status === 'cancelled' || req.status === 'expired') && (
        <div className="bg-white border border-[#e5e2d0] rounded-2xl p-4 flex flex-col items-center gap-2 text-center">
          <XCircle size={24} className="text-[#94a3b8]" />
          <p className="text-[13px] text-[#64748b]">{req.status === 'cancelled' ? t('mb.rideRequestCancelledNote') : t('mb.rideRequestExpiredNote')}</p>
        </div>
      )}

      {sheetOpen && bookingId && <RideLifecycleSheet bookingId={bookingId} onClose={() => setSheetOpen(false)} />}
    </div>
  )
}
