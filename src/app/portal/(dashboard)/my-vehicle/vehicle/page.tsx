'use client'

// Driver Vehicle — the design file's own `driver:vehicle` screen: a
// vehicle hero, capacity/registration date, the approved-services tags,
// a lock note ("services are approved at registration, visit the office
// to change them" — true here too, admin-only), and contact details.
// Below that, links out to this app's own real per-vehicle settings the
// file has no equivalent for (delivery preferences, weekend share
// offers, shop catalog sourcing prefs) — each stays its own page.

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { toast } from 'sonner'
import { Truck, Phone, Lock, ChevronRight, Package, CalendarClock, ShoppingBag, CheckCircle2, Route as RouteIcon, Megaphone, Landmark } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { vehicleDisplayName } from '@/lib/vehicleDisplayName'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { ImageUpload } from '@/components/admin/ImageUpload'

interface Vehicle {
  id: string; owner_name: string; owner_mobile: string; owner_whatsapp: string | null
  vehicle_type: string; vehicle_number: string; total_seats: number | null; color: string | null; model: string | null
  commission_mode: string; created_at: string; delivers: boolean; fleet_id: string | null
  offers_hourly: boolean; offers_shadi: boolean; offers_rental: boolean; offers_machinery: boolean; offers_tractor: boolean; offers_loader: boolean
  hourly_rate_pkr: number | null; shadi_full_day_rate_pkr: number | null
  machinery_hourly_rate_pkr: number | null; machinery_mobilization_fee_pkr: number | null
  machinery_hourly_rate_min_pkr: number | null; machinery_hourly_rate_max_pkr: number | null
  loader_trip_rate_pkr: number | null; rental_tier: string | null
  logo_url: string | null; bank_account_title: string | null; bank_name: string | null; bank_account_number: string | null
  easypaisa_number: string | null; easypaisa_account_title: string | null; jazzcash_number: string | null; jazzcash_account_title: string | null
}
// 838: Hourly/Rental figures come from the committee's fare guide for the
// vehicle's rental_tier — the only thing riders are actually charged by
// (787+) — not from the per-vehicle rate columns, which were out of step
// with it on live data.
interface FareGuide { tier_key: string; hourly_rate_pkr: number; rental_base_pkr: number; rental_per_km_pkr: number }
interface RegRequest {
  owner_id_card_front_url: string | null; owner_id_card_back_url: string | null
  license_front_url: string | null; license_back_url: string | null
  vehicle_doc_url: string | null; driver_photo_url: string | null
}
interface TractorService { service_key: string; name_en: string; name_ur: string; rate_pkr: number; unit: string }

function fmt(n: number) { return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 }) }

const SERVICE_KEYS: { flag: keyof Vehicle; label: string }[] = [
  { flag: 'offers_hourly', label: 'mv.tab.hourly' },
  { flag: 'offers_rental', label: 'vp.rentalPageTitle' },
  { flag: 'offers_shadi', label: 'mv.tab.shadi' },
  { flag: 'delivers', label: 'mv.tab.delivery' },
]

