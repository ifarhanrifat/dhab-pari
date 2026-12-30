'use client'

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { createClient } from '@/lib/supabase/client'
import { usePortalUser } from '@/hooks/usePortalUser'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { AlertTriangle, HandHeart, PlusCircle, X, CheckCircle2, RotateCcw, Droplet } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { PortalHelp } from '@/components/portal/PortalHelp'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { ImageUpload } from '@/components/admin/ImageUpload'

type Kind = 'civic_problem' | 'help_request'

interface Report {
  id: string; kind: Kind; category: string; title: string | null; description: string | null; photo_url: string | null
  location_text: string | null; contact_name: string | null; contact_mobile: string | null
  status: string; admin_notes: string | null; created_at: string; moderation_status: string
}

const CIVIC_CATEGORIES = ['street_light', 'garbage', 'water', 'road', 'drainage', 'electricity', 'stray_animals', 'other']
const HELP_CATEGORIES = ['medical', 'transport', 'elderly', 'missing_person', 'fire', 'accident', 'other']
const CIVIC_STATUS_TONE: Record<string, string> = {
  reported: 'bg-amber-100 text-amber-700', assigned: 'bg-sky-100 text-sky-700',
  in_progress: 'bg-blue-100 text-blue-700', fixed: 'bg-emerald-100 text-emerald-700',
}

const emptyCivic = { category: 'street_light', title: '', description: '', photo_url: '', location_text: '' }
const emptyHelp = { category: 'medical', description: '', location_text: '', contact_name: '', contact_mobile: '' }

