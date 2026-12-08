'use client'

import { useEffect, useMemo, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { School, MapPin, Phone, Globe, Search, Navigation } from 'lucide-react'
import { PortalHelp } from '@/components/portal/PortalHelp'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { mapsSearchUrl } from '@/lib/mapsLink'

interface Institute {
  id: string; name: string; name_ur: string | null; description: string | null; description_ur: string | null
  address: string | null; category: string; subjects: string | null; subjects_ur: string | null
  phone: string | null; website: string | null
  district: string | null; city: string | null; institute_type: string; genders_accepted: string
  admission_status: string; certification_body: string | null; verification_status: string
}
interface Course {
  id: string; institute_id: string; course_name: string; course_name_ur: string | null; category: string
  duration: string | null; fee_type: string; fee_amount: string | null
}
const COURSE_CATEGORIES = ['freelancing', 'web_development', 'graphic_design', 'digital_marketing', 'video_editing', 'cyber_security', 'ai_automation', 'ecommerce', 'office_computer', 'spoken_english', 'vocational_trade', 'other']
const DISTRICTS = ['Rawalpindi', 'Attock', 'Chakwal', 'Jhelum', 'Murree', 'Talagang']

// Phase: searchable cross-institute course directory, 2026-12-08. The
// original feature only listed whole institutes with one free-text
// "subjects" line each -- real ask was "search Cyber Security, see every
// institute offering it", which needed real course rows (institute_courses,
// migration 1012) to search over, not a paragraph of prose per institute.
export default function PortalInstitutesPage() {
  const { t, isUrdu } = useLocale()
  const [rows, setRows] = useState<Institute[]>([])
  const [courses, setCourses] = useState<Course[]>([])
  const [loading, setLoading] = useState(true)
  const [query, setQuery] = useState('')
  const [category, setCategory] = useState('')
  const [district, setDistrict] = useState('')

  useEffect(() => {
    const supabase = createClient()
    Promise.all([
      supabase.from('institutes').select('*').order('name'),
      supabase.from('institute_courses').select('*').order('display_order').order('course_name'),
    ]).then(([i, c]) => {
      setRows((i.data ?? []) as Institute[]); setCourses((c.data ?? []) as Course[]); setLoading(false)
    })
  }, [])

  const coursesByInstitute = useMemo(() => {
    const map = new Map<string, Course[]>()
    for (const c of courses) {
      if (category && c.category !== category) continue
      if (query.trim()) {
        const q = query.trim().toLowerCase()
        const name = (isUrdu && c.course_name_ur ? c.course_name_ur : c.course_name).toLowerCase()
        const catLabel = t(`in.ccat.${c.category}`).toLowerCase()
        if (!name.includes(q) && !catLabel.includes(q)) continue
      }
      if (!map.has(c.institute_id)) map.set(c.institute_id, [])
      map.get(c.institute_id)!.push(c)
    }
    return map
  }, [courses, category, query, isUrdu, t])

  const isFiltering = !!(query.trim() || category)
  const filtered = rows.filter((r) => {
    if (district && r.district !== district) return false
    if (isFiltering) return coursesByInstitute.has(r.id)
    return true
  })

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'}>
      <div className="mb-5">
        <h1 className="font-heading text-[14px] font-bold text-dp-primary flex items-center gap-2"><School size={15} className="text-dp-secondary" /> {t('in.title')} <PortalHelp pageKey="institutes" /></h1>
        <p className="font-sans text-[14px] text-dp-on-surface-variant mt-1">{t('in.portalBlurb')}</p>
      </div>

      <div className="flex flex-col sm:flex-row gap-2.5 mb-5">
        <div className="relative flex-1">
          <Search size={15} className="absolute top-1/2 -translate-y-1/2 start-3 text-dp-on-surface-variant" />
          <input value={query} onChange={(e) => setQuery(e.target.value)} placeholder={t('in.searchPlaceholder')} className="input-field ps-9" />
        </div>
        <select value={category} onChange={(e) => setCategory(e.target.value)} className="input-field sm:w-52">
          <option value="">{t('in.allCategories')}</option>
          {COURSE_CATEGORIES.map((c) => <option key={c} value={c}>{t(`in.ccat.${c}`)}</option>)}
        </select>
        <select value={district} onChange={(e) => setDistrict(e.target.value)} className="input-field sm:w-44">
          <option value="">{t('in.allDistricts')}</option>
          {DISTRICTS.map((d) => <option key={d} value={d}>{d}</option>)}
        </select>
      </div>

      {loading ? (
        <p className="font-sans text-[13px] text-dp-on-surface-variant"><LoadingDots /></p>
      ) : filtered.length === 0 ? (
        <p className="font-sans text-[13px] text-dp-on-surface-variant">{isFiltering ? t('in.noCoursesMatch') : t('in.none')}</p>
      ) : (
        <div className="grid sm:grid-cols-2 gap-3">
          {filtered.map((r) => {
            const matched = coursesByInstitute.get(r.id)
            const displayCourses = isFiltering ? matched : courses.filter((c) => c.institute_id === r.id)
            return (
            <div key={r.id} className="bg-white border border-dp-outline-variant rounded-lg p-4">
              <div className="flex items-center gap-2 flex-wrap mb-1">
                <p className="font-sans text-[14px] font-bold text-dp-on-surface">{isUrdu && r.name_ur ? r.name_ur : r.name}</p>
                <span className="text-[9px] font-bold uppercase text-dp-secondary bg-dp-secondary/10 rounded-full px-1.5 py-0.5">{t(`in.type.${r.institute_type}`)}</span>
                {r.district && <span className="text-[9px] font-bold text-dp-on-surface-variant bg-dp-surface-container-high rounded-full px-1.5 py-0.5">{r.district}{r.city ? ` · ${r.city}` : ''}</span>}
                {r.admission_status === 'open' && <span className="text-[9px] font-bold text-emerald-700 bg-emerald-100 rounded-full px-1.5 py-0.5">{t('in.astatus.open')}</span>}
              </div>
              {r.description && <p className="font-sans text-[12.5px] text-dp-on-surface-variant leading-relaxed mb-2">{isUrdu && r.description_ur ? r.description_ur : r.description}</p>}
              {displayCourses && displayCourses.length > 0 && (
                <div className="mb-2">
                  {isFiltering && <p className="font-sans text-[10.5px] font-bold uppercase text-dp-secondary mb-1">{t('in.matchingCourses')}</p>}
                  <div className="flex flex-wrap gap-1.5">
                    {displayCourses.map((c) => (
                      <span key={c.id} className="font-sans text-[11.5px] text-dp-on-surface bg-dp-surface-container-high rounded-lg px-2 py-1">
                        {isUrdu && c.course_name_ur ? c.course_name_ur : c.course_name}
                        {c.fee_type === 'free' && <span className="text-emerald-700 font-semibold"> · {t('in.feetype.free')}</span>}
                      </span>
                    ))}
                  </div>
                </div>
              )}
              <div className="space-y-1">
                {r.address && (
                  <p className="font-sans text-[12px] text-dp-on-surface-variant flex items-center gap-1.5">
                    <MapPin size={12} className="shrink-0" /> {r.address}
                    <a href={mapsSearchUrl(r.name, r.address)} target="_blank" rel="noreferrer" className="text-dp-secondary hover:underline flex items-center gap-1 shrink-0"><Navigation size={11} /></a>
                  </p>
                )}
                {r.phone && <p className="font-sans text-[12px] text-dp-on-surface-variant flex items-center gap-1.5"><Phone size={12} /> <span className="ltr-num">{r.phone}</span></p>}
                {r.website && <a href={r.website} target="_blank" rel="noreferrer" className="font-sans text-[12px] text-dp-secondary hover:underline flex items-center gap-1.5"><Globe size={12} /> {r.website}</a>}
              </div>
            </div>
          )})}
        </div>
      )}
    </div>
  )
}
