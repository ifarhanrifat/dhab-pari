'use client'

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { createClient } from '@/lib/supabase/client'
import { PlusCircle, X, Pencil, Trash2, Eye, EyeOff, Zap, Lock, LockOpen, Star, ImagePlus } from 'lucide-react'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { ImageUpload } from '@/components/admin/ImageUpload'
import { BeltTextField } from '@/components/admin/BeltTextField'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'

interface Project { id: string; title: string; title_ur: string | null; description: string | null; description_ur: string | null; status: string; progress_percent: number; budget_pkr: number | null; spent_pkr: number | null; category: string | null; location: string | null; location_ur: string | null; sector: string | null; is_featured: boolean; before_image_url: string | null; after_image_url: string | null; start_date: string | null; end_date: string | null; beneficiaries_count: number | null; funding_model: string | null; monthly_operating_cost_pkr: number | null
  // Migration 311 — a donor-proposed project, its badge-tier fast-track
  // flag (skips community voting), and the staff-only visibility switch.
  admin_hidden: boolean; skip_voting: boolean; proposed_by_portal_user_id: string | null
  // Migration 359 — fully invisible to the public (not admin_hidden, which
  // means "draft/rejected proposal", a different concept from "this is a
  // real, live project that must never be individually identifiable").
  is_private: boolean
  // Migration 361 — independent, combinable controls for when full
  // invisibility (is_private) is more than what's actually needed: hide
  // just the donation list, just the expense list, or just donor names
  // (amounts still shown) — any combination, project stays listed either way.
  hide_donations: boolean; hide_expenses: boolean; hide_donor_names: boolean; hide_fees: boolean
  // Migration 364 — an optional public stand-in for `title`. The real
  // title never changes (accounting/ledger identity), but every
  // donor-facing surface (card, detail page, donate picker, ticker,
  // receipts) shows this instead when it's set — for a project whose
  // real title *is* someone's private information (a patient's name).
  display_name: string | null
  // Migration 365 — not a privacy control at all: just keeps a row (the
  // committee's own general account, e.g.) off the public projects
  // listing as a "project" card, while it stays exactly as donatable and
  // exactly as visible in donation/expense history as any normal project.
  unlisted: boolean
  // Migration 382 — an already-published video_content row (the same
  // table Featured Videos on the home page reads), not a second upload
  // pipeline. Trainer assignment isn't a projects column at all — it
  // lives on admin_users.assigned_training_program_ids, moved via the
  // assign_academy_trainer() RPC below.
  intro_video_id: string | null
  // Migration 527 — same video_content table as intro_video_id above, but
  // shown on every project category once marked completed, not gated to
  // sports/training: a villager thanking or talking about this project.
  testimonial_video_id: string | null }
interface TrainerCandidate { id: string; full_name: string; assigned_training_program_ids: string[] | null }
interface VideoOption { id: string; title: string }
// project_media (116) — a real photo gallery, separate from the single
// before_image_url/after_image_url pair. is_cover (383) marks which one
// (if any) represents the project on the home page / listing card;
// before/after keep their own dedicated slots regardless.
interface GalleryPhoto { id: string; url: string; caption: string | null; is_cover: boolean; display_order: number }

const statuses = ['ongoing', 'completed', 'upcoming']
const categories = ['infrastructure', 'water', 'health', 'education', 'environment', 'welfare', 'sports', 'training', 'other']
// Values are i18n keys (module scope has no useLocale()) — resolved via
// t() at render time.
const statusLabelKey: Record<string, string> = {
  ongoing: 'pj.statusOngoing', completed: 'pj.statusCompleted', upcoming: 'pj.statusUpcoming',
  announced: 'pj.statusAnnounced', reviewing: 'pj.statusReviewing', rejected: 'pj.statusRejected',
}
const categoryLabelKey: Record<string, string> = {
  infrastructure: 'pj.catInfrastructure', water: 'pj.catWater', health: 'pj.catHealth', education: 'pj.catEducation',
  environment: 'pj.catEnvironment', welfare: 'pj.catWelfare', sports: 'pj.catSports', training: 'pj.catTraining', other: 'pj.catOther',
}
const feeChargingCategory = (category: string) => category === 'sports' || category === 'training'

