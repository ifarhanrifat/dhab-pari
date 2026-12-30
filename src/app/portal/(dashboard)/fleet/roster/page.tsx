'use client'

// 2026-11-21: Job Calendar — real ask, given live: "who adjusts drivers
// for a route, and if a driver goes on leave, reassign against the
// already-booked schedule, so every driver has a clear day-wise job
// calendar telling them when and where their next job is." Audited
// what existed first (942's own migration comment has the full trail):
// a permanent one-driver-per-vehicle assignment, a same-day emergency
// vehicle swap, and a past-tense duty-shift log — nothing forward-
// looking, and no way to record a driver's leave at all. This is the
// admin half: a day-by-day list (not a literal month grid — this app
// is phone-portrait throughout, and a 30-column grid doesn't fit one),
// matching this app's own established pattern (date picker + list,
// same as the Fleet dashboard's own "Today's Schedule" and Terminal
// Schedule) rather than inventing a new layout idiom.
//
// This explicitly reverses fleet/drivers/page.tsx's own standing
// comment that there should be no second allotment system — a direct,
// specific ask after reviewing exactly that boundary, the same way
// migration 879 reversed an earlier "don't touch driver shuffle" rule.
// route_run_substitutions (that page's own system) stays exactly as-is
// for same-day emergencies; this is the planned, ahead-of-time layer,
// and effective_route_driver() (942) makes the two compose instead of
// fight.

import Link from 'next/link'
import { useEffect, useState } from 'react'
import { ChevronLeft, CalendarDays, AlertTriangle, Users2, X } from 'lucide-react'
import { toast } from 'sonner'
import { FleetPanel, FleetPanelHead, FleetPanelBody, FleetFormGrid, FleetFormField } from '@/components/portal/FleetPanel'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { formatUrduTime12 } from '@/lib/urduFormat'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { today as pktToday } from '@/lib/dateRangePresets'
import { RouteLabel } from '@/components/transport/RouteLabel'
import { MobilityBottomSheet } from '@/components/mobility/MobilityBottomSheet'

interface RosterRow {
  route_id: string; origin: string; destination: string; origin_ur: string | null; destination_ur: string | null; departure_time: string | null
  vehicle_number: string | null; vehicle_type: string; the_date: string
  driver_fleet_staff_id: string | null; driver_name: string | null; via: string
  is_override: boolean; override_note: string | null; driver_on_leave: boolean
  duty_hours: number
  // Dec 29 retest, Part C 1.2: real per-day second-driver coverage and
  // a rest-rule check, computed live by fleet_route_roster (1356) --
  // not just a long-duty hint anymore.
  requires_second_driver: boolean
  co_driver_fleet_staff_id: string | null; co_driver_name: string | null; co_driver_via: string
  rest_violation: boolean
  // Dec 29 third retest item 4: rest_violation alone doesn't say
  // *which* driver it's about -- a busy default co-driver used to
  // just show their name with no warning at all, same gap 1362
  // already closed at the actual sale gate.
  co_driver_rest_violation: boolean
  // Round 7, item A3: driver_on_leave above only ever covered the
  // primary driver -- a co-driver on leave for the day showed with no
  // flag at all, same gap this file already closed for rest violations.
  co_driver_on_leave: boolean
}
// 2.7, Dec 24 review: "offer a second driver for trips over 12 hours"
// -- a soft nudge, not a hard rule (there's no relief-driver field to
// assign one into), since one driver legitimately *can* cover a long
// duty; this just makes the long-haul cases visible in the one place
// an owner is already reassigning a driver.
const LONG_DUTY_HOURS = 12
interface LeaveRow { fleet_staff_id: string; driver_name: string; leave_date: string; reason: string | null }
interface DriverReadinessSnapshot {
  fleet_staff_id: string; current_city: string | null; current_city_ur: string | null; current_city_source: string
  currently_driving: boolean; rest_hours_left: number; on_leave: boolean; rest_violation: boolean; ready: boolean
}
interface DepartureReadiness {
  route_id: string; vehicle_number: string | null; the_date: string; is_return_leg: boolean
  origin: string; destination: string; origin_ur: string | null; destination_ur: string | null
  departure_time: string; departure_at: string; requires_second_driver: boolean
  driver: DriverReadinessSnapshot | null; driver_name: string | null
  co_driver: DriverReadinessSnapshot | null; co_driver_name: string | null
}
interface DriverOption { id: string; full_name: string; home_terminal_city: string | null }

