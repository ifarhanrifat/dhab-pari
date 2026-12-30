'use client'

// Dec 24 review, Plan 4, item 4.4: "A profile for each driver" —
// photo, phone, licence (moved off the bus), CNIC (owner-only), home
// terminal, duty hours, trips, rating. Reached from the Drivers
// roster's own "View profile" link.

import { useEffect, useState } from 'react'
import { useParams } from 'next/navigation'
import { toast } from 'sonner'
import { IdCard, Phone, Star, Clock, History, Home } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { FleetPanel, FleetPanelHead, FleetFormGrid, FleetFormField, FleetNoAccess } from '@/components/portal/FleetPanel'

interface Terminal { id: string; name: string; city: string }
interface DutyShift { vehicle_number: string | null; route_label: string | null; shift_start: string; shift_end: string | null }
interface DriverProfile {
  full_name: string; full_name_ur: string | null; mobile: string | null; photo_url: string | null
  license_number: string | null; license_expiry: string | null; license_status: 'none' | 'expired' | 'expiring_soon' | 'valid'
  cnic_number: string | null; home_terminal: Terminal | null
  rating: { average: number | null; count: number }
  duty_shifts: DutyShift[]; duty_hours_this_month: number; trips_count: number
}

function fmtPKT(iso: string | null) {
  if (!iso) return null
  return new Date(iso).toLocaleString('en-US', { timeZone: 'Asia/Karachi', hour: '2-digit', minute: '2-digit', day: '2-digit', month: 'short' })
}
const LICENSE_COLOR: Record<string, string> = { expired: '#b91c1c', expiring_soon: '#b45309', valid: '#166534', none: '#94a3b8' }

