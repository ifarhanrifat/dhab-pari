'use client'

// 860: Fleet Staff sub-page, reached from the Dashboard tab's quick
// links. Carries over the existing staff add/remove/counter-assign UI
// (854/855) unchanged, plus the new salary tracking (migration 860):
// set a monthly salary and record a payment, both owner-only, same
// "full equal access, minus staff/salary management" split fleet_staff
// has always had.

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { ChevronLeft, UserPlus, Users2, ShieldCheck, History, Search, Wallet, Clock, Repeat2, Copy, Check, Send, X } from 'lucide-react'
import { FleetPanel, FleetPanelHead, FleetPanelBody, FleetStat, FleetFormGrid, FleetFormField, FleetNoAccess } from '@/components/portal/FleetPanel'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { DonationReceiptUpload } from '@/components/public/DonationReceiptUpload'
import { ConfirmDialog } from '@/components/admin/ConfirmDialog'
import { ActionConfirmSheet } from '@/components/transport/ActionConfirmSheet'
import { routeArrowText } from '@/components/transport/RouteLabel'
import { formatPkr } from '@/lib/urduFormat'
import { MobilityBottomSheet } from '@/components/mobility/MobilityBottomSheet'

interface StaffMember {
  id: string; portal_user_id: string; full_name: string; mobile: string | null; username: string | null
  counter_id: string | null; counter_city: string | null; counter_name: string | null
  home_terminal_id: string | null; home_terminal_city: string | null; home_terminal_name: string | null
  role: string; commission_amount_pkr: number | null; commission_this_month_pkr: number; current_monthly_salary_pkr: number | null
  overtime_this_month_pkr: number; on_duty_since: string | null; on_duty_shift_id: string | null
  license_number: string | null; license_expiry: string | null; cnic_number: string | null
  date_of_birth: string | null; blood_group: string | null; medical_report_url: string | null; photo_url: string | null
}
function fmt(n: number) {
  return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 })
}
const BLOOD_GROUPS = ['A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-'] as const
interface Counter { id: string; city: string; city_ur: string | null; name: string | null; name_ur: string | null }
interface RolePermission { role: string; module: string; can_edit: boolean }
interface AuditEntry { id: string; actor_name: string | null; action: string; details: Record<string, unknown> | null; created_at: string }
interface FleetVehicle { id: string; vehicle_number: string | null; vehicle_type: string }
interface PayrollHistory {
  balance_owed_pkr: number
  recent_salary_changes: { id: string; monthly_salary_pkr: number; effective_from: string }[]
  recent_overtime: { id: string; work_date: string; hours: number | null; amount_pkr: number; note: string | null }[]
  recent_salary_payments: { id: string; amount_pkr: number; paid_on: string; note: string | null }[]
  recent_commissions: { id: string; amount_pkr: number; seats: number; status: string; created_at: string }[]
}
interface StaffInvite {
  id: string; invited_phone: string; role: string; code: string; created_at: string; expires_at: string
  redeemed_at: string | null; redeemed_full_name: string | null
}
// 986: 'driver' is now a real option here too — for a vehicle the owner
// already self-added (no admin review needed), this invite directly
// grants fleet_staff(role='driver') access, no vehicle registration of
// the operator's own involved. The separate "Invite a Driver" flow
// below stays for the other real case: someone bringing their OWN new
// vehicle into the fleet, which does need its own admin-reviewed
// registration.
// 2026-12-23: Section 3 of the live review — 7 roles collapsed to 4
// (fleet_manager merges Staff+Manager, terminal_staff merges Booking
// Officer+Terminal Manager+Other, accountant/driver unchanged).
const INVITE_ROLES = ['driver', 'fleet_manager', 'terminal_staff', 'accountant'] as const
interface PayrollSettings {
  pay_frequency: 'monthly' | 'weekly' | 'per_trip'; overtime_calculation: 'hourly_rate' | 'fixed_shift' | 'manual'
  overtime_hourly_rate_pkr: number | null; overtime_fixed_shift_pkr: number | null
  commission_eligibility: 'confirmed_paid' | 'completed_journey'; default_commission_per_seat_pkr: number | null
}
interface RosterShift {
  id: string; driver_name: string; vehicle_id: string; vehicle_number: string | null; vehicle_type: string
  route_id: string | null; route_label: string | null
  shift_start: string; shift_end: string | null; incident_note: string | null; handover_from_shift_id: string | null; rest_break_count: number
}
const PAY_FREQUENCY_SUFFIX_KEY: Record<string, string> = { monthly: 'mv.perMonthSuffixLabel', weekly: 'mv.perWeekSuffixLabel', per_trip: 'mv.perTripSuffixLabel' }

const PERMISSION_ROLES = ['terminal_staff', 'accountant'] as const
const PERMISSION_MODULES = ['staff_payroll', 'cash', 'bookings', 'schedule', 'expenses'] as const
// 2026-11-21: real complaint, given live — "huge page, don't know what
// it's for," next to a direct comparison to how professional HR/staff
// tools organize this (separate Directory/Payroll/Permissions areas,
// not one long scroll). Nothing here changes what any control does —
// every handler/RPC below is untouched — this only regroups the exact
// same sections behind tabs, same pattern /portal/drive's own
// Home/Trip/Cash/Pay tabs already use in this codebase.
type StaffTab = 'directory' | 'payroll' | 'drivers' | 'permissions'

