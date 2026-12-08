'use client'

// Diamond-tier perk, 2026-12-08: a donor who has reached the Diamond
// (or honorary Royal Patron) badge can apply for committee membership --
// same "badge-gated page" shape as propose-project/submit-blog use for
// their own tier gates. This only ever creates an application the
// committee reviews (see /admin/members) -- never a login or a public
// roster entry by itself.

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { createClient } from '@/lib/supabase/client'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { Lock, Gem, Clock, CheckCircle } from 'lucide-react'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { DonorBadge } from '@/components/public/DonorBadge'
import { type DonorBadgeTier } from '@/lib/donorBadges'
import { PortalHelp } from '@/components/portal/PortalHelp'

interface Application { id: string; status: string; message: string; created_at: string }

export default function ApplyCommitteePage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const [tier, setTier] = useState<DonorBadgeTier | null | undefined>(undefined)
  const [application, setApplication] = useState<Application | null | undefined>(undefined)
  const [message, setMessage] = useState('')
  const [saving, setSaving] = useState(false)

  const load = async () => {
    if (!user) return
    const supabase = createClient()
    supabase.rpc('donor_badge_tier', { p_portal_user_id: user.id }).then(({ data }) => setTier((data ?? null) as DonorBadgeTier | null))
    const { data } = await supabase.from('committee_membership_applications')
      .select('id, status, message, created_at').eq('portal_user_id', user.id)
      .order('created_at', { ascending: false }).limit(1).maybeSingle()
    setApplication((data as Application | null) ?? null)
  }
  useEffect(() => { load() }, [user])

  const submit = async () => {
    if (!user || !message.trim()) return
    setSaving(true)
    const { error } = await createClient().from('committee_membership_applications').insert({
      portal_user_id: user.id, message: message.trim(),
    })
    setSaving(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('cma.submitted'))
    setMessage('')
    load()
  }

  if (userLoading || tier === undefined || application === undefined) {
    return <div className="text-center py-12 text-dp-on-surface-variant font-sans">{t('action.loading', 'Loading...')}</div>
  }

  if (!(tier === 'ocean' || tier === 'wellspring')) {
    return (
      <div className="max-w-lg" dir={isUrdu ? 'rtl' : 'ltr'} style={isUrdu ? { fontFamily: 'var(--font-urdu-ui)' } : undefined}>
        <div className="bg-white border border-dp-outline-variant rounded-lg p-8 text-center">
          <Lock size={28} className="text-dp-on-surface-variant mx-auto mb-3" />
          <h1 className="font-heading text-[14px] font-bold text-dp-primary mb-2">{t('cma.badgeRequiredTitle')}</h1>
          <p className="font-sans text-[14px] text-dp-on-surface-variant leading-relaxed mb-5">{t('cma.badgeRequiredBody')}</p>
          <Link href="/portal/statement" className="inline-block px-5 py-2.5 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold hover:bg-dp-primary transition-colors">
            {t('cma.badgeRequiredCta')}
          </Link>
        </div>
      </div>
    )
  }

  return (
    <div className="max-w-lg" dir={isUrdu ? 'rtl' : 'ltr'} style={isUrdu ? { fontFamily: 'var(--font-urdu-ui)' } : undefined}>
      <div className="mb-6">
        <h1 className="font-heading text-[14px] font-bold text-dp-primary flex items-center gap-2"><Gem size={15} className="text-cyan-600" /> {t('cma.pageTitle')} <PortalHelp pageKey="badges" /></h1>
        <p className="font-sans text-[14px] text-dp-on-surface-variant mt-1">{t('cma.subtitle')}</p>
        <div className="mt-2"><DonorBadge tier={tier} isUrdu={isUrdu} /></div>
      </div>

      {application?.status === 'pending' ? (
        <div className="bg-amber-50 border border-amber-200 rounded-lg p-5 flex items-start gap-3">
          <Clock size={20} className="text-amber-600 shrink-0 mt-0.5" />
          <div>
            <p className="font-heading text-[14px] font-bold text-amber-800">{t('cma.pendingTitle')}</p>
            <p className="font-sans text-[13.5px] text-amber-700 mt-0.5 leading-relaxed">{t('cma.pendingBody')}</p>
          </div>
        </div>
      ) : application?.status === 'approved' ? (
        <div className="bg-emerald-50 border border-emerald-200 rounded-lg p-5 flex items-start gap-3">
          <CheckCircle size={20} className="text-emerald-600 shrink-0 mt-0.5" />
          <div>
            <p className="font-heading text-[14px] font-bold text-emerald-800">{t('cma.approvedTitle')}</p>
            <p className="font-sans text-[13.5px] text-emerald-700 mt-0.5 leading-relaxed">{t('cma.approvedBody')}</p>
          </div>
        </div>
      ) : (
        <div className="bg-white border border-dp-outline-variant rounded-lg p-6 space-y-4">
          {application?.status === 'rejected' && (
            <p className="font-sans text-[13px] text-dp-on-surface-variant">{t('cma.rejectedBody')}</p>
          )}
          <div>
            <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-2">{t('cma.messageLabel')}</label>
            <textarea
              value={message} onChange={(e) => setMessage(e.target.value)} rows={5}
              placeholder={t('cma.messagePlaceholder')}
              className="input-field resize-none"
            />
          </div>
          <button
            onClick={submit} disabled={saving || !message.trim()}
            className="w-full bg-dp-secondary text-white py-3 rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all disabled:opacity-50"
          >
            {t('cma.submitBtn')}
          </button>
        </div>
      )}
    </div>
  )
}
