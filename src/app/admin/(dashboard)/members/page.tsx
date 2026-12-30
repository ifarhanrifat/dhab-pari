'use client'
import { useEffect, useState } from 'react'
import Image from 'next/image'
import { createClient } from '@/lib/supabase/client'
import { PlusCircle, X, Pencil, Trash2, Gem, Check, UserPlus, Copy } from 'lucide-react'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { ImageUpload } from '@/components/admin/ImageUpload'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'

interface Member {
  id: string; name: string; name_ur: string | null; position: string; position_ur: string | null; phone: string | null
  bio: string | null; bio_ur: string | null; display_order: number; is_active: boolean; photo_url: string | null
  admin_user_id: string | null; proxy_admin_user_id: string | null; uses_smartphone: boolean; handles_non_whatsapp_notice: boolean
}
interface AdminUserOpt { id: string; full_name: string }
// Diamond-tier perk, 2026-12-08: eligible donors can apply here; this is
// an intake/review queue only -- approving does NOT create a login or a
// public roster row by itself, that's still a deliberate "Add Member"
// below, same as for anyone else.
interface Application {
  id: string; message: string; status: string; created_at: string
  portal_users: { full_name: string; mobile: string | null } | { full_name: string; mobile: string | null }[] | null
}
const empty = {
  name: '', name_ur: '', position: '', position_ur: '', phone: '', bio: '', bio_ur: '', display_order: 0, is_active: true, photo_url: '',
  admin_user_id: '', proxy_admin_user_id: '', uses_smartphone: true, handles_non_whatsapp_notice: false,
}

