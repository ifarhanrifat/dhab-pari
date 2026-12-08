'use client'

// Institute directory (migration 331), extended with per-course structure
// (migration 1012) -- a search across institutes by course name/category
// needed real course rows, not one free-text "subjects" field per
// institute. No moderation queue on institutes themselves: only staff
// write this, same trust level as sectors or service_items.
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { School, Plus, Pencil, Trash2, X, ChevronDown, ChevronUp, BookOpen } from 'lucide-react'
import { ConfirmDialog } from '@/components/admin/ConfirmDialog'
import { LoadingDots } from '@/components/shared/LoadingDots'

interface Institute {
  id: string; name: string; name_ur: string | null; description: string | null; description_ur: string | null
  address: string | null; category: string; subjects: string | null; subjects_ur: string | null
  phone: string | null; website: string | null; is_active: boolean
  district: string | null; city: string | null; institute_type: string; genders_accepted: string
  admission_status: string; certification_body: string | null; last_verified_at: string
  verification_status: string; source_note: string | null
}
interface Course {
  id: string; institute_id: string; course_name: string; course_name_ur: string | null; category: string
  duration: string | null; fee_type: string; fee_amount: string | null; display_order: number; is_active: boolean
}

const empty = {
  name: '', name_ur: '', description: '', description_ur: '', address: '', category: 'vocational', subjects: '', subjects_ur: '',
  phone: '', website: '', is_active: true, district: '', city: '', institute_type: 'private', genders_accepted: 'both',
  admission_status: 'unconfirmed', certification_body: '', last_verified_at: new Date().toISOString().slice(0, 10),
  verification_status: 'pending', source_note: '',
}
const emptyCourse = { course_name: '', course_name_ur: '', category: 'other', duration: '', fee_type: 'paid', fee_amount: '', display_order: 0, is_active: true }
const CATEGORIES = ['freelancing', 'vocational', 'academic', 'other']
const DISTRICTS = ['Rawalpindi', 'Attock', 'Chakwal', 'Jhelum', 'Murree', 'Talagang']
const INSTITUTE_TYPES = ['government', 'private', 'ngo']
const GENDERS = ['male', 'female', 'both']
const ADMISSION_STATUSES = ['open', 'upcoming', 'closed', 'unconfirmed']
const COURSE_CATEGORIES = ['freelancing', 'web_development', 'graphic_design', 'digital_marketing', 'video_editing', 'cyber_security', 'ai_automation', 'ecommerce', 'office_computer', 'spoken_english', 'vocational_trade', 'other']
const isStale = (dateStr: string) => (Date.now() - new Date(dateStr).getTime()) / 86400000 > 90

