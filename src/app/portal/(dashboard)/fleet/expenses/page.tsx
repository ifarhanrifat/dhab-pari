'use client'

// 860: Expenses tab — the existing log-an-expense form (854's record_
// vehicle_expense), moved off the single long fleet page, plus a history
// list (new UI; the data already existed in vehicle_expenses, just
// wasn't shown anywhere before).

import { useEffect, useState } from 'react'
import { Fuel, FileImage, Plus, History } from 'lucide-react'
import { FleetPanel, FleetPanelHead, FleetPanelBody, FleetFormGrid, FleetFormField, FleetNoAccess } from '@/components/portal/FleetPanel'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { formatUrduDateShort } from '@/lib/urduFormat'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { DonationReceiptUpload } from '@/components/public/DonationReceiptUpload'
import { routeArrowText } from '@/components/transport/RouteLabel'

interface FleetVehicle { id: string; owner_name: string; vehicle_type: string; vehicle_number: string | null }
interface Expense { id: string; vehicle_id: string; category: string; amount_pkr: number; note: string | null; expense_date: string; receipt_url: string | null }
interface RecentRun { id: string; started_at: string; vehicle_routes: { origin: string; destination: string } | null }

function fmt(n: number) {
  return Number(n ?? 0).toLocaleString(undefined, { maximumFractionDigits: 0 })
}
function fmtDate(iso: string) {
  return formatUrduDateShort(new Date(iso))
}

