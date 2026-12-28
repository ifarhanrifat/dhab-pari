'use client'

// Rider-facing half of Part 2 (bus photos + details). Deliberately a
// separate, smaller view from BusDetailView: no documents, no owner
// mobile, no income/trip-history/fuel/repairs -- backed by
// vehicle_public_profile(), a public-fields-only RPC, not
// fleet_bus_detail(). Always read-only regardless of who's viewing it;
// an owner/staff member who wants to edit uses /portal/fleet/bus/[id].

import { useEffect, useState } from 'react'
import { Bus, Camera, Gauge } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { BusPhotoManager, type BusPhoto } from '@/components/fleet/BusPhotoManager'

interface PublicProfile {
  vehicle: {
    id: string; vehicle_number: string | null; vehicle_type: string; model: string | null; color: string | null
    total_seats: number | null; has_ac: boolean | null; has_charging: boolean | null; has_wifi: boolean | null; has_toilet: boolean | null
    is_sleeper: boolean | null; is_electric: boolean | null; seat_layout: string | null; other_features: string[]
    fleet_name: string | null; fleet_name_ur: string | null
  }
  photos: BusPhoto[]
}

export function RiderBusProfileView({ vehicleId, backHref, backLabel }: { vehicleId: string; backHref: string; backLabel: string }) {
  const { t, isUrdu } = useLocale()
  const nm = (en: string, ur: string | null) => (isUrdu && ur ? ur : en)
  const supabase = createClient()
  const [profile, setProfile] = useState<PublicProfile | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    supabase.rpc('vehicle_public_profile', { p_vehicle_id: vehicleId }).then(({ data, error: err }) => {
      if (err) { setError(err.message); setLoading(false); return }
      setProfile(data as PublicProfile)
      setLoading(false)
    })
  }, [vehicleId]) // eslint-disable-line react-hooks/exhaustive-deps

  if (loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (error || !profile) {
    return <div className="bg-white rounded-lg border border-dp-outline-variant p-8 text-center"><p className="font-sans text-[14px] text-dp-on-surface-variant">{error ?? t('bd.notFound')}</p></div>
  }

  const { vehicle: v, photos } = profile

  return (
    <div className="shop-ink-theme max-w-3xl">
      <a href={backHref} className="font-sans text-[12.5px] text-dp-secondary font-semibold mb-3 inline-block">← {backLabel}</a>

      <div className="flex items-center gap-2.5 mb-5">
        <span className="w-10 h-10 rounded-xl bg-dp-secondary-container/50 text-dp-secondary flex items-center justify-center shrink-0"><Bus size={18} /></span>
        <div className="min-w-0">
          <h1 className="font-heading text-[18px] font-bold text-dp-primary truncate">{v.vehicle_number ?? v.vehicle_type}</h1>
          <p className="font-sans text-[12.5px] text-dp-on-surface-variant truncate">
            <bdi>{nm(v.fleet_name ?? '', v.fleet_name_ur)}</bdi>{v.model ? ` · ${v.model}` : ''}{v.color ? ` · ${v.color}` : ''}
          </p>
        </div>
      </div>

      <section className="mb-5">
        <h2 className="font-sans text-[12px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant mb-2 flex items-center gap-1.5"><Camera size={13} /> {t('bd.photosHeading')}</h2>
        <BusPhotoManager vehicleId={vehicleId} photos={photos} canEdit={false} onChange={() => {}} />
      </section>

      <section className="mb-5 bg-white border border-dp-outline-variant rounded-xl p-3.5">
        <h2 className="font-sans text-[12px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant mb-2 flex items-center gap-1.5"><Gauge size={13} /> {t('bd.amenitiesHeading')}</h2>
        <div className="flex flex-wrap gap-1.5">
          {/* H10, overnight order Dec 28: same berths-vs-seats mislabel
              fixed in BusDetailView -- a real sleeper (is_sleeper=true)
              always said "seats" here too. */}
          {v.total_seats != null && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{v.total_seats} {t(v.is_sleeper ? 'bd.berthsLabel' : 'bd.seatsLabel')}</span>}
          {v.seat_layout && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{v.seat_layout}</span>}
          {v.has_ac && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.acLabel')}</span>}
          {v.is_sleeper && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.sleeperLabel')}</span>}
          {v.is_electric && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.electricLabel')}</span>}
          {v.has_charging && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.chargingLabel')}</span>}
          {v.has_wifi && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.wifiLabel')}</span>}
          {v.has_toilet && <span className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.toiletLabel')}</span>}
        </div>
        {v.other_features.length > 0 && (
          <div className="mt-2.5 pt-2.5 border-t border-dp-outline-variant">
            <p className="font-sans text-[10.5px] font-bold uppercase tracking-[0.04em] text-dp-on-surface-variant mb-1.5">{t('bd.otherFeaturesHeading')}</p>
            <div className="flex flex-wrap gap-1.5">
              {v.other_features.map((f) => (
                <span key={f} className="px-2.5 py-1 rounded-full bg-dp-surface-container-low font-sans text-[12px]">{t('bd.feature.' + f)}</span>
              ))}
            </div>
          </div>
        )}
      </section>
    </div>
  )
}