export default function InstitutesPage() {
  const { t, isUrdu } = useLocale()
  const supabase = createClient()
  const [rows, setRows] = useState<Institute[]>([])
  const [courses, setCourses] = useState<Course[]>([])
  const [loading, setLoading] = useState(true)
  const [showForm, setShowForm] = useState(false)
  const [editing, setEditing] = useState<string | null>(null)
  const [form, setForm] = useState(empty)
  const [saving, setSaving] = useState(false)
  const [confirmDeleteId, setConfirmDeleteId] = useState<string | null>(null)
  const [expanded, setExpanded] = useState<string | null>(null)
  const [courseForm, setCourseForm] = useState(emptyCourse)
  const [showCourseForm, setShowCourseForm] = useState(false)
  const [editingCourse, setEditingCourse] = useState<string | null>(null)
  const [courseInstituteId, setCourseInstituteId] = useState<string | null>(null)

  const load = async () => {
    const [{ data: institutesData }, { data: coursesData }] = await Promise.all([
      supabase.from('institutes').select('*').order('name'),
      supabase.from('institute_courses').select('*').order('display_order').order('course_name'),
    ])
    setRows((institutesData ?? []) as Institute[])
    setCourses((coursesData ?? []) as Course[])
    setLoading(false)
  }
  useEffect(() => { load() }, []) // eslint-disable-line react-hooks/exhaustive-deps

  const edit = (r: Institute) => {
    setForm({
      name: r.name, name_ur: r.name_ur ?? '', description: r.description ?? '', description_ur: r.description_ur ?? '',
      address: r.address ?? '', category: r.category, subjects: r.subjects ?? '', subjects_ur: r.subjects_ur ?? '',
      phone: r.phone ?? '', website: r.website ?? '', is_active: r.is_active,
      district: r.district ?? '', city: r.city ?? '', institute_type: r.institute_type, genders_accepted: r.genders_accepted,
      admission_status: r.admission_status, certification_body: r.certification_body ?? '', last_verified_at: r.last_verified_at,
      verification_status: r.verification_status, source_note: r.source_note ?? '',
    })
    setEditing(r.id)
    setShowForm(true)
  }

  const save = async () => {
    if (!form.name.trim()) { toast.error(t('in.nameRequired')); return }
    setSaving(true)
    const payload = {
      name: form.name.trim(), name_ur: form.name_ur.trim() || null,
      description: form.description.trim() || null, description_ur: form.description_ur.trim() || null,
      address: form.address.trim() || null, category: form.category,
      subjects: form.subjects.trim() || null, subjects_ur: form.subjects_ur.trim() || null,
      phone: form.phone.trim() || null, website: form.website.trim() || null, is_active: form.is_active,
      district: form.district.trim() || null, city: form.city.trim() || null, institute_type: form.institute_type,
      genders_accepted: form.genders_accepted, admission_status: form.admission_status,
      certification_body: form.certification_body.trim() || null, last_verified_at: form.last_verified_at,
      verification_status: form.verification_status, source_note: form.source_note.trim() || null,
    }
    const { error } = editing
      ? await supabase.from('institutes').update(payload).eq('id', editing)
      : await supabase.from('institutes').insert(payload)
    setSaving(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('in.saved'))
    setForm(empty); setEditing(null); setShowForm(false)
    load()
  }

  const remove = async () => {
    if (!confirmDeleteId) return
    const { error } = await supabase.from('institutes').delete().eq('id', confirmDeleteId)
    setConfirmDeleteId(null)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('in.deleted'))
    load()
  }

  const markVerifiedToday = async (id: string) => {
    await supabase.from('institutes').update({ last_verified_at: new Date().toISOString().slice(0, 10), verification_status: 'verified' }).eq('id', id)
    toast.success(t('agh.markedVerified')); load()
  }

  const openCourseForm = (instituteId: string, c?: Course) => {
    setCourseInstituteId(instituteId)
    if (c) {
      setCourseForm({ course_name: c.course_name, course_name_ur: c.course_name_ur ?? '', category: c.category, duration: c.duration ?? '', fee_type: c.fee_type, fee_amount: c.fee_amount ?? '', display_order: c.display_order, is_active: c.is_active })
      setEditingCourse(c.id)
    } else {
      setCourseForm(emptyCourse)
      setEditingCourse(null)
    }
    setShowCourseForm(true)
  }

  const saveCourse = async () => {
    if (!courseForm.course_name.trim() || !courseInstituteId) { toast.error(t('in.nameRequired')); return }
    const payload = { ...courseForm, course_name: courseForm.course_name.trim(), course_name_ur: courseForm.course_name_ur.trim() || null, duration: courseForm.duration.trim() || null, fee_amount: courseForm.fee_amount.trim() || null, institute_id: courseInstituteId }
    const { error } = editingCourse
      ? await supabase.from('institute_courses').update(payload).eq('id', editingCourse)
      : await supabase.from('institute_courses').insert(payload)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('in.saved'))
    setShowCourseForm(false); setEditingCourse(null); setCourseInstituteId(null); setCourseForm(emptyCourse)
    load()
  }

  const removeCourse = async (id: string) => {
    if (!confirm(t('agh.confirmDelete'))) return
    await supabase.from('institute_courses').delete().eq('id', id)
    toast.success(t('in.deleted')); load()
  }

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'}>
      <div className="mb-6 flex items-start justify-between gap-4 flex-wrap">
        <div>
          <h1 className="font-heading text-[14px] font-bold text-dp-primary flex items-center gap-2.5">
            <School size={15} className="text-dp-secondary" /> {t('in.title')}
          </h1>
          <p className="font-sans text-[13.5px] text-dp-on-surface-variant mt-1.5 leading-relaxed">{t('in.blurb')}</p>
        </div>
        <button onClick={() => { setForm(empty); setEditing(null); setShowForm(true) }} className="flex items-center gap-1.5 bg-dp-secondary text-white px-4 py-2.5 rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all">
          <Plus size={15} /> {t('in.newInstitute')}
        </button>
      </div>

      {loading && <div className="text-center py-12 text-dp-on-surface-variant"><LoadingDots /></div>}
      {!loading && rows.length === 0 && <div className="text-center py-12 text-dp-on-surface-variant">{t('in.none')}</div>}

      <div className="space-y-2.5">
        {rows.map((r) => {
          const rowCourses = courses.filter((c) => c.institute_id === r.id)
          const isExpanded = expanded === r.id
          return (
          <div key={r.id} className="bg-white border border-dp-outline-variant rounded-lg p-4">
            <div className="flex items-start justify-between gap-3">
              <div className="min-w-0">
                <div className="flex items-center gap-2 flex-wrap">
                  <p className="font-sans text-[14.5px] font-bold text-dp-on-surface">{r.name}</p>
                  <span className="text-[10px] font-bold uppercase text-dp-secondary bg-dp-secondary/10 rounded-full px-2 py-0.5">{t(`in.type.${r.institute_type}`)}</span>
                  {r.district && <span className="text-[10px] font-bold text-dp-on-surface-variant bg-dp-surface-container-high rounded-full px-2 py-0.5">{r.district}{r.city ? ` · ${r.city}` : ''}</span>}
                  <span className={`text-[10px] font-bold rounded-full px-2 py-0.5 ${r.verification_status === 'verified' ? 'text-emerald-700 bg-emerald-100' : 'text-amber-700 bg-amber-100'}`}>{t(`in.vstatus.${r.verification_status}`)}</span>
                  {!r.is_active && <span className="text-[10px] font-bold text-dp-error bg-dp-error/10 rounded-full px-2 py-0.5">{t('g.inactive')}</span>}
                </div>
                {r.subjects && <p className="font-sans text-[12.5px] text-dp-secondary font-semibold mt-1">{isUrdu && r.subjects_ur ? r.subjects_ur : r.subjects}</p>}
                <p className="font-sans text-[12px] text-dp-on-surface-variant mt-1">{[r.address, r.phone, r.website].filter(Boolean).join(' · ')}</p>
                <p className={`font-sans text-[11.5px] mt-1 ${isStale(r.last_verified_at) ? 'text-amber-600 font-semibold' : 'text-dp-on-surface-variant'}`}>{t('agh.lastVerified')}: <span className="ltr-num">{r.last_verified_at}</span>{isStale(r.last_verified_at) ? ` — ${t('agh.staleWarning')}` : ''}</p>
                {r.source_note && <p className="font-sans text-[11.5px] text-dp-on-surface-variant italic mt-1">{r.source_note}</p>}
              </div>
              <div className="flex items-center gap-1 shrink-0">
                <button onClick={() => markVerifiedToday(r.id)} className="px-2.5 py-1.5 text-[11px] font-sans font-semibold text-emerald-700 border border-emerald-200 rounded-lg cursor-pointer hover:bg-emerald-50">{t('agh.verifyToday')}</button>
                <button onClick={() => edit(r)} className="p-2 text-dp-on-surface-variant hover:text-dp-secondary cursor-pointer"><Pencil size={15} /></button>
                <button onClick={() => setConfirmDeleteId(r.id)} className="p-2 text-dp-error hover:bg-dp-error/10 rounded-lg cursor-pointer"><Trash2 size={15} /></button>
              </div>
            </div>
            <button onClick={() => setExpanded(isExpanded ? null : r.id)} className="flex items-center gap-1.5 mt-2.5 font-sans text-[12px] font-semibold text-dp-secondary cursor-pointer">
              <BookOpen size={13} /> {t('in.courses')} ({rowCourses.length}) {isExpanded ? <ChevronUp size={13} /> : <ChevronDown size={13} />}
            </button>
            {isExpanded && (
              <div className="mt-3 pt-3 border-t border-dp-outline-variant space-y-2">
                {rowCourses.map((c) => (
                  <div key={c.id} className="flex items-center justify-between gap-2 bg-dp-surface-container-high/50 rounded-lg px-3 py-2">
                    <div className="min-w-0">
                      <p className="font-sans text-[13px] font-semibold text-dp-on-surface">{c.course_name} <span className="text-[10px] font-bold uppercase text-dp-on-surface-variant">· {t(`in.ccat.${c.category}`)}</span></p>
                      <p className="font-sans text-[11.5px] text-dp-on-surface-variant">{[c.duration, t(`in.feetype.${c.fee_type}`), c.fee_amount].filter(Boolean).join(' · ')}</p>
                    </div>
                    <div className="flex items-center gap-1 shrink-0">
                      <button onClick={() => openCourseForm(r.id, c)} className="p-1.5 text-dp-on-surface-variant hover:text-dp-secondary cursor-pointer"><Pencil size={13} /></button>
                      <button onClick={() => removeCourse(c.id)} className="p-1.5 text-dp-error hover:bg-dp-error/10 rounded-lg cursor-pointer"><Trash2 size={13} /></button>
                    </div>
                  </div>
                ))}
                <button onClick={() => openCourseForm(r.id)} className="flex items-center gap-1.5 font-sans text-[12px] font-semibold text-dp-secondary cursor-pointer"><Plus size={13} /> {t('in.addCourse')}</button>
              </div>
            )}
          </div>
        )})}
      </div>

      {showForm && (
        <div className="fixed inset-0 bg-black/50 z-[100] flex items-center justify-center p-4" onClick={() => setShowForm(false)}>
          <div className="bg-white rounded-lg p-6 w-full max-w-lg max-h-[90vh] overflow-y-auto shadow-xl" onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between mb-4">
              <h2 className="font-heading text-[14px] font-bold text-dp-primary">{editing ? t('in.editInstitute') : t('in.newInstitute')}</h2>
              <button onClick={() => setShowForm(false)} className="cursor-pointer"><X size={18} /></button>
            </div>
            <div className="space-y-3">
              <input value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder={t('in.name')} className="input-field" />
              <input value={form.name_ur} onChange={(e) => setForm({ ...form, name_ur: e.target.value })} placeholder={t('w.nameUrdu')} className="input-field" style={{ fontFamily: 'var(--font-urdu-ui)', direction: 'rtl' }} />
              <div className="grid grid-cols-2 gap-3">
                <select value={form.district} onChange={(e) => setForm({ ...form, district: e.target.value })} className="input-field">
                  <option value="">{t('in.district')}</option>
                  {DISTRICTS.map((d) => <option key={d} value={d}>{d}</option>)}
                </select>
                <input value={form.city} onChange={(e) => setForm({ ...form, city: e.target.value })} placeholder={t('in.city')} className="input-field" />
              </div>
              <div className="grid grid-cols-2 gap-3">
                <select value={form.institute_type} onChange={(e) => setForm({ ...form, institute_type: e.target.value })} className="input-field">
                  {INSTITUTE_TYPES.map((v) => <option key={v} value={v}>{t(`in.type.${v}`)}</option>)}
                </select>
                <select value={form.genders_accepted} onChange={(e) => setForm({ ...form, genders_accepted: e.target.value })} className="input-field">
                  {GENDERS.map((v) => <option key={v} value={v}>{t(`in.gender.${v}`)}</option>)}
                </select>
              </div>
              <div className="grid grid-cols-2 gap-3">
                <select value={form.admission_status} onChange={(e) => setForm({ ...form, admission_status: e.target.value })} className="input-field">
                  {ADMISSION_STATUSES.map((v) => <option key={v} value={v}>{t(`in.astatus.${v}`)}</option>)}
                </select>
                <select value={form.category} onChange={(e) => setForm({ ...form, category: e.target.value })} className="input-field">
                  {CATEGORIES.map((c) => <option key={c} value={c}>{c}</option>)}
                </select>
              </div>
              <input value={form.certification_body} onChange={(e) => setForm({ ...form, certification_body: e.target.value })} placeholder={t('in.certBody')} className="input-field" />
              <input value={form.subjects} onChange={(e) => setForm({ ...form, subjects: e.target.value })} placeholder={t('in.subjects')} className="input-field" />
              <input value={form.subjects_ur} onChange={(e) => setForm({ ...form, subjects_ur: e.target.value })} placeholder={t('in.subjectsUr')} className="input-field" style={{ fontFamily: 'var(--font-urdu-ui)', direction: 'rtl' }} />
              <textarea value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} placeholder={t('in.description')} rows={2} className="input-field resize-none" />
              <textarea value={form.description_ur} onChange={(e) => setForm({ ...form, description_ur: e.target.value })} placeholder={t('in.descriptionUr')} rows={2} className="input-field resize-none" style={{ fontFamily: 'var(--font-urdu-ui)', direction: 'rtl' }} />
              <input value={form.address} onChange={(e) => setForm({ ...form, address: e.target.value })} placeholder={t('in.address')} className="input-field" />
              <input value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} placeholder={t('in.phone')} className="input-field" dir="ltr" />
              <input value={form.website} onChange={(e) => setForm({ ...form, website: e.target.value })} placeholder={t('in.website')} className="input-field" dir="ltr" />
              <div className="grid grid-cols-2 gap-3 items-center">
                <div>
                  <label className="block font-sans text-[12px] font-semibold text-dp-on-surface-variant mb-1">{t('agh.lastVerified')}</label>
                  <input type="date" value={form.last_verified_at} onChange={(e) => setForm({ ...form, last_verified_at: e.target.value })} className="input-field" />
                </div>
                <select value={form.verification_status} onChange={(e) => setForm({ ...form, verification_status: e.target.value })} className="input-field">
                  {['pending', 'verified'].map((v) => <option key={v} value={v}>{t(`in.vstatus.${v}`)}</option>)}
                </select>
              </div>
              <textarea value={form.source_note} onChange={(e) => setForm({ ...form, source_note: e.target.value })} placeholder={t('in.sourceNote')} rows={2} className="input-field resize-none" />
              <label className="flex items-center gap-2 cursor-pointer">
                <input type="checkbox" checked={form.is_active} onChange={(e) => setForm({ ...form, is_active: e.target.checked })} className="w-4 h-4 accent-dp-secondary" />
                <span className="font-sans text-[13px] text-dp-on-surface">{t('g.active')}</span>
              </label>
              <button onClick={save} disabled={saving} className="w-full bg-dp-secondary text-white py-2.5 rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all disabled:opacity-50">
                {saving ? t('action.saving') : t('action.save')}
              </button>
            </div>
          </div>
        </div>
      )}

      {showCourseForm && (
        <div className="fixed inset-0 bg-black/50 z-[110] flex items-center justify-center p-4" onClick={() => setShowCourseForm(false)}>
          <div className="bg-white rounded-lg p-6 w-full max-w-md max-h-[90vh] overflow-y-auto shadow-xl" onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between mb-4">
              <h2 className="font-heading text-[14px] font-bold text-dp-primary">{editingCourse ? t('in.editCourse') : t('in.addCourse')}</h2>
              <button onClick={() => setShowCourseForm(false)} className="cursor-pointer"><X size={18} /></button>
            </div>
            <div className="space-y-3">
              <input value={courseForm.course_name} onChange={(e) => setCourseForm({ ...courseForm, course_name: e.target.value })} placeholder={t('in.courseNameEn')} className="input-field" />
              <input value={courseForm.course_name_ur} onChange={(e) => setCourseForm({ ...courseForm, course_name_ur: e.target.value })} placeholder={t('in.courseNameUr')} className="input-field" style={{ fontFamily: 'var(--font-urdu-ui)', direction: 'rtl' }} />
              <select value={courseForm.category} onChange={(e) => setCourseForm({ ...courseForm, category: e.target.value })} className="input-field">
                {COURSE_CATEGORIES.map((c) => <option key={c} value={c}>{t(`in.ccat.${c}`)}</option>)}
              </select>
              <input value={courseForm.duration} onChange={(e) => setCourseForm({ ...courseForm, duration: e.target.value })} placeholder={t('in.duration')} className="input-field" />
              <div className="grid grid-cols-2 gap-3">
                <select value={courseForm.fee_type} onChange={(e) => setCourseForm({ ...courseForm, fee_type: e.target.value })} className="input-field">
                  {['free', 'paid', 'funded', 'subsidized'].map((v) => <option key={v} value={v}>{t(`in.feetype.${v}`)}</option>)}
                </select>
                <input value={courseForm.fee_amount} onChange={(e) => setCourseForm({ ...courseForm, fee_amount: e.target.value })} placeholder={t('in.feeAmount')} className="input-field" />
              </div>
              <button onClick={saveCourse} className="w-full bg-dp-secondary text-white py-2.5 rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all">{editingCourse ? t('ic.updateBtn') : t('in.addCourse')}</button>
            </div>
          </div>
        </div>
      )}

      <ConfirmDialog open={!!confirmDeleteId} title={t('in.deleteInstitute')} message={t('in.deleteConfirm')} onConfirm={remove} onCancel={() => setConfirmDeleteId(null)} />
    </div>
  )
}
