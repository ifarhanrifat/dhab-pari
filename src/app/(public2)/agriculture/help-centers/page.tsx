'use client'

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { createClient } from '@/lib/supabase/client'
import { Building2, ArrowLeft } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { AgHelpCenterCard, type AgHelpCenter } from '@/components/public/AgHelpCenterCard'

type Center = AgHelpCenter

// Phase 3 of the "Village OS" feature set, 2026-10-02. Agriculture
// Extension, OFWM, BARI, Soil & Water Testing Lab -- plain-language "what
// they actually do" cards, not department jargon, with real contact info
// (verified against the live government source at data-entry time, not
// assumed).
export default function AgricultureHelpCentersPage() {
  const { t, isUrdu } = useLocale()
  const [centers, setCenters] = useState<Center[]>([])
  const [loading, setLoading] = useState(true)

  useEffect(() => {
    // Livestock/veterinary centers show on the dedicated Livestock page
    // instead, so the same contact never appears twice.
    createClient().from('ag_help_centers').select('*').eq('category', 'agriculture').order('display_order').order('name')
      .then(({ data }) => { setCenters((data ?? []) as Center[]); setLoading(false) })
  }, [])

  return (
    <div className="max-w-[900px] mx-auto py-10" dir={isUrdu ? 'rtl' : 'ltr'} style={isUrdu ? { fontFamily: 'var(--font-urdu-ui)' } : undefined}>
      <Link href="/agriculture" className="inline-flex items-center gap-1.5 font-sans text-[14px] text-dp2-primary-dark hover:underline mb-4"><ArrowLeft size={14} className={isUrdu ? 'rotate-180' : ''} /> {t('ag.pageTitle')}</Link>
      <div className="flex items-center gap-2.5 mb-1.5">
        <Building2 size={26} className="text-dp2-primary" />
        <h1 className="font-heading text-[20px] md:text-[21px] font-bold text-dp2-primary">{t('agh.centersTitle')}</h1>
      </div>
      <p className="font-sans text-[15px] text-slate-500 mb-6">{t('agh.centersIntro')}</p>

      {loading ? (
        <div className="text-center py-12 text-slate-500"><LoadingDots /></div>
      ) : centers.length === 0 ? (
        <p className="text-center py-16 text-slate-500 font-sans text-[15px] bg-white border border-dp2-card-border rounded-2xl">{t('agh.noneFound')}</p>
      ) : (
        <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
          {centers.map((c) => <AgHelpCenterCard key={c.id} center={c} />)}
        </div>
      )}
    </div>
  )
}