export default function DriverProfilePage() {
  const { t, isUrdu } = useLocale()
  const { fleetStaffId } = useParams<{ fleetStaffId: string }>()
  const supabase = createClient()

  const [profile, setProfile] = useState<DriverProfile | null>(null)
  const [terminals, setTerminals] = useState<Terminal[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  // H4, overnight order Dec 28: the Edit button used to show for any
  // fleet_staff viewer who could reach this page, even though the save
  // RPC (set_fleet_driver_profile) only ever accepted owner/fleet_
  // manager -- anyone else saw an Edit control that errors the moment
  // they press Save.
  const [canEdit, setCanEdit] = useState(false)
  const [editing, setEditing] = useState(false)
  const [licenseNumber, setLicenseNumber] = useState('')
  const [licenseExpiry, setLicenseExpiry] = useState('')
  const [cnicNumber, setCnicNumber] = useState('')
  const [homeTerminalId, setHomeTerminalId] = useState('')
  const [fullNameUr, setFullNameUr] = useState('')
  const [saving, setSaving] = useState(false)

  const load = async () => {
    const { data, error: err } = await supabase.rpc('fleet_driver_profile', { p_fleet_staff_id: fleetStaffId })
    if (err) { setError(friendlyError(err, undefined, isUrdu)); setLoading(false); return }
    const p = data as DriverProfile
    setProfile(p)
    setLicenseNumber(p.license_number ?? ''); setLicenseExpiry(p.license_expiry ?? '')
    setCnicNumber(p.cnic_number ?? ''); setHomeTerminalId(p.home_terminal?.id ?? '')
    setFullNameUr(p.full_name_ur ?? '')
    const { data: mine } = await supabase.rpc('my_managed_fleet')
    const f = mine as { fleet_id: string; is_owner: boolean; role: string | null } | null
    setCanEdit(!!f && (f.is_owner || f.role === 'fleet_manager'))
    if (f) {
      const { data: fc } = await supabase.from('fleet_counters').select('id, name, city').eq('fleet_id', f.fleet_id).order('city')
      setTerminals((fc ?? []) as Terminal[])
    }
    setLoading(false)
  }
  useEffect(() => { load() }, [fleetStaffId]) // eslint-disable-line react-hooks/exhaustive-deps

  const save = async () => {
    setSaving(true)
    const { error: err } = await supabase.rpc('set_fleet_driver_profile', {
      p_fleet_staff_id: fleetStaffId, p_license_number: licenseNumber || null, p_license_expiry: licenseExpiry || null,
      p_cnic_number: cnicNumber || null, p_home_terminal_id: homeTerminalId || null, p_full_name_ur: fullNameUr || null,
    })
    setSaving(false)
    if (err) { toast.error(friendlyError(err)); return }
    toast.success(t('dp.savedToast'))
    setEditing(false)
    load()
  }

  if (loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (error || !profile) return <FleetNoAccess heading={t('mv.noAccessHeading')} reason={error ?? t('dp.notFound')} backHref="/portal/fleet/drivers" backLabel={t('mv.backToBoardBtn')} />

  return (
    <div className="flex flex-col gap-3 max-w-xl">
      <h1 className="t-title text-dp-primary flex items-center gap-2">
        <IdCard size={19} /> {isUrdu && profile.full_name_ur ? profile.full_name_ur : profile.full_name}
      </h1>

      <FleetPanel>
        <FleetPanelHead icon={<Phone size={14} />} title={t('dp.contactHeading')}
          action={profile.mobile ? <a href={`tel:${profile.mobile}`} className="font-sans text-[12px] font-bold text-[#166534] ltr-num">{profile.mobile}</a> : null} />
      </FleetPanel>

      <FleetPanel>
        <FleetPanelHead icon={<Star size={14} />} title={t('dp.ratingHeading')}
          description={profile.rating.count > 0 ? `${profile.rating.average} ★ (${profile.rating.count})` : t('dp.noRatingsYet')} />
      </FleetPanel>

      <FleetPanel>
        <FleetPanelHead icon={<IdCard size={14} />} title={t('dp.licenseCnicHeading')}
          action={canEdit ? <button onClick={() => setEditing((v) => !v)} className="font-sans text-[11.5px] font-bold text-[#166534]">{editing ? t('w.cancel') : t('w.edit')}</button> : null} />
        {editing ? (
          <div className="p-3.5">
            <FleetFormGrid>
              <FleetFormField label={t('dp.licenseNumberLabel')}>
                <input value={licenseNumber} onChange={(e) => setLicenseNumber(e.target.value)} className="w-full px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12.5px]" />
              </FleetFormField>
              <FleetFormField label={t('dp.licenseExpiryLabel')}>
                <input type="date" value={licenseExpiry} onChange={(e) => setLicenseExpiry(e.target.value)} className="w-full px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12.5px] ltr-num" />
              </FleetFormField>
              <FleetFormField label={t('dp.cnicLabel')} full>
                <input value={cnicNumber} onChange={(e) => setCnicNumber(e.target.value)} placeholder="XXXXX-XXXXXXX-X" className="w-full px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12.5px] ltr-num" />
              </FleetFormField>
              <FleetFormField label={t('dp.homeTerminalLabel')} full>
                <select value={homeTerminalId} onChange={(e) => setHomeTerminalId(e.target.value)} className="w-full px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12.5px]">
                  <option value="">{t('dp.noTerminalOption')}</option>
                  {terminals.map((term) => <option key={term.id} value={term.id}>{term.name} · {term.city}</option>)}
                </select>
              </FleetFormField>
              <FleetFormField label={t('dp.fullNameUrLabel')} full>
                <input value={fullNameUr} onChange={(e) => setFullNameUr(e.target.value)} dir="rtl" className="w-full px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12.5px]" />
              </FleetFormField>
            </FleetFormGrid>
            <button onClick={save} disabled={saving} className="mt-3 w-full py-2 rounded-lg bg-[#166534] text-white font-sans text-[12.5px] font-bold">
              {saving ? t('w.saving') : t('w.save')}
            </button>
          </div>
        ) : (
          <div className="p-3.5 flex flex-col gap-2">
            <div className="flex items-center justify-between">
              <span className="font-sans text-[12.5px] text-[#64748b]">{t('dp.licenseNumberLabel')}</span>
              <span className="font-sans text-[12.5px] font-bold text-[#1e293b] ltr-num">{profile.license_number ?? '—'}</span>
            </div>
            <div className="flex items-center justify-between">
              <span className="font-sans text-[12.5px] text-[#64748b]">{t('dp.licenseExpiryLabel')}</span>
              <span className="font-sans text-[12.5px] font-bold" style={{ color: LICENSE_COLOR[profile.license_status] }}>
                <bdi dir="ltr" className="ltr-num">{profile.license_expiry ?? '—'}</bdi>{profile.license_status !== 'none' ? ` · ${t('dp.licenseStatus.' + profile.license_status)}` : ''}
              </span>
            </div>
            <div className="flex items-center justify-between">
              <span className="font-sans text-[12.5px] text-[#64748b]">{t('dp.cnicLabel')}</span>
              <span className="font-sans text-[12.5px] font-bold text-[#1e293b]">{profile.cnic_number ? <bdi dir="ltr" className="ltr-num">{profile.cnic_number}</bdi> : t('dp.cnicOwnerOnlyHint')}</span>
            </div>
            <div className="flex items-center justify-between">
              <span className="font-sans text-[12.5px] text-[#64748b] flex items-center gap-1"><Home size={11} /> {t('dp.homeTerminalLabel')}</span>
              <span className="font-sans text-[12.5px] font-bold text-[#1e293b]">{profile.home_terminal ? `${profile.home_terminal.name} · ${profile.home_terminal.city}` : '—'}</span>
            </div>
          </div>
        )}
      </FleetPanel>

      <FleetPanel>
        <FleetPanelHead icon={<Clock size={14} />} title={t('dp.dutyHeading')}
          description={`${profile.duty_hours_this_month} ${t('dp.hoursThisMonthSuffix')} · ${profile.trips_count} ${t('dp.tripsSuffix')}`} />
      </FleetPanel>

      <FleetPanel>
        <FleetPanelHead icon={<History size={14} />} title={t('dp.recentShiftsHeading')} />
        {profile.duty_shifts.length === 0 ? (
          <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('dp.noShiftsYet')}</p>
        ) : (
          <div className="p-3.5 flex flex-col gap-1.5">
            {profile.duty_shifts.map((s, i) => (
              <p key={i} className="font-sans text-[12px] text-[#64748b]">
                {fmtPKT(s.shift_start)}{s.shift_end ? ` – ${fmtPKT(s.shift_end)}` : ` (${t('bd.inProgress')})`} · {s.vehicle_number ?? '—'}{s.route_label ? ` · ${s.route_label}` : ''}
              </p>
            ))}
          </div>
        )}
      </FleetPanel>
    </div>
  )
}