// Real ask, 2026-12-14: "Report a Problem" and "Ask for Help" were
// near-duplicate features (same shape: category/description/location,
// same moderation workflow) with one real submission ever between the
// two of them. Merged into one sidebar entry and one table
// (community_reports, migration 1045) with a kind toggle -- Suggestions
// was considered too but turned out to be a much bigger, already-load-
// bearing multi-purpose inbox (volunteer sign-ups, role requests), left
// alone deliberately.
export default function CommunityReportsPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const [reports, setReports] = useState<Report[]>([])
  const [loading, setLoading] = useState(true)
  const [showForm, setShowForm] = useState(false)
  const [kind, setKind] = useState<Kind>('civic_problem')
  const [civic, setCivic] = useState(emptyCivic)
  const [help, setHelp] = useState(emptyHelp)
  const [saving, setSaving] = useState(false)

  const load = async () => {
    if (!user) return
    const supabase = createClient()
    const { data } = await supabase.from('community_reports').select('*').eq('portal_user_id', user.id).order('created_at', { ascending: false })
    setReports((data ?? []) as Report[])
    setLoading(false)
  }
  useEffect(() => { load() }, [user])

  const openNew = () => {
    setKind('civic_problem')
    setCivic(emptyCivic)
    setHelp({ ...emptyHelp, contact_name: user?.full_name ?? '', contact_mobile: user?.mobile ?? '' })
    setShowForm(true)
  }

  const save = async () => {
    if (!user) return
    const supabase = createClient()
    setSaving(true)
    const { error } = kind === 'civic_problem'
      ? await (async () => {
          if (!civic.title.trim()) { toast.error(t('cr.titleRequired')); return { error: 'skip' } }
          return supabase.from('community_reports').insert({
            kind: 'civic_problem', portal_user_id: user.id, category: civic.category, title: civic.title.trim(),
            description: civic.description.trim() || null, photo_url: civic.photo_url || null,
            location_text: civic.location_text.trim() || null, status: 'reported',
          })
        })()
      : await (async () => {
          if (!help.description.trim() || !help.contact_name.trim() || !help.contact_mobile.trim()) {
            toast.error(t('hr.fillRequired')); return { error: 'skip' }
          }
          return supabase.from('community_reports').insert({
            kind: 'help_request', portal_user_id: user.id, category: help.category, description: help.description.trim(),
            location_text: help.location_text.trim() || null, contact_name: help.contact_name.trim(), contact_mobile: help.contact_mobile.trim(),
            status: 'open',
          })
        })()
    setSaving(false)
    if (error === 'skip') return
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(kind === 'civic_problem' ? t('cr.reportSubmitted') : t('hr.requestPosted'))
    setShowForm(false); load()
  }

  const toggleHelpStatus = async (r: Report) => {
    const supabase = createClient()
    const nextStatus = r.status === 'open' ? 'resolved' : 'open'
    const { error } = await supabase.from('community_reports').update({ status: nextStatus }).eq('id', r.id)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(nextStatus === 'resolved' ? t('hr.markedResolved') : t('hr.markedOpen'))
    load()
  }

  if (userLoading) return <div className="text-center py-12 text-dp-on-surface-variant font-sans"><LoadingDots /></div>

  return (
    <div>
      <div dir={isUrdu ? 'rtl' : 'ltr'} className="mb-6 flex items-center justify-between flex-wrap gap-3">
        <div>
          <h1 className="font-heading text-[14px] font-bold text-dp-primary flex items-center gap-2"><AlertTriangle size={15} className="text-dp-secondary" /> {t('cmr.pageTitle')} <PortalHelp pageKey="communityReports" /></h1>
          <p className="font-sans text-[14px] text-dp-on-surface-variant mt-1">{t('cmr.blurb')}</p>
        </div>
        <button onClick={openNew} className="flex items-center gap-2 px-4 py-2.5 bg-dp-secondary text-white rounded-lg font-sans text-[13.5px] font-semibold active:scale-[0.98] hover:bg-dp-primary transition-colors cursor-pointer">
          <PlusCircle size={16} /> {t('cmr.newEntry')}
        </button>
      </div>

      {loading ? (
        <p className="font-sans text-[14px] text-dp-on-surface-variant"><LoadingDots /></p>
      ) : reports.length === 0 ? (
        <div className="bg-white border border-dp-outline-variant rounded-lg p-10 text-center max-w-[1200px]">
          <p className="font-sans text-[14px] text-dp-on-surface-variant">{t('cmr.noneYet')}</p>
        </div>
      ) : (
        <div dir={isUrdu ? 'rtl' : 'ltr'} className="space-y-3 max-w-[1200px]">
          {reports.map((r) => (
            <div key={r.id} className={`bg-white border border-dp-outline-variant rounded-lg p-4 ${r.status === 'resolved' ? 'opacity-60' : ''}`}>
              <div className="flex items-start justify-between gap-3">
                <div className="min-w-0">
                  <span className="text-[10px] font-bold px-2 py-0.5 rounded-full bg-dp-surface-container-high uppercase font-sans">
                    {r.kind === 'civic_problem' ? t('cmr.kindCivic') : t('cmr.kindHelp')}
                  </span>
                  <span className="text-[10.5px] font-bold px-2 py-0.5 rounded-full bg-dp-secondary-container text-dp-on-secondary-container uppercase ms-1.5">
                    {t(r.kind === 'civic_problem' ? `cr.cat.${r.category}` : `hr.cat.${r.category}`)}
                  </span>
                  <p className="font-sans text-[15px] font-semibold text-dp-on-surface mt-1.5">{r.title ?? r.description}</p>
                  {r.kind === 'civic_problem' && r.title && r.description && <p className="font-sans text-[13px] text-dp-on-surface-variant mt-0.5">{r.description}</p>}
                  {r.location_text && <p className="font-sans text-[12.5px] text-dp-on-surface-variant mt-1">{r.location_text}</p>}
                  {r.kind === 'help_request' && <p className="font-sans text-[12.5px] text-dp-on-surface-variant mt-1">{r.contact_name} · {r.contact_mobile}</p>}
                  {r.admin_notes && <p className="font-sans text-[12.5px] text-dp-on-surface-variant mt-1.5 bg-dp-surface-container-low rounded p-2">{r.admin_notes}</p>}
                  {r.status === 'resolved' && <span className="text-[10.5px] font-bold px-2 py-0.5 rounded-full bg-dp-surface-container-low text-dp-on-surface-variant mt-1.5 inline-block">{t('hr.resolved')}</span>}
                </div>
                <div className="flex items-center gap-2 shrink-0">
                  {r.moderation_status === 'pending' ? (
                    <span className="text-[10.5px] font-bold px-2.5 py-1 rounded-full uppercase bg-amber-100 text-amber-700">{t('mod.pendingReview')}</span>
                  ) : r.moderation_status === 'rejected' ? (
                    <span className="text-[10.5px] font-bold px-2.5 py-1 rounded-full uppercase bg-red-100 text-red-700">{t('mod.rejectedBadge')}</span>
                  ) : r.kind === 'civic_problem' ? (
                    <span className={`text-[10.5px] font-bold px-2.5 py-1 rounded-full uppercase ${CIVIC_STATUS_TONE[r.status]}`}>{t(`cr.status.${r.status}`)}</span>
                  ) : null}
                  {r.kind === 'help_request' && r.moderation_status === 'approved' && (
                    <button onClick={() => toggleHelpStatus(r)} className="p-2 text-dp-on-surface-variant hover:text-dp-secondary cursor-pointer">
                      {r.status === 'open' ? <CheckCircle2 size={16} /> : <RotateCcw size={16} />}
                    </button>
                  )}
                </div>
              </div>
            </div>
          ))}
        </div>
      )}

      {showForm && (
        <div className="fixed inset-0 bg-black/50 z-[100] flex items-center justify-center p-4" onClick={() => setShowForm(false)}>
          <div dir={isUrdu ? 'rtl' : 'ltr'} className="dp-modal-box bg-white rounded-lg w-full max-w-md shadow-xl" onClick={(e) => e.stopPropagation()}>
            <div className="dp-modal-head flex items-center justify-between">
              <h2 className="font-heading text-[14px] font-bold text-dp-primary">{t('cmr.newEntry')}</h2>
              <button onClick={() => setShowForm(false)} className="cursor-pointer text-dp-on-surface-variant"><X size={20} /></button>
            </div>
            <div className="dp-modal-body space-y-4">
              <div className="flex gap-2">
                <button onClick={() => setKind('civic_problem')} className={`flex-1 flex items-center justify-center gap-1.5 px-3 py-2.5 rounded-lg font-sans text-[12.5px] font-semibold cursor-pointer transition-all ${kind === 'civic_problem' ? 'bg-dp-primary text-white' : 'border border-dp-outline-variant text-dp-on-surface-variant'}`}>
                  <AlertTriangle size={14} /> {t('cmr.kindCivic')}
                </button>
                <button onClick={() => setKind('help_request')} className={`flex-1 flex items-center justify-center gap-1.5 px-3 py-2.5 rounded-lg font-sans text-[12.5px] font-semibold cursor-pointer transition-all ${kind === 'help_request' ? 'bg-dp-primary text-white' : 'border border-dp-outline-variant text-dp-on-surface-variant'}`}>
                  <HandHeart size={14} /> {t('cmr.kindHelp')}
                </button>
              </div>

              {kind === 'civic_problem' ? (
                <>
                  <div>
                    <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('w.category')}</label>
                    <select value={civic.category} onChange={(e) => setCivic({ ...civic, category: e.target.value })} className="input-field">
                      {CIVIC_CATEGORIES.map((c) => <option key={c} value={c}>{t(`cr.cat.${c}`)}</option>)}
                    </select>
                  </div>
                  <div>
                    <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('cr.problemTitle')}</label>
                    <input value={civic.title} onChange={(e) => setCivic({ ...civic, title: e.target.value })} placeholder={t('cr.problemTitlePlaceholder')} className="input-field" />
                  </div>
                  <div>
                    <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('w.descriptionOptional')}</label>
                    <textarea value={civic.description} onChange={(e) => setCivic({ ...civic, description: e.target.value })} rows={3} className="input-field resize-none" />
                  </div>
                  <ImageUpload bucket="images" currentUrl={civic.photo_url} onUpload={(url) => setCivic({ ...civic, photo_url: url })} label={t('lf.photoOptional')} optional />
                  <div>
                    <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('lf.location')}</label>
                    <input value={civic.location_text} onChange={(e) => setCivic({ ...civic, location_text: e.target.value })} placeholder={t('cr.locationPlaceholder')} className="input-field" />
                  </div>
                </>
              ) : (
                <>
                  <div dir={isUrdu ? 'rtl' : 'ltr'} className="bg-red-50 border border-red-200 rounded-lg p-3 flex items-center justify-between gap-3">
                    <p className="font-sans text-[12.5px] text-red-900"><Droplet size={13} className="inline me-1" /> {t('hr.bloodRedirect')}</p>
                    <Link href="/blood" className="text-red-700 font-semibold text-[11px] shrink-0 hover:underline">{t('hr.goToBlood')}</Link>
                  </div>
                  <div>
                    <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('w.category')}</label>
                    <select value={help.category} onChange={(e) => setHelp({ ...help, category: e.target.value })} className="input-field">
                      {HELP_CATEGORIES.map((c) => <option key={c} value={c}>{t(`hr.cat.${c}`)}</option>)}
                    </select>
                  </div>
                  <div>
                    <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('hr.description')}</label>
                    <textarea value={help.description} onChange={(e) => setHelp({ ...help, description: e.target.value })} rows={3} className="input-field resize-none" placeholder={t('hr.descriptionPlaceholder')} />
                  </div>
                  <div>
                    <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('lf.location')}</label>
                    <input value={help.location_text} onChange={(e) => setHelp({ ...help, location_text: e.target.value })} className="input-field" />
                  </div>
                  <div className="border-t border-dp-outline-variant pt-4">
                    <p className="font-sans text-[12px] font-bold text-dp-on-surface-variant uppercase tracking-wide mb-3">{t('p.publicContactInfo')}</p>
                    <div className="space-y-3">
                      <div>
                        <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('p.contactName')}</label>
                        <input value={help.contact_name} onChange={(e) => setHelp({ ...help, contact_name: e.target.value })} className="input-field" />
                      </div>
                      <div>
                        <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('g.mobileReq')}</label>
                        <input value={help.contact_mobile} onChange={(e) => setHelp({ ...help, contact_mobile: e.target.value })} className="input-field" />
                      </div>
                    </div>
                  </div>
                </>
              )}
            </div>
            <div className="dp-modal-foot">
              <button onClick={save} disabled={saving} className="w-full bg-dp-secondary text-white py-3 rounded-lg font-sans font-semibold active:scale-[0.98] cursor-pointer hover:bg-dp-primary transition-colors disabled:opacity-50 disabled:cursor-not-allowed">
                {saving ? t('p.saving') : kind === 'civic_problem' ? t('cr.submitReport') : t('hr.submitRequest')}
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  )
}