function today() { return pktToday() }
// A3, Dec 29 fix order: this used to parse dateStr as local time then
// re-emit via toISOString (UTC) -- the same device-timezone-dependent
// shift pktToday() exists to avoid, just applied to date arithmetic
// instead of "today" itself. Date.UTC keeps the whole round trip in
// one fixed zone, never the device's ambient one.
function addDays(dateStr: string, n: number) {
  const [y, m, d] = dateStr.split('-').map(Number)
  return new Date(Date.UTC(y, m - 1, d + n)).toISOString().slice(0, 10)
}
// Dec 29 second retest item 7: roster times showed raw "7:00 AM"
// regardless of locale -- formatUrduTime12 (already used elsewhere,
// e.g. /transport) gives the real Urdu time-of-day style instead.
function fmtTime(t: string | null, isUrdu: boolean) {
  if (!t) return null
  if (isUrdu) return formatUrduTime12(t)
  const [h, m] = t.split(':')
  const hour = Number(h); const ampm = hour >= 12 ? 'PM' : 'AM'; const h12 = hour % 12 === 0 ? 12 : hour % 12
  return `${h12}:${m} ${ampm}`
}
function fmtDateHeading(dateStr: string, isUrdu: boolean) {
  return new Date(dateStr + 'T00:00:00').toLocaleDateString(isUrdu ? 'ur-PK' : 'en-PK', { weekday: 'short', day: 'numeric', month: 'short' })
}
// Part E Stage E6, D6.6 (O-6): spec's own line, verbatim -- "phone =
// day chips + list of trips with driver." The list-of-trips half
// (and the assign sheet's rest-hours line below) already existed in
// full; this page's own date picker was a raw <input type="date">,
// never a tappable chip row. The desktop week-grid half of O-6 is
// deliberately NOT built here -- this exact page's own standing
// comment (top of file) already reasoned through and rejected a grid
// for this feature, specifically because the app is phone-portrait
// throughout; building a desktop-only layout that contradicts that
// would be a bigger, separate call, not a "smaller fix."
function dayChipLabel(dateStr: string, todayStr: string, isUrdu: boolean) {
  if (dateStr === todayStr) return isUrdu ? 'آج' : 'Today'
  return new Date(dateStr + 'T00:00:00').toLocaleDateString(isUrdu ? 'ur-PK' : 'en-PK', { weekday: 'short', day: 'numeric' })
}
function addDaysStr(dateStr: string, n: number) {
  const d = new Date(dateStr + 'T00:00:00')
  d.setDate(d.getDate() + n)
  return d.toISOString().slice(0, 10)
}
const VIA_STYLE: Record<string, { bg: string; fg: string }> = {
  default: { bg: '#F1F5F9', fg: '#64748b' },
  same_day_substitute: { bg: '#EFF6FF', fg: '#1d4ed8' },
  roster_override: { bg: '#FFFBEB', fg: '#b45309' },
  needs_cover: { bg: '#FEF2F2', fg: '#b91c1c' },
  default_unregistered: { bg: '#FEF2F2', fg: '#b91c1c' },
}