const empty = { title: '', title_ur: '', description: '', description_ur: '', status: 'upcoming', progress_percent: 0, budget_pkr: 0, spent_pkr: 0, category: 'infrastructure', location: '', location_ur: '', sector: '', is_featured: false, before_image_url: '', after_image_url: '', start_date: '', end_date: '', beneficiaries_count: 0, funding_model: 'one_time', monthly_operating_cost_pkr: 0, is_private: false, hide_donations: false, hide_expenses: false, hide_donor_names: false, hide_fees: false, display_name: '', unlisted: false, intro_video_id: '', testimonial_video_id: '', beltText: '' }

export default function AdminProjectsPage() {
  const { t, isUrdu } = useLocale()
  const [projects, setProjects] = useState<Project[]>([])
  const [loading, setLoading] = useState(true)
  const [showForm, setShowForm] = useState(false)
  const [editing, setEditing] = useState<string | null>(null)
  const [form, setForm] = useState(empty)
  const [filter, setFilter] = useState('all')
  const [trainerAdminId, setTrainerAdminId] = useState('')
  const [trainerCandidates, setTrainerCandidates] = useState<TrainerCandidate[]>([])
  const [videoOptions, setVideoOptions] = useState<VideoOption[]>([])
  const [galleryPhotos, setGalleryPhotos] = useState<GalleryPhoto[]>([])
  const [coverByProject, setCoverByProject] = useState<Record<string, string>>({})
  const supabase = createClient()

  const load = async () => {
    const [{ data }, { data: candidates }, { data: videos }] = await Promise.all([
      supabase.from('projects').select('*').order('created_at', { ascending: false }),
      supabase.rpc('academy_trainer_candidates'),
      supabase.from('video_content').select('id, title').eq('is_published', true).order('title'),
    ])
    setProjects(data ?? [])
    setTrainerCandidates((candidates ?? []) as TrainerCandidate[])
    setVideoOptions(videos ?? [])
    setLoading(false)

    // A thumbnail per row — a designated cover first, then whichever of
    // before/after exists, so a glance down this list actually shows
    // something instead of every row reading identically.
    const ids = (data ?? []).map((p) => p.id)
    if (ids.length > 0) {
      const { data: coverRows } = await supabase.from('project_media').select('project_id, url').eq('is_cover', true).in('project_id', ids)
      const byId: Record<string, string> = {}
      for (const c of coverRows ?? []) byId[c.project_id] = c.url
      setCoverByProject(byId)
    }
  }
  useEffect(() => { load() }, [])

  const filtered = filter === 'all' ? projects : projects.filter((p) => p.status === filter)

  const save = async () => {
    if (!form.title.trim()) { toast.error(t('pj.titleRequired')); return }
    const { beltText, ...formRest } = form
    const payload = {
      ...formRest, budget_pkr: form.budget_pkr || null, spent_pkr: form.spent_pkr || null, start_date: form.start_date || null,
      end_date: form.end_date || null, beneficiaries_count: form.beneficiaries_count || null, sector: form.sector || null,
      description_ur: form.description_ur || null, display_name: form.display_name.trim() || null,
      monthly_operating_cost_pkr: form.funding_model === 'recurring_support' ? (form.monthly_operating_cost_pkr || null) : null,
      intro_video_id: form.intro_video_id || null,
      testimonial_video_id: form.testimonial_video_id || null,
    }
    let projectId = editing
    if (editing) {
      const { error } = await supabase.from('projects').update(payload).eq('id', editing)
      if (error) { toast.error(friendlyError(error)); return }
      toast.success(t('pj.projectUpdated'))
    } else {
      const { data, error } = await supabase.from('projects').insert(payload).select('id').single()
      if (error) { toast.error(friendlyError(error)); return }
      projectId = data.id
      toast.success(t('pj.projectCreated'))
    }
    // Trainer assignment lives on admin_users, not this row — only touched
    // for a fee-charging academy, and only if it actually changed, so a
    // plain edit of an unrelated field never silently re-fires it.
    if (feeChargingCategory(form.category) && projectId) {
      const currentTrainer = trainerCandidates.find((c) => (c.assigned_training_program_ids ?? []).includes(projectId!))
      if ((currentTrainer?.id ?? '') !== trainerAdminId) {
        const { error: assignError } = await supabase.rpc('assign_academy_trainer', {
          p_project_id: projectId, p_admin_user_id: trainerAdminId || null,
        })
        if (assignError) toast.error(friendlyError(assignError))
      }
    }
    // Admin-created directly, or a donor proposal admin is approving (status/
    // admin_hidden edited right here in this same form) -- either way this
    // is an admin/committee action, so the belt line goes straight live
    // (migration 1003; post_to_news_belt checks manage_parties itself).
    if (projectId && beltText.trim()) {
      const { error: beltError } = await supabase.rpc('post_to_news_belt', { p_content_type: 'project', p_content_id: projectId, p_text_ur: beltText.trim() })
      if (beltError) toast.error(friendlyError(beltError))
    }
    setShowForm(false); setEditing(null); setForm(empty); setTrainerAdminId(''); setGalleryPhotos([]); load()
  }

  const edit = (p: Project) => {
    setForm({ title: p.title, title_ur: p.title_ur ?? '', description: p.description ?? '', description_ur: p.description_ur ?? '', status: p.status, progress_percent: p.progress_percent, budget_pkr: p.budget_pkr ?? 0, spent_pkr: p.spent_pkr ?? 0, category: p.category ?? 'other', location: p.location ?? '', location_ur: p.location_ur ?? '', sector: p.sector ?? '', is_featured: p.is_featured, before_image_url: p.before_image_url ?? '', after_image_url: p.after_image_url ?? '', start_date: p.start_date ?? '', end_date: p.end_date ?? '', beneficiaries_count: p.beneficiaries_count ?? 0, funding_model: p.funding_model ?? 'one_time', monthly_operating_cost_pkr: p.monthly_operating_cost_pkr ?? 0, is_private: p.is_private, hide_donations: p.hide_donations, hide_expenses: p.hide_expenses, hide_donor_names: p.hide_donor_names, hide_fees: p.hide_fees, display_name: p.display_name ?? '', unlisted: p.unlisted, intro_video_id: p.intro_video_id ?? '', testimonial_video_id: p.testimonial_video_id ?? '', beltText: '' })
    setTrainerAdminId(trainerCandidates.find((c) => (c.assigned_training_program_ids ?? []).includes(p.id))?.id ?? '')
    setEditing(p.id); setShowForm(true)
    loadGallery(p.id)
  }

  const loadGallery = async (projectId: string) => {
    const { data } = await supabase.from('project_media').select('id, url, caption, is_cover, display_order')
      .eq('project_id', projectId).order('display_order')
    setGalleryPhotos(data ?? [])
  }

  const addGalleryPhoto = async (url: string) => {
    if (!editing) return
    const { error } = await supabase.from('project_media').insert({
      project_id: editing, url, type: 'photo', display_order: galleryPhotos.length,
    })
    if (error) { toast.error(friendlyError(error)); return }
    loadGallery(editing)
  }

  const removeGalleryPhoto = async (photoId: string) => {
    const { error } = await supabase.from('project_media').delete().eq('id', photoId)
    if (error) { toast.error(friendlyError(error)); return }
    setGalleryPhotos((prev) => prev.filter((g) => g.id !== photoId))
  }

  const setCoverPhoto = async (photoId: string | null) => {
    if (!editing) return
    // The partial unique index (one cover per project) means the old
    // cover has to be cleared before the new one can be set — two steps,
    // not one UPDATE.
    await supabase.from('project_media').update({ is_cover: false }).eq('project_id', editing).eq('is_cover', true)
    if (photoId) await supabase.from('project_media').update({ is_cover: true }).eq('id', photoId)
    loadGallery(editing)
  }

  const remove = async (id: string) => { if (!confirm(t('pj.confirmDelete'))) return; await supabase.from('projects').delete().eq('id', id); toast.success(t('pj.deleted')); load() }
  // Pulls a donor-submitted proposal out of public view without rejecting
  // it outright — independent of status, so it works on a fast-tracked
  // (skip_voting) proposal just as well as a normal one awaiting votes.
  const toggleHidden = async (p: Project) => {
    const { error } = await supabase.from('projects').update({ admin_hidden: !p.admin_hidden }).eq('id', p.id)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(p.admin_hidden ? t('pj.unhiddenToast') : t('pj.hiddenToast'))
    load()
  }

  // Fully invisible to the public (RLS blocks it, not a client-side filter
  // that could be forgotten on some page) — available on every project,
  // not just donor-proposed ones like toggleHidden above.
  const togglePrivate = async (p: Project) => {
    const { error } = await supabase.from('projects').update({ is_private: !p.is_private }).eq('id', p.id)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(p.is_private ? t('pj.madePublicToast') : t('pj.madePrivateToast'))
    load()
  }

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'}>
      <div className="flex flex-wrap items-center justify-between gap-3 mb-6">
        <h1 className="font-heading text-[14px] font-bold text-dp-primary">{t('z.projects')}</h1>
        <button onClick={() => { setForm(empty); setEditing(null); setTrainerAdminId(''); setGalleryPhotos([]); setShowForm(true) }} className="flex items-center gap-2 px-4 py-2 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all"><PlusCircle size={16} /> {t('z.newProject')}</button>
      </div>
      <div className="flex flex-wrap gap-3 mb-6">
        {['all', ...statuses].map((s) => <button key={s} onClick={() => setFilter(s)} className={`px-4 py-1.5 rounded-full font-sans text-[11px] font-semibold tracking-[0.05em] cursor-pointer transition-all ${filter === s ? 'bg-dp-primary text-white' : 'bg-white border border-dp-outline-variant text-dp-on-surface-variant hover:border-dp-primary'}`}>{s === 'all' ? t('pj.filterAll') : t(statusLabelKey[s] ?? s)}</button>)}
      </div>
      <div className="space-y-4">
        {loading && <div className="text-center py-12 text-dp-on-surface-variant"><LoadingDots /></div>}
        {!loading && filtered.map((p) => (
          <div key={p.id} className="bg-white border border-dp-outline-variant rounded-lg p-5 flex flex-col md:flex-row md:items-center justify-between gap-4 hover:border-dp-secondary transition-all">
            <div className="flex-1 min-w-0 flex items-start gap-3">
              {(() => {
                const thumb = coverByProject[p.id] || p.after_image_url || p.before_image_url
                return thumb ? (
                  // eslint-disable-next-line @next/next/no-img-element
                  <img src={thumb} alt="" className="w-14 h-14 rounded-lg object-cover shrink-0 border border-dp-outline-variant" />
                ) : (
                  <div className="w-14 h-14 rounded-lg bg-dp-surface-container shrink-0 border border-dp-outline-variant" />
                )
              })()}
              <div className="min-w-0 flex-1">
              <div className="flex items-center gap-3 mb-1 flex-wrap">
                <StatusPill status={p.status} />
                {p.is_featured && <span className="text-[10px] font-bold text-amber-600 font-sans">{t('pj.featuredBadge')}</span>}
                {p.proposed_by_portal_user_id && p.skip_voting && (
                  <span className="inline-flex items-center gap-1 text-[10px] font-bold text-indigo-700 bg-indigo-50 rounded-full px-2 py-0.5 font-sans"><Zap size={11} /> {t('pj.fastTrackBadge')}</span>
                )}
                {p.admin_hidden && (
                  <span className="inline-flex items-center gap-1 text-[10px] font-bold text-dp-error bg-dp-error/10 rounded-full px-2 py-0.5 font-sans"><EyeOff size={11} /> {t('pj.hiddenBadge')}</span>
                )}
                {p.unlisted && (
                  <span className="inline-flex items-center gap-1 text-[10px] font-bold text-slate-600 bg-slate-100 rounded-full px-2 py-0.5 font-sans" title={t('pj.unlistedHint')}>{t('pj.unlisted')}</span>
                )}
                {p.is_private && (
                  <span className="inline-flex items-center gap-1 text-[10px] font-bold text-purple-700 bg-purple-50 rounded-full px-2 py-0.5 font-sans"><Lock size={11} /> {t('pj.privateBadge')}</span>
                )}
                {!p.is_private && (p.hide_donor_names || p.hide_donations || p.hide_expenses || p.hide_fees) && (
                  <span className="inline-flex items-center gap-1 text-[10px] font-bold text-purple-700 bg-purple-50 rounded-full px-2 py-0.5 font-sans" title={[p.hide_donor_names && t('pj.hideDonorNames'), p.hide_donations && t('pj.hideDonations'), p.hide_expenses && t('pj.hideExpenses'), p.hide_fees && t('pj.hideFees')].filter(Boolean).join(' · ')}>
                    <Lock size={11} /> {t('pj.privacyOptionsTitle')}
                  </span>
                )}
              </div>
              <h3 className="font-sans text-[14px] font-bold text-dp-on-surface truncate">{p.title}</h3>
              <p className="font-sans text-[14px] text-dp-on-surface-variant">{t(categoryLabelKey[p.category ?? ''] ?? p.category ?? '', p.category ?? '')} · {isUrdu ? (p.location_ur || p.location) : p.location} · <span className="ltr-num">{p.progress_percent}%</span></p>
              </div>
            </div>
            <div className="flex items-center gap-2 shrink-0">
              <div className="w-32 bg-dp-surface-container-high h-2 rounded-full overflow-hidden"><div className="h-full bg-dp-secondary" style={{ width: `${p.progress_percent}%` }} /></div>
              {p.proposed_by_portal_user_id && (
                <button onClick={() => toggleHidden(p)} title={t(p.admin_hidden ? 'pj.unhideAction' : 'pj.hideAction')}
                  className={`p-2 rounded-lg cursor-pointer ${p.admin_hidden ? 'text-dp-error hover:bg-dp-error/10' : 'text-dp-on-surface-variant hover:bg-dp-surface-container'}`}>
                  {p.admin_hidden ? <EyeOff size={16} /> : <Eye size={16} />}
                </button>
              )}
              <button onClick={() => togglePrivate(p)} title={t(p.is_private ? 'pj.makePublicAction' : 'pj.makePrivateAction')}
                className={`p-2 rounded-lg cursor-pointer ${p.is_private ? 'text-purple-700 hover:bg-purple-50' : 'text-dp-on-surface-variant hover:bg-dp-surface-container'}`}>
                {p.is_private ? <Lock size={16} /> : <LockOpen size={16} />}
              </button>
              <button onClick={() => edit(p)} className="p-2 text-dp-primary hover:bg-dp-primary/10 rounded-lg cursor-pointer"><Pencil size={16} /></button>
              <button onClick={() => remove(p.id)} className="p-2 text-dp-error hover:bg-dp-error/10 rounded-lg cursor-pointer"><Trash2 size={16} /></button>
            </div>
          </div>
        ))}
        {!loading && filtered.length === 0 && <div className="text-center py-12 text-dp-on-surface-variant">{t('z.noProjectsFound')}</div>}
      </div>

      {showForm && (
        <div className="fixed inset-0 bg-black/50 z-[100] flex items-center justify-center p-4" onClick={() => setShowForm(false)}>
          <div className="bg-white rounded-lg p-6 w-full max-w-lg max-h-[90vh] overflow-y-auto shadow-xl" onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between mb-6">
              <h2 className="font-heading text-[14px] font-bold text-dp-primary">{editing ? t('pj.editProjectTitle') : t('pj.newProjectTitle')}</h2>
              <button onClick={() => setShowForm(false)} className="text-dp-on-surface-variant cursor-pointer"><X size={20} /></button>
            </div>
            <div className="space-y-4">
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('a.titleEn')}</label><input value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} className="input-field" /></div>
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('a.titleUr')}</label><input value={form.title_ur} onChange={(e) => setForm({ ...form, title_ur: e.target.value })} className="input-field" style={{ fontFamily: 'var(--font-urdu-ui)', direction: 'rtl' }} /></div>
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('a.description')}</label><textarea value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} rows={3} className="input-field resize-none" /></div>
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('z.descriptionUr')}</label><textarea value={form.description_ur} onChange={(e) => setForm({ ...form, description_ur: e.target.value })} rows={3} className="input-field resize-none" style={{ fontFamily: 'var(--font-urdu-ui)', direction: 'rtl' }} /></div>
              <div className="grid grid-cols-2 gap-4">
                <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('w.status')}</label><select value={form.status} onChange={(e) => setForm({ ...form, status: e.target.value })} className="input-field">{statuses.map((s) => <option key={s} value={s}>{t(statusLabelKey[s] ?? s)}</option>)}</select></div>
                <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('w.category')}</label><select value={form.category} onChange={(e) => setForm({ ...form, category: e.target.value })} className="input-field">{categories.map((c) => <option key={c} value={c}>{t(categoryLabelKey[c] ?? c)}</option>)}</select></div>
              </div>
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('pj.progressLabel')} {form.progress_percent}%</label><input type="range" min={0} max={100} value={form.progress_percent} onChange={(e) => setForm({ ...form, progress_percent: +e.target.value })} className="w-full accent-dp-secondary" /></div>
              <div className="grid grid-cols-2 gap-4">
                <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('z.budgetPkr')}</label><input type="number" value={form.budget_pkr || ''} onChange={(e) => setForm({ ...form, budget_pkr: +e.target.value })} className="input-field" /></div>
                <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('z.spentPkr')}</label><input type="number" value={form.spent_pkr || ''} onChange={(e) => setForm({ ...form, spent_pkr: +e.target.value })} className="input-field" /></div>
              </div>
              <div className="border border-dp-outline-variant rounded-lg p-4">
                <label className="flex items-center gap-2 cursor-pointer mb-3">
                  <input type="checkbox" checked={form.funding_model === 'recurring_support'} onChange={(e) => setForm({ ...form, funding_model: e.target.checked ? 'recurring_support' : 'one_time' })} className="accent-dp-secondary" />
                  <span className="font-sans text-[14px] font-semibold">{t('z.needsMonthly')}</span>
                </label>
                {form.funding_model === 'recurring_support' && (
                  <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('z.monthlyOperating')}</label><input type="number" value={form.monthly_operating_cost_pkr || ''} onChange={(e) => setForm({ ...form, monthly_operating_cost_pkr: +e.target.value })} className="input-field" /></div>
                )}
              </div>
              <div className="grid grid-cols-2 gap-4">
                <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('g.startDate')}</label><input type="date" value={form.start_date} onChange={(e) => setForm({ ...form, start_date: e.target.value })} className="input-field" /></div>
                <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('z.endDate')}</label><input type="date" value={form.end_date} onChange={(e) => setForm({ ...form, end_date: e.target.value })} className="input-field" /></div>
              </div>
              <div className="grid grid-cols-2 gap-4">
                <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('z.location')}</label><input value={form.location} onChange={(e) => setForm({ ...form, location: e.target.value })} className="input-field" /></div>
                <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('w.sector')}</label><input value={form.sector} onChange={(e) => setForm({ ...form, sector: e.target.value })} placeholder={t('pj.sectorPlaceholder')} className="input-field" /></div>
              </div>
              {/* Optional — an English-only Location shows as-is in Urdu mode
                  too (same fallback title_ur/description_ur already use).
                  Fill this in only when the venue name itself needs to read
                  in Urdu, e.g. "Village Community Hall" → "گاؤں کا کمیونٹی ہال". */}
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('pj.locationUr')}</label><input value={form.location_ur} onChange={(e) => setForm({ ...form, location_ur: e.target.value })} className="input-field" style={{ fontFamily: 'var(--font-urdu-ui)', direction: 'rtl' }} /></div>
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('z.beneficiaries')}</label><input type="number" value={form.beneficiaries_count || ''} onChange={(e) => setForm({ ...form, beneficiaries_count: +e.target.value })} className="input-field" /></div>
              {feeChargingCategory(form.category) && (
                <div className="border border-dp-outline-variant rounded-lg p-4 flex items-center justify-between gap-3 flex-wrap">
                  <div>
                    <p className="font-sans text-[13.5px] font-semibold text-dp-on-surface">{t('pj.batchesTitle')}</p>
                    <p className="font-sans text-[12px] text-dp-on-surface-variant mt-0.5">{t('pj.batchesHint')}</p>
                  </div>
                  {editing ? (
                    <Link href={`/admin/academy-fees?project=${editing}`} className="shrink-0 px-4 py-2 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold hover:bg-dp-primary transition-colors">
                      {t('pj.manageBatchesBtn')}
                    </Link>
                  ) : (
                    <p className="font-sans text-[12px] text-dp-on-surface-variant italic">{t('pj.saveFirstHint')}</p>
                  )}
                </div>
              )}
              {feeChargingCategory(form.category) && (
                <div className="border border-dp-outline-variant rounded-lg p-4">
                  <label className="block font-sans text-[13.5px] font-semibold text-dp-on-surface mb-1">{t('pj.trainerLabel')}</label>
                  <select value={trainerAdminId} onChange={(e) => setTrainerAdminId(e.target.value)} className="input-field">
                    <option value="">{t('pj.noTrainerAssigned')}</option>
                    {trainerCandidates.map((c) => <option key={c.id} value={c.id}>{c.full_name}</option>)}
                  </select>
                  <p className="font-sans text-[12px] text-dp-on-surface-variant mt-1">{t('pj.trainerHint')}</p>
                  <p className="font-sans text-[11.5px] text-dp-on-surface-variant mt-2">{t('pj.trainerBioEditHint')}</p>
                </div>
              )}
              {feeChargingCategory(form.category) && (
                <div>
                  <label className="block font-sans text-[13.5px] font-semibold text-dp-on-surface mb-1">{t('pj.introVideoLabel')}</label>
                  <select value={form.intro_video_id} onChange={(e) => setForm({ ...form, intro_video_id: e.target.value })} className="input-field">
                    <option value="">{t('pj.noIntroVideo')}</option>
                    {videoOptions.map((v) => <option key={v.id} value={v.id}>{v.title}</option>)}
                  </select>
                  {videoOptions.length === 0 && <p className="font-sans text-[12px] text-dp-on-surface-variant mt-1">{t('pj.noPublishedVideos')}</p>}
                </div>
              )}
              <div>
                <label className="block font-sans text-[13.5px] font-semibold text-dp-on-surface mb-1">{t('pj.testimonialVideoLabel')}</label>
                <select value={form.testimonial_video_id} onChange={(e) => setForm({ ...form, testimonial_video_id: e.target.value })} className="input-field">
                  <option value="">{t('pj.noTestimonialVideo')}</option>
                  {videoOptions.map((v) => <option key={v.id} value={v.id}>{v.title}</option>)}
                </select>
                <p className="font-sans text-[12px] text-dp-on-surface-variant mt-1">{t('pj.testimonialVideoHint')}</p>
                {videoOptions.length === 0 && <p className="font-sans text-[12px] text-dp-on-surface-variant mt-1">{t('pj.noPublishedVideos')}</p>}
              </div>
              {form.category === 'health' ? (
                // Health/medical projects always use one fixed cover image,
                // never a real patient's before/after photo — not editable
                // here on purpose.
                <div className="flex items-center gap-3 bg-dp-surface-container-low border border-dp-outline-variant rounded-lg p-3">
                  <img src="/images/health-project-cover.jpg" alt="" className="w-16 h-16 rounded object-cover shrink-0" />
                  <p className="font-sans text-[12.5px] text-dp-on-surface-variant leading-relaxed">{t('pj.healthImageNote')}</p>
                </div>
              ) : (
                <div className="grid grid-cols-2 gap-4">
                  <ImageUpload bucket="images" currentUrl={form.before_image_url} onUpload={(url) => setForm({ ...form, before_image_url: url })} label={t('pj.beforePhoto')} />
                  <ImageUpload bucket="images" currentUrl={form.after_image_url} onUpload={(url) => setForm({ ...form, after_image_url: url })} label={t('pj.afterPhoto')} />
                </div>
              )}

              {form.category !== 'health' && (
                <div className="border border-dp-outline-variant rounded-lg p-4">
                  <p className="font-sans text-[13.5px] font-semibold text-dp-on-surface mb-1">{t('pj.galleryTitle')}</p>
                  {!editing ? (
                    <p className="font-sans text-[12px] text-dp-on-surface-variant italic">{t('pj.saveFirstHint')}</p>
                  ) : (
                    <>
                      <p className="font-sans text-[12px] text-dp-on-surface-variant mb-3">{t('pj.galleryHint')}</p>
                      {galleryPhotos.length > 0 && (
                        <div className="grid grid-cols-3 sm:grid-cols-4 gap-2.5 mb-3">
                          {galleryPhotos.map((g) => (
                            <div key={g.id} className="relative group rounded-lg overflow-hidden border border-dp-outline-variant aspect-square">
                              {/* eslint-disable-next-line @next/next/no-img-element */}
                              <img src={g.url} alt="" className="w-full h-full object-cover" />
                              {g.is_cover && (
                                <span className="absolute top-1 start-1 bg-amber-500 text-white text-[9px] font-bold px-1.5 py-0.5 rounded-full uppercase flex items-center gap-0.5">
                                  <Star size={9} fill="currentColor" /> {t('pj.coverBadge')}
                                </span>
                              )}
                              <div className="absolute inset-0 bg-black/50 opacity-0 group-hover:opacity-100 transition-opacity flex items-center justify-center gap-1.5">
                                <button type="button" title={t('pj.setCoverBtn')} onClick={() => setCoverPhoto(g.is_cover ? null : g.id)}
                                  className={`p-1.5 rounded-full cursor-pointer ${g.is_cover ? 'bg-amber-500 text-white' : 'bg-white text-dp-on-surface hover:bg-amber-100'}`}>
                                  <Star size={13} fill={g.is_cover ? 'currentColor' : 'none'} />
                                </button>
                                <button type="button" title={t('pj.removePhotoBtn')} onClick={() => removeGalleryPhoto(g.id)}
                                  className="p-1.5 rounded-full bg-white text-dp-error hover:bg-dp-error/10 cursor-pointer">
                                  <Trash2 size={13} />
                                </button>
                              </div>
                            </div>
                          ))}
                        </div>
                      )}
                      <ImageUpload key={galleryPhotos.length} bucket="images" onUpload={addGalleryPhoto} label={t('pj.addPhotoBtn')} />
                    </>
                  )}
                </div>
              )}
              <label className="flex items-center gap-2 cursor-pointer"><input type="checkbox" checked={form.is_featured} onChange={(e) => setForm({ ...form, is_featured: e.target.checked })} className="accent-dp-secondary" /><span className="font-sans text-[14px]">{t('z.featuredProject')}</span></label>
              <div>
                <label className="flex items-center gap-2 cursor-pointer"><input type="checkbox" checked={form.unlisted} onChange={(e) => setForm({ ...form, unlisted: e.target.checked })} className="accent-dp-secondary" /><span className="font-sans text-[14px]">{t('pj.unlisted')}</span></label>
                <p className="font-sans text-[12px] text-dp-on-surface-variant mt-1 ms-6">{t('pj.unlistedHint')}</p>
              </div>

              <div className="border border-dp-outline-variant rounded-lg p-3.5 space-y-2.5">
                <p className="font-sans text-[12px] font-bold text-dp-on-surface-variant uppercase tracking-[0.05em]">{t('pj.privacyOptionsTitle')}</p>
                <div>
                  <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1">{t('pj.displayNameLabel')}</label>
                  <input value={form.display_name} onChange={(e) => setForm({ ...form, display_name: e.target.value })} placeholder={t('pj.displayNamePlaceholder')} className="input-field" />
                  <p className="font-sans text-[12px] text-dp-on-surface-variant mt-1">{t('pj.displayNameHint')}</p>
                </div>
                <label className="flex items-center gap-2 cursor-pointer"><input type="checkbox" checked={form.hide_donor_names} disabled={form.is_private} onChange={(e) => setForm({ ...form, hide_donor_names: e.target.checked })} className="accent-dp-secondary" /><span className="font-sans text-[14px]">{t('pj.hideDonorNames')}</span></label>
                <label className="flex items-center gap-2 cursor-pointer"><input type="checkbox" checked={form.hide_donations} disabled={form.is_private} onChange={(e) => setForm({ ...form, hide_donations: e.target.checked })} className="accent-dp-secondary" /><span className="font-sans text-[14px]">{t('pj.hideDonations')}</span></label>
                <label className="flex items-center gap-2 cursor-pointer"><input type="checkbox" checked={form.hide_expenses} disabled={form.is_private} onChange={(e) => setForm({ ...form, hide_expenses: e.target.checked })} className="accent-dp-secondary" /><span className="font-sans text-[14px]">{t('pj.hideExpenses')}</span></label>
                {feeChargingCategory(form.category) && (
                  <div>
                    <label className="flex items-center gap-2 cursor-pointer"><input type="checkbox" checked={form.hide_fees} disabled={form.is_private} onChange={(e) => setForm({ ...form, hide_fees: e.target.checked })} className="accent-dp-secondary" /><span className="font-sans text-[14px]">{t('pj.hideFees')}</span></label>
                    <p className="font-sans text-[12px] text-dp-on-surface-variant mt-1 ms-6">{t('pj.hideFeesHint')}</p>
                  </div>
                )}
                <div className="border-t border-dp-outline-variant pt-2.5">
                  <label className="flex items-center gap-2 cursor-pointer"><input type="checkbox" checked={form.is_private} onChange={(e) => setForm({ ...form, is_private: e.target.checked })} className="accent-dp-secondary" /><span className="font-sans text-[14px] font-semibold">{t('pj.privateProject')}</span></label>
                  {form.is_private && <p className="font-sans text-[12px] text-dp-on-surface-variant mt-1">{t('pj.privateProjectHint')}</p>}
                </div>
              </div>

              <BeltTextField value={form.beltText} onChange={(v) => setForm({ ...form, beltText: v })} />
              <button onClick={save} className="w-full bg-dp-secondary text-white py-3 rounded-lg font-sans text-[11px] font-semibold hover:bg-dp-primary transition-all cursor-pointer">{editing ? t('pj.updateProjectBtn') : t('pj.createProjectBtn')}</button>
            </div>
          </div>
        </div>
      )}
    </div>
  )
}

function StatusPill({ status }: { status: string }) {
  const { t } = useLocale()
  const s: Record<string, string> = { ongoing: 'bg-amber-100 text-amber-800', completed: 'bg-dp-primary text-white', upcoming: 'bg-blue-100 text-blue-800', announced: 'bg-slate-200 text-slate-600', reviewing: 'bg-purple-100 text-purple-800', rejected: 'bg-red-100 text-red-700' }
  return <span className={`text-[10px] uppercase font-bold px-2 py-0.5 rounded-full font-sans ${s[status] ?? ''}`}>{t(statusLabelKey[status] ?? status, status)}</span>
}
