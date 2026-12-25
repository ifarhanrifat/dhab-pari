'use client'

// Dec 24 review, Plan 4, 4.9: "A trip edit screen with 'logged by'."
// Shared between the admin trip-history detail view and the fleet
// owner's own Trips page (my-vehicle/trips) — both show the same
// route_run, so one form covers "owner and admin" rather than two.
// correct_route_run (1187) does the real work; this is just the form
// plus the always-visible correction history underneath, since "shows
// the old and new values and who changed them" is meant to be seen on
// the trip itself, not dug up from a separate audit log.

import { useEffect, useState } from 'react'
import { Pencil, X } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { useLocale } from '@/lib/i18n/LocaleProvider'

interface Options {
  vehicles: { id: string; owner_name: string; vehicle_number: string | null; vehicle_type: string }[]
  drivers: { portal_user_id: string; full_name: string; role: string }[]
}
interface Correction { field: string; old_value: string | null; new_value: string | null; reason: string | null; corrected_by_name: string; created_at: string }

function toLocalInputValue(iso: string | null): string {
  if (!iso) return ''
  const d = new Date(iso)
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`
}

export function TripCorrectionPanel({ routeRunId, startedAt, endedAt, onCorrected }: {
  routeRunId: string; startedAt: string; endedAt: string | null; onCorrected?: () => void
}) {
  const { t } = useLocale()
  const supabase = createClient()
  const [open, setOpen] = useState(false)
  const [options, setOptions] = useState<Options | null>(null)
  const [corrections, setCorrections] = useState<Correction[]>([])
  const [loadingOptions, setLoadingOptions] = useState(false)
  const [saving, setSaving] = useState(false)
  const [startedInput, setStartedInput] = useState('')
  const [endedInput, setEndedInput] = useState('')
  const [vehicleId, setVehicleId] = useState('')
  const [driverId, setDriverId] = useState('')
  const [reason, setReason] = useState('')

  const loadHistory = async () => {
    const { data } = await supabase.rpc('route_run_corrections_for', { p_route_run_id: routeRunId })
    setCorrections((data ?? []) as Correction[])
  }
  useEffect(() => { loadHistory() }, [routeRunId]) // eslint-disable-line react-hooks/exhaustive-deps

  const openForm = async () => {
    setStartedInput(toLocalInputValue(startedAt))
    setEndedInput(toLocalInputValue(endedAt))
    setVehicleId(''); setDriverId(''); setReason('')
    setOpen(true)
    setLoadingOptions(true)
    const { data, error } = await supabase.rpc('route_run_correction_options', { p_route_run_id: routeRunId })
    setLoadingOptions(false)
    if (error) { toast.error(friendlyError(error)); setOpen(false); return }
    setOptions(data as Options)
  }

  const save = async () => {
    setSaving(true)
    const { error } = await supabase.rpc('correct_route_run', {
      p_route_run_id: routeRunId,
      p_started_at: startedInput ? new Date(startedInput).toISOString() : null,
      p_ended_at: endedInput ? new Date(endedInput).toISOString() : null,
      p_vehicle_id: vehicleId || null,
      p_driver_portal_user_id: driverId || null,
      p_reason: reason.trim() || null,
    })
    setSaving(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('th.tripCorrectedToast'))
    setOpen(false)
    loadHistory()
    onCorrected?.()
  }

  return (
    <div className="flex flex-col gap-2">
      {!open ? (
        <button onClick={openForm} className="flex items-center gap-1.5 font-sans text-[11.5px] font-bold text-[#1d4ed8] cursor-pointer self-start">
          <Pencil size={12} /> {t('th.editTripBtn')}
        </button>
      ) : (
        <div className="bg-white border border-gray-200 rounded-lg p-3 flex flex-col gap-2.5">
          <div className="flex items-center justify-between">
            <p className="font-sans text-[12.5px] font-bold text-gray-900">{t('th.editTripBtn')}</p>
            <button onClick={() => setOpen(false)} className="text-gray-500 cursor-pointer"><X size={15} /></button>
          </div>
          {loadingOptions || !options ? (
            <p className="font-sans text-[12px] text-gray-500">{t('action.loading')}</p>
          ) : (
            <>
              <div className="grid grid-cols-2 gap-2">
                <div>
                  <label className="block font-sans text-[10.5px] font-bold text-gray-500 mb-1">{t('th.startedAtLabel')}</label>
                  <input type="datetime-local" value={startedInput} onChange={(e) => setStartedInput(e.target.value)} className="w-full px-2 py-1.5 border border-gray-200 rounded-lg font-sans text-[12px] ltr-num" />
                </div>
                <div>
                  <label className="block font-sans text-[10.5px] font-bold text-gray-500 mb-1">{t('th.endedAtLabel')}</label>
                  <input type="datetime-local" value={endedInput} onChange={(e) => setEndedInput(e.target.value)} className="w-full px-2 py-1.5 border border-gray-200 rounded-lg font-sans text-[12px] ltr-num" />
                </div>
              </div>
              <div>
                <label className="block font-sans text-[10.5px] font-bold text-gray-500 mb-1">{t('th.correctVehicleLabel')}</label>
                <select value={vehicleId} onChange={(e) => setVehicleId(e.target.value)} className="w-full px-2 py-1.5 border border-gray-200 rounded-lg font-sans text-[12px]">
                  <option value="">{t('th.noChangeOption')}</option>
                  {options.vehicles.map((v) => <option key={v.id} value={v.id}>{v.owner_name} · {v.vehicle_number ?? v.vehicle_type}</option>)}
                </select>
              </div>
              <div>
                <label className="block font-sans text-[10.5px] font-bold text-gray-500 mb-1">{t('th.correctDriverLabel')}</label>
                <select value={driverId} onChange={(e) => setDriverId(e.target.value)} className="w-full px-2 py-1.5 border border-gray-200 rounded-lg font-sans text-[12px]">
                  <option value="">{t('th.noChangeOption')}</option>
                  {options.drivers.map((d) => <option key={d.portal_user_id} value={d.portal_user_id}>{d.full_name}</option>)}
                </select>
              </div>
              <div>
                <label className="block font-sans text-[10.5px] font-bold text-gray-500 mb-1">{t('th.correctionReasonLabel')}</label>
                <input value={reason} onChange={(e) => setReason(e.target.value)} placeholder={t('th.correctionReasonPlaceholder')} className="w-full px-2 py-1.5 border border-gray-200 rounded-lg font-sans text-[12px]" />
              </div>
              <button onClick={save} disabled={saving} className="w-full px-3 py-2 rounded-lg bg-[#1d4ed8] text-white font-sans text-[12.5px] font-bold cursor-pointer disabled:opacity-50">
                {saving ? t('action.saving') : t('th.saveCorrectionBtn')}
              </button>
            </>
          )}
        </div>
      )}

      {corrections.length > 0 && (
        <div className="flex flex-col gap-1">
          <p className="font-sans text-[10px] font-bold uppercase tracking-[0.06em] text-gray-500">{t('th.correctionHistoryHeading')}</p>
          {corrections.map((c, i) => (
            <div key={i} className="text-[11px] font-sans text-gray-600 bg-gray-50 rounded-lg px-2.5 py-1.5">
              <span className="font-bold text-gray-800">{t(`th.correctionField_${c.field}`)}</span>: <span className="line-through text-gray-400">{c.old_value}</span> → <span className="font-semibold text-gray-800">{c.new_value}</span>
              <span className="block text-gray-400">{t('th.correctedByPrefix')} {c.corrected_by_name}{c.reason ? ` · ${c.reason}` : ''}</span>
            </div>
          ))}
        </div>
      )}
    </div>
  )
}