export default function AdminMembersPage() {
  const { t, isUrdu } = useLocale()
  const [members, setMembers] = useState<Member[]>([])
  const [adminUsers, setAdminUsers] = useState<AdminUserOpt[]>([])
  const [applications, setApplications] = useState<Application[]>([])
  const [loading, setLoading] = useState(true)
  const [showForm, setShowForm] = useState(false)
  const [editing, setEditing] = useState<string | null>(null)
  const [form, setForm] = useState(empty)
  const [inviting, setInviting] = useState<Member | null>(null)
  const [inviteMobile, setInviteMobile] = useState('')
  const [inviteLink, setInviteLink] = useState<string | null>(null)
  const [sendingInvite, setSendingInvite] = useState(false)
  const supabase = createClient()

  const load = async () => {
    const [membersRes, adminUsersRes, applicationsRes] = await Promise.all([
      supabase.from('committee_members').select('*').order('display_order'),
      // Used to link a committee member to their own login (or a fixed standing
      // proxy for the members without smartphones) — see Meetings & Agenda.
      // Only visible for admin-tier callers per admin_users RLS; degrades
      // gracefully to an empty list otherwise (fields just show "Not linked").
      supabase.from('admin_users').select('id, full_name').eq('is_active', true).order('full_name'),
      supabase.from('committee_membership_applications').select('*, portal_users(full_name, mobile)').eq('status', 'pending').order('created_at', { ascending: false }),
    ])
    setMembers(membersRes.data ?? [])
    setAdminUsers(adminUsersRes.data ?? [])
    setApplications((applicationsRes.data ?? []) as Application[])
    setLoading(false)
  }
  useEffect(() => { load() }, [])

  const applicant = (a: Application) => Array.isArray(a.portal_users) ? a.portal_users[0] : a.portal_users

  const reviewer = async () => {
    const { data: { user } } = await supabase.auth.getUser()
    const { data: me } = await supabase.from('admin_users').select('id').eq('auth_user_id', user!.id).single()
    return me?.id
  }
  const decideApplication = async (id: string, status: 'approved' | 'rejected') => {
    const reviewedBy = await reviewer()
    const { error } = await supabase.from('committee_membership_applications')
      .update({ status, reviewed_by: reviewedBy, reviewed_at: new Date().toISOString() }).eq('id', id)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(status === 'approved' ? t('mod.approved') : t('mod.rejected')); load()
  }

  const adminUserName = (id: string | null) => adminUsers.find((a) => a.id === id)?.full_name ?? null

  // Phase 1 of the Community App plan's committee-onboarding piece: sends a
  // one-time, 48h invite rather than letting a committee member claim a
  // login themselves. accept_committee_invite() checks the mobile matches
  // their own portal account before linking anything — this button only
  // issues the token, it never grants access by itself.
  const sendInvite = async () => {
    if (!inviting || !inviteMobile.trim()) return
    setSendingInvite(true)
    try {
      const { data, error } = await supabase.rpc('invite_committee_member', { p_committee_member_id: inviting.id, p_mobile: inviteMobile.trim() })
      if (error) throw error
      const token = (data as { token: string }).token
      setInviteLink(`https://www.dhabpari.com/portal/accept-invite?token=${token}`)
    } catch (e) {
      toast.error(friendlyError(e))
    } finally {
      setSendingInvite(false)
    }
  }
  const closeInvite = () => { setInviting(null); setInviteMobile(''); setInviteLink(null) }

  const save = async () => {
    if (!form.name.trim() || !form.position.trim()) { toast.error(t('mb.nameAndPositionRequired')); return }
    const payload = {
      ...form, phone: form.phone || null, bio: form.bio || null, bio_ur: form.bio_ur || null, name_ur: form.name_ur || null, position_ur: form.position_ur || null,
      admin_user_id: form.admin_user_id || null, proxy_admin_user_id: form.proxy_admin_user_id || null, photo_url: form.photo_url || null,
    }
    if (editing) { const { error } = await supabase.from('committee_members').update(payload).eq('id', editing); if (error) { toast.error(friendlyError(error)); return }; toast.success(t('mb.updated')) }
    else { const { error } = await supabase.from('committee_members').insert(payload); if (error) { toast.error(friendlyError(error)); return }; toast.success(t('mb.added')) }
    setShowForm(false); setEditing(null); setForm(empty); load()
  }
  const edit = (m: Member) => {
    setForm({
      name: m.name, name_ur: m.name_ur ?? '', position: m.position, position_ur: m.position_ur ?? '', phone: m.phone ?? '',
      bio: m.bio ?? '', bio_ur: m.bio_ur ?? '', display_order: m.display_order, is_active: m.is_active, photo_url: m.photo_url ?? '',
      admin_user_id: m.admin_user_id ?? '', proxy_admin_user_id: m.proxy_admin_user_id ?? '', uses_smartphone: m.uses_smartphone,
      handles_non_whatsapp_notice: m.handles_non_whatsapp_notice,
    })
    setEditing(m.id); setShowForm(true)
  }
  const remove = async (id: string) => { if (!confirm(t('mb.confirmRemove'))) return; await supabase.from('committee_members').delete().eq('id', id); toast.success(t('mb.removed')); load() }

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'}>
      <div className="flex items-center justify-between gap-3 flex-wrap mb-6">
        <h1 className="font-heading text-[14px] font-bold text-dp-primary">{t('z.committeeMembers')}</h1>
        <button onClick={() => { setForm(empty); setEditing(null); setShowForm(true) }} className="flex items-center gap-2 px-4 py-2 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all"><PlusCircle size={16} /> {t('z.addMember')}</button>
      </div>
      {!loading && (
        <div className="bg-white border border-dp-outline-variant rounded-lg p-5 mb-6">
          <h2 className="font-heading text-[13px] font-bold text-dp-primary flex items-center gap-2 mb-1"><Gem size={15} className="text-cyan-600" /> {t('mb.committeeApplications')}</h2>
          <p className="font-sans text-[11.5px] text-dp-on-surface-variant mb-4">{t('mb.applyApprovedHint')}</p>
          {applications.length === 0 ? (
            <p className="font-sans text-[13px] text-dp-on-surface-variant">{t('mb.applyNoneYet')}</p>
          ) : (
            <div className="space-y-3">
              {applications.map((a) => {
                const p = applicant(a)
                return (
                  <div key={a.id} className="border border-dp-outline-variant rounded-lg p-4">
                    <div className="flex items-center justify-between gap-3 flex-wrap mb-1.5">
                      <span className="font-sans text-[13.5px] font-bold text-dp-on-surface">{p?.full_name ?? t('mb.unknown')}</span>
                      <span className="font-sans text-[11px] text-dp-on-surface-variant">{new Date(a.created_at).toLocaleDateString()}</span>
                    </div>
                    {p?.mobile && <p className="font-sans text-[12px] text-dp-on-surface-variant mb-2">{p.mobile}</p>}
                    <p className="font-sans text-[13px] text-dp-on-surface whitespace-pre-wrap mb-3">{a.message}</p>
                    <div className="flex gap-2">
                      <button onClick={() => decideApplication(a.id, 'approved')} className="flex items-center gap-1.5 px-3 py-1.5 bg-emerald-600 text-white rounded-lg font-sans text-[11.5px] font-semibold cursor-pointer hover:bg-emerald-700"><Check size={13} /> {t('mod.approve')}</button>
                      <button onClick={() => decideApplication(a.id, 'rejected')} className="flex items-center gap-1.5 px-3 py-1.5 border border-dp-error text-dp-error rounded-lg font-sans text-[11.5px] font-semibold cursor-pointer hover:bg-dp-error/10"><X size={13} /> {t('mod.reject')}</button>
                    </div>
                  </div>
                )
              })}
            </div>
          )}
        </div>
      )}
      <div className="space-y-4">
        {loading && <div className="text-center py-12 text-dp-on-surface-variant"><LoadingDots /></div>}
        {!loading && members.map((m) => (
          <div key={m.id} className="bg-white border border-dp-outline-variant rounded-lg p-5 flex items-center justify-between gap-4 hover:border-dp-secondary transition-all">
            <div className="flex items-center gap-4">
              {m.photo_url ? (
                <Image src={m.photo_url} alt={m.name} width={48} height={48} className="w-12 h-12 rounded-full object-cover shrink-0" />
              ) : (
                <div className="w-12 h-12 rounded-full bg-dp-primary-container text-dp-on-primary-container flex items-center justify-center font-bold font-sans text-[16px] shrink-0">
                  {m.name.split(' ').map((w) => w[0]).join('').slice(0, 2).toUpperCase()}
                </div>
              )}
              <div>
                <h3 className="font-sans text-[14px] font-bold text-dp-on-surface">{m.name}</h3>
                <p className="font-sans text-[14px] text-dp-secondary font-semibold">{m.position}</p>
                {m.phone && <p className="font-sans text-[12px] text-dp-on-surface-variant">{m.phone}</p>}
                <p className="font-sans text-[11.5px] text-dp-on-surface-variant mt-0.5">
                  {m.admin_user_id
                    ? `${t('mb.loginPrefix')} ${adminUserName(m.admin_user_id) ?? t('mb.unknown')}`
                    : m.proxy_admin_user_id
                      ? `${t('mb.proxyPrefix')} ${adminUserName(m.proxy_admin_user_id) ?? t('mb.unknown')}`
                      : t('mb.noLoginOrProxy')}
                </p>
              </div>
            </div>
            <div className="flex items-center gap-2 shrink-0">
              <span className={`text-[10px] font-bold font-sans px-2 py-0.5 rounded-full ${m.is_active ? 'bg-dp-secondary-container text-dp-on-secondary-container' : 'bg-dp-surface-container text-dp-on-surface-variant'}`}>{m.is_active ? t('g.active') : t('g.inactive')}</span>
              <span className="text-[12px] font-sans text-dp-on-surface-variant">#{m.display_order}</span>
              {!m.admin_user_id && (
                <button onClick={() => setInviting(m)} title="Invite to link their portal account" className="p-2 text-dp-secondary hover:bg-dp-secondary/10 rounded-lg cursor-pointer"><UserPlus size={16} /></button>
              )}
              <button onClick={() => edit(m)} className="p-2 text-dp-primary hover:bg-dp-primary/10 rounded-lg cursor-pointer"><Pencil size={16} /></button>
              <button onClick={() => remove(m.id)} className="p-2 text-dp-error hover:bg-dp-error/10 rounded-lg cursor-pointer"><Trash2 size={16} /></button>
            </div>
          </div>
        ))}
      </div>
      {inviting && (
        <div className="fixed inset-0 bg-black/50 z-[100] flex items-center justify-center p-4" onClick={closeInvite}>
          <div className="bg-white rounded-lg p-6 w-full max-w-md shadow-xl" onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between mb-4"><h2 className="font-heading text-[14px] font-bold text-dp-primary">Invite {inviting.name} to link their account</h2><button onClick={closeInvite} className="cursor-pointer"><X size={20} /></button></div>
            {!inviteLink ? (
              <>
                <p className="font-sans text-[13px] text-dp-on-surface-variant mb-3">
                  They'll verify this mobile number matches their own portal account before anything is linked — this never grants access by itself.
                </p>
                <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">Their portal mobile number</label>
                <input value={inviteMobile} onChange={(e) => setInviteMobile(e.target.value)} placeholder="03xxxxxxxxx" className="input-field mb-4" />
                <button onClick={sendInvite} disabled={sendingInvite || !inviteMobile.trim()} className="w-full bg-dp-secondary text-white py-3 rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all disabled:opacity-50">
                  {sendingInvite ? 'Sending…' : 'Create invite'}
                </button>
              </>
            ) : (
              <>
                <p className="font-sans text-[13px] text-dp-on-surface-variant mb-3">Send this link — it expires in 48 hours and can only be used by that mobile number's own portal account.</p>
                <div className="flex items-center gap-2 mb-4">
                  <input readOnly value={inviteLink} className="input-field flex-1 text-[12px]" />
                  <button onClick={() => { navigator.clipboard.writeText(inviteLink); toast.success('Copied') }} className="p-2.5 border border-dp-outline-variant rounded-lg cursor-pointer"><Copy size={16} /></button>
                </div>
                <a href={`https://wa.me/?text=${encodeURIComponent(`Assalam o Alaikum ${inviting.name}, please tap this link to link your account for the committee workspace: ${inviteLink}`)}`}
                  target="_blank" rel="noopener noreferrer" className="w-full block text-center bg-dp-secondary text-white py-3 rounded-lg font-sans text-[11px] font-semibold hover:bg-dp-primary transition-all">Share via WhatsApp</a>
              </>
            )}
          </div>
        </div>
      )}
      {showForm && (
        <div className="fixed inset-0 bg-black/50 z-[100] flex items-center justify-center p-4" onClick={() => setShowForm(false)}>
          <div className="bg-white rounded-lg p-6 w-full max-w-lg max-h-[90vh] overflow-y-auto shadow-xl" onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between mb-6"><h2 className="font-heading text-[14px] font-bold text-dp-primary">{editing ? t('mb.editMemberTitle') : t('mb.addMemberTitle')}</h2><button onClick={() => setShowForm(false)} className="cursor-pointer"><X size={20} /></button></div>
            <div className="space-y-4">
              <ImageUpload bucket="images" label={t('mb.photoOptional')} optional currentUrl={form.photo_url} onUpload={(url) => setForm({ ...form, photo_url: url })} />
              <div className="grid grid-cols-2 gap-4">
                <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('z.nameEn')}</label><input value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} className="input-field" /></div>
                <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('z.nameUr')}</label><input value={form.name_ur} onChange={(e) => setForm({ ...form, name_ur: e.target.value })} className="input-field" style={{ fontFamily: 'var(--font-urdu-ui)', direction: 'rtl' }} /></div>
              </div>
              <div className="grid grid-cols-2 gap-4">
                <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('z.positionEn')}</label><input value={form.position} onChange={(e) => setForm({ ...form, position: e.target.value })} className="input-field" /></div>
                <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('z.positionUr')}</label><input value={form.position_ur} onChange={(e) => setForm({ ...form, position_ur: e.target.value })} className="input-field" style={{ fontFamily: 'var(--font-urdu-ui)', direction: 'rtl' }} /></div>
              </div>
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('a.phone')}</label><input value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} className="input-field" /></div>
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('mb.bioLabel')}</label><textarea value={form.bio} onChange={(e) => setForm({ ...form, bio: e.target.value })} rows={3} className="input-field resize-none" /></div>
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('z.bioUr')}</label><textarea value={form.bio_ur} onChange={(e) => setForm({ ...form, bio_ur: e.target.value })} rows={3} className="input-field resize-none" style={{ fontFamily: 'var(--font-urdu-ui)', direction: 'rtl' }} /></div>
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('g.displayOrder')}</label><input type="number" value={form.display_order || ''} onChange={(e) => setForm({ ...form, display_order: +e.target.value })} className="input-field" /></div>
              <label className="flex items-center gap-2 cursor-pointer"><input type="checkbox" checked={form.is_active} onChange={(e) => setForm({ ...form, is_active: e.target.checked })} className="accent-dp-secondary" /><span className="font-sans text-[14px]">{t('z.activeMember')}</span></label>

              <div className="border-t border-dp-outline-variant pt-4 mt-2">
                <p className="font-sans text-[13px] font-bold text-dp-on-surface-variant uppercase tracking-[0.05em] mb-3">{t('mt.title')}</p>
                <label className="flex items-center gap-2 cursor-pointer mb-3">
                  <input type="checkbox" checked={form.uses_smartphone} onChange={(e) => setForm({ ...form, uses_smartphone: e.target.checked })} className="accent-dp-secondary" />
                  <span className="font-sans text-[14px]">{t('z.usesSmartphone')}</span>
                </label>
                <label className="flex items-center gap-2 cursor-pointer mb-3">
                  <input type="checkbox" checked={form.handles_non_whatsapp_notice} onChange={(e) => setForm({ ...form, handles_non_whatsapp_notice: e.target.checked })} className="accent-dp-secondary" />
                  <span className="font-sans text-[14px]">{t('mb.personallyInformsNote')}</span>
                </label>
                <div className="mb-3">
                  <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('z.softwareLogin')}</label>
                  <select value={form.admin_user_id} onChange={(e) => setForm({ ...form, admin_user_id: e.target.value })} className="input-field">
                    <option value="">{t('z.notLinked')}</option>
                    {adminUsers.map((a) => <option key={a.id} value={a.id}>{a.full_name}</option>)}
                  </select>
                </div>
                {!form.uses_smartphone && (
                  <div>
                    <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('mb.standingProxyLabel')}</label>
                    <select value={form.proxy_admin_user_id} onChange={(e) => setForm({ ...form, proxy_admin_user_id: e.target.value })} className="input-field">
                      <option value="">{t('z.noProxy')}</option>
                      {adminUsers.map((a) => <option key={a.id} value={a.id}>{a.full_name}</option>)}
                    </select>
                  </div>
                )}
              </div>
              <button onClick={save} className="w-full bg-dp-secondary text-white py-3 rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all">{editing ? t('mb.updateMemberBtn') : t('mb.addMemberBtn')}</button>
            </div>
          </div>
        </div>
      )}
    </div>
  )
}