export default function FleetExpensesPage() {
  const { t } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [fleetId, setFleetId] = useState<string | null>(null)
  // 1160: terminal_staff could see every vehicle's full expense history
  // and log an expense against any of them -- blocked server-side now
  // (record_vehicle_expense + the read RLS policy); this just keeps the
  // UI from attempting the call and surfacing a raw RPC-error toast.
  const [isTerminalStaff, setIsTerminalStaff] = useState(false)
  const [vehicles, setVehicles] = useState<FleetVehicle[]>([])
  const [expenses, setExpenses] = useState<Expense[]>([])
  const [receiptUrls, setReceiptUrls] = useState<Record<string, string>>({})
  const [vehicleId, setVehicleId] = useState('')
  const [category, setCategory] = useState('fuel')
  const [amount, setAmount] = useState('')
  const [note, setNote] = useState('')
  const [stationName, setStationName] = useState('')
  const [routeRunId, setRouteRunId] = useState('')
  const [recentRuns, setRecentRuns] = useState<RecentRun[]>([])
  const [logging, setLogging] = useState(false)
  const [receiptPath, setReceiptPath] = useState('')

  const load = async () => {
    const { data: mine } = await supabase.rpc('my_managed_fleet')
    const f = mine as { fleet_id: string; role: string | null } | null
    setFleetId(f?.fleet_id ?? null)
    setIsTerminalStaff(f?.role === 'terminal_staff')
    if (f && f.role !== 'terminal_staff') {
      const { data: v } = await supabase.rpc('my_fleet_vehicles')
      const vs = (v ?? []) as FleetVehicle[]
      setVehicles(vs)
      if (vs.length > 0) setVehicleId((prev) => prev || vs[0].id)
      const { data: exp } = await supabase.from('vehicle_expenses')
        .select('id, vehicle_id, category, amount_pkr, note, expense_date, receipt_url')
        .in('vehicle_id', vs.map((x) => x.id)).order('expense_date', { ascending: false }).limit(50)
      const list = (exp ?? []) as Expense[]
      setExpenses(list)
      const withReceipts = list.filter((e) => e.receipt_url)
      if (withReceipts.length > 0) {
        const urls: Record<string, string> = {}
        await Promise.all(withReceipts.map(async (e) => {
          const { data: signed } = await supabase.storage.from('vehicle_expense_receipts').createSignedUrl(e.receipt_url!, 300)
          if (signed) urls[e.id] = signed.signedUrl
        }))
        setReceiptUrls(urls)
      }
    }
    setLoading(false)
  }

  useEffect(() => {
    if (!user) return
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user])

  useEffect(() => {
    if (!vehicleId) { setRecentRuns([]); return }
    supabase.from('route_runs').select('id, started_at, vehicle_routes!inner(origin, destination, vehicle_id)').eq('vehicle_routes.vehicle_id', vehicleId)
      .order('started_at', { ascending: false }).limit(10).then(({ data }) => setRecentRuns((data ?? []) as unknown as RecentRun[]))
  }, [vehicleId]) // eslint-disable-line react-hooks/exhaustive-deps

  const logExpense = async () => {
    if (!vehicleId || !amount) { toast.error(t('mv.enterExpenseAmountError')); return }
    setLogging(true)
    const { error } = await supabase.rpc('record_vehicle_expense', {
      p_vehicle_id: vehicleId, p_category: category, p_amount_pkr: Number(amount), p_note: note || null,
      p_route_run_id: routeRunId || null, p_station_name: category === 'fuel' ? (stationName || null) : null,
      p_receipt_url: receiptPath || null,
    })
    setLogging(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('mv.expenseLoggedToast'))
    setAmount(''); setNote(''); setStationName(''); setRouteRunId(''); setReceiptPath('')
    load()
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>
  if (!fleetId) return <p className="font-sans text-[13px] text-[#64748b] text-center py-12">{t('mv.noFleetYetHint')}</p>
  if (isTerminalStaff) return <FleetNoAccess heading={t('mv.noAccessHeading')} reason={t('mv.terminalStaffNoExpenseAccessHint')} backLabel={t('mv.backToBoardBtn')} />

  return (
    <div className="flex flex-col gap-3">
      <h1 className="font-bold text-[20px] sm:text-[22px] text-dp-primary flex items-center gap-2"><Fuel size={19} /> {t('mv.fleetExpensesHeading')}</h1>

      {vehicles.length > 0 && (
        <FleetPanel>
          <FleetPanelHead icon={<Plus size={14} />} title={t('mv.logExpenseBtn')} description={t('mv.panelDesc.logExpense')} />
          <FleetPanelBody>
          <FleetFormGrid>
            <FleetFormField label={t('mv.vehicleColumnLabel')} full>
              <select value={vehicleId} onChange={(e) => setVehicleId(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                {vehicles.map((v) => <option key={v.id} value={v.id}>{v.vehicle_number || v.vehicle_type || v.owner_name}{v.vehicle_type && v.vehicle_number ? ` · ${v.vehicle_type}` : ''}</option>)}
              </select>
            </FleetFormField>
            <FleetFormField label={t('cm.categoryLabel')}>
              <select value={category} onChange={(e) => setCategory(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                <option value="fuel">{t('mv.expenseCategoryFuel')}</option>
                <option value="maintenance">{t('mv.expenseCategoryMaintenance')}</option>
                <option value="toll">{t('mv.expenseCategoryToll')}</option>
                <option value="other">{t('mv.expenseCategoryOther')}</option>
              </select>
            </FleetFormField>
            <FleetFormField label={t('mv.expenseAmountPlaceholder')}>
              <input type="number" value={amount} onChange={(e) => setAmount(e.target.value)} placeholder={t('mv.expenseAmountPlaceholder')}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
            </FleetFormField>
            <FleetFormField label={t('mv.expenseNotePlaceholder')} full={category !== 'fuel'}>
              <input value={note} onChange={(e) => setNote(e.target.value)} placeholder={t('mv.expenseNotePlaceholder')}
                className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
            </FleetFormField>
            {category === 'fuel' && (
              <FleetFormField label={t('mv.stationNamePlaceholder')}>
                <input value={stationName} onChange={(e) => setStationName(e.target.value)} placeholder={t('mv.stationNamePlaceholder')}
                  className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]" />
              </FleetFormField>
            )}
            <div className="col-span-2">
              <DonationReceiptUpload bucket="vehicle_expense_receipts" label={t('mv.uploadReceiptLabel')} onUpload={setReceiptPath} required={false} />
            </div>
            {recentRuns.length > 0 && (
              <FleetFormField label={t('mv.attributeToTripLabel')} full>
                <select value={routeRunId} onChange={(e) => setRouteRunId(e.target.value)} className="w-full px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px]">
                  <option value="">—</option>
                  {recentRuns.map((r) => <option key={r.id} value={r.id}>{routeArrowText(r.vehicle_routes?.origin ?? '', r.vehicle_routes?.destination ?? '')} · {fmtDate(r.started_at)}</option>)}
                </select>
              </FleetFormField>
            )}
            <button onClick={logExpense} disabled={logging} className="col-span-2 w-full px-4 py-2.5 rounded-xl bg-[#166534] text-white font-sans text-[13.5px] font-bold cursor-pointer disabled:opacity-50">
              {logging ? t('action.loading') : t('mv.logExpenseBtn')}
            </button>
          </FleetFormGrid>
          </FleetPanelBody>
        </FleetPanel>
      )}

      <FleetPanel>
        <FleetPanelHead icon={<History size={14} />} title={t('mv.expenseHistoryHeading')} description={t('mv.panelDesc.expenses')}
          action={expenses.length > 0 ? <span className="font-sans text-[11.5px] font-bold text-[#b91c1c] ltr-num">₨{fmt(expenses.reduce((s, e) => s + Number(e.amount_pkr), 0))}</span> : undefined} />
        {expenses.length === 0 ? (
          <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('mv.noExpensesYetHint')}</p>
        ) : (
          <>
            <div className="overflow-x-auto">
              <table className="w-full text-start border-collapse">
                <thead>
                  <tr className="font-sans text-[9.5px] font-bold uppercase tracking-[0.05em] text-[#94a3b8] bg-[#F9F9F6] border-b border-[#f1f5f9]">
                    <th className="px-3.5 py-1.5 text-start whitespace-nowrap">{t('w.date')}</th>
                    <th className="px-3.5 py-1.5 text-start whitespace-nowrap">{t('mv.vehicleColumnLabel')}</th>
                    <th className="px-3.5 py-1.5 text-start whitespace-nowrap">{t('w.particular')}</th>
                    <th className="px-3.5 py-1.5 text-end whitespace-nowrap">{t('w.amount')}</th>
                  </tr>
                </thead>
                <tbody>
                  {expenses.map((e) => {
                    const v = vehicles.find((x) => x.id === e.vehicle_id)
                    return (
                      <tr key={e.id} className="border-t border-[#f1f5f9] align-middle">
                        <td className="px-3.5 py-2.5 font-sans text-[11px] text-[#94a3b8] whitespace-nowrap"><span className="ltr-num">{fmtDate(e.expense_date)}</span></td>
                        <td className="px-3.5 py-2.5 font-sans text-[12.5px] font-semibold text-[#1e293b] whitespace-nowrap"><span className="ltr-num">{v?.vehicle_number || v?.vehicle_type || v?.owner_name || ''}</span></td>
                        <td className="px-3.5 py-2.5">
                          <p className="font-sans text-[12.5px] text-[#1e293b] whitespace-nowrap">{t(`mv.expenseCategory${e.category.charAt(0).toUpperCase()}${e.category.slice(1)}`)}{e.note ? <span className="text-[#94a3b8]"> · {e.note}</span> : null}</p>
                          {receiptUrls[e.id] && (
                            <a href={receiptUrls[e.id]} target="_blank" rel="noopener noreferrer" className="inline-flex items-center gap-1 font-sans text-[10.5px] font-semibold text-[#166534] whitespace-nowrap">
                              <FileImage size={11} /> {t('mv.viewReceiptBtn')}
                            </a>
                          )}
                        </td>
                        <td className="px-3.5 py-2.5 text-end font-sans text-[13px] font-bold text-[#b91c1c] whitespace-nowrap"><span className="ltr-num">₨{fmt(e.amount_pkr)}</span></td>
                      </tr>
                    )
                  })}
                </tbody>
              </table>
            </div>
          </>
        )}
      </FleetPanel>
    </div>
  )
}
