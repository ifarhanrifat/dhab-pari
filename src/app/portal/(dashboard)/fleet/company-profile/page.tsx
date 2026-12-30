'use client'

// Part 2 of the post-Plan-5 security/profile work order: "all bus
// owners will have their own help numbers multiple, their own company
// names... which we never have yet." fleets.name/name_ur/logo_url
// already existed (set via the old payment-info page) but had no real
// editing surface of their own, and there was no way at all to give a
// fleet its own labelled help numbers — every ticket fell back to the
// site's own number. Owner edits here; a fleet manager can view but
// not change anything (same split as fleet/settings' payment page).

import Link from 'next/link'
import { useEffect, useState } from 'react'
import { ChevronLeft, ChevronRight, Phone, Building2, Star, Trash2, AlertTriangle, Pencil, MapPin, History } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { FleetPanel, FleetPanelHead, FleetPanelBody, FleetFormGrid, FleetFormField, FleetStatusPill } from '@/components/portal/FleetPanel'
import { ImageUpload } from '@/components/admin/ImageUpload'
import { ConfirmDialog } from '@/components/admin/ConfirmDialog'

interface HelpNumber { id: string; label: string; phone: string; is_main: boolean; confirmed: boolean }
interface Profile {
  id: string; name: string; name_ur: string | null; logo_url: string | null; is_owner: boolean
  help_numbers: HelpNumber[]
}
// Part E Stage E6, D6.8: "a change-history list". fleet_audit_log /
// log_fleet_action / fleet_audit_log_recent (885) already exist and
// every profile-editing RPC already logs to it (migration 1407 closed
// the one gap, set_main_fleet_help_number) -- this page never called
// fleet_audit_log_recent at all. Reuses the exact AuditEntry shape and
// render pattern fleet/staff/page.tsx's own audit panel already uses.
interface AuditEntry { id: string; actor_name: string | null; action: string; details: Record<string, unknown> | null; created_at: string }
const PROFILE_AUDIT_ACTIONS = new Set(['company_profile_updated', 'help_number_added', 'help_number_updated', 'help_number_removed', 'main_help_number_set'])

