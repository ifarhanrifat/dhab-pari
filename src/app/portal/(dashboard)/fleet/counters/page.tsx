'use client'

// 860: Counters sub-page, reached from the Dashboard tab's quick links.
// Same create-a-city-counter form as the old single-page fleet.tsx
// (855), unchanged logic, just moved to its own route.

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { ChevronLeft, Building2, Plus, MapPin, Search, Settings2 } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { FleetPanel, FleetPanelHead, FleetPanelBody, FleetFormGrid, FleetFormField, FleetStatusPill } from '@/components/portal/FleetPanel'
import { MobilityBottomSheet } from '@/components/mobility/MobilityBottomSheet'
import { LocationPickerSheet, type PickedLocation } from '@/components/mobility/LocationPickerSheet'
import { ConfirmDialog } from '@/components/admin/ConfirmDialog'

interface Counter {
  id: string; city: string; name: string | null; city_ur: string | null; name_ur: string | null
  cash_office_code: string | null; manager_name: string | null
  today_bookings_count: number; lat: number | null; lng: number | null; cash_in_hand_pkr: number
  address: string | null; address_ur: string | null; phone: string | null; opening_hours: string | null
  is_active: boolean
}
interface Staffer { portal_user_id: string; full_name: string; role: string; counter_id: string | null; home_terminal_city: string | null }
function fmt(n: number) {
  return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 })
}
const emptyEditForm = { city: '', name: '', lat: '', lng: '', cash_office_code: '', managerId: '', address: '', addressUr: '', phone: '', openingHours: '' }

