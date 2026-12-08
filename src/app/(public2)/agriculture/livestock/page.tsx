'use client'

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { createClient } from '@/lib/supabase/client'
import { PawPrint, ArrowLeft, Clock, ShieldCheck, ShoppingBag } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { AgHelpCenterCard, type AgHelpCenter } from '@/components/public/AgHelpCenterCard'

interface Guide {
  id: string; animal: string; animal_ur: string; topic_name: string; topic_name_ur: string
  details: string | null; details_ur: string | null; timing: string | null; timing_ur: string | null
  care_tips: string | null; care_tips_ur: string | null; photo_url: string | null; photo_credit: string | null
}
type Center = AgHelpCenter

// Phase 3 of the "Village OS" feature set, 2026-10-02. Same scope
// discipline as the rest of the hub: health/vaccination/feed awareness and
// real vet contacts, no livestock marketplace or buyer-matching -- buying
// and selling animals already has a real home (Classifieds' 'animals'
// category), linked below instead of duplicated here.
export default function LivestockPage() {
  const { t, isUrdu } = useLocale()
  const [guides, setGuides] = useState<Guide[]>([])
  const [centers, setCenters] = useState<Center[]>([])
  const [loading, setLoading] = useState(true)
  const [activeAnimal, setActiveAnimal] = useState<string | null>(null)

  useEffect(() => {
    const supabase = createClient()
    Promise.all([
      supabase.from('ag_livestock_guides').select('*').order('animal').order('display_order'),
      supabase.from('ag_help_centers').select('id, name, name_ur, what_they_offer, what_they_offer_ur, phone, address, address_ur').eq('category', 'livestock').order('display_order').order('name'),
    ]).then(([g, c]) => {
      setGuides((g.data ?? []) as Guide[]); setCenters((c.data ?? []) as Center[]); setLoading(false)
    })
  }, [])

  const animals = Array.from(new Set(guides.map((g) => g.animal)))
  const filtered = activeAnimal ? guides.filter((g) => g.animal === activeAnimal) : guides

  return (
    <div className="max-w-[900px] mx-auto py-10" dir={isUrdu ? 'rtl' : 'ltr'} style={isUrdu ? { fontFamily: 'var(--font-urdu-ui)' } : undefined}>
      <Link href="/agriculture" className="inline-flex items-center gap-1.5 font-sans text-[14px] text-dp2-primary-dark hover:underline mb-4"><ArrowLeft size={14} className={isUrdu ? 'rotate-180' : ''} /> {t('ag.pageTitle')}</Link>
      <div className="flex items-center gap-2.5 mb-1.5">
        <PawPrint size={26} className="text-amber-700" />
        <h1 className="font-heading text-[20px] md:text-[21px] font-bold text-dp2-primary">{t('agh.livestockTitle')}</h1>
      </div>
      <p className="font-sans text-[15px] text-slate-500 mb-6">{t('agh.livestockIntro')}</p>

      <Link href="/classifieds" className="flex items-center justify-between gap-3 bg-white border-2 border-dp2-primary-dark/30 rounded-2xl p-4 mb-6 hover:border-dp2-primary-dark transition-all">
        <div className="flex items-center gap-3"><ShoppingBag size={20} className="text-dp2-primary-dark" /><span className="font-sans text-[15px] font-semibold text-slate-800">{t('agh.buySellAnimalsPointer')}</span></div>
      </Link>

      {loading ? (
        <div className="text-center py-12 text-slate-500"><LoadingDots /></div>
      ) : (
        <>
          {animals.length > 1 && (
            <div className="flex flex-wrap gap-2 mb-6">
              <button onClick={() => setActiveAnimal(null)} className={`px-4 py-1.5 rounded-full font-sans text-[14px] font-semibold cursor-pointer transition-all ${!activeAnimal ? 'bg-dp2-primary text-white' : 'bg-white border border-dp2-card-border text-slate-500 hover:border-dp2-primary'}`}>{t('agh.allAnimals')}</button>
              {animals.map((a) => {
                const label = guides.find((g) => g.animal === a)
                return (
                  <button key={a} onClick={() => setActiveAnimal(a)} className={`px-4 py-1.5 rounded-full font-sans text-[14px] font-semibold cursor-pointer transition-all ${activeAnimal === a ? 'bg-dp2-primary text-white' : 'bg-white border border-dp2-card-border text-slate-500 hover:border-dp2-primary'}`}>
                    {isUrdu ? label?.animal_ur : a}
                  </button>
                )
              })}
            </div>
          )}

          {filtered.length === 0 ? (
            <p className="text-center py-12 text-slate-500 font-sans text-[15px] bg-white border border-dp2-card-border rounded-2xl mb-8">{t('agh.noneFound')}</p>
          ) : (
            <div className="space-y-4 mb-8">
              {filtered.map((g) => (
                <div key={g.id} className="bg-white border border-dp2-card-border rounded-2xl p-5">
                  {g.photo_url && (
                    <div className="mb-3 -mx-5 -mt-5">
                      {/* eslint-disable-next-line @next/next/no-img-element */}
                      <img src={g.photo_url} alt={isUrdu ? g.topic_name_ur : g.topic_name} className="w-full h-44 object-cover rounded-t-2xl" loading="lazy" />
                      {g.photo_credit && <p className="font-sans text-[10.5px] text-slate-400 text-right px-3 pt-1">{t('agh.photoCredit')}: {g.photo_credit}</p>}
                    </div>
                  )}
                  <span className="text-[11.5px] font-bold px-2 py-0.5 rounded-full bg-emerald-100 text-emerald-700 uppercase">{isUrdu ? g.animal_ur : g.animal}</span>
                  <h3 className="font-heading text-[15px] font-bold text-slate-800 mt-1.5 mb-3">{isUrdu ? g.topic_name_ur : g.topic_name}</h3>
                  {(isUrdu ? g.details_ur : g.details) && (
                    <div className="mb-3">
                      <p className="font-sans text-[13px] font-bold text-slate-500 uppercase tracking-wide mb-1">{t('agh.detailsLabel')}</p>
                      <p className="font-sans text-[15px] text-slate-800 leading-relaxed">{isUrdu ? g.details_ur : g.details}</p>
                    </div>
                  )}
                  {(isUrdu ? g.timing_ur : g.timing) && (
                    <div className="flex gap-2.5 mb-3">
                      <Clock size={16} className="text-sky-600 shrink-0 mt-0.5" />
                      <div>
                        <p className="font-sans text-[13px] font-bold text-slate-500 uppercase tracking-wide mb-1">{t('agh.timingLabel')}</p>
                        <p className="font-sans text-[15px] text-slate-800 leading-relaxed">{isUrdu ? g.timing_ur : g.timing}</p>
                      </div>
                    </div>
                  )}
                  {(isUrdu ? g.care_tips_ur : g.care_tips) && (
                    <div className="flex gap-2.5">
                      <ShieldCheck size={16} className="text-emerald-600 shrink-0 mt-0.5" />
                      <div>
                        <p className="font-sans text-[13px] font-bold text-slate-500 uppercase tracking-wide mb-1">{t('agh.careTipsLabel')}</p>
                        <p className="font-sans text-[15px] text-slate-800 leading-relaxed">{isUrdu ? g.care_tips_ur : g.care_tips}</p>
                      </div>
                    </div>
                  )}
                </div>
              ))}
            </div>
          )}

          <h2 className="font-heading text-[17px] md:text-[21px] font-bold text-slate-800 mb-4">{t('agh.centersTitle')}</h2>
          {centers.length === 0 ? (
            <p className="text-center py-12 text-slate-500 font-sans text-[15px] bg-white border border-dp2-card-border rounded-2xl">{t('agh.noneFound')}</p>
          ) : (
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
              {centers.map((c) => <AgHelpCenterCard key={c.id} center={c} />)}
            </div>
          )}
        </>
      )}
    </div>
  )
}