export default function FleetCompanyProfilePage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [fleetId, setFleetId] = useState<string | null>(null)
  const [profile, setProfile] = useState<Profile | null>(null)
  const [name, setName] = useState('')
  const [nameUr, setNameUr] = useState('')
  const [logoUrl, setLogoUrl] = useState('')
  const [saving, setSaving] = useState(false)
  const [newLabel, setNewLabel] = useState('')
  const [newPhone, setNewPhone] = useState('')
  const [addingNumber, setAddingNumber] = useState(false)
  // G7, Dec 27 fix order: a backfilled/unconfirmed number had no way
  // to actually become confirmed -- update_fleet_help_number already
  // sets confirmed = true on save (migration 1200), but nothing in
  // this page ever called it; the only "fix" an owner could find was
  // deleting the row and re-adding it from scratch. A real edit
  // flow for an existing row, not just add/delete.
  const [editingId, setEditingId] = useState<string | null>(null)
  const [editLabel, setEditLabel] = useState('')
  const [editPhone, setEditPhone] = useState('')
  const [savingEdit, setSavingEdit] = useState(false)
  const [auditLog, setAuditLog] = useState<AuditEntry[]>([])
  const [pendingDeleteId, setPendingDeleteId] = useState<string | null>(null)

  const load = async () => {
    const { data: mine } = await supabase.rpc('my_managed_fleet')
    const f = mine as { fleet_id: string; is_owner: boolean } | null
    setFleetId(f?.fleet_id ?? null)
    if (f?.fleet_id) {
      const [{ data }, { data: a }] = await Promise.all([
        supabase.rpc('fleet_company_profile', { p_fleet_id: f.fleet_id }),
        f.is_owner ? supabase.rpc('fleet_audit_log_recent', { p_fleet_id: f.fleet_id, p_limit: 100 }) : Promise.resolve({ data: null }),
      ])
      const p = data as Profile | null
      setProfile(p)
      if (p) { setName(p.name ?? ''); setNameUr(p.name_ur ?? ''); setLogoUrl(p.logo_url ?? '') }
      setAuditLog(((a ?? []) as AuditEntry[]).filter((e) => PROFILE_AUDIT_ACTIONS.has(e.action)))
    }
    setLoading(false)
  }

  useEffect(() => {
    if (!user) return
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  const saveProfile = async () => {
    if (!fleetId || !name.trim()) { toast.error(t('mv.enterCounterCityError')); return }
    setSaving(true)
    const { error } = await supabase.rpc('set_fleet_company_profile', { p_fleet_id: fleetId, p_name: name, p_name_ur: nameUr || null, p_logo_url: logoUrl || null })
    setSaving(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.companyProfileSavedToast'))
    load()
  }

  const addHelpNumber = async () => {
    if (!fleetId || !newLabel.trim() || !newPhone.trim()) return
    setAddingNumber(true)
    const { error } = await supabase.rpc('add_fleet_help_number', { p_fleet_id: fleetId, p_label: newLabel, p_phone: newPhone, p_is_main: !(profile?.help_numbers.length) })
    setAddingNumber(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.helpNumberAddedToast'))
    setNewLabel(''); setNewPhone(''); load()
  }

  const setMain = async (id: string) => {
    const { error } = await supabase.rpc('set_main_fleet_help_number', { p_id: id })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.mainNumberSetToast'))
    load()
  }

  const deleteNumber = async (id: string) => {
    const { error } = await supabase.rpc('delete_fleet_help_number', { p_id: id })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.helpNumberDeletedToast'))
    load()
  }

  const openEditNumber = (h: HelpNumber) => {
    setEditingId(h.id); setEditLabel(h.label); setEditPhone(h.phone)
  }

  const saveEditNumber = async () => {
    if (!editingId || !editLabel.trim() || !editPhone.trim()) return
    setSavingEdit(true)
    const { error } = await supabase.rpc('update_fleet_help_number', { p_id: editingId, p_label: editLabel, p_phone: editPhone })
    setSavingEdit(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.helpNumberUpdatedToast'))
    // Dec 29 retest 2.2: update_fleet_help_number always sets
    // confirmed = true on save (1200) -- the badge just never showed
    // it without a hard reload. Update local state immediately instead
    // of only waiting on load()'s own round trip below.
    const savedId = editingId
    setProfile((p) => p && {
      ...p, help_numbers: p.help_numbers.map((h) => h.id === savedId ? { ...h, label: editLabel.trim(), phone: editPhone.trim(), confirmed: true } : h),
    })
    setEditingId(null); load()
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (!fleetId || !profile) return <p className="font-sans text-[13px] text-[#64748b] text-center py-12">{t('mv.noFleetYetHint')}</p>

  const isOwner = profile.is_owner
  const mainUnconfirmed = profile.help_numbers.find((h) => h.is_main && !h.confirmed)

  return (
    <div className="flex flex-col gap-3">
      <div className="flex items-center gap-2">
        <Link href="/portal/fleet" aria-label={t('g.back')} className="shrink-0 w-8 h-8 rounded-full flex items-center justify-center text-[#334155]">
          <ChevronLeft size={18} className={isUrdu ? 'rotate-180' : ''} />
        </Link>
        <h1 className="t-title text-dp-primary truncate">{t('mv.companyProfileHeading')}</h1>
      </div>

      <FleetPanel>
        <FleetPanelHead icon={<Building2 size={14} />} title={t('mv.companyProfileHeading')} description={t('mv.panelDesc.companyProfile')} />
        <FleetPanelBody className="flex flex-col gap-2.5">
          {isOwner ? (
            <>
              <ImageUpload bucket="images" currentUrl={logoUrl || undefined} onUpload={setLogoUrl} label={t('mv.busServiceLogoLabel')} />
              <input value={name} onChange={(e) => setName(e.target.value)} placeholder={t('mv.companyNameLabel')} className="input-field text-[13px]" />
              <input value={nameUr} onChange={(e) => setNameUr(e.target.value)} placeholder={t('mv.companyNameUrLabel')} className="input-field text-[13px]" dir="rtl" />
              {/* Part E Stage E6, D6.8: "a live ticket-header preview."
                  Exact same markup ManualTicketDocument.tsx (the real
                  printed ticket, :179-187) uses for a fleet's own
                  letterhead -- driven by this form's own live state
                  (not the saved profile), so it updates as the owner
                  types, before they've even saved. */}
              {(name || nameUr) && (
                <div className="rounded-lg border border-[#e5e2d0] bg-white p-3">
                  <p className="font-sans text-[10px] font-bold text-[#94a3b8] uppercase tracking-[0.06em] mb-2">{t('mv.ticketPreviewLabel')}</p>
                  <div className="flex items-center gap-3">
                    {logoUrl && <img src={logoUrl} alt="" className="w-14 h-14 rounded-lg object-cover shrink-0 border border-[#e5e2d0]" />}
                    <div className="min-w-0">
                      <p className="font-sans text-[16px] font-bold text-[#1e293b] truncate"><bdi>{isUrdu ? (nameUr || name) : (name || nameUr)}</bdi></p>
                    </div>
                  </div>
                  <div className="text-center mt-2.5 pt-2.5 border-t border-[#e5e2d0]">
                    <p className="font-sans text-[11.5px] font-bold text-[#64748b] uppercase tracking-[0.08em]">{isUrdu ? 'بس ٹکٹ' : 'Bus Ticket'}</p>
                  </div>
                </div>
              )}
              <button onClick={saveProfile} disabled={saving} className="py-2 rounded-lg bg-[#166534] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">
                {saving ? t('action.saving') : t('action.save')}
              </button>
            </>
          ) : (
            <div className="flex items-center gap-3">
              {profile.logo_url && <img src={profile.logo_url} alt="" className="w-10 h-10 rounded-lg object-cover" />}
              <div>
                <p className="font-sans text-[13.5px] font-bold text-[#1e293b]">{profile.name}</p>
                {profile.name_ur && <p className="font-sans text-[12px] text-[#64748b]">{profile.name_ur}</p>}
              </div>
            </div>
          )}
        </FleetPanelBody>
      </FleetPanel>

      <FleetPanel>
        <FleetPanelHead icon={<Phone size={14} />} title={t('mv.helpNumbersHeading')} description={t('mv.panelDesc.helpNumbers')} />
        <FleetPanelBody className="flex flex-col gap-2">
          {isOwner && mainUnconfirmed && (
            <div className="flex items-start gap-2 px-3 py-2.5 rounded-lg bg-amber-50 border border-amber-200">
              <AlertTriangle size={14} className="text-amber-600 shrink-0 mt-0.5" />
              <p className="font-sans text-[12px] text-amber-800">{t('mv.confirmHelpNumberPrompt')}</p>
            </div>
          )}
          {profile.help_numbers.length === 0 ? (
            <p className="font-sans text-[12px] text-[#94a3b8] text-center py-3">{t('mv.noHelpNumbersYetHint')}</p>
          ) : (
            <div className="flex flex-col divide-y divide-[#f1f5f9]">
              {profile.help_numbers.map((h) => editingId === h.id ? (
                <div key={h.id} className="flex flex-col gap-2 py-2">
                  <input value={editLabel} onChange={(e) => setEditLabel(e.target.value)} placeholder={t('mv.helpNumberLabelPlaceholder')} className="input-field text-[13px]" />
                  <label className="t-help block mb-0.5">{t('mv.helpNumberPhonePlaceholder')}</label>
                  <input value={editPhone} onChange={(e) => setEditPhone(e.target.value)} placeholder="" className="input-field text-[13px] ltr-num" />
                  <div className="flex gap-2">
                    <button onClick={saveEditNumber} disabled={savingEdit} className="flex-1 px-2.5 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">
                      {savingEdit ? t('action.saving') : t('action.save')}
                    </button>
                    <button onClick={() => setEditingId(null)} className="flex-1 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#64748b] cursor-pointer">{t('action.cancel')}</button>
                  </div>
                </div>
              ) : (
                <div key={h.id} className="flex items-center justify-between gap-2 py-2">
                  <div className="min-w-0">
                    {/* G10, Dec 27 fix order: a backfilled row's label
                        is a raw English literal ('bookings') stored
                        at insert time (migration 1198) -- translate it
                        for display when it matches one of the known
                        presets this page itself offers when adding a
                        number; a genuinely custom label (anything the
                        owner typed by hand) still shows as-is. */}
                    <p className="font-sans text-[13px] font-semibold text-[#1e293b] truncate">
                      {(['bookings', 'complaints', 'whatsapp'] as const).includes(h.label as 'bookings' | 'complaints' | 'whatsapp')
                        ? t(`mv.helpNumberLabelPreset.${h.label}`) : h.label}
                    </p>
                    <p className="font-sans text-[12px] text-[#64748b] ltr-num">{h.phone}</p>
                  </div>
                  <div className="flex items-center gap-2 shrink-0">
                    {!h.confirmed && <FleetStatusPill tone="amber">{t('mv.unconfirmedBadge')}</FleetStatusPill>}
                    {h.is_main ? (
                      <FleetStatusPill tone="green"><Star size={9} className="inline me-0.5" />{t('mv.mainBadge')}</FleetStatusPill>
                    ) : isOwner ? (
                      <button onClick={() => setMain(h.id)} className="font-sans text-[11px] font-semibold text-[#166534] cursor-pointer">{t('mv.setMainBtn')}</button>
                    ) : null}
                    {isOwner && (
                      <button onClick={() => openEditNumber(h)} aria-label={t('action.edit')} className="text-[#166534] cursor-pointer"><Pencil size={13} /></button>
                    )}
                    {isOwner && (
                      <button onClick={() => setPendingDeleteId(h.id)} aria-label={t('action.remove')} className="text-[#dc2626] cursor-pointer"><Trash2 size={14} /></button>
                    )}
                  </div>
                </div>
              ))}
            </div>
          )}
          {isOwner && (
            <FleetFormGrid>
              <FleetFormField label={t('mv.helpNumberLabelPlaceholder')}>
                <input value={newLabel} onChange={(e) => setNewLabel(e.target.value)} placeholder={t('mv.helpNumberLabelPlaceholder')} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] mb-1.5" />
                <div className="flex flex-wrap gap-1.5">
                  {(['bookings', 'complaints', 'whatsapp'] as const).map((preset) => (
                    <button key={preset} type="button" onClick={() => setNewLabel(t(`mv.helpNumberLabelPreset.${preset}`))}
                      className="px-2.5 py-1 rounded-full border border-[#e5e2d0] font-sans text-[11.5px] text-[#334155] cursor-pointer">
                      {t(`mv.helpNumberLabelPreset.${preset}`)}
                    </button>
                  ))}
                </div>
              </FleetFormField>
              <FleetFormField label={t('mv.helpNumberPhonePlaceholder')}>
                <input value={newPhone} onChange={(e) => setNewPhone(e.target.value)} placeholder="" className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
              </FleetFormField>
              <button onClick={addHelpNumber} disabled={addingNumber} className="col-span-2 w-full px-4 py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[13.5px] font-bold cursor-pointer disabled:opacity-50">
                {addingNumber ? t('action.loading') : t('mv.addHelpNumberBtn')}
              </button>
            </FleetFormGrid>
          )}
        </FleetPanelBody>
      </FleetPanel>

      {/* B19, Dec 29 fix order: "add fleet terminals (address, map
          pin, phones, hours) here or link to counters" -- the
          counters page (fleet_counters.address/phone/opening_hours/
          lat/lng) already builds exactly this, so this is the
          "link to counters" half rather than a duplicate UI. */}
      <Link href="/portal/fleet/counters" className="block">
        <FleetPanel>
          <FleetPanelHead
            icon={<MapPin size={14} />}
            title={t('mv.fleetTerminalsLinkHeading')}
            description={t('mv.fleetTerminalsLinkDesc')}
            action={<ChevronRight size={14} className={`text-[#94a3b8] ${isUrdu ? 'rotate-180' : ''}`} />}
          />
        </FleetPanel>
      </Link>

      {isOwner && (
        <FleetPanel>
          <FleetPanelHead icon={<History size={14} />} title={t('mv.auditLogHeading')} description={t('mv.panelDesc.auditLog')} />
          {auditLog.length === 0 ? (
            <p className="font-sans text-[11.5px] text-[#94a3b8] text-center py-4">{t('mv.noAuditEntriesHint')}</p>
          ) : (
            <div className="flex flex-col divide-y divide-[#f1f5f9]">
              {auditLog.map((e) => (
                <div key={e.id} className="flex items-start justify-between gap-2 px-3.5 py-2">
                  <div className="min-w-0">
                    <p className="font-sans text-[11.5px] font-semibold text-[#1e293b]">{t(`mv.auditAction.${e.action}`)}</p>
                    <p className="font-sans text-[10.5px] text-[#94a3b8]">{e.actor_name ?? '—'}</p>
                  </div>
                  <span className="font-sans text-[10px] text-[#94a3b8] shrink-0 ltr-num">{new Date(e.created_at).toLocaleString(isUrdu ? 'ur-PK' : 'en-PK', { dateStyle: 'short', timeStyle: 'short' })}</span>
                </div>
              ))}
            </div>
          )}
        </FleetPanel>
      )}

      <ConfirmDialog open={!!pendingDeleteId} title={t('action.remove')} message={t('mv.deleteHelpNumberConfirm')}
        confirmLabel={t('action.remove')} onConfirm={() => { if (pendingDeleteId) deleteNumber(pendingDeleteId); setPendingDeleteId(null) }} onCancel={() => setPendingDeleteId(null)} />
    </div>
  )
}
