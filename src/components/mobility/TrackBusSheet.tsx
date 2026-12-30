'use client'

// Job 5: "a rider with a confirmed seat sees the bus on a map during
// their own trip only, with the next stop and rough arrival. Nothing
// visible after the trip ends or to anyone without a seat." Deliberately
// separate from the permanent Route Group panel (RouteGroupPanel.tsx),
// which shares live location with every rider who's ever booked the
// route, forever — this is scoped server-side (rider_live_bus_location,
// migration 1157) to exactly this one confirmed booking's own run.

import { useEffect, useState } from 'react'
import dynamic from 'next/dynamic'
import { createClient } from '@/lib/supabase/client'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { computeLiveEtas } from '@/lib/roadRoute'
import { MobilityBottomSheet } from '@/components/mobility/MobilityBottomSheet'
import { LoadingDots } from '@/components/shared/LoadingDots'
import type { MapPin } from '@/components/shared/LeafletMap'

const LeafletMap = dynamic(() => import('@/components/shared/LeafletMap'), { ssr: false })

interface Stop { id: string; label: string; label_ur: string | null; lat: number; lng: number; stop_order: number }
interface TrackInfo {
  active: boolean; reason?: 'not_confirmed' | 'no_route' | 'not_started' | 'ended'
  direction?: 'outbound' | 'return'; route_path?: { lat: number; lng: number }[] | null; route_duration_min?: number | null
  origin?: string; destination?: string; stops?: Stop[]
  driver_lat?: number | null; driver_lng?: number | null; driver_updated_at?: string | null
}

export function TrackBusSheet({ bookingId, onClose }: { bookingId: string; onClose: () => void }) {
  const { t, isUrdu } = useLocale()
  const supabase = createClient()
  const [info, setInfo] = useState<TrackInfo | null>(null)
  const [loading, setLoading] = useState(true)

  useEffect(() => {
    const load = async () => {
      const { data } = await supabase.rpc('rider_live_bus_location', { p_booking_id: bookingId })
      setInfo((data as TrackInfo) ?? null)
      setLoading(false)
    }
    load()
    const id = setInterval(load, 12000)
    return () => clearInterval(id)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [bookingId])

  const driverPos = info?.driver_lat != null && info?.driver_lng != null ? { lat: info.driver_lat, lng: info.driver_lng } : null
  const stops = info?.stops ?? []
  const orderedStops = info?.direction === 'return' ? [...stops].reverse() : stops
  const etas = computeLiveEtas(info?.route_path ?? [], info?.route_duration_min ?? null, driverPos, stops, info?.direction ?? 'outbound')
  const nextStop = orderedStops.find((s) => !etas[s.id]?.passed)
  const nextStopEta = nextStop ? etas[nextStop.id] : undefined

  const pins: MapPin[] = [
    ...stops.map((s) => ({ lat: s.lat, lng: s.lng, emoji: '📍', color: '#f59e0b' })),
    ...(driverPos ? [{ lat: driverPos.lat, lng: driverPos.lng, emoji: '🚐', color: '#166534', isVehicle: true }] : []),
  ]

  return (
    <MobilityBottomSheet title={t('mv.trackBusHeading')} onClose={onClose}>
      {loading ? (
        <div className="py-10 flex justify-center"><LoadingDots /></div>
      ) : !info?.active ? (
        <p className="font-sans text-[13px] text-[#64748b] text-center bg-[#f8fafc] border border-[#e5e2d0] rounded-xl px-3 py-4">
          {info?.reason === 'ended' ? t('mv.trackBusEndedHint')
            : info?.reason === 'not_confirmed' ? t('mv.trackBusNotConfirmedHint')
            : t('mv.trackBusNotStartedHint')}
        </p>
      ) : (
        <div className="flex flex-col gap-3">
          <LeafletMap pins={pins} route={info.route_path ?? undefined} height={220} className="rounded-xl" />
          <div className="rounded-xl border border-[#e5e2d0] px-3.5 py-3 flex items-center justify-between">
            <div>
              <p className="font-sans text-[10.5px] text-[#64748b]">{t('mv.nextStopLabel')}</p>
              <p className="font-sans text-[13px] font-bold text-[#1e293b]"><bdi>{nextStop ? (isUrdu && nextStop.label_ur ? nextStop.label_ur : nextStop.label) : t('mv.finalStopReachedHint')}</bdi></p>
            </div>
            {nextStop && nextStopEta && !nextStopEta.passed && (
              <p className="font-sans text-[15px] font-extrabold text-[#166534] shrink-0"><bdi dir="ltr" className="ltr-num">{nextStopEta.minutesAway}</bdi> {t('mv.minAwaySuffix')}</p>
            )}
          </div>
          {!driverPos && <p className="font-sans text-[11.5px] text-[#94a3b8] text-center">{t('mv.waitingForDriverPingHint')}</p>}
        </div>
      )}
    </MobilityBottomSheet>
  )
}
