'use client'

// Real gap, 2026-12-09: shops.portal_user_id (391) has existed for a
// long time, but nothing ever let a portal user actually request one --
// every shop was admin-created by hand. submit_shop_registration (1032)
// is the self-service entry point this page calls; admin review happens
// at /admin/shop-registrations, same request-then-approve shape vehicle
// registration already uses.

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { useRouter } from 'next/navigation'
import { ArrowLeft, Store, Loader2, Clock, CheckCircle2, AlertCircle } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'

const SHOP_TYPES = [
  'general_store', 'hotel_dhaba', 'fried_snacks', 'tea_stall', 'bakery_tandoor', 'meat_shop',
  'dairy_shop', 'fruit_veg', 'building_materials', 'gas_agency', 'barber', 'pharmacy', 'other',
] as const

interface RegStatus { id: string; status: 'pending' | 'approved' | 'rejected'; rejection_reason: string | null; created_at: string }

export default function ShopPartnerRequestPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const router = useRouter()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [status, setStatus] = useState<RegStatus | null>(null)

  const [shopName, setShopName] = useState('')
  const [shopNameUr, setShopNameUr] = useState('')
  const [primaryType, setPrimaryType] = useState<typeof SHOP_TYPES[number]>('general_store')
  const [description, setDescription] = useState('')
  const [location, setLocation] = useState('')
  const [ownerMobile, setOwnerMobile] = useState('')
  const [deliveryEnabled, setDeliveryEnabled] = useState(false)
  const [submitting, setSubmitting] = useState(false)

  useEffect(() => {
    if (!user) return
    setOwnerMobile(user.mobile ?? '')
    supabase.rpc('my_shop_registration_status').then(({ data }) => { setStatus((data as RegStatus) ?? null); setLoading(false) })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  const submit = async () => {
    if (!shopName.trim()) { toast.error(t('partner.shopNameRequired')); return }
    setSubmitting(true)
    const { error } = await supabase.rpc('submit_shop_registration', {
      p_shop_name: shopName.trim(), p_shop_name_ur: shopNameUr.trim() || null, p_primary_type: primaryType,
      p_description: description.trim() || null, p_location: location.trim() || null, p_location_ur: null,
      p_owner_mobile: ownerMobile.trim() || null, p_delivery_enabled: deliveryEnabled,
    })
    setSubmitting(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('partner.shopSubmittedToast'))
    setStatus({ id: '', status: 'pending', rejection_reason: null, created_at: new Date().toISOString() })
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>

  return (
    <div className="flex flex-col gap-3">
      <Link href="/portal/partner" className="inline-flex items-center gap-1.5 text-[13px] font-semibold text-[#64748b] cursor-pointer w-fit">
        <ArrowLeft size={14} className={isUrdu ? 'rotate-180' : ''} /> {t('partner.pageTitle')}
      </Link>
      <div>
        <h1 className="font-bold text-[20px] sm:text-[22px] text-dp-primary flex items-center gap-2"><Store size={19} /> {t('partner.shopTitle')}</h1>
      </div>

      {status?.status === 'pending' ? (
        <div className="bg-amber-50 border border-amber-200 rounded-2xl p-4 flex items-start gap-2.5">
          <Clock size={18} className="text-amber-700 shrink-0 mt-0.5" />
          <p className="text-[13.5px] text-amber-800">{t('partner.shopPendingHint')}</p>
        </div>
      ) : status?.status === 'approved' ? (
        <div className="bg-green-50 border border-green-200 rounded-2xl p-4 flex items-start gap-2.5">
          <CheckCircle2 size={18} className="text-green-700 shrink-0 mt-0.5" />
          <p className="text-[13.5px] text-green-800">{t('partner.shopApprovedHint')}</p>
        </div>
      ) : (
        <>
          {status?.status === 'rejected' && (
            <div className="bg-red-50 border border-red-200 rounded-2xl p-3 flex items-start gap-2">
              <AlertCircle size={16} className="text-red-700 shrink-0 mt-0.5" />
              <p className="text-[12.5px] text-red-800">{status.rejection_reason}</p>
            </div>
          )}
          <div className="bg-white border border-[#e5e2d0] rounded-2xl p-4 flex flex-col gap-3">
            <div>
              <label className="block text-[12px] font-semibold text-[#64748b] mb-1">{t('partner.shopNameLabel')}</label>
              <input value={shopName} onChange={(e) => setShopName(e.target.value)} className="dp2-input text-[13.5px]" />
            </div>
            <div>
              <label className="block text-[12px] font-semibold text-[#64748b] mb-1">{t('partner.shopNameUrLabel')}</label>
              <input value={shopNameUr} onChange={(e) => setShopNameUr(e.target.value)} dir="rtl" className="dp2-input text-[13.5px]" />
            </div>
            <div>
              <label className="block text-[12px] font-semibold text-[#64748b] mb-1">{t('partner.shopTypeLabel')}</label>
              <select value={primaryType} onChange={(e) => setPrimaryType(e.target.value as typeof primaryType)} className="dp2-input text-[13.5px]">
                {SHOP_TYPES.map((k) => <option key={k} value={k}>{t(`sreg.type.${k}`)}</option>)}
              </select>
            </div>
            <div>
              <label className="block text-[12px] font-semibold text-[#64748b] mb-1">{t('sreg.descriptionLabel')}</label>
              <textarea value={description} onChange={(e) => setDescription(e.target.value)} rows={2} className="dp2-input text-[13.5px] resize-none" />
            </div>
            <div>
              <label className="block text-[12px] font-semibold text-[#64748b] mb-1">{t('vr.addressPlaceholder')}</label>
              <input value={location} onChange={(e) => setLocation(e.target.value)} className="dp2-input text-[13.5px]" />
            </div>
            <div>
              <label className="block text-[12px] font-semibold text-[#64748b] mb-1">{t('p.mobileLabel')}</label>
              <input value={ownerMobile} onChange={(e) => setOwnerMobile(e.target.value)} className="dp2-input text-[13.5px]" />
            </div>
            <label className="flex items-center gap-2 cursor-pointer">
              <input type="checkbox" checked={deliveryEnabled} onChange={(e) => setDeliveryEnabled(e.target.checked)} />
              <span className="text-[13px] font-semibold text-[#1e293b]">{t('mk.deliveryEnabledLabel')}</span>
            </label>
            <button onClick={submit} disabled={submitting} className="w-full bg-[#166534] text-white rounded-xl py-3 font-semibold cursor-pointer disabled:opacity-50 flex items-center justify-center gap-2">
              {submitting ? <Loader2 size={16} className="animate-spin" /> : null} {t('partner.submitShopBtn')}
            </button>
          </div>
        </>
      )}
    </div>
  )
}