export default function FleetStaffPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [fleetId, setFleetId] = useState<string | null>(null)
  const [isOwner, setIsOwner] = useState(false)
  const [staff, setStaff] = useState<StaffMember[]>([])
  const [counters, setCounters] = useState<Counter[]>([])
  const [phone, setPhone] = useState('')
  // H10, overnight order Dec 28 (item 9): defaulted to 'fleet_manager'
  // -- an owner who didn't notice the dropdown could invite someone at
  // a significant permission level without ever consciously choosing
  // it. No default now; the select and the submit guard below both
  // force an explicit pick, same pattern the counter select already
  // uses for terminal_staff.
  const [inviteRole, setInviteRole] = useState<string>('')
  const [inviteCounterId, setInviteCounterId] = useState('')
  const [adding, setAdding] = useState(false)
  const [invites, setInvites] = useState<StaffInvite[]>([])
  const [lastCode, setLastCode] = useState<string | null>(null)
  const [copiedId, setCopiedId] = useState<string | null>(null)
  // S4 fix, 2026-12-24: role/counter changes and staff removal used to
  // apply on the spot (role change via a bare window.confirm() that's
  // silently a no-op inside the Android WebView; counter change with no
  // guard at all) — a real in-app ConfirmDialog now gates all three,
  // matching the house pattern (recurring/page.tsx).
  const [pendingRoleChange, setPendingRoleChange] = useState<{ fleetStaffId: string; role: string; name: string } | null>(null)
  const [pendingCounterChange, setPendingCounterChange] = useState<{ portalUserId: string; counterId: string; name: string } | null>(null)
  const [pendingRemoveStaff, setPendingRemoveStaff] = useState<{ portalUserId: string; name: string } | null>(null)
  // Retest 2.9, Dec 28: the real H3 pass (overnight order Dec 28)
  // converted role/counter/remove-staff/home-terminal/handover/end-
  // shift on this exact page to ConfirmDialog, but missed this one --
  // cancelling an invite was still a bare browser confirm().
  const [pendingCancelInvite, setPendingCancelInvite] = useState<{ id: string; phone: string } | null>(null)
  // H3, overnight order Dec 28: home terminal, duty handover and end-
  // shift all acted the instant the dropdown/button was touched -- same
  // class of risk role/counter/remove-staff above already guard against.
  const [pendingHomeTerminalChange, setPendingHomeTerminalChange] = useState<{ portalUserId: string; terminalId: string; name: string } | null>(null)
  const [pendingHandover, setPendingHandover] = useState<{ fleetStaffId: string; shiftId: string; toFleetStaffId: string; fromName: string; toName: string } | null>(null)
  const [pendingEndShift, setPendingEndShift] = useState<{ shiftId: string; name: string } | null>(null)
  const [pendingDeleteShift, setPendingDeleteShift] = useState<{ shiftId: string; name: string } | null>(null)
  const [salaryDraft, setSalaryDraft] = useState<Record<string, string>>({})
  const [paymentDraft, setPaymentDraft] = useState<Record<string, string>>({})
  const [commissionDraft, setCommissionDraft] = useState<Record<string, string>>({})
  const [permissions, setPermissions] = useState<RolePermission[]>([])
  const [auditLog, setAuditLog] = useState<AuditEntry[]>([])
  const [showAudit, setShowAudit] = useState(false)
  const [driverDraft, setDriverDraft] = useState<Record<string, { license_number: string; license_expiry: string; cnic_number: string; date_of_birth: string; blood_group: string }>>({})
  // 2026-11-18: real gap caught on review — the mockup's Employee
  // register panel has a search box + role filter; this page had neither.
  const [searchQuery, setSearchQuery] = useState('')
  const [roleFilter, setRoleFilter] = useState('')
  const [vehicles, setVehicles] = useState<FleetVehicle[]>([])
  const [payrollSettings, setPayrollSettings] = useState<PayrollSettings | null>(null)
  const [payrollDraft, setPayrollDraft] = useState<PayrollSettings | null>(null)
  const [savingPayroll, setSavingPayroll] = useState(false)
  const [overtimeDraft, setOvertimeDraft] = useState<Record<string, { date: string; hours: string; amount: string; note: string }>>({})
  // Round 7, item A7: no list/edit/undo for salary/overtime/payment/
  // commission, and no balance-owed figure -- fleet_staff_payroll_history
  // (1391) gives the same recent-entries shape the driver already sees
  // about themselves (my_driver_payroll, 1354), now for the owner too.
  const [openHistoryId, setOpenHistoryId] = useState<string | null>(null)
  const [history, setHistory] = useState<Record<string, PayrollHistory>>({})
  const [loadingHistoryId, setLoadingHistoryId] = useState<string | null>(null)
  const [shiftDraft, setShiftDraft] = useState<Record<string, { vehicle_id: string; route_id: string; start: string; end: string }>>({})
  const [vehicleRoutes, setVehicleRoutes] = useState<Record<string, { id: string; origin: string; destination: string; origin_ur: string | null; destination_ur: string | null }[]>>({})
  const [handoverDraft, setHandoverDraft] = useState<Record<string, string>>({})
  const [showRoster, setShowRoster] = useState(false)
  const [roster, setRoster] = useState<RosterShift[]>([])
  const [tab, setTab] = useState<StaffTab>('directory')

  const load = async () => {
    const { data: mine } = await supabase.rpc('my_managed_fleet')
    const f = mine as { fleet_id: string; is_owner: boolean } | null
    setFleetId(f?.fleet_id ?? null)
    setIsOwner(f?.is_owner ?? false)
    if (f?.is_owner) {
      const [{ data: s }, { data: c }, { data: p }, { data: a }, { data: v }, { data: ps }, { data: inv }] = await Promise.all([
        supabase.rpc('my_fleet_staff', { p_fleet_id: f.fleet_id }),
        supabase.rpc('my_fleet_counters', { p_fleet_id: f.fleet_id }),
        supabase.rpc('fleet_role_permissions_matrix', { p_fleet_id: f.fleet_id }),
        supabase.rpc('fleet_audit_log_recent', { p_fleet_id: f.fleet_id, p_limit: 50 }),
        supabase.rpc('my_fleet_vehicles'),
        supabase.rpc('my_fleet_payroll_settings', { p_fleet_id: f.fleet_id }),
        supabase.rpc('my_fleet_staff_invites', { p_fleet_id: f.fleet_id }),
      ])
      setStaff((s ?? []) as StaffMember[])
      setCounters((c ?? []) as Counter[])
      setPermissions((p ?? []) as RolePermission[])
      setAuditLog((a ?? []) as AuditEntry[])
      setVehicles((v ?? []) as FleetVehicle[])
      setPayrollSettings((ps ?? null) as PayrollSettings | null)
      setPayrollDraft((ps ?? null) as PayrollSettings | null)
      setInvites((inv ?? []) as StaffInvite[])
    }
    setLoading(false)
  }

  const loadRoster = async () => {
    if (!fleetId) return
    const { data } = await supabase.rpc('fleet_driver_duty_roster', { p_fleet_id: fleetId })
    setRoster((data ?? []) as RosterShift[])
  }

  useEffect(() => {
    if (!user) return
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  // 2026-11-21: unified invite — "everyone should be invited from the
  // same window, select the role and invite, saved with reinvite/
  // delete." One call does both: a phone that already has an account
  // is added immediately, a brand-new one gets a real, resendable/
  // cancellable code-based invite — same mechanism as the existing
  // driver-invite flow, deliberately NOT extended to the 'driver' role
  // itself (rejected server-side; onboarding a driver = onboarding a
  // whole new vehicle through its own admin-reviewed registration,
  // not a one-click add).
  const inviteStaff = async () => {
    if (!fleetId || !phone.trim()) { toast.error(t('mv.enterStaffPhoneError')); return }
    if (!inviteRole) { toast.error(t('mv.selectRoleRequiredOption')); return }
    if (inviteRole === 'terminal_staff' && !inviteCounterId) { toast.error(t('mv.terminalStaffNeedsCounterHint')); return }
    setAdding(true)
    const { data, error } = await supabase.rpc('invite_fleet_staff', {
      p_fleet_id: fleetId, p_phone: phone, p_role: inviteRole, p_counter_id: inviteRole === 'terminal_staff' ? inviteCounterId : null,
    })
    setAdding(false)
    if (error) { toast.error(friendlyError(error)); return }
    const result = data as { status: 'added' | 'invited'; full_name?: string; code?: string }
    if (result.status === 'added') {
      toast.success(t('mv.staffAddedDirectlyToast').replace('{name}', result.full_name ?? ''))
      setLastCode(null)
    } else {
      setLastCode(result.code ?? null)
      toast.success(t('mv.staffInviteSentToast'))
    }
    setPhone('')
    setInviteRole('')
    setInviteCounterId('')
    load()
  }

  const cancelInvite = async (id: string) => {
    const { error } = await supabase.rpc('cancel_fleet_staff_invite', { p_invite_id: id })
    if (error) { toast.error(friendlyError(error)); return }
    load()
  }
  const confirmCancelInvite = async () => {
    if (!pendingCancelInvite) return
    await cancelInvite(pendingCancelInvite.id)
    setPendingCancelInvite(null)
  }

  const reinviteStaff = async (id: string) => {
    const { data, error } = await supabase.rpc('reinvite_fleet_staff', { p_invite_id: id })
    if (error) { toast.error(friendlyError(error)); return }
    setLastCode(data as string)
    toast.success(t('mv.staffInviteSentToast'))
    load()
  }

  const copyCode = (id: string, code: string) => {
    navigator.clipboard?.writeText(code).then(() => { setCopiedId(id); setTimeout(() => setCopiedId(null), 2000) })
  }

  const removeStaff = async (portalUserId: string) => {
    if (!fleetId) return
    const { error } = await supabase.rpc('remove_fleet_staff', { p_fleet_id: fleetId, p_portal_user_id: portalUserId })
    if (error) { toast.error(friendlyError(error)); return }
    load()
  }
  const confirmRemoveStaff = async () => {
    if (!pendingRemoveStaff) return
    await removeStaff(pendingRemoveStaff.portalUserId)
    setPendingRemoveStaff(null)
  }

  const assignCounter = async (portalUserId: string, counterId: string) => {
    if (!fleetId) return
    const { error } = await supabase.rpc('assign_staff_to_counter', { p_fleet_id: fleetId, p_portal_user_id: portalUserId, p_counter_id: counterId || null })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('action.saved'))
    load()
  }
  const confirmCounterChange = async () => {
    if (!pendingCounterChange) return
    await assignCounter(pendingCounterChange.portalUserId, pendingCounterChange.counterId)
    setPendingCounterChange(null)
  }

  // 932: a driver's home terminal (for GPS attendance check-in) is a
  // separate concept from counter_id (terminal-desk write scoping) —
  // assigning one must never narrow the other.
  const assignHomeTerminal = async (portalUserId: string, terminalId: string) => {
    if (!fleetId) return
    const { error } = await supabase.rpc('set_staff_home_terminal', { p_fleet_id: fleetId, p_portal_user_id: portalUserId, p_home_terminal_id: terminalId || null })
    if (error) { toast.error(friendlyError(error)); return }
    load()
  }

  const saveSalary = async (fleetStaffId: string) => {
    const amount = salaryDraft[fleetStaffId]
    if (!amount) return
    const { error } = await supabase.rpc('set_fleet_staff_salary', { p_fleet_staff_id: fleetStaffId, p_monthly_salary_pkr: Number(amount) })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.salarySetToast'))
    setSalaryDraft((d) => ({ ...d, [fleetStaffId]: '' }))
  }

  const recordPayment = async (fleetStaffId: string) => {
    const amount = paymentDraft[fleetStaffId]
    if (!amount) return
    const { error } = await supabase.rpc('record_staff_salary_payment', { p_fleet_staff_id: fleetStaffId, p_amount_pkr: Number(amount) })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.paymentRecordedToast'))
    setPaymentDraft((d) => ({ ...d, [fleetStaffId]: '' }))
    // A6: this never reloaded, so a balance/history view relying on it
    // stayed stale until a hard refresh.
    load()
    if (openHistoryId === fleetStaffId) loadHistory(fleetStaffId)
  }

  const loadHistory = async (fleetStaffId: string) => {
    setLoadingHistoryId(fleetStaffId)
    const { data, error } = await supabase.rpc('fleet_staff_payroll_history', { p_fleet_staff_id: fleetStaffId })
    setLoadingHistoryId(null)
    if (error) { toast.error(friendlyError(error)); return }
    setHistory((h) => ({ ...h, [fleetStaffId]: data as PayrollHistory }))
  }
  const toggleHistory = (fleetStaffId: string) => {
    if (openHistoryId === fleetStaffId) { setOpenHistoryId(null); return }
    setOpenHistoryId(fleetStaffId)
    if (!history[fleetStaffId]) loadHistory(fleetStaffId)
  }
  const undoOvertime = async (fleetStaffId: string, entryId: string) => {
    const { error } = await supabase.rpc('delete_staff_overtime_entry', { p_id: entryId })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('action.deleted'))
    load(); loadHistory(fleetStaffId)
  }
  const undoPayment = async (fleetStaffId: string, entryId: string) => {
    const { error } = await supabase.rpc('delete_staff_salary_payment', { p_id: entryId })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('action.deleted'))
    load(); loadHistory(fleetStaffId)
  }

  const setRole = async (fleetStaffId: string, role: string) => {
    const { error } = await supabase.rpc('set_fleet_staff_role', { p_fleet_staff_id: fleetStaffId, p_role: role })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('action.saved'))
    load()
  }
  const confirmRoleChange = async () => {
    if (!pendingRoleChange) return
    await setRole(pendingRoleChange.fleetStaffId, pendingRoleChange.role)
    setPendingRoleChange(null)
  }

  const saveCommission = async (fleetStaffId: string) => {
    const amount = commissionDraft[fleetStaffId]
    const { error } = await supabase.rpc('set_fleet_staff_commission', { p_fleet_staff_id: fleetStaffId, p_commission_amount_pkr: amount ? Number(amount) : null })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.commissionSetToast'))
    setCommissionDraft((d) => ({ ...d, [fleetStaffId]: '' }))
    load()
  }

  // 888: "driver" is now a real role with the fields an actual driver
  // registration needs, so adding one lives inside this page instead
  // of a disconnected invite-and-self-register flow.
  const driverField = (s: StaffMember, key: 'license_number' | 'license_expiry' | 'cnic_number' | 'date_of_birth' | 'blood_group') =>
    driverDraft[s.id]?.[key] ?? (s[key] ?? '')
  const setDriverField = (fleetStaffId: string, key: 'license_number' | 'license_expiry' | 'cnic_number' | 'date_of_birth' | 'blood_group', value: string) =>
    setDriverDraft((d) => {
      const base = d[fleetStaffId] ?? { license_number: '', license_expiry: '', cnic_number: '', date_of_birth: '', blood_group: '' }
      return { ...d, [fleetStaffId]: { ...base, [key]: value } }
    })
  const saveDriverDetails = async (s: StaffMember) => {
    const draft = driverDraft[s.id]
    const { error } = await supabase.rpc('set_fleet_staff_driver_details', {
      p_fleet_staff_id: s.id,
      p_license_number: draft?.license_number ?? s.license_number ?? null,
      p_license_expiry: (draft?.license_expiry ?? s.license_expiry) || null,
      p_cnic_number: draft?.cnic_number ?? s.cnic_number ?? null,
      p_date_of_birth: (draft?.date_of_birth ?? s.date_of_birth) || null,
      p_blood_group: (draft?.blood_group ?? s.blood_group) || null,
    })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.driverDetailsSavedToast'))
    load()
  }
  const uploadDriverFile = async (fleetStaffId: string, field: 'medical_report_url' | 'photo_url', path: string) => {
    const { error } = await supabase.rpc('set_fleet_staff_driver_details', {
      p_fleet_staff_id: fleetStaffId, p_medical_report_url: field === 'medical_report_url' ? path : null, p_photo_url: field === 'photo_url' ? path : null,
    })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.driverDetailsSavedToast'))
    load()
  }

  // 885: a trusted role can be granted a specific capability the owner
  // would otherwise have to do personally — payroll or cash handling.
  // No permission row at all = today's exact behavior (owner-only), so
  // this can only ever widen access, never take something away.
  const togglePermission = async (role: string, module: string, canEdit: boolean) => {
    if (!fleetId) return
    const { error } = await supabase.rpc('set_fleet_role_permission', { p_fleet_id: fleetId, p_role: role, p_module: module, p_can_edit: canEdit })
    if (error) { toast.error(friendlyError(error)); return }
    setPermissions((perms) => perms.map((p) => (p.role === role && p.module === module ? { ...p, can_edit: canEdit } : p)))
    toast.success(t('action.saved'))
  }

  // 2026-11-18: Payroll configuration that actually changes computed
  // behavior, not the mockup's own "Illustrative" placeholder.
  const savePayrollSettings = async () => {
    if (!fleetId || !payrollDraft) return
    setSavingPayroll(true)
    const { error } = await supabase.rpc('set_fleet_payroll_settings', {
      p_fleet_id: fleetId, p_pay_frequency: payrollDraft.pay_frequency, p_overtime_calculation: payrollDraft.overtime_calculation,
      p_overtime_hourly_rate_pkr: payrollDraft.overtime_hourly_rate_pkr, p_overtime_fixed_shift_pkr: payrollDraft.overtime_fixed_shift_pkr,
      p_commission_eligibility: payrollDraft.commission_eligibility, p_default_commission_per_seat_pkr: payrollDraft.default_commission_per_seat_pkr,
    })
    setSavingPayroll(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.payrollSettingsSavedToast'))
    setPayrollSettings(payrollDraft)
  }

  const recordOvertime = async (fleetStaffId: string) => {
    const d = overtimeDraft[fleetStaffId]
    if (!d?.date) { toast.error(t('mv.enterExpiryDateError')); return }
    const { error } = await supabase.rpc('record_staff_overtime', {
      p_fleet_staff_id: fleetStaffId, p_work_date: d.date,
      p_hours: d.hours ? Number(d.hours) : null, p_manual_amount_pkr: d.amount ? Number(d.amount) : null,
      p_note: d.note || null,
    })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.overtimeRecordedToast'))
    setOvertimeDraft((m) => ({ ...m, [fleetStaffId]: { date: '', hours: '', amount: '', note: '' } }))
    load()
    if (openHistoryId === fleetStaffId) loadHistory(fleetStaffId)
  }

  // 2026-11-18: real duty-interval tracking — admin/dispatcher-
  // recorded, not driver self-service (that stays with the parked
  // driver-app rebuild).
  // Round 7, item A1: was showing the manual-booking form's own error
  // key ("Enter passenger name and fare collected") for this
  // completely unrelated form; dedicated key now. Also never exposed
  // a route picker or an end-time field even though record_duty_shift
  // already accepted both (always sent p_route_id: null).
  const loadVehicleRoutes = async (vehicleId: string) => {
    if (!vehicleId || vehicleRoutes[vehicleId]) return
    const { data } = await supabase.from('vehicle_routes').select('id, origin, destination, origin_ur, destination_ur').eq('vehicle_id', vehicleId).eq('is_active', true)
    setVehicleRoutes((m) => ({ ...m, [vehicleId]: (data ?? []) as { id: string; origin: string; destination: string; origin_ur: string | null; destination_ur: string | null }[] }))
  }
  const recordShift = async (fleetStaffId: string) => {
    const d = shiftDraft[fleetStaffId]
    if (!d?.vehicle_id || !d?.start) { toast.error(t('mv.fillDutyShiftError')); return }
    const { error } = await supabase.rpc('record_duty_shift', {
      p_fleet_staff_id: fleetStaffId, p_vehicle_id: d.vehicle_id, p_route_id: d.route_id || null,
      p_shift_start: new Date(d.start).toISOString(), p_shift_end: d.end ? new Date(d.end).toISOString() : null,
    })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.dutyShiftRecordedToast'))
    setShiftDraft((m) => ({ ...m, [fleetStaffId]: { vehicle_id: '', route_id: '', start: '', end: '' } }))
    load()
    if (showRoster) loadRoster()
  }
  const deleteShift = async (shiftId: string) => {
    const { error } = await supabase.rpc('delete_duty_shift', { p_shift_id: shiftId })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('action.deleted'))
    load()
    if (showRoster) loadRoster()
  }
  // Round 7, item A1 follow-up: edit_duty_shift (1386) was written but
  // never actually wired to anything -- only delete was. Same vehicle/
  // route/start/end fields as the create form, pre-filled from the
  // roster row (fleet_driver_duty_roster now returns the raw ids, 1392).
  const [editingShift, setEditingShift] = useState<RosterShift | null>(null)
  const [editShiftDraft, setEditShiftDraft] = useState({ vehicleId: '', routeId: '', start: '', end: '' })
  const [savingEditShift, setSavingEditShift] = useState(false)
  const toDatetimeLocal = (iso: string) => {
    const d = new Date(iso)
    return new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 16)
  }
  const openEditShift = (r: RosterShift) => {
    setEditingShift(r)
    setEditShiftDraft({ vehicleId: r.vehicle_id, routeId: r.route_id ?? '', start: toDatetimeLocal(r.shift_start), end: r.shift_end ? toDatetimeLocal(r.shift_end) : '' })
    loadVehicleRoutes(r.vehicle_id)
  }
  const saveEditShift = async () => {
    if (!editingShift || !editShiftDraft.vehicleId || !editShiftDraft.start) { toast.error(t('mv.fillDutyShiftError')); return }
    setSavingEditShift(true)
    const { error } = await supabase.rpc('edit_duty_shift', {
      p_shift_id: editingShift.id, p_vehicle_id: editShiftDraft.vehicleId, p_route_id: editShiftDraft.routeId || null,
      p_shift_start: new Date(editShiftDraft.start).toISOString(), p_shift_end: editShiftDraft.end ? new Date(editShiftDraft.end).toISOString() : null,
    })
    setSavingEditShift(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('action.saved'))
    setEditingShift(null)
    load()
    if (showRoster) loadRoster()
  }

  const endShift = async (shiftId: string) => {
    const { error } = await supabase.rpc('end_duty_shift', { p_shift_id: shiftId })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.shiftEndedToast'))
    load()
    if (showRoster) loadRoster()
  }

  const handover = async (shiftId: string, toFleetStaffId: string) => {
    if (!toFleetStaffId) return
    const { error } = await supabase.rpc('record_duty_handover', { p_shift_id: shiftId, p_to_fleet_staff_id: toFleetStaffId })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.handoverCompleteToast'))
    load()
    if (showRoster) loadRoster()
  }
  const confirmHomeTerminalChange = async () => {
    if (!pendingHomeTerminalChange) return
    await assignHomeTerminal(pendingHomeTerminalChange.portalUserId, pendingHomeTerminalChange.terminalId)
    setPendingHomeTerminalChange(null)
  }
  const confirmHandoverAction = async () => {
    if (!pendingHandover) return
    const { fleetStaffId, shiftId, toFleetStaffId } = pendingHandover
    setPendingHandover(null)
    setHandoverDraft((m) => ({ ...m, [fleetStaffId]: '' }))
    await handover(shiftId, toFleetStaffId)
  }
  const cancelHandoverAction = () => {
    if (pendingHandover) setHandoverDraft((m) => ({ ...m, [pendingHandover.fleetStaffId]: '' }))
    setPendingHandover(null)
  }
  const confirmEndShiftAction = async () => {
    if (!pendingEndShift) return
    const { shiftId } = pendingEndShift
    setPendingEndShift(null)
    await endShift(shiftId)
  }
  const confirmDeleteShiftAction = async () => {
    if (!pendingDeleteShift) return
    const { shiftId } = pendingDeleteShift
    setPendingDeleteShift(null)
    await deleteShift(shiftId)
  }

  const toggleRoster = () => {
    const next = !showRoster
    setShowRoster(next)
    if (next) loadRoster()
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>

  const q = searchQuery.trim().toLowerCase()
  const filteredStaff = staff.filter((s) => (!roleFilter || s.role === roleFilter) && (!q || s.full_name.toLowerCase().includes(q)))
  const driverStaff = staff.filter((s) => s.role === 'driver')

  return (
    <div className="flex flex-col gap-3">
      <div className="flex items-center gap-2">
        <Link href="/portal/fleet" className="p-1 -ms-1 text-[#64748b]"><ChevronLeft size={18} className={isUrdu ? 'rotate-180' : ''} /></Link>
        <h1 className="t-title text-dp-primary flex items-center gap-2"><UserPlus size={17} /> {t('mv.fleetStaffHeading')}</h1>
      </div>

      {!isOwner ? (
        <FleetNoAccess heading={t('mv.noAccessHeading')} reason={t('mv.ownerOnlySectionHint')} backLabel={t('mv.backToBoardBtn')} />
      ) : (
        <>
          <div className="flex gap-1.5 bg-white border border-[#e5e2d0] rounded-xl p-1">
            {([
              ['directory', t('mv.staffTabDirectory')], ['payroll', t('mv.staffTabPayroll')],
              ['drivers', t('mv.staffTabDrivers')], ['permissions', t('mv.staffTabPermissions')],
            ] as [StaffTab, string][]).map(([key, label]) => (
              <button key={key} onClick={() => setTab(key)} className={`flex-1 py-2 rounded-lg font-sans text-[11.5px] font-bold cursor-pointer ${tab === key ? 'bg-[#166534] text-white' : 'text-[#64748b]'}`}>{label}</button>
            ))}
          </div>

          {tab === 'directory' && (
          <>
          <div className="grid grid-cols-2 gap-2.5">
            <FleetStat label={t('mv.statActiveEmployeesLabel')} value={staff.length} icon={<Users2 size={12} />} />
            <FleetStat label={t('mv.statDriversLabel')} value={driverStaff.length} />
          </div>

          <FleetPanel>
            <FleetPanelHead icon={<UserPlus size={14} />} title={t('mv.inviteStaffHeading')} description={t('mv.panelDesc.inviteStaff')} />
            <FleetPanelBody>
              <div className="flex flex-col gap-2">
                {/* P21, 2026-12-24: this invites any role, not just
                    drivers -- the placeholder said "driver" regardless. */}
                <input value={phone} onChange={(e) => setPhone(e.target.value)} placeholder={t('mv.staffPhonePlaceholder')}
                  className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
                <select value={inviteRole} onChange={(e) => setInviteRole(e.target.value)}
                  className={`w-full px-3 py-2 border rounded-lg font-sans text-[13px] ${!inviteRole ? 'border-[#fecaca] bg-[#fef2f2]' : 'border-[#e5e2d0]'}`}>
                  <option value="">{t('mv.selectRoleRequiredOption')}</option>
                  {INVITE_ROLES.map((r) => <option key={r} value={r}>{t(`mv.role.${r}`)}</option>)}
                </select>
                {inviteRole === 'terminal_staff' && (
                  <select value={inviteCounterId} onChange={(e) => setInviteCounterId(e.target.value)}
                    className={`w-full px-3 py-2 border rounded-lg font-sans text-[13px] ${!inviteCounterId ? 'border-[#fecaca] bg-[#fef2f2]' : 'border-[#e5e2d0]'}`}>
                    <option value="">{t('mv.terminalStaffCounterRequiredOption')}</option>
                    {counters.map((c) => <option key={c.id} value={c.id}>{isUrdu && c.city_ur ? c.city_ur : c.city}{c.name ? ` · ${isUrdu && c.name_ur ? c.name_ur : c.name}` : ''}</option>)}
                  </select>
                )}
                <button onClick={inviteStaff} disabled={adding} className="w-full flex items-center justify-center gap-1.5 px-4 py-2.5 rounded-lg bg-[#166534] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">
                  <Send size={13} /> {adding ? t('action.loading') : t('mv.sendInviteBtn')}
                </button>
              </div>
              {/* 986: "Driver" above is for someone who'll operate a
                  vehicle you already added yourself — no vehicle
                  registration of their own involved. If instead they're
                  bringing their OWN new vehicle into the fleet, that
                  still needs its own admin-reviewed registration — kept
                  as the separate flow linked below. */}
              <p className="font-sans text-[10.5px] text-[#94a3b8] mt-2">
                {t('mv.driverBringsOwnVehicleHint')} <Link href="/portal/fleet/invite" className="font-semibold text-[#166534] underline underline-offset-2">{t('mv.inviteDriverHeading')}</Link>.
              </p>
              {lastCode && (
                <div className="mt-2.5 bg-[#F0FDF4] border border-[#bbf7d0] rounded-lg p-3 flex items-center justify-between gap-2">
                  <div>
                    <p className="font-sans text-[11px] text-[#166534]">{t('mv.shareThisCodeHint')}</p>
                    <p className="font-sans text-[22px] font-extrabold text-[#166534] ltr-num tracking-wider">{lastCode}</p>
                    <p className="font-sans text-[10px] text-[#166534] mt-0.5">{t('mv.tellThemToVisitHint')} <span className="font-semibold ltr-num">dhabpari.com/portal/fleet/join</span></p>
                  </div>
                  <button onClick={() => copyCode('last', lastCode)} className="shrink-0 p-2 rounded-lg border border-[#bbf7d0] cursor-pointer text-[#166534]" aria-label={t('action.copy')}>
                    {copiedId === 'last' ? <Check size={16} /> : <Copy size={16} />}
                  </button>
                </div>
              )}
            </FleetPanelBody>
          </FleetPanel>

          {/* 2026-11-21: "saved with reinvite or delete button" — every
              invite ever sent, pending/added/expired, with its code
              still visible while pending so the owner can read it out
              again without regenerating. */}
          {invites.length > 0 && (
            <FleetPanel>
              <FleetPanelHead icon={<Send size={14} />} title={t('mv.invitationsHeading')}
                action={<span className="px-2 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[10px] font-bold ltr-num">{invites.length}</span>} />
              <div className="flex flex-col divide-y divide-[#f1f5f9]">
                {invites.map((i) => {
                  const pending = !i.redeemed_at && new Date(i.expires_at) > new Date()
                  const expired = !i.redeemed_at && new Date(i.expires_at) <= new Date()
                  return (
                    <div key={i.id} className="px-3.5 py-2.5">
                      <div className="flex items-center justify-between gap-2">
                        <span className="font-sans text-[12.5px] font-semibold text-[#1e293b] ltr-num">{i.invited_phone}</span>
                        <span className="shrink-0 px-1.5 py-0.5 rounded-full bg-[#F1F5F9] text-[#64748b] font-sans text-[9.5px] font-bold">{t(`mv.role.${i.role}`)}</span>
                      </div>
                      <div className="flex items-center justify-between gap-2 mt-1">
                        <span className="font-sans text-[11px] font-bold" style={{ color: i.redeemed_at ? '#166534' : expired ? '#b91c1c' : '#b45309' }}>
                          {i.redeemed_at ? `${t('mv.inviteStatusJoined')}${i.redeemed_full_name ? ` · ${i.redeemed_full_name}` : ''}` : expired ? t('mv.inviteStatusExpired') : t('mv.inviteStatusPending')}
                        </span>
                        {pending && (
                          <div className="flex items-center gap-2 shrink-0">
                            <button onClick={() => copyCode(i.id, i.code)} className="flex items-center gap-1 font-sans text-[11px] font-bold text-[#166534] cursor-pointer ltr-num">
                              {copiedId === i.id ? <Check size={11} /> : <Copy size={11} />} {i.code}
                            </button>
                            <button onClick={() => reinviteStaff(i.id)} className="font-sans text-[11px] font-semibold text-[#166534] cursor-pointer">{t('mv.reinviteBtn')}</button>
                            <button onClick={() => setPendingCancelInvite({ id: i.id, phone: i.invited_phone })} className="p-1 text-[#b91c1c] cursor-pointer"><X size={13} /></button>
                          </div>
                        )}
                        {expired && (
                          <div className="flex items-center gap-2 shrink-0">
                            <button onClick={() => reinviteStaff(i.id)} className="font-sans text-[11px] font-semibold text-[#166534] cursor-pointer">{t('mv.reinviteBtn')}</button>
                            <button onClick={() => setPendingCancelInvite({ id: i.id, phone: i.invited_phone })} className="p-1 text-[#b91c1c] cursor-pointer"><X size={13} /></button>
                          </div>
                        )}
                      </div>
                    </div>
                  )
                })}
              </div>
            </FleetPanel>
          )}

          <FleetPanel>
            <FleetPanelHead icon={<Users2 size={14} />} title={t('mv.fleetStaffHeading')} description={t('mv.panelDesc.staff')}
              action={<span className="px-2 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[10px] font-bold ltr-num">{staff.length}</span>} />
          {staff.length > 0 && (
            <div className="flex gap-1.5 p-3 pb-0">
              <div className="relative flex-1">
                <Search size={13} className="absolute top-1/2 -translate-y-1/2 start-2.5 text-[#94a3b8]" />
                <input value={searchQuery} onChange={(e) => setSearchQuery(e.target.value)} placeholder={t('mv.searchStaffPlaceholder')}
                  className="w-full ps-8 pe-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[12px]" />
              </div>
              <select value={roleFilter} onChange={(e) => setRoleFilter(e.target.value)} className="px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11.5px] shrink-0">
                <option value="">{t('mv.allRolesOption')}</option>
                <option value="fleet_manager">{t('mv.role.fleet_manager')}</option>
                <option value="terminal_staff">{t('mv.role.terminal_staff')}</option>
                <option value="accountant">{t('mv.role.accountant')}</option>
                <option value="driver">{t('mv.role.driver')}</option>
              </select>
            </div>
          )}
          {staff.length === 0 ? (
            <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noStaffYetHint')}</p>
          ) : filteredStaff.length === 0 ? (
            <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noMatchingStaffHint')}</p>
          ) : (
            <div className="flex flex-col divide-y divide-[#f1f5f9]">
              {filteredStaff.map((s) => (
                <div key={s.id} className="px-3.5 py-3">
                  <div className="flex items-center justify-between gap-2">
                    <span className="font-sans text-[13px] font-bold text-[#1e293b] flex items-center gap-2 min-w-0">
                      <span className="w-7 h-7 rounded-full bg-[#F0FDF4] text-[#166534] flex items-center justify-center shrink-0 font-sans text-[11px] font-extrabold uppercase">{s.full_name.trim().charAt(0) || '?'}</span>
                      <span className="truncate">{s.full_name}</span>
                      <span className="shrink-0 px-1.5 py-0.5 rounded-full bg-[#F1F5F9] text-[#64748b] font-sans text-[9.5px] font-bold">{t(`mv.role.${s.role}`)}</span>
                    </span>
                    <button onClick={() => setPendingRemoveStaff({ portalUserId: s.portal_user_id, name: s.full_name })} className="shrink-0 font-sans text-[11px] font-bold text-[#b91c1c] cursor-pointer">{t('action.remove')}</button>
                  </div>
                  {/* 2026-12-23: two staff can share a display name (e.g.
                      two "QA Driver Bus One" cards) — phone/username
                      tells them apart. */}
                  <p className="font-sans text-[10.5px] text-[#94a3b8] ms-9 -mt-0.5 ltr-num">{s.mobile ?? s.username ?? ''}</p>
                  <select value={s.role} onChange={(e) => setPendingRoleChange({ fleetStaffId: s.id, role: e.target.value, name: s.full_name })} className="mt-1.5 w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11.5px]">
                    <option value="fleet_manager">{t('mv.role.fleet_manager')}</option>
                    <option value="terminal_staff">{t('mv.role.terminal_staff')}</option>
                    <option value="accountant">{t('mv.role.accountant')}</option>
                    <option value="driver">{t('mv.role.driver')}</option>
                  </select>
                  {/* B14, Dec 29 fix order: "drivers get both 'counter' and
                      'home terminal' boxes" -- counter_id is terminal-desk
                      write scoping (855's own comment), a concept a driver
                      never uses; home_terminal_id below is their real,
                      separate field. Hidden here for drivers. */}
                  {counters.length > 0 && s.role !== 'driver' && (
                    <select value={s.counter_id ?? ''} onChange={(e) => setPendingCounterChange({ portalUserId: s.portal_user_id, counterId: e.target.value, name: s.full_name })}
                      className={`mt-1.5 w-full px-2 py-1.5 border rounded-lg font-sans text-[11.5px] ${s.role === 'terminal_staff' && !s.counter_id ? 'border-[#fecaca] bg-[#fef2f2]' : 'border-[#e5e2d0]'}`}>
                      <option value="">{t('mv.noCounterOption')}</option>
                      {counters.map((c) => <option key={c.id} value={c.id}>{isUrdu && c.city_ur ? c.city_ur : c.city}{c.name ? ` · ${isUrdu && c.name_ur ? c.name_ur : c.name}` : ''}</option>)}
                    </select>
                  )}
                  {s.role === 'terminal_staff' && !s.counter_id && (
                    <p className="font-sans text-[10.5px] font-semibold text-[#b91c1c] mt-1">{t('mv.terminalStaffNeedsCounterHint')}</p>
                  )}
                  {s.role === 'driver' && counters.length > 0 && (
                    <div className="mt-1.5">
                      <p className="font-sans text-[9.5px] font-bold uppercase tracking-[0.05em] text-[#94a3b8] mb-1">{t('mv.homeTerminalLabel')}</p>
                      <select value={s.home_terminal_id ?? ''} onChange={(e) => setPendingHomeTerminalChange({ portalUserId: s.portal_user_id, terminalId: e.target.value, name: s.full_name })} className="w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11.5px]">
                        <option value="">{t('mv.noCounterOption')}</option>
                        {counters.map((c) => <option key={c.id} value={c.id}>{isUrdu && c.city_ur ? c.city_ur : c.city}{c.name ? ` · ${isUrdu && c.name_ur ? c.name_ur : c.name}` : ''}</option>)}
                      </select>
                      <p className="font-sans text-[9.5px] text-[#94a3b8] mt-0.5">{t('mv.homeTerminalHint')}</p>
                    </div>
                  )}
                </div>
              ))}
            </div>
          )}
          </FleetPanel>
          </>
          )}

          {tab === 'payroll' && (
          <>
          <div className="grid grid-cols-2 gap-2.5">
            <FleetStat label={t('mv.statMonthlyPayrollLabel')} value={`₨${fmt(staff.reduce((sum, s) => sum + (s.current_monthly_salary_pkr ?? 0), 0))}`} />
            <FleetStat label={t('mv.statCommissionPayableLabel')} value={`₨${fmt(staff.reduce((sum, s) => sum + s.commission_this_month_pkr, 0))}`} valueClassName="text-[#b45309]" />
          </div>

          {/* 2026-11-18: Payroll configuration that actually changes
              computed behavior — the mockup's own panel is tagged
              "Illustrative"; this one isn't. */}
          {payrollDraft && (
            <FleetPanel>
              <FleetPanelHead icon={<Wallet size={14} />} title={t('mv.payrollSettingsHeading')} description={t('mv.panelDesc.payrollSettings')} />
              <FleetPanelBody>
                <FleetFormGrid>
                  <FleetFormField label={t('mv.payFrequencyLabel')}>
                    <select value={payrollDraft.pay_frequency} onChange={(e) => setPayrollDraft((d) => d && { ...d, pay_frequency: e.target.value as PayrollSettings['pay_frequency'] })}
                      className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                      <option value="monthly">{t('mv.payFrequencyMonthly')}</option>
                      <option value="weekly">{t('mv.payFrequencyWeekly')}</option>
                      <option value="per_trip">{t('mv.payFrequencyPerTrip')}</option>
                    </select>
                  </FleetFormField>
                  <FleetFormField label={t('mv.commissionEligibilityLabel')}>
                    <select value={payrollDraft.commission_eligibility} onChange={(e) => setPayrollDraft((d) => d && { ...d, commission_eligibility: e.target.value as PayrollSettings['commission_eligibility'] })}
                      className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                      <option value="confirmed_paid">{t('mv.commissionEligibilityConfirmedPaid')}</option>
                      <option value="completed_journey">{t('mv.commissionEligibilityCompletedJourney')}</option>
                    </select>
                  </FleetFormField>
                  <FleetFormField label={t('mv.overtimeCalculationLabel')} full>
                    <select value={payrollDraft.overtime_calculation} onChange={(e) => setPayrollDraft((d) => d && { ...d, overtime_calculation: e.target.value as PayrollSettings['overtime_calculation'] })}
                      className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                      <option value="manual">{t('mv.overtimeManualOption')}</option>
                      <option value="hourly_rate">{t('mv.overtimeHourlyRateOption')}</option>
                      <option value="fixed_shift">{t('mv.overtimeFixedShiftOption')}</option>
                    </select>
                  </FleetFormField>
                  {payrollDraft.overtime_calculation === 'hourly_rate' && (
                    <FleetFormField label={t('mv.overtimeHourlyRateLabel')}>
                      <input type="number" value={payrollDraft.overtime_hourly_rate_pkr ?? ''} onChange={(e) => setPayrollDraft((d) => d && { ...d, overtime_hourly_rate_pkr: e.target.value ? Number(e.target.value) : null })}
                        className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
                    </FleetFormField>
                  )}
                  {payrollDraft.overtime_calculation === 'fixed_shift' && (
                    <FleetFormField label={t('mv.overtimeFixedShiftLabel')}>
                      <input type="number" value={payrollDraft.overtime_fixed_shift_pkr ?? ''} onChange={(e) => setPayrollDraft((d) => d && { ...d, overtime_fixed_shift_pkr: e.target.value ? Number(e.target.value) : null })}
                        className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
                    </FleetFormField>
                  )}
                  <FleetFormField label={t('mv.defaultCommissionLabel')} full>
                    <input type="number" value={payrollDraft.default_commission_per_seat_pkr ?? ''} onChange={(e) => setPayrollDraft((d) => d && { ...d, default_commission_per_seat_pkr: e.target.value ? Number(e.target.value) : null })}
                      className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
                  </FleetFormField>
                  <button onClick={savePayrollSettings} disabled={savingPayroll || JSON.stringify(payrollDraft) === JSON.stringify(payrollSettings)}
                    className="col-span-2 w-full bg-[#166534] text-white rounded-xl py-2.5 font-sans font-semibold text-[13.5px] cursor-pointer disabled:opacity-50">
                    {savingPayroll ? t('action.saving') : t('action.save')}
                  </button>
                </FleetFormGrid>
              </FleetPanelBody>
            </FleetPanel>
          )}

          <FleetPanel>
            <FleetPanelHead icon={<Users2 size={14} />} title={t('mv.fleetStaffHeading')} description={t('mv.panelDesc.staff')}
              action={<span className="px-2 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[10px] font-bold ltr-num">{staff.length}</span>} />
          {staff.length === 0 ? (
            <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noStaffYetHint')}</p>
          ) : (
            <div className="flex flex-col divide-y divide-[#f1f5f9]">
              {staff.map((s) => (
                <div key={s.id} className="px-3.5 py-3">
                  <span className="font-sans text-[13px] font-bold text-[#1e293b] flex items-center gap-2 min-w-0">
                    <span className="w-7 h-7 rounded-full bg-[#F0FDF4] text-[#166534] flex items-center justify-center shrink-0 font-sans text-[11px] font-extrabold uppercase">{s.full_name.trim().charAt(0) || '?'}</span>
                    <span className="truncate">{s.full_name}</span>
                    <span className="shrink-0 px-1.5 py-0.5 rounded-full bg-[#F1F5F9] text-[#64748b] font-sans text-[9.5px] font-bold">{t(`mv.role.${s.role}`)}</span>
                  </span>
                  {/* 2026-11-17: Staff screen rebuild — real gap found
                      reading the code: set_fleet_staff_salary (860)
                      could be called, but nothing ever showed what
                      salary was currently on file for anyone. */}
                  <p className="font-sans text-[11px] text-[#64748b] mt-2 pt-2 border-t border-[#f1f5f9]">
                    {t('mv.payPlanLabel')}: <span className="font-semibold text-[#1e293b]">{s.current_monthly_salary_pkr != null ? `₨${fmt(s.current_monthly_salary_pkr)} ${t(PAY_FREQUENCY_SUFFIX_KEY[payrollSettings?.pay_frequency ?? 'monthly'])}` : t('mv.noSalarySetHint')}</span>
                  </p>
                  {/* B14, Dec 29 fix order: "four number boxes and one
                      text box per person with no labels" -- these inputs
                      only had placeholder text (gone once typed, easy to
                      miss) with nothing explaining what each box is for.
                      Added the same small uppercase label already used
                      above for home terminal. */}
                  <p className="font-sans text-[9.5px] font-bold uppercase tracking-[0.05em] text-[#94a3b8] mt-2 pt-2 border-t border-[#f1f5f9] mb-1">{t('mv.setSalaryLabel')}</p>
                  <div className="flex gap-2">
                    <input type="number" value={salaryDraft[s.id] ?? ''} onChange={(e) => setSalaryDraft((d) => ({ ...d, [s.id]: e.target.value }))}
                      placeholder={t('mv.monthlySalaryPlaceholder')} className="flex-1 px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11.5px] ltr-num" />
                    <button onClick={() => saveSalary(s.id)} className="shrink-0 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11px] font-semibold text-[#166534] cursor-pointer">{t('mv.setSalaryBtn')}</button>
                  </div>
                  {/* 2026-11-18: real overtime ledger, computed from the
                      fleet's chosen payroll method. */}
                  <p className="font-sans text-[10.5px] text-[#64748b] mt-1.5">{t('mv.overtimeThisMonthLabel')}: <span className="font-semibold text-[#1e293b] ltr-num">₨{fmt(s.overtime_this_month_pkr)}</span></p>
                  {/* B14: overtime is deliberately a manually entered date
                      + amount/hours, not auto-linked to roster hours --
                      checked against the roster/duty-compliance model
                      (my_driver_job_calendar, 1163) and found no "hours
                      actually worked" figure exists anywhere to link to;
                      the roster only has scheduled departure/duration,
                      not a clock-in/out log. Labeling the manual entry
                      clearly instead of pretending a real link exists. */}
                  <p className="font-sans text-[9.5px] font-bold uppercase tracking-[0.05em] text-[#94a3b8] mb-1">{t('mv.recordOvertimeLabel')}</p>
                  <div className="flex flex-wrap gap-2">
                    <input type="date" value={overtimeDraft[s.id]?.date ?? ''} onChange={(e) => setOvertimeDraft((m) => ({ ...m, [s.id]: { date: e.target.value, hours: m[s.id]?.hours ?? '', amount: m[s.id]?.amount ?? '', note: m[s.id]?.note ?? '' } }))}
                      className="w-28 px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11px] ltr-num" />
                    {payrollSettings?.overtime_calculation === 'manual' ? (
                      <input type="number" value={overtimeDraft[s.id]?.amount ?? ''} onChange={(e) => setOvertimeDraft((m) => ({ ...m, [s.id]: { date: m[s.id]?.date ?? '', hours: '', amount: e.target.value, note: m[s.id]?.note ?? '' } }))}
                        placeholder={t('mv.overtimeAmountPlaceholder')} className="flex-1 px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11px] ltr-num" />
                    ) : payrollSettings?.overtime_calculation === 'hourly_rate' ? (
                      <input type="number" value={overtimeDraft[s.id]?.hours ?? ''} onChange={(e) => setOvertimeDraft((m) => ({ ...m, [s.id]: { date: m[s.id]?.date ?? '', hours: e.target.value, amount: '', note: m[s.id]?.note ?? '' } }))}
                        placeholder={t('mv.overtimeHoursPlaceholder')} className="flex-1 px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11px] ltr-num" />
                    ) : null}
                    <div className="flex-1 min-w-[120px]">
                      <label className="t-help block mb-0.5">{t('mv.overtimeReasonPlaceholder')}</label>
                      <input value={overtimeDraft[s.id]?.note ?? ''} onChange={(e) => setOvertimeDraft((m) => ({ ...m, [s.id]: { date: m[s.id]?.date ?? '', hours: m[s.id]?.hours ?? '', amount: m[s.id]?.amount ?? '', note: e.target.value } }))}
                        placeholder="" className="w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11px]" />
                    </div>
                    <button onClick={() => recordOvertime(s.id)} className="shrink-0 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11px] font-semibold text-[#166534] cursor-pointer">{t('mv.recordOvertimeBtn')}</button>
                  </div>
                  <p className="font-sans text-[9.5px] font-bold uppercase tracking-[0.05em] text-[#94a3b8] mt-1.5 mb-1">{t('mv.recordPaymentLabel')}</p>
                  <div className="flex gap-2">
                    <input type="number" value={paymentDraft[s.id] ?? ''} onChange={(e) => setPaymentDraft((d) => ({ ...d, [s.id]: e.target.value }))}
                      placeholder="" className="flex-1 px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11.5px] ltr-num" />
                    <button onClick={() => recordPayment(s.id)} className="shrink-0 px-2.5 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11px] font-semibold cursor-pointer">{t('mv.recordPaymentBtn')}</button>
                  </div>
                  {/* 883: real gap — commission was never tied to actual
                      bookings, only a flat salary. PKR per confirmed
                      seat, credited when this staff member records a
                      sale and reversed if it's later cancelled. */}
                  <p className="font-sans text-[9.5px] font-bold uppercase tracking-[0.05em] text-[#94a3b8] mt-1.5 pt-1.5 border-t border-[#f1f5f9] mb-1">{t('mv.setCommissionLabel')}</p>
                  {/* Round 7, item A7: the current rate only ever lived
                      inside this editable input's own value -- easy to
                      miss as "the current rate" rather than a stale
                      placeholder. A plain read-only line above it. */}
                  <p className="font-sans text-[10.5px] text-[#64748b] mb-1">{t('mv.currentCommissionRateLabel')}: <span className="font-semibold text-[#1e293b]">{s.commission_amount_pkr != null ? `₨${fmt(s.commission_amount_pkr)}` : t('mv.usingFleetDefaultHint')}</span></p>
                  <div className="flex gap-2">
                    <input type="number" value={commissionDraft[s.id] ?? (s.commission_amount_pkr != null ? String(s.commission_amount_pkr) : '')}
                      onChange={(e) => setCommissionDraft((d) => ({ ...d, [s.id]: e.target.value }))}
                      placeholder={t('mv.commissionPerSeatPlaceholder')} className="flex-1 px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11.5px] ltr-num" />
                    <button onClick={() => saveCommission(s.id)} className="shrink-0 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11px] font-semibold text-[#166534] cursor-pointer">{t('mv.setCommissionBtn')}</button>
                  </div>
                  {s.commission_amount_pkr != null && (
                    <p className="font-sans text-[10.5px] text-[#166534] mt-1">{t('mv.commissionThisMonthLabel')}: ₨{s.commission_this_month_pkr.toLocaleString()}</p>
                  )}

                  <button onClick={() => toggleHistory(s.id)} className="flex items-center gap-1 mt-2 pt-2 border-t border-[#f1f5f9] font-sans text-[11px] font-semibold text-[#166534] cursor-pointer">
                    <History size={11} /> {t(openHistoryId === s.id ? 'mv.hidePayrollHistoryBtn' : 'mv.showPayrollHistoryBtn')}
                  </button>
                  {openHistoryId === s.id && (
                    loadingHistoryId === s.id || !history[s.id] ? (
                      <div className="py-3"><LoadingDots /></div>
                    ) : (
                      <div className="mt-1.5 flex flex-col gap-2">
                        <p className="font-sans text-[11.5px] font-bold">
                          {t('mv.balanceOwedLabel')}: <span className={`ltr-num ${history[s.id].balance_owed_pkr > 0 ? 'text-[#b45309]' : 'text-[#166534]'}`}>{formatPkr(history[s.id].balance_owed_pkr)}</span>
                        </p>
                        <p className="font-sans text-[9px] text-[#94a3b8]">{t('mv.balanceOwedHint')}</p>
                        {history[s.id].recent_overtime.length > 0 && (
                          <div>
                            <p className="font-sans text-[9.5px] font-bold uppercase tracking-[0.05em] text-[#94a3b8] mb-1">{t('mv.recordOvertimeLabel')}</p>
                            {history[s.id].recent_overtime.map((o) => (
                              <div key={o.id} className="flex items-center justify-between gap-2 font-sans text-[11px] text-[#1e293b] py-0.5">
                                <span className="ltr-num truncate">{o.work_date} · ₨{fmt(o.amount_pkr)}{o.note ? ` · ${o.note}` : ''}</span>
                                <button onClick={() => undoOvertime(s.id, o.id)} className="shrink-0 font-sans text-[10px] font-semibold text-[#b91c1c] cursor-pointer">{t('action.undo')}</button>
                              </div>
                            ))}
                          </div>
                        )}
                        {history[s.id].recent_salary_payments.length > 0 && (
                          <div>
                            <p className="font-sans text-[9.5px] font-bold uppercase tracking-[0.05em] text-[#94a3b8] mb-1">{t('mv.recordPaymentLabel')}</p>
                            {history[s.id].recent_salary_payments.map((p) => (
                              <div key={p.id} className="flex items-center justify-between gap-2 font-sans text-[11px] text-[#1e293b] py-0.5">
                                <span className="ltr-num truncate">{p.paid_on} · ₨{fmt(p.amount_pkr)}</span>
                                <button onClick={() => undoPayment(s.id, p.id)} className="shrink-0 font-sans text-[10px] font-semibold text-[#b91c1c] cursor-pointer">{t('action.undo')}</button>
                              </div>
                            ))}
                          </div>
                        )}
                        {history[s.id].recent_commissions.length > 0 && (
                          <div>
                            <p className="font-sans text-[9.5px] font-bold uppercase tracking-[0.05em] text-[#94a3b8] mb-1">{t('mv.setCommissionLabel')}</p>
                            {history[s.id].recent_commissions.map((c) => (
                              <p key={c.id} className="font-sans text-[11px] text-[#1e293b] py-0.5">
                                {new Date(c.created_at).toLocaleDateString()} · {c.seats} {t('mv.todayLabel')} · ₨{fmt(c.amount_pkr)} {c.status === 'reversed' ? `(${t('mv.commissionReversedLabel')})` : ''}
                              </p>
                            ))}
                          </div>
                        )}
                        {history[s.id].recent_salary_changes.length > 0 && (
                          <div>
                            <p className="font-sans text-[9.5px] font-bold uppercase tracking-[0.05em] text-[#94a3b8] mb-1">{t('mv.payPlanLabel')}</p>
                            {history[s.id].recent_salary_changes.map((sc) => (
                              <p key={sc.id} className="font-sans text-[11px] text-[#1e293b] py-0.5 ltr-num">{sc.effective_from} · ₨{fmt(sc.monthly_salary_pkr)}</p>
                            ))}
                          </div>
                        )}
                      </div>
                    )
                  )}
                </div>
              ))}
            </div>
          )}
          </FleetPanel>
          </>
          )}

          {tab === 'drivers' && (
          <>
          {/* 2026-11-18: the mockup's duty-rule callout is accurate
              and kept as-is; "Open driver roster" now opens a real
              roster instead of a toast. */}
          <FleetPanel>
            <FleetPanelHead icon={<Repeat2 size={14} />} title={t('mv.dutyComplianceHeading')}
              action={<button onClick={toggleRoster} className="px-2.5 py-1 rounded-lg border border-[#e5e2d0] font-sans text-[11px] text-[#166534] font-semibold cursor-pointer">{showRoster ? t('action.showLess') : t('mv.openDriverRosterBtn')}</button>} />
            <FleetPanelBody>
              {/* P23, 2026-12-24: this explainer read like a developer's
                  own spec note for a feature that doesn't exist yet
                  (shift start/end, handover time, rest between trips)
                  rather than real user-facing copy -- removed per
                  Rizwan's call; the real duty-hours feature is deferred
                  to its own later review. */}
              {showRoster && (
                roster.length === 0 ? (
                  <p className="font-sans text-[12px] text-[#94a3b8] text-center py-4">{t('mv.rosterEmptyHint')}</p>
                ) : (
                  <div className="flex flex-col gap-2 mt-2.5">
                    {roster.map((r) => (
                      <div key={r.id} className="border border-[#e5e2d0] rounded-lg p-2.5">
                        <div className="flex items-center justify-between gap-2">
                          <p className="font-sans text-[12px] font-bold text-[#1e293b]">{r.driver_name}</p>
                          <span className="font-sans text-[10.5px] text-[#64748b]">
                            <bdi dir="ltr" className="ltr-num">{new Date(r.shift_start).toLocaleTimeString(isUrdu ? 'ur-PK' : 'en-PK', { hour: '2-digit', minute: '2-digit' })}</bdi>
                            {r.shift_end ? <>{' – '}<bdi dir="ltr" className="ltr-num">{new Date(r.shift_end).toLocaleTimeString(isUrdu ? 'ur-PK' : 'en-PK', { hour: '2-digit', minute: '2-digit' })}</bdi></> : <> – {t('mv.availOnTripLabel')}</>}
                          </span>
                        </div>
                        <p className="font-sans text-[10.5px] text-[#64748b] mt-0.5">{r.vehicle_number || r.vehicle_type}{r.route_label ? ` · ${r.route_label}` : ''}</p>
                        <div className="flex items-center justify-between gap-2 mt-1">
                          <div className="flex items-center gap-2">
                            {r.rest_break_count > 0 && <span className="font-sans text-[10px] text-[#166534]">{t('mv.restBreaksCountLabel').replace('{n}', String(r.rest_break_count))}</span>}
                            {r.handover_from_shift_id && <span className="font-sans text-[10px] text-[#b45309]">{t('mv.handedOverFromLabel')}</span>}
                          </div>
                          {/* Round 7, item A1: "can't be edited or
                              deleted" -- a wrongly-entered shift had no
                              way to be removed at all (only end/
                              handover existed). */}
                          <div className="flex items-center gap-2 shrink-0">
                            <button onClick={() => openEditShift(r)} className="px-2 py-0.5 rounded-lg border border-[#e5e2d0] font-sans text-[10px] font-semibold text-[#166534] cursor-pointer">{t('action.edit')}</button>
                            <button onClick={() => setPendingDeleteShift({ shiftId: r.id, name: r.driver_name })} className="px-2 py-0.5 rounded-lg border border-[#e5e2d0] font-sans text-[10px] font-semibold text-[#b91c1c] cursor-pointer">{t('action.delete')}</button>
                          </div>
                        </div>
                      </div>
                    ))}
                  </div>
                )
              )}
            </FleetPanelBody>
          </FleetPanel>

          <FleetPanel>
            <FleetPanelHead icon={<UserPlus size={14} />} title={t('mv.driverRecordsHeading')} description={t('mv.panelDesc.driverRecords')}
              action={<span className="px-2 py-0.5 rounded-full bg-[#F0FDF4] text-[#166534] font-sans text-[10px] font-bold ltr-num">{driverStaff.length}</span>} />
          {driverStaff.length === 0 ? (
            <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noDriversYetHint')}</p>
          ) : (
            <div className="flex flex-col divide-y divide-[#f1f5f9]">
              {driverStaff.map((s) => (
                <div key={s.id} className="px-3.5 py-3">
                  <span className="font-sans text-[13px] font-bold text-[#1e293b] flex items-center gap-2 min-w-0 mb-1.5">
                    <span className="w-7 h-7 rounded-full bg-[#F0FDF4] text-[#166534] flex items-center justify-center shrink-0 font-sans text-[11px] font-extrabold uppercase">{s.full_name.trim().charAt(0) || '?'}</span>
                    <span className="truncate">{s.full_name}</span>
                  </span>
                  {/* 2026-11-18: real duty-interval tracking — the
                      mockup's own "Open driver roster" button just
                      toasts "Duty roster opened", no real roster
                      exists even there. Admin-recorded here, not
                      driver self-service. */}
                  {s.on_duty_since ? (
                    <div className="flex items-center justify-between gap-2 bg-[#F0FDF4] rounded-lg px-2.5 py-1.5">
                      <span className="flex items-center gap-1 font-sans text-[11px] font-semibold text-[#166534]">
                        <Clock size={11} /> {t('mv.onDutySinceLabel')}: {new Date(s.on_duty_since).toLocaleTimeString(isUrdu ? 'ur-PK' : 'en-PK', { hour: '2-digit', minute: '2-digit' })}
                      </span>
                      <div className="flex gap-1.5 shrink-0">
                        <button onClick={() => s.on_duty_shift_id && setPendingEndShift({ shiftId: s.on_duty_shift_id, name: s.full_name })} className="px-2 py-1 rounded-lg border border-[#e5e2d0] font-sans text-[10.5px] font-semibold text-[#b91c1c] cursor-pointer">{t('mv.endShiftBtn')}</button>
                        <select value={handoverDraft[s.id] ?? ''} onChange={(e) => {
                            setHandoverDraft((m) => ({ ...m, [s.id]: e.target.value }))
                            if (e.target.value && s.on_duty_shift_id) {
                              const toName = driverStaff.find((d) => d.id === e.target.value)?.full_name ?? ''
                              setPendingHandover({ fleetStaffId: s.id, shiftId: s.on_duty_shift_id, toFleetStaffId: e.target.value, fromName: s.full_name, toName })
                            }
                          }}
                          className="px-1.5 py-1 border border-[#e5e2d0] rounded-lg font-sans text-[10.5px]">
                          <option value="">{t('mv.handoverToLabel')}</option>
                          {driverStaff.filter((d) => d.id !== s.id && !d.on_duty_since).map((d) => <option key={d.id} value={d.id}>{d.full_name}</option>)}
                        </select>
                      </div>
                    </div>
                  ) : (
                    // Round 7, item A1: neither field had a visible
                    // label (only the vehicle select's own placeholder
                    // option, which disappears once something is
                    // picked) -- added small caption labels above each
                    // field, same pattern as FleetFormField elsewhere.
                    // Also never exposed a route or end-time, even
                    // though record_duty_shift always accepted both.
                    <div className="flex flex-col gap-1.5">
                      <div className="grid grid-cols-2 gap-1.5">
                        <div>
                          <p className="font-sans text-[9.5px] font-bold uppercase tracking-[0.04em] text-[#94a3b8] mb-0.5">{t('mv.dutyShiftVehicleFieldLabel')}</p>
                          <select value={shiftDraft[s.id]?.vehicle_id ?? ''} onChange={(e) => {
                              const vehicleId = e.target.value
                              setShiftDraft((m) => ({ ...m, [s.id]: { vehicle_id: vehicleId, route_id: '', start: m[s.id]?.start ?? '', end: m[s.id]?.end ?? '' } }))
                              loadVehicleRoutes(vehicleId)
                            }}
                            className="w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11px]">
                            <option value="">{t('mv.dutyShiftVehicleLabel')}</option>
                            {vehicles.map((v) => <option key={v.id} value={v.id}>{v.vehicle_number || v.vehicle_type}</option>)}
                          </select>
                        </div>
                        <div>
                          <p className="font-sans text-[9.5px] font-bold uppercase tracking-[0.04em] text-[#94a3b8] mb-0.5">{t('mv.dutyShiftRouteFieldLabel')}</p>
                          <select value={shiftDraft[s.id]?.route_id ?? ''} disabled={!shiftDraft[s.id]?.vehicle_id}
                            onChange={(e) => setShiftDraft((m) => ({ ...m, [s.id]: { vehicle_id: m[s.id]?.vehicle_id ?? '', route_id: e.target.value, start: m[s.id]?.start ?? '', end: m[s.id]?.end ?? '' } }))}
                            className="w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11px] disabled:opacity-50">
                            <option value="">{t('mv.noRouteOption')}</option>
                            {(vehicleRoutes[shiftDraft[s.id]?.vehicle_id ?? ''] ?? []).map((r) => <option key={r.id} value={r.id}>{routeArrowText(isUrdu && r.origin_ur ? r.origin_ur : r.origin, isUrdu && r.destination_ur ? r.destination_ur : r.destination)}</option>)}
                          </select>
                        </div>
                      </div>
                      <div className="grid grid-cols-2 gap-1.5">
                        <div>
                          <p className="font-sans text-[9.5px] font-bold uppercase tracking-[0.04em] text-[#94a3b8] mb-0.5">{t('mv.dutyShiftStartFieldLabel')}</p>
                          <input type="datetime-local" value={shiftDraft[s.id]?.start ?? ''} onChange={(e) => setShiftDraft((m) => ({ ...m, [s.id]: { vehicle_id: m[s.id]?.vehicle_id ?? '', route_id: m[s.id]?.route_id ?? '', start: e.target.value, end: m[s.id]?.end ?? '' } } ))}
                            className="w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11px] ltr-num" />
                        </div>
                        <div>
                          <p className="font-sans text-[9.5px] font-bold uppercase tracking-[0.04em] text-[#94a3b8] mb-0.5">{t('mv.dutyShiftEndFieldLabel')}</p>
                          <input type="datetime-local" value={shiftDraft[s.id]?.end ?? ''} onChange={(e) => setShiftDraft((m) => ({ ...m, [s.id]: { vehicle_id: m[s.id]?.vehicle_id ?? '', route_id: m[s.id]?.route_id ?? '', start: m[s.id]?.start ?? '', end: e.target.value } } ))}
                            className="w-full px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11px] ltr-num" />
                        </div>
                      </div>
                      <button onClick={() => recordShift(s.id)} className="self-end px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11px] font-semibold text-[#166534] cursor-pointer">{t('mv.recordDutyShiftBtn')}</button>
                    </div>
                  )}
                  {/* 888: a real driver registration — licence, CNIC, DOB,
                      blood group, medical report, photo — the same
                      information /my-vehicle/register already collects
                      for a self-registering driver, now available right
                      here for a driver added as staff. */}
                  <p className="font-sans text-[10.5px] font-bold uppercase tracking-[0.05em] text-[#64748b] mt-2 pt-2 border-t border-[#f1f5f9]">{t('mv.driverDetailsHeading')}</p>
                  <div className="grid grid-cols-2 gap-1.5 mt-1">
                    <input value={driverField(s, 'license_number')} onChange={(e) => setDriverField(s.id, 'license_number', e.target.value)}
                      placeholder={t('mv.licenseNumberPlaceholder')} className="px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11.5px] ltr-num" />
                    <input type="date" value={driverField(s, 'license_expiry')} onChange={(e) => setDriverField(s.id, 'license_expiry', e.target.value)}
                      className="px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11.5px] ltr-num" />
                    <input value={driverField(s, 'cnic_number')} onChange={(e) => setDriverField(s.id, 'cnic_number', e.target.value)}
                      placeholder={t('vr.cnicPlaceholder')} className="px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11.5px] ltr-num" />
                    <input type="date" value={driverField(s, 'date_of_birth')} onChange={(e) => setDriverField(s.id, 'date_of_birth', e.target.value)}
                      className="px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11.5px] ltr-num" />
                    <select value={driverField(s, 'blood_group')} onChange={(e) => setDriverField(s.id, 'blood_group', e.target.value)} className="px-2 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11.5px] col-span-2">
                      <option value="">{t('mv.bloodGroupLabel')}</option>
                      {BLOOD_GROUPS.map((bg) => <option key={bg} value={bg}>{bg}</option>)}
                    </select>
                  </div>
                  <button onClick={() => saveDriverDetails(s)} className="mt-1.5 px-2.5 py-1.5 rounded-lg border border-[#e5e2d0] font-sans text-[11px] font-semibold text-[#166534] cursor-pointer">{t('action.save')}</button>
                  <div className="grid grid-cols-2 gap-1.5 mt-1.5">
                    <DonationReceiptUpload bucket="vehicle_registration_documents" label={t('vr.driverPhotoLabel')} required={false} onUpload={(path) => uploadDriverFile(s.id, 'photo_url', path)} />
                    <DonationReceiptUpload bucket="vehicle_registration_documents" label={t('mv.medicalReportLabel')} required={false} onUpload={(path) => uploadDriverFile(s.id, 'medical_report_url', path)} />
                  </div>
                </div>
              ))}
            </div>
          )}
          </FleetPanel>
          </>
          )}

          {tab === 'permissions' && (
          <>
          {/* 885: delegate a specific capability to a trusted role —
              no row at all means today's exact owner-only behavior, so
              checking a box here can only widen access, never narrow it. */}
          <FleetPanel>
            <FleetPanelHead icon={<ShieldCheck size={14} />} title={t('mv.permissionsHeading')} description={t('mv.permissionsHint')} />
            <div className="overflow-x-auto">
              <table className="w-full text-start border-collapse">
                <thead>
                  <tr className="bg-[#F9F9F6] border-b border-[#f1f5f9]">
                    <th className="font-sans text-[9.5px] font-bold uppercase tracking-[0.05em] text-[#94a3b8] px-3.5 py-2 text-start">{t('mv.staffColumnLabel')}</th>
                    {PERMISSION_MODULES.map((m) => (
                      <th key={m} className="font-sans text-[9.5px] font-bold uppercase tracking-[0.05em] text-[#94a3b8] py-2 text-center px-2">{t(`mv.permModule.${m}`)}</th>
                    ))}
                  </tr>
                </thead>
                <tbody>
                  {PERMISSION_ROLES.map((role) => (
                    <tr key={role} className="border-t border-[#f1f5f9]">
                      <td className="font-sans text-[11.5px] font-semibold text-[#1e293b] px-3.5 py-2">{t(`mv.role.${role}`)}</td>
                      {PERMISSION_MODULES.map((module) => {
                        const perm = permissions.find((p) => p.role === role && p.module === module)
                        // 2026-12-23: second fix-list item 8 — cash settlement
                        // is the accountant's main job, not an extra the owner
                        // has to remember to grant; fleet_staff_role_has_permission
                        // now always allows it server-side regardless of this
                        // stored flag, so the checkbox here just reflects that
                        // reality instead of implying a toggle that has no effect.
                        const isAccountantCashAlwaysOn = role === 'accountant' && module === 'cash'
                        // S3 fix, 2026-12-24: "Bookings" is only ever checked
                        // server-side for the literal role 'accountant'
                        // (fleet_staff_accountant_blocked) — toggling it for
                        // terminal_staff has zero effect anywhere, confirmed
                        // live. The box used to still render interactive,
                        // implying a control that did nothing — disabled and
                        // unchecked here instead, with a reason on hover.
                        const isBookingsInertForTerminalStaff = role === 'terminal_staff' && module === 'bookings'
                        return (
                          <td key={module} className="text-center py-2">
                            <input type="checkbox" checked={isBookingsInertForTerminalStaff ? false : (isAccountantCashAlwaysOn ? true : (perm?.can_edit ?? false))}
                              disabled={isAccountantCashAlwaysOn || isBookingsInertForTerminalStaff}
                              title={isBookingsInertForTerminalStaff ? t('mv.bookingsPermNotApplicableHint') : undefined}
                              onChange={(e) => togglePermission(role, module, e.target.checked)} className="cursor-pointer accent-[#166534] disabled:opacity-60" />
                          </td>
                        )
                      })}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            {/* 2026-11-20: Accountant is now blocked from booking writes
                (create/cancel/reschedule/board/no-show/alight/close-stop)
                by default, server-side — the "Bookings" column is what
                re-enables it for that role on this fleet. The other 3
                roles were never restricted, so toggling it for them is
                a no-op — stated plainly rather than hidden. */}
            <p className="font-sans text-[10.5px] text-[#64748b] px-3.5">{t('mv.accountantCashAlwaysOnHint')}</p>
            <p className="font-sans text-[10.5px] text-[#64748b] px-3.5">{t('mv.bookingsPermHint')}</p>
            {/* 2026-11-21: real gap found live — every non-driver staff
                role could edit a route's schedule or close/relaunch it
                entirely, a dispatch-level decision. "Schedule" is the
                opposite direction from Bookings: OFF by default for
                every role (owner-only) until explicitly turned on here. */}
            <p className="font-sans text-[10.5px] text-[#64748b] px-3.5 pb-3">{t('mv.schedulePermHint')}</p>
          </FleetPanel>

          {/* 885: a real audit trail for sensitive fleet actions —
              staff/payroll/cash changes, bookings cancelled. */}
          <FleetPanel>
            <FleetPanelHead icon={<History size={14} />} title={t('mv.auditLogHeading')} description={t('mv.panelDesc.auditLog')}
              action={<button onClick={() => setShowAudit((v) => !v)} className="px-2.5 py-1 rounded-lg border border-[#e5e2d0] font-sans text-[11px] text-[#166534] font-semibold cursor-pointer">{showAudit ? t('action.showLess') : t('action.showMore')}</button>} />
            {showAudit && (
              auditLog.length === 0 ? (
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
              )
            )}
          </FleetPanel>
          </>
          )}
        </>
      )}

      {/* B14, Dec 29 fix order: role/counter/home-terminal confirms used
          the generic ConfirmDialog ("Change this person's role?") with no
          fact box -- an owner had no way to actually see from the confirm
          step which value they were about to set. Upgraded to
          ActionConfirmSheet (H3/D1.8's own fact-box component) naming the
          staff member and both the old and new value. */}
      <ActionConfirmSheet
        open={!!pendingRoleChange}
        title={t('mv.confirmRoleChangeHint')}
        fields={pendingRoleChange ? [
          { label: t('mv.confirmFieldStaffMember'), value: pendingRoleChange.name },
          { label: t('mv.confirmFieldCurrentRole'), value: t(`mv.role.${staff.find((s) => s.id === pendingRoleChange.fleetStaffId)?.role ?? ''}`) },
          { label: t('mv.confirmFieldNewRole'), value: t(`mv.role.${pendingRoleChange.role}`) },
        ] : []}
        resultText={t('mv.confirmRoleChangeResult')}
        confirmLabel={t('action.confirm')}
        onConfirm={confirmRoleChange}
        onCancel={() => setPendingRoleChange(null)}
      />
      <ActionConfirmSheet
        open={!!pendingCounterChange}
        title={t('mv.confirmCounterChangeHint')}
        fields={pendingCounterChange ? [
          { label: t('mv.confirmFieldStaffMember'), value: pendingCounterChange.name },
          { label: t('mv.confirmFieldNewCounter'), value: pendingCounterChange.counterId ? (() => { const cc = counters.find((c) => c.id === pendingCounterChange.counterId); return cc ? (isUrdu && cc.city_ur ? cc.city_ur : cc.city) : '—' })() : t('mv.noCounterOption') },
        ] : []}
        resultText={t('mv.confirmCounterChangeResult')}
        confirmLabel={t('action.confirm')}
        onConfirm={confirmCounterChange}
        onCancel={() => setPendingCounterChange(null)}
      />
      <ConfirmDialog open={!!pendingRemoveStaff} title={pendingRemoveStaff?.name ?? t('action.confirm')}
        message={`${t('mv.confirmRemoveStaffHint')} ${t('mv.confirmRemoveStaffDetail')}`}
        confirmLabel={t('action.remove')} onConfirm={confirmRemoveStaff} onCancel={() => setPendingRemoveStaff(null)} />
      <ActionConfirmSheet
        open={!!pendingHomeTerminalChange}
        title={t('mv.confirmHomeTerminalChangeHint')}
        fields={pendingHomeTerminalChange ? [
          { label: t('mv.confirmFieldStaffMember'), value: pendingHomeTerminalChange.name },
          { label: t('mv.confirmFieldNewHomeTerminal'), value: pendingHomeTerminalChange.terminalId ? (() => { const cc = counters.find((c) => c.id === pendingHomeTerminalChange.terminalId); return cc ? (isUrdu && cc.city_ur ? cc.city_ur : cc.city) : '—' })() : t('mv.noCounterOption') },
        ] : []}
        resultText={t('mv.confirmHomeTerminalChangeResult')}
        confirmLabel={t('action.confirm')}
        onConfirm={confirmHomeTerminalChange}
        onCancel={() => setPendingHomeTerminalChange(null)}
      />
      <ConfirmDialog open={!!pendingHandover} title={pendingHandover?.fromName ?? t('action.confirm')}
        message={pendingHandover ? t('mv.confirmHandoverHint').replace('{to}', pendingHandover.toName) : ''}
        confirmLabel={t('action.confirm')} onConfirm={confirmHandoverAction} onCancel={cancelHandoverAction} />
      <ConfirmDialog open={!!pendingEndShift} title={pendingEndShift?.name ?? t('action.confirm')} message={t('mv.confirmEndShiftHint')}
        confirmLabel={t('mv.endShiftBtn')} onConfirm={confirmEndShiftAction} onCancel={() => setPendingEndShift(null)} />
      <ConfirmDialog open={!!pendingDeleteShift} title={pendingDeleteShift?.name ?? t('action.confirm')} message={t('mv.confirmDeleteShiftHint')}
        confirmLabel={t('action.delete')} onConfirm={confirmDeleteShiftAction} onCancel={() => setPendingDeleteShift(null)} />
      <ConfirmDialog open={!!pendingCancelInvite} title={pendingCancelInvite?.phone ?? t('action.confirm')} message={t('mv.confirmCancelInviteHint')}
        confirmLabel={t('action.confirm')} onConfirm={confirmCancelInvite} onCancel={() => setPendingCancelInvite(null)} />

      {editingShift && (
        <MobilityBottomSheet title={`${t('action.edit')} · ${editingShift.driver_name}`} onClose={() => setEditingShift(null)}>
          <FleetFormGrid>
            <FleetFormField label={t('mv.dutyShiftVehicleFieldLabel')} full>
              <select value={editShiftDraft.vehicleId}
                onChange={(e) => { setEditShiftDraft((d) => ({ ...d, vehicleId: e.target.value, routeId: '' })); loadVehicleRoutes(e.target.value) }}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                {vehicles.map((v) => <option key={v.id} value={v.id}>{v.vehicle_number || v.vehicle_type}</option>)}
              </select>
            </FleetFormField>
            <FleetFormField label={t('mv.dutyShiftRouteFieldLabel')} optional full>
              <select value={editShiftDraft.routeId} onChange={(e) => setEditShiftDraft((d) => ({ ...d, routeId: e.target.value }))}
                disabled={!editShiftDraft.vehicleId} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                <option value="">{t('mv.noRouteOption')}</option>
                {(vehicleRoutes[editShiftDraft.vehicleId] ?? []).map((r) => <option key={r.id} value={r.id}>{routeArrowText(isUrdu && r.origin_ur ? r.origin_ur : r.origin, isUrdu && r.destination_ur ? r.destination_ur : r.destination)}</option>)}
              </select>
            </FleetFormField>
            <FleetFormField label={t('mv.dutyShiftStartFieldLabel')}>
              <input type="datetime-local" value={editShiftDraft.start} onChange={(e) => setEditShiftDraft((d) => ({ ...d, start: e.target.value }))}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </FleetFormField>
            <FleetFormField label={t('mv.dutyShiftEndFieldLabel')} optional>
              <input type="datetime-local" value={editShiftDraft.end} onChange={(e) => setEditShiftDraft((d) => ({ ...d, end: e.target.value }))}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </FleetFormField>
            <button onClick={saveEditShift} disabled={savingEditShift} className="col-span-2 w-full px-4 py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[13.5px] font-bold cursor-pointer disabled:opacity-50">
              {savingEditShift ? t('action.saving') : t('action.save')}
            </button>
          </FleetFormGrid>
        </MobilityBottomSheet>
      )}
    </div>
  )
}