export default function FleetRosterPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [fleetId, setFleetId] = useState<string | null>(null)
  const [isOwner, setIsOwner] = useState(false)
  const [drivers, setDrivers] = useState<DriverOption[]>([])
  const [roster, setRoster] = useState<RosterRow[]>([])
  const [leaveList, setLeaveList] = useState<LeaveRow[]>([])
  // Round 7, item 8: "readiness view per upcoming trip ... both drivers
  // named, each one's current city/terminal, rest hours left, ready/not
  // ready" -- real net-new gap, nothing in the app showed this before.
  const [readiness, setReadiness] = useState<DepartureReadiness[]>([])
  const [anchorDate, setAnchorDate] = useState(today())
  const [rangeDays, setRangeDays] = useState(7)

  const [reassignKey, setReassignKey] = useState<string | null>(null)
  const [reassignDriver, setReassignDriver] = useState('')
  const [reassignCoDriver, setReassignCoDriver] = useState('')
  const [reassignNote, setReassignNote] = useState('')
  // Round 7, item 10: the rest-gap block had no owner override at all --
  // the generic driver_rule_overrides system (1354) already existed for
  // the second-driver rule, now reused here (migration 1393) under a new
  // 'rest_gap' key. When the block fires, offer a reason prompt instead
  // of just a dead-end error.
  const [pendingOverride, setPendingOverride] = useState<{ row: RosterRow; which: 'driver' | 'co_driver' } | null>(null)
  const [overrideReason, setOverrideReason] = useState('')
  const [savingOverride, setSavingOverride] = useState(false)
  const isRestGapError = (error: { message?: string } | null) => !!error?.message?.includes('needs at least') && error.message.includes('rest around')
  const [saving, setSaving] = useState(false)

  const [leaveDriver, setLeaveDriver] = useState('')
  const [leaveFrom, setLeaveFrom] = useState(today())
  const [leaveTo, setLeaveTo] = useState(today())
  const [leaveReason, setLeaveReason] = useState('')
  const [savingLeave, setSavingLeave] = useState(false)

  const dateFrom = anchorDate
  const dateTo = addDays(anchorDate, rangeDays - 1)

  const load = async () => {
    const { data: mine } = await supabase.rpc('my_managed_fleet')
    const f = mine as { fleet_id: string; is_owner: boolean } | null
    setFleetId(f?.fleet_id ?? null)
    setIsOwner(f?.is_owner ?? false)
    if (f) {
      const [{ data: s }, { data: r }, { data: l }, { data: rd }] = await Promise.all([
        supabase.rpc('my_fleet_staff', { p_fleet_id: f.fleet_id }),
        supabase.rpc('fleet_route_roster', { p_fleet_id: f.fleet_id, p_date_from: dateFrom, p_date_to: dateTo }),
        supabase.rpc('fleet_driver_leave_list', { p_fleet_id: f.fleet_id, p_date_from: dateFrom, p_date_to: dateTo }),
        supabase.rpc('fleet_departure_readiness', { p_fleet_id: f.fleet_id, p_hours_ahead: 24 }),
      ])
      setDrivers(((s ?? []) as { id: string; full_name: string; role: string; home_terminal_city: string | null }[]).filter((x) => x.role === 'driver').map((x) => ({ id: x.id, full_name: x.full_name, home_terminal_city: x.home_terminal_city })))
      setRoster((r ?? []) as RosterRow[])
      setLeaveList((l ?? []) as LeaveRow[])
      setReadiness((rd ?? []) as DepartureReadiness[])
    }
    setLoading(false)
  }

  useEffect(() => {
    if (!user) return
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user, anchorDate, rangeDays])

  // Round 7, item 9: "replacement suggestions ... free drivers sorted
  // by who is at or nearest the departure terminal with enough rest
  // (today a plain list)." Reuses driver_readiness_snapshot (1395,
  // item 8's own RPC) per candidate driver for this specific route/
  // date, instead of a second ranking formula.
  const [suggestOrder, setSuggestOrder] = useState<Record<string, number>>({})
  const openReassign = (row: RosterRow) => {
    const key = `${row.route_id}|${row.the_date}`
    setReassignKey(key)
    setReassignDriver(row.driver_fleet_staff_id ?? '')
    setReassignCoDriver(row.co_driver_fleet_staff_id ?? '')
    setReassignNote(row.override_note ?? '')
    setSuggestOrder({})
    Promise.all(drivers.map(async (d) => {
      const { data } = await supabase.rpc('driver_readiness_snapshot', { p_fleet_staff_id: d.id, p_route_id: row.route_id, p_date: row.the_date })
      const snap = data as DriverReadinessSnapshot | null
      // Lower is better: at the departure terminal and rested, then
      // just rested, then at the terminal but not rested, then neither.
      const atTerminal = snap?.current_city === row.origin
      const rested = !snap?.rest_violation
      const rank = atTerminal && rested ? 0 : rested ? 1 : atTerminal ? 2 : 3
      return [d.id, rank] as const
    })).then((pairs) => setSuggestOrder(Object.fromEntries(pairs)))
  }

  const saveReassign = async (row: RosterRow) => {
    setSaving(true)
    const { error } = await supabase.rpc('set_route_day_driver', {
      p_route_id: row.route_id, p_date: row.the_date, p_fleet_staff_id: reassignDriver || null, p_note: reassignNote.trim() || null,
    })
    if (error) {
      setSaving(false)
      if (isRestGapError(error)) { setPendingOverride({ row, which: 'driver' }); return }
      toast.error(friendlyError(error))
      return
    }
    // Dec 29 retest, Part C 1.2: only write the co-driver slot for
    // routes that actually need one, and only when it changed --
    // set_route_day_co_driver runs the same rest-gap check as the
    // primary driver's own RPC above, so this can still fail on its
    // own (e.g. the chosen second driver needs rest elsewhere).
    if (row.requires_second_driver && reassignCoDriver !== (row.co_driver_fleet_staff_id ?? '')) {
      const { error: coError } = await supabase.rpc('set_route_day_co_driver', {
        p_route_id: row.route_id, p_date: row.the_date, p_fleet_staff_id: reassignCoDriver || null,
      })
      if (coError) {
        setSaving(false)
        if (isRestGapError(coError)) { setPendingOverride({ row, which: 'co_driver' }); return }
        toast.error(friendlyError(coError))
        return
      }
    }
    setSaving(false)
    toast.success(t('mv.rosterUpdatedToast'))
    setReassignKey(null)
    load()
  }

  const confirmOverride = async () => {
    if (!pendingOverride || !overrideReason.trim()) { toast.error(t('mv.enterOverrideReasonError')); return }
    setSavingOverride(true)
    const { row, which } = pendingOverride
    const { error: overrideError } = await supabase.rpc('override_driver_duty_rule', {
      p_route_id: row.route_id, p_travel_date: row.the_date, p_direction: 'outbound', p_rule: 'rest_gap', p_reason: overrideReason.trim(),
    })
    if (overrideError) { setSavingOverride(false); toast.error(friendlyError(overrideError)); return }
    const { error } = which === 'driver'
      ? await supabase.rpc('set_route_day_driver', { p_route_id: row.route_id, p_date: row.the_date, p_fleet_staff_id: reassignDriver || null, p_note: reassignNote.trim() || null })
      : await supabase.rpc('set_route_day_co_driver', { p_route_id: row.route_id, p_date: row.the_date, p_fleet_staff_id: reassignCoDriver || null })
    setSavingOverride(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.rosterUpdatedToast'))
    setPendingOverride(null)
    setOverrideReason('')
    setReassignKey(null)
    load()
  }

  const clearOverride = async (row: RosterRow) => {
    setSaving(true)
    const { error } = await supabase.rpc('clear_route_day_override', { p_route_id: row.route_id, p_date: row.the_date })
    setSaving(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.rosterUpdatedToast'))
    setReassignKey(null)
    load()
  }

  const saveLeave = async () => {
    if (!fleetId || !leaveDriver) { toast.error(t('mv.pickDriverError')); return }
    setSavingLeave(true)
    const { error } = await supabase.rpc('set_driver_leave', {
      p_fleet_id: fleetId, p_fleet_staff_id: leaveDriver, p_date_from: leaveFrom, p_date_to: leaveTo, p_reason: leaveReason.trim() || null,
    })
    setSavingLeave(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.leaveRecordedToast'))
    setLeaveReason('')
    load()
  }

  const clearLeaveDay = async (row: LeaveRow) => {
    const { error } = await supabase.rpc('clear_driver_leave', { p_fleet_staff_id: row.fleet_staff_id, p_date_from: row.leave_date, p_date_to: row.leave_date })
    if (error) { toast.error(friendlyError(error)); return }
    load()
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (!fleetId) return <p className="font-sans text-[13px] text-[#64748b] text-center py-12">{t('mv.noFleetYetHint')}</p>

  const dates = Array.from({ length: rangeDays }, (_, i) => addDays(anchorDate, i))
  const conflicts = roster.filter((r) => r.driver_on_leave || r.co_driver_on_leave)

  // Job 3: "which drivers are free on a date" — computed from data
  // already fetched for this page (fleet_route_roster + fleet_driver_
  // leave_list + my_fleet_staff), no extra round trip. Keyed to
  // anchorDate, the first date of the visible range, since its data is
  // already loaded.
  const availability = drivers.map((d) => {
    const onLeave = leaveList.some((l) => l.fleet_staff_id === d.id && l.leave_date === anchorDate)
    const busyWith = roster.find((r) => r.the_date === anchorDate && r.driver_fleet_staff_id === d.id)
    return { driver: d, onLeave, busyWith }
  })

  return (
    <div className="flex flex-col gap-3">
      {/* Item 4.7, Dec 28: dropped the tagline under this heading -- see chalan/page.tsx's note. */}
      <div className="flex items-center gap-2">
        <Link href="/portal/fleet" className="p-1 -ms-1 text-[#64748b]"><ChevronLeft size={18} className={isUrdu ? 'rotate-180' : ''} /></Link>
        <h1 className="t-title text-dp-primary flex items-center gap-2"><CalendarDays size={17} /> {t('mv.jobCalendarHeading')}</h1>
      </div>

      <div className="flex gap-1.5 overflow-x-auto pb-0.5">
        {Array.from({ length: 7 }, (_, i) => addDaysStr(today(), i)).map((d) => (
          <button key={d} onClick={() => setAnchorDate(d)}
            className={`px-2.5 py-1.5 rounded-full font-sans text-[11.5px] font-semibold whitespace-nowrap shrink-0 cursor-pointer ${anchorDate === d ? 'bg-[#166534] text-white' : 'bg-[#F9F9F6] text-[#64748b] border border-[#e5e2d0]'}`}>
            {dayChipLabel(d, today(), isUrdu)}
          </button>
        ))}
      </div>
      <div className="flex items-center gap-2">
        <input type="date" value={anchorDate} onChange={(e) => setAnchorDate(e.target.value)} className="px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
        <select value={rangeDays} onChange={(e) => setRangeDays(Number(e.target.value))} className="px-2 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[12px]">
          <option value={7}>{t('mv.rosterRange7')}</option>
          <option value={14}>{t('mv.rosterRange14')}</option>
          <option value={30}>{t('mv.rosterRange30')}</option>
        </select>
      </div>

      {/* The real point of the whole page: surface exactly which
          already-booked routes have a driver conflict right now, so
          the owner never has to scan the whole list to find it. */}
      {conflicts.length > 0 && (
        <FleetPanel tone="danger">
          <FleetPanelHead tone="danger" icon={<AlertTriangle size={14} />} title={t('mv.rosterConflictsHeading')} description={t('mv.panelDesc.rosterConflicts')}
            action={<span className="px-2 py-0.5 rounded-full bg-[#FEF2F2] text-[#b91c1c] font-sans text-[10px] font-bold ltr-num">{conflicts.length}</span>} />
          <div className="flex flex-col divide-y divide-[#f1f5f9]">
            {conflicts.map((r) => (
              <div key={`${r.route_id}|${r.the_date}`} className="flex items-center justify-between gap-2 px-3.5 py-2.5">
                <div className="min-w-0">
                  <p className="font-sans text-[12.5px] font-bold text-[#1e293b] truncate">{fmtDateHeading(r.the_date, isUrdu)} · <RouteLabel from={isUrdu && r.origin_ur ? r.origin_ur : r.origin} to={isUrdu && r.destination_ur ? r.destination_ur : r.destination} /></p>
                  <p className="font-sans text-[11px] text-[#b91c1c]">
                    {[r.driver_on_leave ? r.driver_name : null, r.co_driver_on_leave ? r.co_driver_name : null]
                      .filter((n): n is string => !!n)
                      .map((n) => t('mv.rosterDriverOnLeaveLabel').replace('{name}', n))
                      .join(' · ')}
                  </p>
                </div>
                <button onClick={() => openReassign(r)} className="shrink-0 px-2.5 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11px] font-bold cursor-pointer">{t('mv.reassignBtn')}</button>
              </div>
            ))}
          </div>
        </FleetPanel>
      )}

      {/* Round 7, item 8: who's actually ready for each of the next
          24 hours' departures, and where they are right now -- a
          pre-flight checklist, not the day-by-day edit list below. */}
      {readiness.length > 0 && (
        <FleetPanel>
          <FleetPanelHead icon={<Users2 size={14} />} title={t('mv.departureReadinessHeading')} description={t('mv.departureReadinessDesc')} />
          <div className="flex flex-col divide-y divide-[#f1f5f9]">
            {readiness.map((r) => {
              const overallReady = !!r.driver?.ready && (!r.requires_second_driver || !!r.co_driver?.ready)
              const renderSlot = (snap: DriverReadinessSnapshot | null, name: string | null) => {
                if (!name) return <p className="font-sans text-[11.5px] text-[#b91c1c] font-semibold">{t('mv.rosterNeedsCoverLabel')}</p>
                const city = snap && (isUrdu && snap.current_city_ur ? snap.current_city_ur : snap.current_city)
                return (
                  <div className="flex items-center justify-between gap-2">
                    <p className="font-sans text-[12px] text-[#1e293b] truncate">{name}{city ? <span className="text-[#94a3b8]"> · {city}</span> : null}</p>
                    <div className="shrink-0 flex items-center gap-1.5">
                      {snap?.currently_driving && <span className="font-sans text-[10px] text-[#b45309]">{t('mv.readinessOnDutyLabel')}</span>}
                      {!snap?.currently_driving && !!snap && <span className="font-sans text-[10px] text-[#94a3b8]">{t('mv.restHoursLeftLabel').replace('{hours}', String(snap.rest_hours_left))}</span>}
                      <span className={`px-2 py-0.5 rounded-full font-sans text-[10px] font-bold ${snap?.ready ? 'bg-[#F0FDF4] text-[#166534]' : 'bg-[#FEF2F2] text-[#b91c1c]'}`}>
                        {snap?.ready ? t('mv.readyLabel') : snap?.on_leave ? t('mv.onLeaveBadge') : t('mv.notReadyLabel')}
                      </span>
                    </div>
                  </div>
                )
              }
              return (
                <div key={`${r.route_id}|${r.the_date}|${r.is_return_leg}`} className="flex flex-col gap-1.5 px-3.5 py-2.5">
                  <div className="flex items-center justify-between gap-2">
                    <p className="font-sans text-[12.5px] font-bold text-[#1e293b]">
                      {fmtDateHeading(r.the_date, isUrdu)} · <RouteLabel from={isUrdu && r.origin_ur ? r.origin_ur : r.origin} to={isUrdu && r.destination_ur ? r.destination_ur : r.destination} /> · <span className="ltr-num" dir="auto">{fmtTime(r.departure_time, isUrdu)}</span>
                    </p>
                    <span className={`shrink-0 px-2 py-0.5 rounded-full font-sans text-[10px] font-bold ${overallReady ? 'bg-[#F0FDF4] text-[#166534]' : 'bg-[#FEF2F2] text-[#b91c1c]'}`}>
                      {overallReady ? t('mv.readyLabel') : t('mv.notReadyLabel')}
                    </span>
                  </div>
                  {renderSlot(r.driver, r.driver_name)}
                  {r.requires_second_driver && renderSlot(r.co_driver, r.co_driver_name)}
                </div>
              )
            })}
          </div>
        </FleetPanel>
      )}

      {/* Job 3: which drivers are free on anchorDate — the first date
          of the visible range above, so this stays in sync with it
          instead of needing its own date picker. */}
      <FleetPanel>
        <FleetPanelHead icon={<Users2 size={14} />} title={t('mv.driverAvailabilityHeading')} description={t('mv.panelDesc.driverAvailability').replace('{date}', fmtDateHeading(anchorDate, isUrdu))} />
        {availability.length === 0 ? (
          <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noDriversYetHint')}</p>
        ) : (
          <div className="flex flex-col divide-y divide-[#f1f5f9]">
            {availability.map(({ driver, onLeave, busyWith }) => (
              <div key={driver.id} className="flex items-center justify-between gap-2 px-3.5 py-2">
                <p className="font-sans text-[12.5px] font-bold text-[#1e293b] truncate">{driver.full_name}</p>
                {onLeave ? (
                  <span className="shrink-0 px-2 py-0.5 rounded-full bg-[#FEF2F2] text-[#b91c1c] font-sans text-[10.5px] font-bold">{t('mv.onLeaveBadge')}</span>
                ) : busyWith ? (
                  <span className="shrink-0 px-2 py-0.5 rounded-full bg-[#EFF6FF] text-[#1d4ed8] font-sans text-[10.5px] font-bold truncate max-w-[55%]"><RouteLabel from={isUrdu && busyWith.origin_ur ? busyWith.origin_ur : busyWith.origin} to={isUrdu && busyWith.destination_ur ? busyWith.destination_ur : busyWith.destination} /></span>
                ) : (
                  <span className="shrink-0 px-2 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[10.5px] font-bold">{t('mv.freeLabel')}</span>
                )}
              </div>
            ))}
          </div>
        )}
      </FleetPanel>

      {/* Driver leave — owner only, matching set_staff_home_terminal's
          own gate (staff-HR actions are owner-gated throughout). */}
      {isOwner && (
        <FleetPanel>
          <FleetPanelHead icon={<Users2 size={14} />} title={t('mv.driverLeaveHeading')} description={t('mv.panelDesc.driverLeave')} />
          <FleetPanelBody>
            <FleetFormGrid>
              <FleetFormField label={t('mv.driverLabel')} full>
                <select value={leaveDriver} onChange={(e) => setLeaveDriver(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                  <option value="">{t('mv.pickDriverOption')}</option>
                  {drivers.map((d) => <option key={d.id} value={d.id}>{d.full_name}</option>)}
                </select>
              </FleetFormField>
              <FleetFormField label={t('mv.leaveFromLabel')}>
                <input type="date" value={leaveFrom} onChange={(e) => setLeaveFrom(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
              </FleetFormField>
              <FleetFormField label={t('mv.leaveToLabel')}>
                <input type="date" value={leaveTo} onChange={(e) => setLeaveTo(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
              </FleetFormField>
              <FleetFormField label={t('mv.leaveReasonLabel')} optional full>
                <input value={leaveReason} onChange={(e) => setLeaveReason(e.target.value)} placeholder={t('mv.leaveReasonPlaceholder')} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
              </FleetFormField>
              <button onClick={saveLeave} disabled={savingLeave} className="col-span-2 w-full bg-[#166534] text-white rounded-xl py-2.5 font-sans font-semibold text-[13.5px] cursor-pointer disabled:opacity-50">
                {savingLeave ? t('action.saving') : t('mv.setLeaveBtn')}
              </button>
            </FleetFormGrid>
            {leaveList.length > 0 && (
              <div className="flex flex-col gap-1.5 mt-3 pt-3 border-t border-[#f1f5f9]">
                {leaveList.map((l) => (
                  <div key={`${l.fleet_staff_id}|${l.leave_date}`} className="flex items-center justify-between gap-2 bg-[#F9F9F6] rounded-lg px-2.5 py-1.5">
                    <p className="font-sans text-[11.5px] text-[#1e293b] truncate"><span className="font-bold">{l.driver_name}</span> · {fmtDateHeading(l.leave_date, isUrdu)}{l.reason ? ` · ${l.reason}` : ''}</p>
                    <button onClick={() => clearLeaveDay(l)} className="shrink-0 p-1 text-[#94a3b8] cursor-pointer"><X size={13} /></button>
                  </div>
                ))}
              </div>
            )}
          </FleetPanelBody>
        </FleetPanel>
      )}

      {/* Day-by-day roster — every scheduled route, its effective
          driver, and an inline reassign control. */}
      {dates.map((d) => {
        const dayRows = roster.filter((r) => r.the_date === d)
        if (dayRows.length === 0) return null
        return (
          <FleetPanel key={d}>
            <FleetPanelHead title={fmtDateHeading(d, isUrdu)} />
            <div className="flex flex-col divide-y divide-[#f1f5f9]">
              {dayRows.map((r) => {
                const key = `${r.route_id}|${r.the_date}`
                const style = VIA_STYLE[r.via] ?? VIA_STYLE.default
                return (
                  <div key={key} className="px-3.5 py-2.5">
                    <div className="flex items-center justify-between gap-2">
                      <p className="font-sans text-[12.5px] font-bold text-[#1e293b]"><bdi dir="ltr" className="ltr-num">{fmtTime(r.departure_time, isUrdu) ?? '—'}</bdi> · <RouteLabel from={isUrdu && r.origin_ur ? r.origin_ur : r.origin} to={isUrdu && r.destination_ur ? r.destination_ur : r.destination} /></p>
                      <span className="shrink-0 font-sans text-[11px] text-[#64748b]">{r.vehicle_number ? <bdi dir="ltr" className="ltr-num">{r.vehicle_number}</bdi> : r.vehicle_type}</span>
                    </div>
                    <div className="flex items-center gap-1.5 mt-1 flex-wrap">
                      <span className="px-2 py-0.5 rounded-full font-sans text-[10.5px] font-bold" style={{ background: style.bg, color: style.fg }}>
                        {r.driver_name ?? t('mv.rosterNeedsCoverLabel')}
                      </span>
                      {r.driver_on_leave && <span className="px-2 py-0.5 rounded-full bg-[#FEF2F2] text-[#b91c1c] font-sans text-[10px] font-bold">{t('mv.onLeaveBadge')}</span>}
                      {r.is_override && <span className="font-sans text-[10px] text-[#94a3b8]">{t('mv.rosterOverrideBadge')}</span>}
                      {r.duty_hours > LONG_DUTY_HOURS && <span className="px-2 py-0.5 rounded-full bg-[#FFFBEB] text-[#b45309] font-sans text-[10px] font-bold">{t('mv.rosterLongDutyBadge').replace('{hours}', String(r.duty_hours))}</span>}
                      {/* Round 7, item A3: a co-driver on leave is just
                          as much "needs a change" as no co-driver at all
                          or one with a rest violation -- used to show
                          their name with no warning. */}
                      {r.requires_second_driver && (!r.co_driver_fleet_staff_id || (r.co_driver_via === 'default' && r.co_driver_rest_violation) || r.co_driver_on_leave) && (
                        <span className="px-2 py-0.5 rounded-full bg-[#FEF2F2] text-[#b91c1c] font-sans text-[10.5px] font-bold">{t('mv.rosterNeedsSecondDriverBadge')}</span>
                      )}
                      {r.rest_violation && (
                        <span className="px-2 py-0.5 rounded-full bg-[#FEF2F2] text-[#b91c1c] font-sans text-[10.5px] font-bold">{t('mv.rosterRestViolationBadge')}</span>
                      )}
                      {r.requires_second_driver && r.co_driver_name && (
                        <span className="font-sans text-[10px] text-[#64748b]">{t('mv.coDriverLabel')}: {r.co_driver_name}</span>
                      )}
                      {r.co_driver_on_leave && <span className="px-2 py-0.5 rounded-full bg-[#FEF2F2] text-[#b91c1c] font-sans text-[10px] font-bold">{t('mv.onLeaveBadge')}</span>}
                    </div>
                    {reassignKey === key ? (
                      <div className="flex flex-col gap-1.5 mt-2 pt-2 border-t border-[#f1f5f9]">
                        {r.duty_hours > LONG_DUTY_HOURS && <p className="font-sans text-[11px] text-[#b45309] bg-[#FFFBEB] border border-[#fde68a] rounded-lg px-2 py-1.5">{t('mv.rosterSecondDriverHint').replace('{hours}', String(r.duty_hours))}</p>}
                        <select value={reassignDriver} onChange={(e) => setReassignDriver(e.target.value)} className="w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px]">
                          <option value="">{t('mv.rosterMarkNeedsCoverOption')}</option>
                          {[...drivers].sort((a, b) => (suggestOrder[a.id] ?? 3) - (suggestOrder[b.id] ?? 3)).map((dr) => <option key={dr.id} value={dr.id}>{dr.full_name}{dr.home_terminal_city ? ` (${dr.home_terminal_city})` : ''}</option>)}
                        </select>
                        {/* Round 7, item 12: "a driver with no home
                            terminal can be assigned to a Rawalpindi
                            departure with no location check" -- no
                            check of any kind existed, for any driver,
                            not even one with a home terminal set
                            elsewhere. A visible warning, not a hard
                            block -- a driver's real location can
                            legitimately differ from their home
                            terminal on a given day. */}
                        {(() => {
                          const picked = drivers.find((dr) => dr.id === reassignDriver)
                          if (!picked) return null
                          if (!picked.home_terminal_city) return <p className="font-sans text-[11px] text-[#b45309] bg-[#FFFBEB] border border-[#fde68a] rounded-lg px-2 py-1.5">{t('mv.driverNoHomeTerminalWarning')}</p>
                          if (picked.home_terminal_city !== r.origin) return <p className="font-sans text-[11px] text-[#b45309] bg-[#FFFBEB] border border-[#fde68a] rounded-lg px-2 py-1.5">{t('mv.driverHomeTerminalMismatchWarning').replace('{city}', picked.home_terminal_city).replace('{origin}', r.origin)}</p>
                          return null
                        })()}
                        {r.requires_second_driver && (
                          <select value={reassignCoDriver} onChange={(e) => setReassignCoDriver(e.target.value)} className="w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px]">
                            <option value="">{t('mv.rosterMarkNoCoDriverOption')}</option>
                            {drivers.filter((dr) => dr.id !== reassignDriver).sort((a, b) => (suggestOrder[a.id] ?? 3) - (suggestOrder[b.id] ?? 3)).map((dr) => <option key={dr.id} value={dr.id}>{t('mv.coDriverLabel')}: {dr.full_name}{dr.home_terminal_city ? ` (${dr.home_terminal_city})` : ''}</option>)}
                          </select>
                        )}
                        <label className="t-help block mb-0.5">{t('mv.rosterNotePlaceholder')}</label>
                        <input value={reassignNote} onChange={(e) => setReassignNote(e.target.value)} placeholder="" className="w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px]" />
                        <div className="flex gap-2">
                          <button onClick={() => saveReassign(r)} disabled={saving} className="flex-1 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11.5px] font-bold cursor-pointer disabled:opacity-50">{saving ? t('action.saving') : t('action.save')}</button>
                          {r.is_override && <button onClick={() => clearOverride(r)} disabled={saving} className="flex-1 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#64748b] cursor-pointer disabled:opacity-50">{t('mv.rosterRevertToDefaultBtn')}</button>}
                          <button onClick={() => setReassignKey(null)} className="flex-1 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11.5px] font-semibold text-[#64748b] cursor-pointer">{t('action.cancel')}</button>
                        </div>
                      </div>
                    ) : (
                      <button onClick={() => openReassign(r)} className="font-sans text-[11px] font-semibold text-[#166534] mt-1.5 cursor-pointer">{t('mv.reassignBtn')}</button>
                    )}
                  </div>
                )
              })}
            </div>
          </FleetPanel>
        )
      })}

      {pendingOverride && (
        <MobilityBottomSheet title={t('mv.overrideRestRuleHeading')} onClose={() => { setPendingOverride(null); setOverrideReason('') }}>
          <div className="flex flex-col gap-2.5">
            <p className="font-sans text-[12px] text-[#64748b]">{t('mv.overrideRestRuleHint')}</p>
            <textarea value={overrideReason} onChange={(e) => setOverrideReason(e.target.value)} placeholder={t('mv.overrideReasonPlaceholder')} rows={3}
              className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            <div className="flex gap-2">
              <button onClick={confirmOverride} disabled={savingOverride} className="flex-1 py-2.5 rounded-xl bg-[#b45309] text-white font-sans text-[13px] font-bold cursor-pointer disabled:opacity-50">
                {savingOverride ? t('action.saving') : t('mv.overrideAndAssignBtn')}
              </button>
              <button onClick={() => { setPendingOverride(null); setOverrideReason('') }} className="flex-1 py-2.5 rounded-xl border border-[#e5e2d0] font-sans text-[13px] font-semibold text-[#64748b] cursor-pointer">{t('action.cancel')}</button>
            </div>
          </div>
        </MobilityBottomSheet>
      )}
    </div>
  )
}
