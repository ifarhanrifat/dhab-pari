'use client'

// Committee review queue for self-service shop registration (1032) --
// same shape as vehicle-registrations/page.tsx (491's own review
// screen), just without documents: a shop has none of a vehicle's
// regulatory requirements, so this is name/type/location/description,
// approve or reject.

import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { useSystemAccess } from '@/hooks/useSystemAccess'
import { Store, CheckCircle2, XCircle, Phone } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'

interface Request {
  id: string; shop_name: string; shop_name_ur: string | null; primary_type: string
  description: string | null; location: string | null; location_ur: string | null
  owner_mobile: string | null; delivery_enabled: boolean
  status: 'pending' | 'approved' | 'rejected'; rejection_reason: string | null
  created_at: string; reviewed_at: string | null; submitter_name: string; submitter_mobile: string | null
}

export default function AdminShopRegistrationsPage() {
  const { t, isUrdu } = useLocale()
  const access = useSystemAccess()
  const supabase = createClient()

  const [tab, setTab] = useState<'pending' | 'approved' | 'rejected'>('pending')
  const [rows, setRows] = useState<Request[]>([])
  const [loading, setLoading] = useState(true)
  const [expandedId, setExpandedId] = useState<string | null>(null)
  const [rejectReason, setRejectReason] = useState('')
  const [rejectingId, setRejectingId] = useState<string | null>(null)
  const [saving, setSaving] = useState(false)

  const load = async (status: typeof tab) => {
    setLoading(true)
    const { data, error } = await supabase.rpc('admin_list_shop_registrations', { p_status: status })
    if (error) toast.error(friendlyError(error, undefined, isUrdu))
    setRows((data ?? []) as Request[])
    setLoading(false)
  }
  useEffect(() => { load(tab) }, [tab]) // eslint-disable-line react-hooks/exhaustive-deps

  const approve = async (r: Request) => {
    setSaving(true)
    const { error } = await supabase.rpc('admin_approve_shop_registration', { p_request_id: r.id })
    setSaving(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('sreg.approvedToast'))
    setExpandedId(null)
    load(tab)
  }
  const reject = async (r: Request) => {
    if (!rejectReason.trim()) { toast.error(t('sreg.reasonRequiredError')); return }
    setSaving(true)
    const { error } = await supabase.rpc('admin_reject_shop_registration', { p_request_id: r.id, p_reason: rejectReason.trim() })
    setSaving(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    toast.success(t('sreg.rejectedToast'))
    setExpandedId(null); setRejectReason('')
    load(tab)
  }

  if (access.loading) return <div className="text-center py-12 text-dp-on-surface-variant font-sans"><LoadingDots /></div>
  if (!access.canDonorsProjects) {
    return <div className="bg-white rounded-lg border border-dp-outline-variant p-8 text-center"><p className="font-sans text-[14px] text-dp-on-surface-variant">{t('vreg.noAccessMessage')}</p></div>
  }

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'} className="shop-ink-theme">
      <div className="mb-6">
        <h1 className="font-heading text-[14px] font-bold text-dp-primary flex items-center gap-2"><Store size={15} /> {t('sreg.pageTitle')}</h1>
        <p className="font-sans text-[13.5px] text-dp-on-surface-variant mt-1">{t('sreg.pageSubtitle')}</p>
      </div>

      <div className="flex items-center gap-1 bg-dp-surface-container rounded-lg p-1 mb-5 w-fit">
        {(['pending', 'approved', 'rejected'] as const).map((s) => (
          <button key={s} onClick={() => setTab(s)} className={`px-4 py-2 rounded-md text-[11px] font-sans font-semibold cursor-pointer transition-all ${tab === s ? 'bg-white text-dp-primary shadow-sm' : 'text-dp-on-surface-variant'}`}>{t(`vreg.tab.${s}`)}</button>
        ))}
      </div>

      {loading && <p className="font-sans text-[13.5px] text-dp-on-surface-variant"><LoadingDots /></p>}
      {!loading && rows.length === 0 && <p className="font-sans text-[13.5px] text-dp-on-surface-variant">{t('vreg.noResults')}</p>}

      <div className="space-y-3">
        {rows.map((r) => (
          <div key={r.id} className="bg-white border border-dp-outline-variant rounded-lg p-4">
            <button onClick={() => setExpandedId(expandedId === r.id ? null : r.id)} className="w-full text-start cursor-pointer">
              <div className="flex items-start justify-between gap-3 flex-wrap">
                <div>
                  <p className="font-sans text-[14px] font-bold text-dp-on-surface">
                    {isUrdu && r.shop_name_ur ? r.shop_name_ur : r.shop_name} <span className="font-normal text-dp-on-surface-variant">· {t(`sreg.type.${r.primary_type}`)}</span>
                  </p>
                  <p className="font-sans text-[12px] text-dp-on-surface-variant mt-0.5">{t('vreg.submittedByLabel')}: {r.submitter_name}{r.submitter_mobile ? ` · ${r.submitter_mobile}` : ''}</p>
                  <p className="font-sans text-[11.5px] text-dp-on-surface-variant mt-0.5">{new Date(r.created_at).toLocaleDateString('en-GB')}</p>
                </div>
                {r.status === 'rejected' && r.rejection_reason && <p className="font-sans text-[12px] text-dp-error max-w-[200px]">{r.rejection_reason}</p>}
              </div>
            </button>

            {expandedId === r.id && (
              <div className="mt-3 pt-3 border-t border-dp-outline-variant space-y-3">
                <div className="grid grid-cols-2 gap-2 font-sans text-[12.5px]">
                  {r.location && <p className="col-span-2"><span className="text-dp-on-surface-variant">{t('sreg.locationLabel')}:</span> <span className="font-semibold">{isUrdu && r.location_ur ? r.location_ur : r.location}</span></p>}
                  {r.description && <p className="col-span-2"><span className="text-dp-on-surface-variant">{t('sreg.descriptionLabel')}:</span> <span className="font-semibold">{r.description}</span></p>}
                  <p><span className="text-dp-on-surface-variant">{t('mk.deliveryEnabledLabel')}:</span> <span className="font-semibold">{r.delivery_enabled ? t('g.yes') : t('g.no')}</span></p>
                  {r.owner_mobile && <a href={`tel:${r.owner_mobile}`} className="inline-flex items-center gap-1 text-dp-secondary font-semibold"><Phone size={12} /> {r.owner_mobile}</a>}
                </div>

                {r.status === 'pending' && (
                  <>
                    <div className="flex gap-2">
                      <button onClick={() => approve(r)} disabled={saving} className="flex-1 flex items-center justify-center gap-1.5 py-2.5 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary disabled:opacity-50"><CheckCircle2 size={15} /> {t('vreg.approveBtn')}</button>
                      <button onClick={() => setRejectingId(rejectingId === r.id ? null : r.id)} className="flex-1 flex items-center justify-center gap-1.5 py-2.5 border border-dp-error text-dp-error rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-red-50"><XCircle size={15} /> {t('vreg.rejectBtn')}</button>
                    </div>
                    {rejectingId === r.id && (
                      <div className="flex gap-2">
                        <input value={rejectReason} onChange={(e) => setRejectReason(e.target.value)} placeholder={t('vreg.reasonPlaceholder')} className="input-field flex-1" />
                        <button onClick={() => reject(r)} disabled={saving} className="px-3.5 py-2 bg-dp-error text-white rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:opacity-90 disabled:opacity-50">{t('vreg.confirmRejectBtn')}</button>
                      </div>
                    )}
                  </>
                )}
              </div>
            )}
          </div>
        ))}
      </div>
    </div>
  )
}
