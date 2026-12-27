'use client'

// Dec 24 review, Plan 3, item 3.3: "move details editor to a fleet
// settings page." The payment-details editor (bank/Easypaisa/JazzCash
// account info + logo riders see at checkout) used to live inside the
// Cash tab, mixed in with day-to-day cash operations it has nothing to
// do with — this is an identity-level, owner-only edit, same
// discipline as migration 950's own comment on it. fleet/cash/page.tsx
// still shows a read-only summary with a link here; this page is now
// the only place that can actually change it.

import Link from 'next/link'
import { useEffect, useState } from 'react'
import { ChevronLeft, Landmark, Clock } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { FleetPanel, FleetPanelHead, FleetPanelBody, FleetNoAccess } from '@/components/portal/FleetPanel'
import { ImageUpload } from '@/components/admin/ImageUpload'

interface FleetPaymentInfo {
  name: string; logo_url: string | null; bank_account_title: string | null; bank_name: string | null; bank_account_number: string | null
  easypaisa_number: string | null; easypaisa_account_title: string | null; jazzcash_number: string | null; jazzcash_account_title: string | null
}

export default function FleetSettingsPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [fleetId, setFleetId] = useState<string | null>(null)
  const [isOwner, setIsOwner] = useState(false)
  const [bankTitle, setBankTitle] = useState('')
  const [bankName, setBankName] = useState('')
  const [bankNumber, setBankNumber] = useState('')
  const [easypaisaNumber, setEasypaisaNumber] = useState('')
  const [easypaisaTitle, setEasypaisaTitle] = useState('')
  const [jazzcashNumber, setJazzcashNumber] = useState('')
  const [jazzcashTitle, setJazzcashTitle] = useState('')
  const [logoUrl, setLogoUrl] = useState('')
  const [saving, setSaving] = useState(false)
  // G6, Dec 27 fix order: how long a counter can still sell a seat on
  // a trip that was due to depart but hasn't started yet, past its
  // scheduled departure time. Was a borrowed global default (15
  // minutes, meant for a different purpose) with no owner control at
  // all -- now a real per-fleet setting, default 30.
  const [cutoffMinutes, setCutoffMinutes] = useState(30)
  const [savingCutoff, setSavingCutoff] = useState(false)

  const load = async () => {
    const { data: mine } = await supabase.rpc('my_managed_fleet')
    const f = mine as { fleet_id: string; is_owner: boolean } | null
    setFleetId(f?.fleet_id ?? null)
    setIsOwner(f?.is_owner ?? false)
    if (f?.fleet_id && f.is_owner) {
      const { data: pay } = await supabase.rpc('fleet_payment_info', { p_fleet_id: f.fleet_id })
      const p = pay as FleetPaymentInfo | null
      if (p) {
        setBankTitle(p.bank_account_title ?? ''); setBankName(p.bank_name ?? ''); setBankNumber(p.bank_account_number ?? '')
        setEasypaisaNumber(p.easypaisa_number ?? ''); setEasypaisaTitle(p.easypaisa_account_title ?? '')
        setJazzcashNumber(p.jazzcash_number ?? ''); setJazzcashTitle(p.jazzcash_account_title ?? '')
        setLogoUrl(p.logo_url ?? '')
      }
      const { data: fleetRow } = await supabase.from('fleets').select('counter_sale_grace_minutes').eq('id', f.fleet_id).single()
      if (fleetRow) setCutoffMinutes((fleetRow as { counter_sale_grace_minutes: number }).counter_sale_grace_minutes)
    }
    setLoading(false)
  }

  useEffect(() => {
    if (!user) return
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  const savePaymentInfo = async () => {
    if (!fleetId) return
    setSaving(true)
    const { error } = await supabase.rpc('set_fleet_payment_info', {
      p_fleet_id: fleetId, p_bank_account_title: bankTitle || null, p_bank_name: bankName || null, p_bank_account_number: bankNumber || null,
      p_easypaisa_number: easypaisaNumber || null, p_easypaisa_account_title: easypaisaTitle || null, p_logo_url: logoUrl || null,
      p_jazzcash_number: jazzcashNumber || null, p_jazzcash_account_title: jazzcashTitle || null,
    })
    setSaving(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.paymentInfoSavedToast'))
  }

  const saveCutoff = async () => {
    if (!fleetId) return
    setSavingCutoff(true)
    const { error } = await supabase.rpc('set_fleet_sale_cutoff', { p_fleet_id: fleetId, p_grace_minutes: cutoffMinutes })
    setSavingCutoff(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.paymentInfoSavedToast'))
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (!fleetId) return <p className="font-sans text-[13px] text-[#64748b] text-center py-12">{t('mv.noFleetYetHint')}</p>
  if (!isOwner) return <FleetNoAccess heading={t('mv.noAccessHeading')} reason={t('mv.ownerOnlySectionHint')} backHref="/portal/fleet" backLabel={t('mv.backToBoardBtn')} />

  return (
    <div className="flex flex-col gap-3">
      <div className="flex items-center gap-2">
        <Link href="/portal/fleet" aria-label={t('g.back')} className="shrink-0 w-8 h-8 rounded-full flex items-center justify-center text-[#334155]">
          <ChevronLeft size={18} className={isUrdu ? 'rotate-180' : ''} />
        </Link>
        <h1 className="font-bold text-[20px] sm:text-[22px] text-dp-primary truncate">{t('mv.fleetSettingsHeading')}</h1>
      </div>

      <FleetPanel>
        <FleetPanelHead icon={<Landmark size={14} />} title={t('mv.paymentDetailsHeading')} description={t('mv.panelDesc.paymentDetails')} />
        <FleetPanelBody className="flex flex-col gap-2.5">
          <ImageUpload bucket="images" currentUrl={logoUrl || undefined} onUpload={setLogoUrl} label={t('mv.busServiceLogoLabel')} />
          <input value={bankName} onChange={(e) => setBankName(e.target.value)} placeholder={t('mv.bankNameLabel')} className="input-field text-[13px]" />
          <input value={bankNumber} onChange={(e) => setBankNumber(e.target.value)} placeholder={t('mv.bankAccountNumberLabel')} className="input-field text-[13px] ltr-num" />
          <input value={bankTitle} onChange={(e) => setBankTitle(e.target.value)} placeholder={t('mv.bankAccountTitleLabel')} className="input-field text-[13px]" />
          <input value={easypaisaNumber} onChange={(e) => setEasypaisaNumber(e.target.value)} placeholder={t('mv.easypaisaNumberLabel')} className="input-field text-[13px] ltr-num" />
          <input value={easypaisaTitle} onChange={(e) => setEasypaisaTitle(e.target.value)} placeholder={t('mv.easypaisaAccountTitleLabel')} className="input-field text-[13px]" />
          <input value={jazzcashNumber} onChange={(e) => setJazzcashNumber(e.target.value)} placeholder={t('mv.jazzcashNumberLabel')} className="input-field text-[13px] ltr-num" />
          <input value={jazzcashTitle} onChange={(e) => setJazzcashTitle(e.target.value)} placeholder={t('mv.jazzcashAccountTitleLabel')} className="input-field text-[13px]" />
          <button onClick={savePaymentInfo} disabled={saving} className="py-2 rounded-lg bg-[#166534] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">{saving ? t('action.saving') : t('action.save')}</button>
        </FleetPanelBody>
      </FleetPanel>

      <FleetPanel>
        <FleetPanelHead icon={<Clock size={14} />} title={t('mv.saleCutoffHeading')} description={t('mv.saleCutoffDesc')} />
        <FleetPanelBody className="flex flex-col gap-2.5">
          <input type="number" min={0} max={1440} value={cutoffMinutes} onChange={(e) => setCutoffMinutes(Number(e.target.value))}
            className="input-field text-[13px] ltr-num" />
          <button onClick={saveCutoff} disabled={savingCutoff} className="py-2 rounded-lg bg-[#166534] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">{savingCutoff ? t('action.saving') : t('action.save')}</button>
        </FleetPanelBody>
      </FleetPanel>
    </div>
  )
}
