'use client'

// 983: a real gap found comparing the machinery feature against a
// from-scratch design — equipment operators were routed into the same
// full management screen (equipment/page.tsx: fleet switcher, rate-offer
// negotiation, every booking ever) an owner uses, with no single-focus
// "what do I do right now" screen. This is that screen: one current or
// next job, large actions, and an availability toggle — nothing else.
// Reuses the exact same BookingLifecycleSheet/RPCs the full page already
// uses for the actual accept/start/complete work; this page only adds
// the focus the full list never had.

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { Phone, MapPin, Clock3, PauseCircle, PlayCircle, ListChecks } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { BookingLifecycleSheet } from '@/components/mobility/BookingLifecycleSheet'

interface Vehicle { id: string; commission_mode: string; operator_marked_unavailable: boolean; operator_unavailable_reason: string | null }
interface Booking {
  id: string; kind: string; status: string; site_address: string; customer_name: string; customer_mobile: string | null
  rate_pkr: number; requested_hours: number | null; scheduled_date: string | null; scheduled_time: string | null
}

function fmt(n: number) { return Number(n || 0).toLocaleString(undefined, { maximumFractionDigits: 0 }) }

export default function MyEquipmentTodayPage() {
  const { t } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [vehicle, setVehicle] = useState<Vehicle | null>(null)
  const [job, setJob] = useState<Booking | null>(null)
  const [openJob, setOpenJob] = useState(false)
  const [togglingAvailability, setTogglingAvailability] = useState(false)
  const [showUnavailableReason, setShowUnavailableReason] = useState(false)
  const [unavailableReason, setUnavailableReason] = useState('')

  const load = async () => {
    if (!user) return
    const { data: myVehicle } = await supabase.from('vehicles')
      .select('id, commission_mode, operator_marked_unavailable, operator_unavailable_reason')
      .eq('portal_user_id', user.id)
      .or('offers_machinery.eq.true,offers_tractor.eq.true,offers_loader.eq.true')
      .maybeSingle()
    if (myVehicle) {
      setVehicle(myVehicle as Vehicle)
      const { data: bookings } = await supabase.rpc('vehicle_equipment_bookings', { p_vehicle_id: (myVehicle as Vehicle).id })
      const rows = (bookings ?? []) as Booking[]
      const inProgress = rows.find((b) => b.status === 'in_progress')
      const nextAccepted = rows.filter((b) => b.status === 'accepted')
        .sort((a, b) => `${a.scheduled_date}${a.scheduled_time}`.localeCompare(`${b.scheduled_date}${b.scheduled_time}`))[0]
      setJob(inProgress ?? nextAccepted ?? null)
    }
    setLoading(false)
  }

  useEffect(() => {
    if (!user) return
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  const toggleAvailability = async (available: boolean, reason?: string) => {
    if (!vehicle) return
    setTogglingAvailability(true)
    const { error } = await supabase.rpc('set_equipment_operator_availability', { p_vehicle_id: vehicle.id, p_available: available, p_reason: reason || null })
    setTogglingAvailability(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(available ? t('vp.markedAvailableToast') : t('vp.markedUnavailableToast'))
    setShowUnavailableReason(false); setUnavailableReason('')
    load()
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (!vehicle) return <p className="font-sans text-[13px] text-[#64748b] text-center py-12">{t('vp.noEquipmentVehicleHint')}</p>

  return (
    <div className="flex flex-col gap-3">
      <div className="flex items-center justify-between gap-2">
        <h1 className="t-title text-dp-primary">{t('vp.todayHeading')}</h1>
        <Link href="/portal/my-vehicle/equipment" className="flex items-center gap-1.5 font-sans text-[11.5px] font-semibold text-[#166534]">
          <ListChecks size={13} /> {t('vp.viewAllBookingsLink')}
        </Link>
      </div>

      <div className="bg-white border border-[#e5e2d0] rounded-2xl p-3.5">
        {vehicle.operator_marked_unavailable ? (
          <div className="flex items-center justify-between gap-2">
            <div className="min-w-0">
              <p className="font-sans text-[13px] font-bold text-[#64748b]">{t('vp.youAreUnavailableLabel')}</p>
              {vehicle.operator_unavailable_reason && <p className="font-sans text-[11.5px] text-[#94a3b8] italic truncate">&ldquo;{vehicle.operator_unavailable_reason}&rdquo;</p>}
            </div>
            <button onClick={() => toggleAvailability(true)} disabled={togglingAvailability}
              className="shrink-0 flex items-center gap-1.5 px-3 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">
              <PlayCircle size={13} /> {t('vp.markAvailableBtn')}
            </button>
          </div>
        ) : (
          <div className="flex items-center justify-between gap-2">
            <p className="font-sans text-[13px] font-semibold text-[#166534]">{t('vp.youAreAvailableLabel')}</p>
            <button onClick={() => setShowUnavailableReason(true)} disabled={togglingAvailability}
              className="shrink-0 flex items-center gap-1.5 px-3 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#b45309] cursor-pointer disabled:opacity-50">
              <PauseCircle size={13} /> {t('vp.markUnavailableBtn')}
            </button>
          </div>
        )}
        {showUnavailableReason && (
          <div className="flex gap-2 mt-2.5 pt-2.5 border-t border-[#f1f5f9]">
            <input value={unavailableReason} onChange={(e) => setUnavailableReason(e.target.value)} placeholder={t('vp.unavailableReasonPlaceholder')}
              className="flex-1 min-w-0 px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            <button onClick={() => toggleAvailability(false, unavailableReason)} disabled={togglingAvailability}
              className="shrink-0 px-3 py-2 rounded-lg bg-[#b45309] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">
              {t('action.confirm')}
            </button>
          </div>
        )}
      </div>

      {!job ? (
        <div className="bg-white border border-[#e5e2d0] rounded-2xl p-6 text-center">
          <p className="font-sans text-[13px] text-[#94a3b8]">{t('vp.noCurrentJobHint')}</p>
        </div>
      ) : (
        <button onClick={() => setOpenJob(true)} className="w-full text-left bg-white border border-[#e5e2d0] rounded-2xl p-4 cursor-pointer">
          <span className={`inline-block px-2 py-0.5 rounded-full font-sans text-[10.5px] font-bold mb-2 ${job.status === 'in_progress' ? 'bg-[#F0FDF4] text-[#166534]' : 'bg-amber-50 text-amber-700'}`}>
            {job.status === 'in_progress' ? t('vp.jobInProgressHint') : t('mv.nextJobLabel')}
          </span>
          <p className="font-sans text-[16px] font-bold text-[#1e293b]">{job.customer_name}</p>
          <p className="font-sans text-[13px] text-[#64748b] mt-1 flex items-start gap-1.5"><MapPin size={13} className="shrink-0 mt-0.5" /> {job.site_address}</p>
          {job.scheduled_date && (
            <p className="font-sans text-[12.5px] text-[#64748b] mt-1 flex items-center gap-1.5 ltr-num"><Clock3 size={13} />
              {job.scheduled_date}{job.scheduled_time ? ` · ${job.scheduled_time.slice(0, 5)}` : ''}
            </p>
          )}
          <div className="flex items-center justify-between mt-3 pt-3 border-t border-[#f1f5f9]">
            <span className="font-sans text-[18px] font-extrabold text-[#166534]"><bdi dir="ltr" className="ltr-num">₨{fmt(job.rate_pkr)}{job.requested_hours ? ` × ${job.requested_hours}` : ''}</bdi>{job.requested_hours ? t('vp.hoursShort') : ''}</span>
            {job.customer_mobile && (
              <a href={`tel:${job.customer_mobile}`} onClick={(e) => e.stopPropagation()} className="flex items-center gap-1.5 px-3 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[12.5px] font-semibold text-[#166534]">
                <Phone size={13} /> {t('vp.callBtn')}
              </a>
            )}
          </div>
        </button>
      )}

      {openJob && job && (
        <BookingLifecycleSheet kind="equipment" bookingId={job.id} vehicleId={vehicle.id} commissionMode={vehicle.commission_mode}
          onClose={() => setOpenJob(false)} onChanged={load} trackLocation={false} />
      )}
    </div>
  )
}