export default function MyVehicleVehiclePage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [vehicle, setVehicle] = useState<Vehicle | null>(null)
  const [regRequest, setRegRequest] = useState<RegRequest | null>(null)
  const [tractorServices, setTractorServices] = useState<TractorService[]>([])
  const [fareGuide, setFareGuide] = useState<FareGuide | null>(null)
  const [loading, setLoading] = useState(true)
  const [editingPayment, setEditingPayment] = useState(false)
  const [bankTitle, setBankTitle] = useState('')
  const [bankName, setBankName] = useState('')
  const [bankNumber, setBankNumber] = useState('')
  const [easypaisaNumber, setEasypaisaNumber] = useState('')
  const [easypaisaTitle, setEasypaisaTitle] = useState('')
  const [jazzcashNumber, setJazzcashNumber] = useState('')
  const [jazzcashTitle, setJazzcashTitle] = useState('')
  const [logoUrl, setLogoUrl] = useState('')
  const [savingPayment, setSavingPayment] = useState(false)

  useEffect(() => {
    if (!user) return
    supabase.from('vehicles_masked').select('id, owner_name, owner_mobile, owner_whatsapp, vehicle_type, vehicle_number, total_seats, color, model, commission_mode, created_at, delivers, fleet_id, offers_hourly, offers_shadi, offers_rental, offers_machinery, offers_tractor, offers_loader, hourly_rate_pkr, shadi_full_day_rate_pkr, machinery_hourly_rate_pkr, machinery_mobilization_fee_pkr, machinery_hourly_rate_min_pkr, machinery_hourly_rate_max_pkr, loader_trip_rate_pkr, rental_tier, logo_url, bank_account_title, bank_name, bank_account_number, easypaisa_number, easypaisa_account_title, jazzcash_number, jazzcash_account_title')
      .eq('portal_user_id', user.id).maybeSingle().then(async ({ data }) => {
        setVehicle(data)
        if (data) {
          setBankTitle(data.bank_account_title ?? ''); setBankName(data.bank_name ?? ''); setBankNumber(data.bank_account_number ?? '')
          setEasypaisaNumber(data.easypaisa_number ?? ''); setEasypaisaTitle(data.easypaisa_account_title ?? ''); setLogoUrl(data.logo_url ?? '')
          setJazzcashNumber(data.jazzcash_number ?? ''); setJazzcashTitle(data.jazzcash_account_title ?? '')
          const [{ data: reg }, { data: tractor }, { data: guides }] = await Promise.all([
            supabase.from('vehicle_registration_requests').select('owner_id_card_front_url, owner_id_card_back_url, license_front_url, license_back_url, vehicle_doc_url, driver_photo_url')
              .eq('portal_user_id', user.id).eq('status', 'approved').order('created_at', { ascending: false }).limit(1).maybeSingle(),
            data.offers_tractor
              ? supabase.from('tractor_services').select('service_key, name_en, name_ur, rate_pkr, unit').eq('vehicle_id', data.id)
              : Promise.resolve({ data: [] }),
            data.rental_tier && (data.offers_hourly || data.offers_rental)
              ? supabase.rpc('rental_tier_fare_guides_list')
              : Promise.resolve({ data: [] }),
          ])
          setRegRequest(reg ?? null)
          setTractorServices((tractor ?? []) as TractorService[])
          setFareGuide(((guides ?? []) as FareGuide[]).find((g) => g.tier_key === data.rental_tier) ?? null)
        }
        setLoading(false)
      })
  }, [user]) // eslint-disable-line react-hooks/exhaustive-deps

  const [savingMachineryRate, setSavingMachineryRate] = useState(false)
  const adjustMachineryRate = async (delta: number) => {
    if (!vehicle?.machinery_hourly_rate_min_pkr || !vehicle.machinery_hourly_rate_max_pkr) return
    const current = vehicle.machinery_hourly_rate_pkr ?? vehicle.machinery_hourly_rate_min_pkr
    const next = Math.min(vehicle.machinery_hourly_rate_max_pkr, Math.max(vehicle.machinery_hourly_rate_min_pkr, current + delta))
    if (next === current) return
    setSavingMachineryRate(true)
    const { error } = await supabase.rpc('set_own_machinery_rate', { p_vehicle_id: vehicle.id, p_rate_pkr: next })
    setSavingMachineryRate(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    setVehicle((v) => v ? { ...v, machinery_hourly_rate_pkr: next } : v)
  }

  const savePaymentInfo = async () => {
    if (!vehicle) return
    setSavingPayment(true)
    const { error } = await supabase.rpc('set_vehicle_payment_info', {
      p_vehicle_id: vehicle.id, p_bank_account_title: bankTitle || null, p_bank_name: bankName || null, p_bank_account_number: bankNumber || null,
      p_easypaisa_number: easypaisaNumber || null, p_easypaisa_account_title: easypaisaTitle || null, p_logo_url: logoUrl || null,
      p_jazzcash_number: jazzcashNumber || null, p_jazzcash_account_title: jazzcashTitle || null,
    })
    setSavingPayment(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('mv.paymentInfoSavedToast'))
    setVehicle((v) => v ? { ...v, bank_account_title: bankTitle || null, bank_name: bankName || null, bank_account_number: bankNumber || null, easypaisa_number: easypaisaNumber || null, easypaisa_account_title: easypaisaTitle || null, jazzcash_number: jazzcashNumber || null, jazzcash_account_title: jazzcashTitle || null, logo_url: logoUrl || null } : v)
    setEditingPayment(false)
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (!vehicle) return null

  const activeServices = SERVICE_KEYS.filter((s) => vehicle[s.flag])
  const hasEquipment = vehicle.offers_machinery || vehicle.offers_tractor || vehicle.offers_loader

  return (
    <div className="flex flex-col gap-3">
      <h1 className="font-bold text-[20px] sm:text-[22px] text-dp-primary">{t('mb.navVehicle')}</h1>

      <div className="bg-white border border-[#e5e2d0] rounded-2xl overflow-hidden">
        <div className="relative h-[150px]" style={{ background: 'linear-gradient(135deg,#005A36,#166534)' }}>
          {regRequest?.driver_photo_url ? (
            // eslint-disable-next-line @next/next/no-img-element
            <img src={regRequest.driver_photo_url} alt="" className="absolute inset-0 w-full h-full object-cover" />
          ) : (
            <div className="absolute inset-0 flex items-center justify-center"><Truck size={44} className="text-white/85" /></div>
          )}
        </div>
        <div className="p-4">
        <div className="flex items-center justify-between gap-2 mb-3">
          <div className="min-w-0">
            <p className="font-sans text-[16px] font-bold text-[#1e293b] truncate">{vehicleDisplayName(vehicle.vehicle_type, vehicle.model)}</p>
            <p className="font-sans text-[12.5px] text-[#64748b]">{vehicle.color ?? ''}</p>
          </div>
          <span dir="ltr" className="shrink-0 font-sans text-[12px] font-bold px-2 py-0.5 border-2 border-[#005A36] rounded-[5px] text-[#005A36]">{vehicle.vehicle_number}</span>
        </div>
        <dl className="grid grid-cols-2 gap-y-1.5 text-[13px] font-sans">
          {/* Seats is hardcoded to 1 for a machine (create_fleet_vehicle_direct) — showing it here is meaningless noise, not a real fact about the machine. */}
          {!hasEquipment && (
            <><dt className="text-[#64748b]">{t('vp.seatsLabel')}</dt><dd className="text-end font-semibold text-[#1e293b]">{vehicle.total_seats ?? '—'}</dd></>
          )}
          <dt className="text-[#64748b]">{t('vp.registeredOnLabel')}</dt><dd className="text-end font-semibold text-[#1e293b]">{new Date(vehicle.created_at).toLocaleDateString('en-GB')}</dd>
        </dl>

        {(activeServices.length > 0 || hasEquipment) && (
          <>
            <h3 className="font-sans text-[12px] font-bold text-[#64748b] uppercase tracking-[0.05em] mt-4 mb-2">{t('vp.approvedServicesHeading')}</h3>
            <div className="flex flex-wrap gap-1.5">
              {activeServices.map((s) => (
                <span key={s.label} className="inline-flex items-center gap-1 px-2.5 py-1 rounded-full bg-[#166534]/10 text-[#166534] text-[12px] font-semibold">{t(s.label)}</span>
              ))}
              {hasEquipment && <span className="inline-flex items-center gap-1 px-2.5 py-1 rounded-full bg-[#166534]/10 text-[#166534] text-[12px] font-semibold">{t('mv.tab.equipment')}</span>}
            </div>
          </>
        )}

        <div className="flex items-start gap-2 bg-[#F9F9F6] rounded-xl p-3 mt-4">
          <Lock size={14} className="text-[#64748b] shrink-0 mt-0.5" />
          <p className="font-sans text-[12px] text-[#64748b] leading-[1.6]">{t('vp.servicesLockNote')}</p>
        </div>
        </div>
      </div>

      {regRequest && (
        <div className="bg-white border border-[#e5e2d0] rounded-2xl p-4">
          <h3 className="font-sans text-[13px] font-bold text-[#1e293b] mb-2">{t('vp.documentsHeading')}</h3>
          <div className="flex flex-wrap gap-1.5">
            {([
              ['owner_id_card_front_url', 'vp.docCnicFront'], ['owner_id_card_back_url', 'vp.docCnicBack'],
              ['license_front_url', 'vp.docLicenseFront'], ['license_back_url', 'vp.docLicenseBack'],
              ['vehicle_doc_url', 'vp.docRegistration'], ['driver_photo_url', 'vp.docPhoto'],
            ] as const).map(([field, label]) => {
              const onFile = !!regRequest[field]
              return (
                <span key={field} className={`inline-flex items-center gap-1 px-2.5 py-1 rounded-full text-[12px] font-semibold ${onFile ? 'bg-[#166534]/10 text-[#166534]' : 'bg-amber-50 text-amber-800'}`}>
                  {onFile ? <CheckCircle2 size={11} /> : null} {t(label)}
                </span>
              )
            })}
          </div>
        </div>
      )}

      {(vehicle.offers_hourly || vehicle.offers_shadi || vehicle.offers_machinery || vehicle.offers_tractor || vehicle.offers_loader || vehicle.offers_rental) && (
        <div className="bg-white border border-[#e5e2d0] rounded-2xl overflow-hidden">
          <div className="px-4 py-2.5 border-b border-[#f1f5f9]"><h3 className="font-sans text-[13px] font-bold text-[#005A36]">🏷️ {t('vp.ratesHeading')}</h3></div>
          <div className="divide-y divide-[#f8fafc]">
            {vehicle.offers_hourly && (fareGuide != null || vehicle.hourly_rate_pkr != null) && (
              <div className="flex items-center gap-2 px-4 py-2.5"><span className="flex-1 font-sans text-[13px] font-semibold text-[#1e293b]">{t('mv.tab.hourly')}</span><span dir="ltr" className="font-sans text-[12.5px] font-extrabold text-[#166534] ltr-num">{fmt(fareGuide?.hourly_rate_pkr ?? vehicle.hourly_rate_pkr!)}{t('vp.perHourSuffix')}</span></div>
            )}
            {vehicle.offers_shadi && vehicle.shadi_full_day_rate_pkr != null && (
              <div className="flex items-center gap-2 px-4 py-2.5"><span className="flex-1 font-sans text-[13px] font-semibold text-[#1e293b]">{t('mv.tab.shadi')}</span><span dir="ltr" className="font-sans text-[12.5px] font-extrabold text-[#166534] ltr-num">{fmt(vehicle.shadi_full_day_rate_pkr)}{t('vp.perFullDaySuffix')}</span></div>
            )}
            {vehicle.offers_machinery && vehicle.machinery_hourly_rate_min_pkr != null && vehicle.machinery_hourly_rate_max_pkr != null ? (
              <div className="flex items-center gap-2 px-4 py-2.5">
                <span className="flex-1 font-sans text-[13px] font-semibold text-[#1e293b]">{t('mv.tab.equipment')}</span>
                <div dir="ltr" className="flex items-center border border-[#e5e2d0] rounded-[9px] overflow-hidden">
                  <button onClick={() => adjustMachineryRate(-100)} disabled={savingMachineryRate} className="w-7 h-7 border-0 bg-[#F9F9F6] text-[#166534] font-extrabold cursor-pointer disabled:opacity-50">−</button>
                  <span className="min-w-[74px] text-center font-sans font-extrabold text-[12px] ltr-num">{fmt(vehicle.machinery_hourly_rate_pkr ?? vehicle.machinery_hourly_rate_min_pkr)}</span>
                  <button onClick={() => adjustMachineryRate(100)} disabled={savingMachineryRate} className="w-7 h-7 border-0 bg-[#F9F9F6] text-[#166534] font-extrabold cursor-pointer disabled:opacity-50">+</button>
                </div>
              </div>
            ) : vehicle.offers_machinery && vehicle.machinery_hourly_rate_pkr != null && (
              <div className="flex items-center gap-2 px-4 py-2.5"><span className="flex-1 font-sans text-[13px] font-semibold text-[#1e293b]">{t('mv.tab.equipment')}</span><span dir="ltr" className="font-sans text-[12.5px] font-extrabold text-[#166534] ltr-num">{fmt(vehicle.machinery_hourly_rate_pkr)}{t('vp.perHourSuffix')}</span></div>
            )}
            {vehicle.offers_tractor && tractorServices.map((ts) => (
              <div key={ts.service_key} className="flex items-center gap-2 px-4 py-2.5"><span className="flex-1 font-sans text-[13px] font-semibold text-[#1e293b]">{isUrdu ? ts.name_ur : ts.name_en}</span><span dir="ltr" className="font-sans text-[12.5px] font-extrabold text-[#166534] ltr-num">{fmt(ts.rate_pkr)}/{ts.unit}</span></div>
            ))}
            {vehicle.offers_loader && vehicle.loader_trip_rate_pkr != null && (
              <div className="flex items-center gap-2 px-4 py-2.5"><span className="flex-1 font-sans text-[13px] font-semibold text-[#1e293b]">{t('vp.loaderPageTitle')}</span><span dir="ltr" className="font-sans text-[12.5px] font-extrabold text-[#166534] ltr-num">{fmt(vehicle.loader_trip_rate_pkr)}{t('vp.perTripSuffix')}</span></div>
            )}
            {vehicle.offers_rental && fareGuide != null && (
              <div className="flex items-center gap-2 px-4 py-2.5"><span className="flex-1 font-sans text-[13px] font-semibold text-[#1e293b]">{t('vp.rentalPageTitle')}</span><span dir="ltr" className="font-sans text-[12.5px] font-extrabold text-[#166534] ltr-num">{fmt(fareGuide.rental_base_pkr)} + {fmt(fareGuide.rental_per_km_pkr)}{t('vp.perKmSuffix')}</span></div>
            )}
          </div>
          <div className="px-4 py-2.5 bg-[#F9F9F6] font-sans text-[11px] text-[#64748b]">
            {vehicle.offers_machinery && vehicle.machinery_hourly_rate_min_pkr != null && vehicle.machinery_hourly_rate_max_pkr != null
              ? t('vp.ratesLockNoteWithMachineryBand').replace('{min}', fmt(vehicle.machinery_hourly_rate_min_pkr)).replace('{max}', fmt(vehicle.machinery_hourly_rate_max_pkr))
              : t('vp.ratesLockNote')}
          </div>
        </div>
      )}

      {!vehicle.fleet_id && (
        <div className="bg-white border border-[#e5e2d0] rounded-2xl p-4">
          <div className="flex items-center justify-between gap-2 mb-2">
            <h3 className="font-sans text-[13px] font-bold text-[#1e293b] flex items-center gap-1.5"><Landmark size={14} /> {t('mv.paymentDetailsHeading')}</h3>
            {!editingPayment && <button onClick={() => setEditingPayment(true)} className="font-sans text-[11px] font-bold text-[#166534] cursor-pointer">{t('action.edit')}</button>}
          </div>
          <p className="font-sans text-[11px] text-[#64748b] -mt-1 mb-2">{t('mv.panelDesc.paymentDetails')}</p>
          {!editingPayment ? (
            <div className="flex items-start gap-3">
              {vehicle.logo_url ? (
                <img src={vehicle.logo_url} alt="" className="w-12 h-12 rounded-xl object-cover border border-[#e5e2d0] shrink-0" />
              ) : (
                <span className="w-12 h-12 rounded-xl bg-[#f1f5f9] flex items-center justify-center shrink-0"><Landmark size={18} className="text-[#94a3b8]" /></span>
              )}
              <div className="min-w-0 flex-1 flex flex-col gap-1">
                {vehicle.bank_account_number ? (
                  <p className="font-sans text-[12px] text-[#64748b]">{vehicle.bank_name} · <span className="ltr-num">{vehicle.bank_account_number}</span> · {vehicle.bank_account_title}</p>
                ) : null}
                {vehicle.easypaisa_number ? (
                  <p className="font-sans text-[12px] text-[#64748b]">{t('mv.easypaisaLabel')} · <span className="ltr-num">{vehicle.easypaisa_number}</span> · {vehicle.easypaisa_account_title}</p>
                ) : null}
                {vehicle.jazzcash_number ? (
                  <p className="font-sans text-[12px] text-[#64748b]">{t('mv.jazzcashLabel')} · <span className="ltr-num">{vehicle.jazzcash_number}</span> · {vehicle.jazzcash_account_title}</p>
                ) : null}
                {!vehicle.bank_account_number && !vehicle.easypaisa_number && !vehicle.jazzcash_number && (
                  <p className="font-sans text-[12px] text-amber-700">{t('mv.noPaymentInfoYetHint')}</p>
                )}
              </div>
            </div>
          ) : (
            <div className="flex flex-col gap-2.5">
              <ImageUpload bucket="images" currentUrl={logoUrl || undefined} onUpload={setLogoUrl} label={t('mv.busServiceLogoLabel')} />
              <input value={bankName} onChange={(e) => setBankName(e.target.value)} placeholder={t('mv.bankNameLabel')} className="input-field text-[13px]" />
              <input value={bankNumber} onChange={(e) => setBankNumber(e.target.value)} placeholder={t('mv.bankAccountNumberLabel')} className="input-field text-[13px] ltr-num" />
              <input value={bankTitle} onChange={(e) => setBankTitle(e.target.value)} placeholder={t('mv.bankAccountTitleLabel')} className="input-field text-[13px]" />
              <input value={easypaisaNumber} onChange={(e) => setEasypaisaNumber(e.target.value)} placeholder={t('mv.easypaisaNumberLabel')} className="input-field text-[13px] ltr-num" />
              <input value={easypaisaTitle} onChange={(e) => setEasypaisaTitle(e.target.value)} placeholder={t('mv.easypaisaAccountTitleLabel')} className="input-field text-[13px]" />
              <input value={jazzcashNumber} onChange={(e) => setJazzcashNumber(e.target.value)} placeholder={t('mv.jazzcashNumberLabel')} className="input-field text-[13px] ltr-num" />
              <input value={jazzcashTitle} onChange={(e) => setJazzcashTitle(e.target.value)} placeholder={t('mv.jazzcashAccountTitleLabel')} className="input-field text-[13px]" />
              <div className="flex gap-2">
                <button onClick={savePaymentInfo} disabled={savingPayment} className="flex-1 py-2 rounded-lg bg-[#166534] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">{savingPayment ? t('action.saving') : t('action.save')}</button>
                <button onClick={() => setEditingPayment(false)} className="flex-1 py-2 rounded-lg border border-[#e5e2d0] font-sans text-[12.5px] font-semibold cursor-pointer">{t('action.cancel')}</button>
              </div>
            </div>
          )}
        </div>
      )}

      <div className="bg-white border border-[#e5e2d0] rounded-2xl p-4">
        <h3 className="font-sans text-[13px] font-bold text-[#1e293b] mb-2">{t('vp.contactDetailsHeading')}</h3>
        <a href={`tel:${vehicle.owner_mobile}`} className="flex items-center gap-2 font-sans text-[13.5px] text-[#166534] font-semibold">
          <Phone size={14} /> <span className="ltr-num">{vehicle.owner_mobile}</span>
        </a>
      </div>

      <p className="font-sans text-[11px] font-bold uppercase tracking-[0.06em] text-[#64748b] mt-1">{t('vp.vehicleSettingsHeading')}</p>
      <div className="flex flex-col gap-2">
        {/* Delivery/Weekend/Catalog/Routes are all passenger- or goods-
            vehicle concepts (goods delivery, weekend passenger-sharing,
            the shadi/hourly rental catalog, fixed routes) — none apply
            to a standalone machine, which already has its own rate
            adjuster above and its fleet-wide screens if it's in a fleet. */}
        {!hasEquipment && (
          <>
            <Link href="/portal/my-vehicle/delivery" className="flex items-center gap-3 bg-white border border-[#e5e2d0] rounded-2xl p-3">
              <span className="shrink-0 w-9 h-9 rounded-full bg-[#F9F9F6] flex items-center justify-center"><Package size={16} className="text-[#166534]" /></span>
              <span className="flex-1 font-sans text-[13px] font-semibold text-[#1e293b]">{t('mv.tab.delivery')}</span>
              <ChevronRight size={16} className={`text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />
            </Link>
            <Link href="/portal/my-vehicle/weekend" className="flex items-center gap-3 bg-white border border-[#e5e2d0] rounded-2xl p-3">
              <span className="shrink-0 w-9 h-9 rounded-full bg-[#F9F9F6] flex items-center justify-center"><CalendarClock size={16} className="text-[#166534]" /></span>
              <span className="flex-1 font-sans text-[13px] font-semibold text-[#1e293b]">{t('mv.tab.weekend')}</span>
              <ChevronRight size={16} className={`text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />
            </Link>
            <Link href="/portal/my-vehicle/catalog" className="flex items-center gap-3 bg-white border border-[#e5e2d0] rounded-2xl p-3">
              <span className="shrink-0 w-9 h-9 rounded-full bg-[#F9F9F6] flex items-center justify-center"><ShoppingBag size={16} className="text-[#166534]" /></span>
              <span className="flex-1 font-sans text-[13px] font-semibold text-[#1e293b]">{t('mv.tab.catalog')}</span>
              <ChevronRight size={16} className={`text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />
            </Link>
            <Link href="/portal/my-vehicle/routes" className="flex items-center gap-3 bg-white border border-[#e5e2d0] rounded-2xl p-3">
              <span className="shrink-0 w-9 h-9 rounded-full bg-[#F9F9F6] flex items-center justify-center"><RouteIcon size={16} className="text-[#166534]" /></span>
              <span className="flex-1 font-sans text-[13px] font-semibold text-[#1e293b]">{t('mv.tab.routes')}</span>
              <ChevronRight size={16} className={`text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />
            </Link>
          </>
        )}
        <Link href="/portal/my-vehicle/ilan" className="flex items-center gap-3 bg-white border border-[#e5e2d0] rounded-2xl p-3">
          <span className="shrink-0 w-9 h-9 rounded-full bg-[#F9F9F6] flex items-center justify-center"><Megaphone size={16} className="text-[#166534]" /></span>
          <span className="flex-1 font-sans text-[13px] font-semibold text-[#1e293b]">{t('mv.tab.ilan')}</span>
          <ChevronRight size={16} className={`text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />
        </Link>
        {/* Phase 6: a real escape hatch — before this, a driver's only way
            back to donations/water/academy/profile/logout was the
            sidebar's hamburger toggle, easy to miss since nothing in this
            section pointed at it. */}
        <Link href="/portal/account" className="flex items-center gap-3 bg-white border border-[#e5e2d0] rounded-2xl p-3">
          <span className="shrink-0 w-9 h-9 rounded-full bg-[#F9F9F6] flex items-center justify-center text-[15px]">👤</span>
          <span className="flex-1 font-sans text-[13px] font-semibold text-[#1e293b]">{t('mb.morePortalLink')}</span>
          <ChevronRight size={16} className={`text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />
        </Link>
      </div>
    </div>
  )
}
