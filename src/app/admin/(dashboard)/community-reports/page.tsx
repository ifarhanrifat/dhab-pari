'use client'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { AlertTriangle, X, Check, CheckCircle2, RotateCcw } from 'lucide-react'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'

type Kind = 'civic_problem' | 'help_request'

interface Report {
  id: string; kind: Kind; category: string; title: string | null; description: string | null; photo_url: string | null
  location_text: string | null; contact_name: string | null; contact_mobile: string | null
  status: string; admin_notes: string | null; created_at: string
  moderation_status: string; is_active: boolean
  portal_users: { full_name: string; mobile: string | null } | { full_name: string; mobile: string | null }[] | null
}

const CIVIC_STATUSES = ['reported', 'assigned', 'in_progress', 'fixed']
const CIVIC_STATUS_TONE: Record<string, string> = {
  reported: 'bg-amber-100 text-amber-700', assigned: 'bg-sky-100 text-sky-700',
  in_progress: 'bg-blue-100 text-blue-700', fixed: 'bg-emerald-100 text-emerald-700',
}

// Real ask, 2026-10-01 (kept exactly, moved here from admin/notifications):
// "the date of start and date of expiry is very hard to set make it
// easy" — quick preset buttons above the raw input.
const EXPIRY_PRESETS: [string, number][] = [
  ['6h', 6 * 3600000], ['1d', 24 * 3600000], ['3d', 3 * 24 * 3600000], ['1w', 7 * 24 * 3600000], ['2w', 14 * 24 * 3600000],
]
function toLocalInputValue(d: Date) {
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`
}
function ExpiryPresetButtons({ onPick }: { onPick: (value: string) => void }) {
  return (
    <div className="flex flex-wrap gap-1.5 mb-1.5">
      {EXPIRY_PRESETS.map(([label, ms]) => (
        <button key={label} type="button" onClick={() => onPick(toLocalInputValue(new Date(Date.now() + ms)))}
          className="px-2.5 py-1 rounded-full border border-dp-outline-variant text-[11px] font-sans font-semibold text-dp-on-surface-variant hover:border-dp-secondary hover:text-dp-secondary transition-all cursor-pointer">
          {label}
        </button>
      ))}
    </div>
  )
}

// Real ask, 2026-12-14: merged /admin/civic-reports + /admin/help-requests
// (and help_requests' own pending queue, previously folded into
// /admin/notifications's "one control room") into one screen, kind-
// filterable, after merging their tables into community_reports
// (migration 1045). One real behavioral difference kept exactly:
// approving a help_request ALSO broadcasts it as a real emergency appeal
// (create_appeal, severity='emergency') -- approving a civic_problem is
// just a quiet visibility flip, no broadcast. That was never a code
// accident, it's the whole point of "ask for help" vs "report a pothole."
export default function AdminCommunityReportsPage() {
  const { t, isUrdu } = useLocale()
  const [reports, setReports] = useState<Report[]>([])
  const [loading, setLoading] = useState(true)
  const [tab, setTab] = useState<'pending' | 'approved'>('pending')
  const [kindFilter, setKindFilter] = useState<'' | Kind>('')
  const [statusFilter, setStatusFilter] = useState('')
  const [editing, setEditing] = useState<Report | null>(null)
  const [notesDraft, setNotesDraft] = useState('')
  const [statusDraft, setStatusDraft] = useState('')
  const [pendingExpiry, setPendingExpiry] = useState<Record<string, string>>({})
  const supabase = createClient()

  const load = async () => {
    const { data } = await supabase.from('community_reports').select('*, portal_users(full_name, mobile)').order('created_at', { ascending: false })
    setReports((data ?? []) as Report[]); setLoading(false)
  }
  useEffect(() => { load() }, [])

  const reviewer = async () => {
    const { data: { user } } = await supabase.auth.getUser()
    const { data: me } = await supabase.from('admin_users').select('id').eq('auth_user_id', user!.id).single()
    return me?.id
  }

  const approve = async (r: Report) => {
    const reviewedBy = await reviewer()
    const { error } = await supabase.from('community_reports').update({ moderation_status: 'approved', is_active: true, reviewed_by: reviewedBy, reviewed_at: new Date().toISOString() }).eq('id', r.id)
    if (error) { toast.error(friendlyError(error)); return }

    if (r.kind === 'help_request') {
      const catLabel = t(`hr.cat.${r.category}`)
      const bodyUr = `${catLabel}: ${r.description} — رابطہ: ${r.contact_name} (${r.contact_mobile})`
      const bodyEn = `${catLabel}: ${r.description} — Contact: ${r.contact_name} (${r.contact_mobile})`
      const customExpiry = pendingExpiry[r.id]
      const { error: appealErr } = await supabase.rpc('create_appeal', {
        p_kind: 'other', p_severity: 'emergency', p_alert_type: 'help_request',
        p_body_ur: bodyUr, p_body_en: bodyEn, p_title_ur: 'مدد درکار ہے', p_title_en: 'Need Help',
        p_contact_name: r.contact_name, p_contact_number: r.contact_mobile,
        p_expires_at: customExpiry ? new Date(customExpiry).toISOString() : null,
      })
      if (appealErr) { toast.error(t('mod.approvedNoBroadcast') + ': ' + friendlyError(appealErr)); load(); return }
      toast.success(t('mod.approvedAndBroadcast'))
    } else {
      toast.success(t('mod.approved'))
    }
    load()
  }
  const reject = async (r: Report) => {
    const reviewedBy = await reviewer()
    const { error } = await supabase.from('community_reports').update({ moderation_status: 'rejected', reviewed_by: reviewedBy, reviewed_at: new Date().toISOString() }).eq('id', r.id)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mod.rejected')); load()
  }

  const openEdit = (r: Report) => { setEditing(r); setStatusDraft(r.status); setNotesDraft(r.admin_notes ?? '') }
  const saveEdit = async () => {
    if (!editing) return
    const { error } = await supabase.from('community_reports').update({ status: statusDraft, admin_notes: notesDraft.trim() || null, updated_at: new Date().toISOString() }).eq('id', editing.id)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('cr.updated')); setEditing(null); load()
  }
  const toggleHelpResolved = async (r: Report) => {
    const nextStatus = r.status === 'open' ? 'resolved' : 'open'
    const { error } = await supabase.from('community_reports').update({ status: nextStatus, updated_at: new Date().toISOString() }).eq('id', r.id)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(nextStatus === 'resolved' ? t('hr.markedResolved') : t('hr.markedOpen')); load()
  }

  const pending = reports.filter((r) => r.moderation_status === 'pending')
  const approved = reports.filter((r) => r.moderation_status === 'approved')
  const shown = (tab === 'pending' ? pending : approved)
    .filter((r) => !kindFilter || r.kind === kindFilter)
    .filter((r) => tab === 'pending' || r.kind !== 'civic_problem' || !statusFilter || r.status === statusFilter)
  const reporterOf = (r: Report) => Array.isArray(r.portal_users) ? r.portal_users[0] : r.portal_users

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'}>
      <div className="flex items-center justify-between gap-3 flex-wrap mb-6">
        <h1 className="font-heading text-[14px] font-bold text-dp-primary flex items-center gap-2"><AlertTriangle size={15} /> {t('cmr.adminPageTitle')}</h1>
        <div className="flex gap-2 flex-wrap">
          <button onClick={() => setTab('pending')} className={`px-4 py-2 rounded-lg font-sans text-[11px] font-semibold cursor-pointer transition-all ${tab === 'pending' ? 'bg-dp-primary text-white' : 'border border-dp-outline-variant text-dp-on-surface-variant'}`}>
            {t('mod.pending')} {pending.length > 0 && `(${pending.length})`}
          </button>
          <button onClick={() => setTab('approved')} className={`px-4 py-2 rounded-lg font-sans text-[11px] font-semibold cursor-pointer transition-all ${tab === 'approved' ? 'bg-dp-primary text-white' : 'border border-dp-outline-variant text-dp-on-surface-variant'}`}>
            {t('mod.approved')}
          </button>
          <select value={kindFilter} onChange={(e) => setKindFilter(e.target.value as '' | Kind)} className="input-field w-auto">
            <option value="">{t('cmr.allKinds')}</option>
            <option value="civic_problem">{t('cmr.kindCivic')}</option>
            <option value="help_request">{t('cmr.kindHelp')}</option>
          </select>
          {tab === 'approved' && kindFilter !== 'help_request' && (
            <select value={statusFilter} onChange={(e) => setStatusFilter(e.target.value)} className="input-field w-auto">
              <option value="">{t('cr.allStatuses')}</option>
              {CIVIC_STATUSES.map((s) => <option key={s} value={s}>{t(`cr.status.${s}`)}</option>)}
            </select>
          )}
        </div>
      </div>
      <div className="space-y-3">
        {loading && <div className="text-center py-12 text-dp-on-surface-variant"><LoadingDots /></div>}
        {!loading && shown.map((r) => {
          const reporter = reporterOf(r)
          return (
            <div key={r.id} className={`bg-white border rounded-lg p-4 flex items-start justify-between gap-4 flex-wrap ${tab === 'pending' ? 'border-amber-300' : 'border-dp-outline-variant'}`}>
              <button
                onClick={() => tab === 'approved' && r.kind === 'civic_problem' && openEdit(r)}
                className="min-w-0 text-start flex-1 cursor-pointer"
              >
                <div className="flex items-center gap-2 flex-wrap">
                  <span className="text-[10px] font-bold px-2 py-0.5 rounded-full bg-dp-surface-container-high uppercase font-sans">
                    {r.kind === 'civic_problem' ? t('cmr.kindCivic') : t('cmr.kindHelp')}
                  </span>
                  <span className="text-[10px] font-bold px-2 py-0.5 rounded-full bg-dp-surface-container-high uppercase font-sans">
                    {t(r.kind === 'civic_problem' ? `cr.cat.${r.category}` : `hr.cat.${r.category}`)}
                  </span>
                  {tab === 'approved' && r.kind === 'civic_problem' && <span className={`text-[10px] font-bold px-2 py-0.5 rounded-full uppercase ${CIVIC_STATUS_TONE[r.status]}`}>{t(`cr.status.${r.status}`)}</span>}
                  {r.kind === 'help_request' && r.status === 'resolved' && <span className="text-[10px] font-bold px-2 py-0.5 rounded-full uppercase bg-dp-surface-container-high">{t('hr.resolved')}</span>}
                </div>
                <p className="font-sans text-[15px] font-bold text-dp-on-surface mt-1 truncate">{r.title ?? r.description}</p>
                <p className="font-sans text-[12.5px] text-dp-on-surface-variant mt-0.5">
                  {r.kind === 'civic_problem'
                    ? `${reporter?.full_name ?? '—'}${reporter?.mobile ? ` · ${reporter.mobile}` : ''}${r.location_text ? ` · ${r.location_text}` : ''}`
                    : `${r.contact_name} · ${r.contact_mobile}${r.location_text ? ` · ${r.location_text}` : ''}`}
                </p>
              </button>
              {tab === 'pending' && (
                <div className="flex items-end gap-2 shrink-0">
                  {r.kind === 'help_request' && (
                    <div>
                      <label className="block font-sans text-[11px] text-dp-on-surface-variant mb-1">{t('al.customExpiryOptional')}</label>
                      <ExpiryPresetButtons onPick={(v) => setPendingExpiry({ ...pendingExpiry, [r.id]: v })} />
                      <input type="datetime-local" value={pendingExpiry[r.id] ?? ''} onChange={(e) => setPendingExpiry({ ...pendingExpiry, [r.id]: e.target.value })} className="input-field text-[12.5px] py-1.5" />
                    </div>
                  )}
                  <button onClick={() => approve(r)} title={r.kind === 'help_request' ? t('mod.approveAndBroadcast') : t('mod.approve')} className="p-2 bg-emerald-600 text-white rounded-lg cursor-pointer hover:bg-emerald-700"><Check size={15} /></button>
                  <button onClick={() => reject(r)} title={t('mod.reject')} className="p-2 border border-dp-outline-variant text-dp-on-surface-variant rounded-lg cursor-pointer hover:bg-dp-surface-container-low"><X size={15} /></button>
                </div>
              )}
              {tab === 'approved' && r.kind === 'help_request' && (
                <button onClick={() => toggleHelpResolved(r)} className="p-2 text-dp-on-surface-variant hover:text-dp-secondary cursor-pointer shrink-0">
                  {r.status === 'open' ? <CheckCircle2 size={16} /> : <RotateCcw size={16} />}
                </button>
              )}
            </div>
          )
        })}
        {!loading && shown.length === 0 && <p className="text-center py-12 text-dp-on-surface-variant font-sans text-[14px]">{tab === 'pending' ? t('mod.nothingPending') : t('cr.noneFound')}</p>}
      </div>

      {editing && (
        <div className="fixed inset-0 bg-black/50 z-[100] flex items-center justify-center p-4" onClick={() => setEditing(null)}>
          <div className="dp-modal-box bg-white rounded-lg w-full max-w-lg shadow-xl" onClick={(e) => e.stopPropagation()}>
            <div className="dp-modal-head flex items-center justify-between">
              <h2 className="font-heading text-[14px] font-bold text-dp-primary">{editing.title}</h2>
              <button onClick={() => setEditing(null)} className="cursor-pointer"><X size={20} /></button>
            </div>
            <div className="dp-modal-body">
              {editing.photo_url && <img src={editing.photo_url} alt="" className="w-full rounded-lg mb-4 max-h-64 object-cover" />}
              {editing.description && <p className="font-sans text-[13.5px] text-dp-on-surface-variant mb-4">{editing.description}</p>}
              <div className="space-y-4">
                <div>
                  <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('cr.status.label')}</label>
                  <select value={statusDraft} onChange={(e) => setStatusDraft(e.target.value)} className="input-field">
                    {CIVIC_STATUSES.map((s) => <option key={s} value={s}>{t(`cr.status.${s}`)}</option>)}
                  </select>
                </div>
                <div>
                  <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('cr.adminNotes')}</label>
                  <textarea value={notesDraft} onChange={(e) => setNotesDraft(e.target.value)} rows={3} className="input-field resize-none" placeholder={t('cr.adminNotesPlaceholder')} />
                </div>
              </div>
            </div>
            <div className="dp-modal-foot">
              <button onClick={saveEdit} className="w-full bg-dp-secondary text-white py-3 rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all">{t('ic.updateBtn')}</button>
            </div>
          </div>
        </div>
      )}
    </div>
  )
}