export default function FleetCountersPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [fleetId, setFleetId] = useState<string | null>(null)
  const [isOwner, setIsOwner] = useState(false)
  const [counters, setCounters] = useState<Counter[]>([])
  const [staff, setStaff] = useState<Staffer[]>([])
  const [newCity, setNewCity] = useState('')
  const [newName, setNewName] = useState('')
  const [newLat, setNewLat] = useState('')
  const [newLng, setNewLng] = useState('')
  const [newCashOfficeCode, setNewCashOfficeCode] = useState('')
  const [newManagerId, setNewManagerId] = useState('')
  const [newAddress, setNewAddress] = useState('')
  const [newAddressUr, setNewAddressUr] = useState('')
  const [newPhone, setNewPhone] = useState('')
  const [newOpeningHours, setNewOpeningHours] = useState('')
  const [creating, setCreating] = useState(false)
  const [searchQuery, setSearchQuery] = useState('')
  const [editingCounter, setEditingCounter] = useState<Counter | null>(null)
  const [editForm, setEditForm] = useState(emptyEditForm)
  const [savingEdit, setSavingEdit] = useState(false)
  // 2026-12-24 review, 4.8: lat/lng used to be two plain number inputs
  // — nobody actually knows a cash office's coordinates off the top of
  // their head. Same map-tap/search/GPS picker every other location in
  // the app already uses, just for 'new' (the create form) vs 'edit'
  // (the manage sheet).
  const [pickingLocation, setPickingLocation] = useState<'new' | 'edit' | null>(null)

  const load = async () => {
    const { data: mine } = await supabase.rpc('my_managed_fleet')
    const f = mine as { fleet_id: string; is_owner: boolean } | null
    setFleetId(f?.fleet_id ?? null)
    setIsOwner(f?.is_owner ?? false)
    if (f) {
      // Round 7, item A5: this is the one screen that manages counters,
      // so it needs to see deactivated ones too (to reactivate/delete
      // them) -- every other counter-picker across the portal keeps
      // calling my_fleet_counters with no second argument and stops
      // being offered one automatically.
      const { data } = await supabase.rpc('my_fleet_counters', { p_fleet_id: f.fleet_id, p_include_inactive: true })
      setCounters((data ?? []) as Counter[])
      if (f.is_owner) {
        const { data: staffData } = await supabase.rpc('my_fleet_staff', { p_fleet_id: f.fleet_id })
        setStaff(((staffData ?? []) as Staffer[]))
      }
    }
    setLoading(false)
  }

  useEffect(() => {
    if (!user) return
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  const confirmLocation = (loc: PickedLocation) => {
    if (pickingLocation === 'new') { setNewLat(String(loc.lat)); setNewLng(String(loc.lng)) }
    else if (pickingLocation === 'edit') { setEditForm((f) => ({ ...f, lat: String(loc.lat), lng: String(loc.lng) })) }
    setPickingLocation(null)
  }

  const createCounter = async () => {
    if (!fleetId || !newCity.trim()) { toast.error(t('mv.enterCounterCityError')); return }
    setCreating(true)
    const { data, error } = await supabase.rpc('create_fleet_counter', {
      p_fleet_id: fleetId, p_city: newCity, p_name: newName || null,
      p_lat: newLat ? Number(newLat) : null, p_lng: newLng ? Number(newLng) : null,
      p_cash_office_code: newCashOfficeCode || null,
      p_address: newAddress || null, p_address_ur: newAddressUr || null, p_phone: newPhone || null, p_opening_hours: newOpeningHours || null,
    })
    if (error) { setCreating(false); toast.error(friendlyError(error)); return }
    // 2026-12-24 review, O6: "a new counter is placed by tapping the
    // map and shows its manager" — link whichever staff member was
    // picked right here, same assign_staff_to_counter the Staff page's
    // own per-person counter dropdown already calls, so my_fleet_counters'
    // manager_name lookup picks them up immediately.
    if (newManagerId) await supabase.rpc('assign_staff_to_counter', { p_fleet_id: fleetId, p_portal_user_id: newManagerId, p_counter_id: data as string })
    setCreating(false)
    toast.success(t('mv.counterCreatedToast'))
    setNewCity(''); setNewName(''); setNewLat(''); setNewLng(''); setNewCashOfficeCode(''); setNewManagerId('')
    setNewAddress(''); setNewAddressUr(''); setNewPhone(''); setNewOpeningHours('')
    load()
  }

  // 2026-11-18: real gap caught on review — there was no "Manage"
  // action anywhere, and no RPC existed to edit a counter once it was
  // created (only create_fleet_counter). New update_fleet_counter (910).
  const managerOf = (counterId: string) => staff.find((s) => s.counter_id === counterId)?.portal_user_id ?? ''
  const openEdit = (c: Counter) => {
    setEditingCounter(c)
    setEditForm({
      city: c.city, name: c.name ?? '', lat: c.lat != null ? String(c.lat) : '', lng: c.lng != null ? String(c.lng) : '', cash_office_code: c.cash_office_code ?? '', managerId: managerOf(c.id),
      address: c.address ?? '', addressUr: c.address_ur ?? '', phone: c.phone ?? '', openingHours: c.opening_hours ?? '',
    })
  }
  const saveEdit = async () => {
    if (!editingCounter || !editForm.city.trim()) { toast.error(t('mv.enterCounterCityError')); return }
    setSavingEdit(true)
    const { error } = await supabase.rpc('update_fleet_counter', {
      p_counter_id: editingCounter.id, p_city: editForm.city, p_name: editForm.name || null,
      p_lat: editForm.lat ? Number(editForm.lat) : null, p_lng: editForm.lng ? Number(editForm.lng) : null,
      p_cash_office_code: editForm.cash_office_code || null,
      p_address: editForm.address || null, p_address_ur: editForm.addressUr || null, p_phone: editForm.phone || null, p_opening_hours: editForm.openingHours || null,
    })
    if (error) { setSavingEdit(false); toast.error(friendlyError(error)); return }
    // Switching the manager: unassign whoever held this counter before
    // (so my_fleet_counters' LIMIT-1 lookup doesn't still find them) and
    // assign the newly picked one, if any.
    const previousManagerId = managerOf(editingCounter.id)
    if (editForm.managerId !== previousManagerId && fleetId) {
      if (previousManagerId) await supabase.rpc('assign_staff_to_counter', { p_fleet_id: fleetId, p_portal_user_id: previousManagerId, p_counter_id: null })
      if (editForm.managerId) await supabase.rpc('assign_staff_to_counter', { p_fleet_id: fleetId, p_portal_user_id: editForm.managerId, p_counter_id: editingCounter.id })
    }
    setSavingEdit(false)
    toast.success(t('mv.counterUpdatedToast'))
    setEditingCounter(null)
    load()
  }

  // Round 7, item A5: a counter could only ever be edited, never
  // retired -- "QA Test Counter 7" is actually assigned to a real
  // staff member, so delete correctly refuses it server-side;
  // deactivate is the real fix for that case.
  const [togglingId, setTogglingId] = useState<string | null>(null)
  const toggleActive = async (c: Counter) => {
    setTogglingId(c.id)
    const { error } = await supabase.rpc('set_fleet_counter_active', { p_counter_id: c.id, p_is_active: !c.is_active })
    setTogglingId(null)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t(c.is_active ? 'mv.counterDeactivatedToast' : 'mv.counterReactivatedToast'))
    load()
  }
  const [deletingId, setDeletingId] = useState<string | null>(null)
  const [pendingDelete, setPendingDelete] = useState<Counter | null>(null)
  const confirmDeleteCounter = async () => {
    if (!pendingDelete) return
    const c = pendingDelete
    setPendingDelete(null)
    setDeletingId(c.id)
    const { error } = await supabase.rpc('delete_fleet_counter', { p_counter_id: c.id })
    setDeletingId(null)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('action.deleted'))
    load()
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>

  const q = searchQuery.trim().toLowerCase()
  const filteredCounters = counters.filter((c) => !q || c.city.toLowerCase().includes(q) || (c.name ?? '').toLowerCase().includes(q))

  return (
    // Dec 29 live finding: this screen "shares these sizes" with
    // departures/drive (same raw text-[Npx] classes) but was never
    // opted into the .tr-shell scoping hook those screens' own font
    // tables key off -- tr-shell carries no styles of its own (pure
    // marker class), so this only affects which size/line-height
    // table applies, nothing else about this page's look.
    <div className="tr-shell flex flex-col gap-3" dir={isUrdu ? 'rtl' : 'ltr'}>
      <div className="flex items-center gap-2">
        <Link href="/portal/fleet" className="p-1 -ms-1 text-[#64748b]"><ChevronLeft size={18} className={isUrdu ? 'rotate-180' : ''} /></Link>
        <h1 className="t-title text-dp-primary flex items-center gap-2"><Building2 size={17} /> {t('mv.bookingCountersHeading')}</h1>
      </div>

      {isOwner && (
        <FleetPanel>
          <FleetPanelHead icon={<Plus size={14} />} title={t('mv.addCounterBtn')} description={t('mv.panelDesc.newCounter')} />
          <FleetPanelBody>
          <FleetFormGrid>
            <FleetFormField label={t('mv.counterCityPlaceholder')}>
              <input value={newCity} onChange={(e) => setNewCity(e.target.value)} placeholder={t('mv.counterCityPlaceholder')}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            </FleetFormField>
            <FleetFormField label={t('mv.counterNameOptionalPlaceholder')}>
              <input value={newName} onChange={(e) => setNewName(e.target.value)} placeholder={t('mv.counterNameOptionalPlaceholder')}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            </FleetFormField>
            <FleetFormField label={t('mv.counterLocationLabel')} full>
              <button type="button" onClick={() => setPickingLocation('new')}
                className="w-full flex items-center justify-between gap-2 px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] cursor-pointer">
                {newLat && newLng ? (
                  <span className="ltr-num text-[#1e293b]">{Number(newLat).toFixed(5)}, {Number(newLng).toFixed(5)}</span>
                ) : (
                  <span className="text-[#94a3b8]">{t('mv.counterLocationNotSetHint')}</span>
                )}
                <span className="shrink-0 t-btn text-[#166534]">{newLat && newLng ? t('mv.changeLocationBtn') : t('mv.pickCounterLocationBtn')}</span>
              </button>
            </FleetFormField>
            <FleetFormField label={t('mv.counterManagerLabel')} full>
              <select value={newManagerId} onChange={(e) => setNewManagerId(e.target.value)}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                <option value="">{t('mv.noManagerYetOption')}</option>
                {staff.map((s) => <option key={s.portal_user_id} value={s.portal_user_id}>{s.full_name}</option>)}
              </select>
              {/* Round 7, item 24: a counter manager with no cross-city
                  warning at all -- same home-terminal mismatch check
                  item 12 added for driver assignment, a warning not a
                  hard block, since a manager can legitimately cover a
                  different city's counter for a while. */}
              {(() => {
                const picked = staff.find((s) => s.portal_user_id === newManagerId)
                if (!picked || !newCity.trim()) return null
                return picked.home_terminal_city && picked.home_terminal_city !== newCity.trim() ? (
                  <p className="font-sans text-[10.5px] text-[#b45309] mt-1">{t('mv.managerHomeTerminalMismatchWarning').replace('{city}', picked.home_terminal_city).replace('{counterCity}', newCity.trim())}</p>
                ) : null
              })()}
            </FleetFormField>
            {/* 883: real gap — a counter was just a city+name label, with
                no cash-office identity and no visibility into who manages
                it or what it's actually doing today. */}
            <FleetFormField label={t('mv.cashOfficeCodeLabel')} full>
              <input value={newCashOfficeCode} onChange={(e) => setNewCashOfficeCode(e.target.value)} placeholder={t('mv.cashOfficeCodePlaceholder')}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </FleetFormField>
            <FleetFormField label={t('mv.counterAddressPlaceholder')} full>
              <input value={newAddress} onChange={(e) => setNewAddress(e.target.value)} placeholder={t('mv.counterAddressPlaceholder')}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            </FleetFormField>
            <FleetFormField label={t('mv.counterAddressUrPlaceholder')} full>
              <input value={newAddressUr} onChange={(e) => setNewAddressUr(e.target.value)} placeholder={t('mv.counterAddressUrPlaceholder')} dir="rtl"
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            </FleetFormField>
            <FleetFormField label={t('mv.counterPhonePlaceholder')}>
              <input value={newPhone} onChange={(e) => setNewPhone(e.target.value)} placeholder={t('mv.counterPhonePlaceholder')}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </FleetFormField>
            <FleetFormField label={t('mv.counterOpeningHoursPlaceholder')}>
              <input value={newOpeningHours} onChange={(e) => setNewOpeningHours(e.target.value)} placeholder={t('mv.counterOpeningHoursPlaceholder')}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            </FleetFormField>
            <button onClick={createCounter} disabled={creating} className="col-span-2 w-full px-4 py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[13.5px] font-bold cursor-pointer disabled:opacity-50">
              {creating ? t('action.loading') : t('mv.addCounterBtn')}
            </button>
          </FleetFormGrid>
          </FleetPanelBody>
        </FleetPanel>
      )}

      <FleetPanel>
        <FleetPanelHead icon={<Building2 size={14} />} title={t('mv.bookingCountersHeading')} description={t('mv.panelDesc.counters')}
          action={<span className="px-2 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[10px] font-bold ltr-num">{counters.length}</span>} />
        {counters.length > 0 && (
          <div className="relative p-3 pb-0">
            <Search size={13} className="absolute top-1/2 -translate-y-1/2 start-[22px] text-[#94a3b8]" />
            <input value={searchQuery} onChange={(e) => setSearchQuery(e.target.value)} placeholder={t('mv.searchTerminalsPlaceholder')}
              className="w-full ps-8 pe-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px]" />
          </div>
        )}
        {counters.length === 0 ? (
          <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noCountersYetHint')}</p>
        ) : filteredCounters.length === 0 ? (
          <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noMatchingTerminalsHint')}</p>
        ) : (
          <div className="flex flex-col divide-y divide-[#f1f5f9]">
            {/* 2026-11-17: Terminals screen rebuild — this used to be a
                4-column <table>; adding the real cash-status pill and
                cash-in-hand amount pushed it to 6 columns, which just
                squeezed illegibly on a phone width (confirmed live).
                Switched to the same card-list pattern as Vehicles/
                Dashboard instead of cramming more into the table. */}
            {filteredCounters.map((c) => {
              // Part F continuation, Dec 28: city_ur/name_ur were
              // already returned by my_fleet_counters (1245) but never
              // rendered here -- the terminal list stayed English-only
              // in Urdu mode despite the data existing.
              const cCityDisplay = isUrdu && c.city_ur ? c.city_ur : c.city
              const cNameDisplay = isUrdu && c.name_ur ? c.name_ur : c.name
              return (
              <div key={c.id} className={`px-3.5 py-3${c.is_active ? '' : ' opacity-60'}`}>
                <div className="flex items-center justify-between gap-2">
                  <div className="min-w-0">
                    <p className="font-sans text-[13.5px] font-bold text-[#1e293b] truncate">{cCityDisplay}{cNameDisplay ? ` · ${cNameDisplay}` : ''}</p>
                    <p className="font-sans text-[11px] text-[#64748b] mt-0.5">{t('mv.managedByLabel')}: {c.manager_name || '—'}</p>
                  </div>
                  {c.is_active ? (
                    <span className="shrink-0 inline-block px-2 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[10.5px] font-bold whitespace-nowrap"><bdi dir="ltr" className="ltr-num">{c.today_bookings_count}</bdi> {t('mv.todayLabel')}</span>
                  ) : (
                    <span className="shrink-0 inline-block px-2 py-0.5 rounded-full bg-[#F1F5F9] text-[#64748b] font-sans text-[10.5px] font-bold whitespace-nowrap">{t('mv.counterInactiveLabel')}</span>
                  )}
                </div>
                <div className="flex items-center flex-wrap gap-1.5 mt-2">
                  <FleetStatusPill tone={c.cash_in_hand_pkr > 0 ? 'amber' : 'green'}>
                    {t(c.cash_in_hand_pkr > 0 ? 'mv.counterStatusCashPendingLabel' : 'mv.counterStatusActiveLabel')}
                  </FleetStatusPill>
                  <span className="font-sans text-[11px] text-[#1e293b] font-semibold">{t('mv.cashInHandLabel')}: <bdi dir="ltr" className="ltr-num">₨{fmt(c.cash_in_hand_pkr)}</bdi></span>
                  {c.cash_office_code && <span className="font-sans text-[11px] text-[#64748b]">· {t('mv.cashOfficeCodeLabel')}: <bdi dir="ltr" className="ltr-num">{c.cash_office_code}</bdi></span>}
                </div>
                {(c.address || c.phone || c.opening_hours) && (
                  <p className="font-sans text-[11px] text-[#64748b] mt-1.5 truncate">
                    {[isUrdu && c.address_ur ? c.address_ur : c.address, c.phone, c.opening_hours].filter(Boolean).join(' · ')}
                  </p>
                )}
                <div className="flex items-center justify-between mt-2">
                  {c.lat != null && c.lng != null ? (
                    <a href={`https://www.google.com/maps?q=${c.lat},${c.lng}`} target="_blank" rel="noopener noreferrer"
                      className="flex items-center gap-1 font-sans text-[11px] font-semibold text-[#166534]">
                      <MapPin size={11} /> {t('mv.viewOnMapLink')}
                    </a>
                  ) : <span />}
                  {isOwner && (
                    <div className="flex items-center gap-2.5">
                      <button onClick={() => openEdit(c)} className="flex items-center gap-1 font-sans text-[11px] font-semibold text-[#166534] cursor-pointer">
                        <Settings2 size={11} /> {t('mv.manageTerminalBtn')}
                      </button>
                      <button onClick={() => toggleActive(c)} disabled={togglingId === c.id}
                        className="font-sans text-[11px] font-semibold text-[#b45309] cursor-pointer disabled:opacity-50">
                        {t(c.is_active ? 'mv.deactivateCounterBtn' : 'mv.reactivateCounterBtn')}
                      </button>
                      <button onClick={() => setPendingDelete(c)} disabled={deletingId === c.id}
                        className="font-sans text-[11px] font-semibold text-[#b91c1c] cursor-pointer disabled:opacity-50">
                        {t('action.delete')}
                      </button>
                    </div>
                  )}
                </div>
              </div>
              )
            })}
          </div>
        )}
      </FleetPanel>

      {editingCounter && (
        <MobilityBottomSheet title={`${t('mv.manageTerminalBtn')} · ${editingCounter.city}`} onClose={() => setEditingCounter(null)}>
          <FleetFormGrid>
            <FleetFormField label={t('mv.counterCityPlaceholder')}>
              <input value={editForm.city} onChange={(e) => setEditForm((f) => ({ ...f, city: e.target.value }))}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            </FleetFormField>
            <FleetFormField label={t('mv.counterNameOptionalPlaceholder')}>
              <input value={editForm.name} onChange={(e) => setEditForm((f) => ({ ...f, name: e.target.value }))}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            </FleetFormField>
            <FleetFormField label={t('mv.counterLocationLabel')} full>
              <button type="button" onClick={() => setPickingLocation('edit')}
                className="w-full flex items-center justify-between gap-2 px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] cursor-pointer">
                {editForm.lat && editForm.lng ? (
                  <span className="ltr-num text-[#1e293b]">{Number(editForm.lat).toFixed(5)}, {Number(editForm.lng).toFixed(5)}</span>
                ) : (
                  <span className="text-[#94a3b8]">{t('mv.counterLocationNotSetHint')}</span>
                )}
                <span className="shrink-0 t-btn text-[#166534]">{editForm.lat && editForm.lng ? t('mv.changeLocationBtn') : t('mv.pickCounterLocationBtn')}</span>
              </button>
            </FleetFormField>
            <FleetFormField label={t('mv.counterManagerLabel')} full>
              <select value={editForm.managerId} onChange={(e) => setEditForm((f) => ({ ...f, managerId: e.target.value }))}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                <option value="">{t('mv.noManagerYetOption')}</option>
                {staff.map((s) => <option key={s.portal_user_id} value={s.portal_user_id}>{s.full_name}</option>)}
              </select>
              {(() => {
                const picked = staff.find((s) => s.portal_user_id === editForm.managerId)
                if (!picked || !editForm.city.trim()) return null
                return picked.home_terminal_city && picked.home_terminal_city !== editForm.city.trim() ? (
                  <p className="font-sans text-[10.5px] text-[#b45309] mt-1">{t('mv.managerHomeTerminalMismatchWarning').replace('{city}', picked.home_terminal_city).replace('{counterCity}', editForm.city.trim())}</p>
                ) : null
              })()}
            </FleetFormField>
            <FleetFormField label={t('mv.cashOfficeCodeLabel')} full>
              <input value={editForm.cash_office_code} onChange={(e) => setEditForm((f) => ({ ...f, cash_office_code: e.target.value }))}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </FleetFormField>
            <FleetFormField label={t('mv.counterAddressPlaceholder')} full>
              <input value={editForm.address} onChange={(e) => setEditForm((f) => ({ ...f, address: e.target.value }))} placeholder={t('mv.counterAddressPlaceholder')}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            </FleetFormField>
            <FleetFormField label={t('mv.counterAddressUrPlaceholder')} full>
              <input value={editForm.addressUr} onChange={(e) => setEditForm((f) => ({ ...f, addressUr: e.target.value }))} placeholder={t('mv.counterAddressUrPlaceholder')} dir="rtl"
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            </FleetFormField>
            <FleetFormField label={t('mv.counterPhonePlaceholder')}>
              <input value={editForm.phone} onChange={(e) => setEditForm((f) => ({ ...f, phone: e.target.value }))} placeholder={t('mv.counterPhonePlaceholder')}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </FleetFormField>
            <FleetFormField label={t('mv.counterOpeningHoursPlaceholder')}>
              <input value={editForm.openingHours} onChange={(e) => setEditForm((f) => ({ ...f, openingHours: e.target.value }))} placeholder={t('mv.counterOpeningHoursPlaceholder')}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            </FleetFormField>
            <button onClick={saveEdit} disabled={savingEdit} className="col-span-2 w-full px-4 py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[13.5px] font-bold cursor-pointer disabled:opacity-50">
              {savingEdit ? t('action.saving') : t('action.save')}
            </button>
          </FleetFormGrid>
        </MobilityBottomSheet>
      )}

      {pickingLocation && (
        <LocationPickerSheet
          title={t('mv.counterLocationLabel')}
          initial={
            pickingLocation === 'new'
              ? (newLat && newLng ? { lat: Number(newLat), lng: Number(newLng), label: newCity } : null)
              : (editForm.lat && editForm.lng ? { lat: Number(editForm.lat), lng: Number(editForm.lng), label: editForm.city } : null)
          }
          onClose={() => setPickingLocation(null)}
          onConfirm={confirmLocation}
        />
      )}

      <ConfirmDialog open={!!pendingDelete} title={pendingDelete ? (isUrdu && pendingDelete.city_ur ? pendingDelete.city_ur : pendingDelete.city) : t('action.confirm')}
        message={t('mv.confirmDeleteCounterHint')} confirmLabel={t('action.delete')} onConfirm={confirmDeleteCounter} onCancel={() => setPendingDelete(null)} />
    </div>
  )
}
