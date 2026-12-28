'use client'

// Dec 24 review, Plan 4, 4.9: "A trip edit screen with 'logged by'."
// Owners had no list of their own past runs at all — only the admin's
// own trip-history page (route_run_detail, admin-only) had a per-run
// view. This is the fleet-owner side of the same correction screen:
// a simple list of this fleet's runs (my_recent_route_runs, scoped to
// whatever the caller can administer), each opening the same
// route_run_detail the admin page already trusts, plus
// TripCorrectionPanel for the actual edit. Passengers/luggage/expenses
// already have their own dedicated pages (chalan, expenses, cash) —
// this one stays about the trip record itself, not a second copy of
// those.

import { useEffect, useState } from 'react'
import Link from 'next/link'
import dynamic from 'next/dynamic'
import { ChevronLeft, History, UserCog, ArrowLeft } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { TripCorrectionPanel } from '@/components/mobility/TripCorrectionPanel'
import { RouteLabel } from '@/components/transport/RouteLabel'
import { today as pktToday } from '@/lib/dateRangePresets'

const LeafletMap = dynamic(() => import('@/components/shared/LeafletMap'), { ssr: false })

interface RunRow { id: string; route_id: string; direction: string; started_at: string; ended_at: string | null; origin: string; destination: string; owner_name: string; vehicle_type: string }
interface DriverEntry { owner_name: string; reason: string; created_at: string | null; ended_at?: string | null }
interface RunDetail {
  route_run_id: string; origin: string; destination: string; owner_name: string; vehicle_type: string
  started_at: string; ended_at: string | null; travel_date: string
  planned_path: { lat: number; lng: number }[] | null
  driver_timeline: DriverEntry[]
}

// A3, Dec 29 fix order: raw new Date().toISOString() is a UTC instant
// -- for the ~5 hours after PKT midnight it's still "yesterday" in
// UTC, so this (and the date-range default below) silently showed the
// wrong day. pktToday() is the shared Asia/Karachi-fixed helper
// already used across most of this app's other date defaults.
function today() { return pktToday() }
function fmtDateTime(iso: string | null) { return iso ? new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit', timeZone: 'Asia/Karachi' }) : '—' }

export default function FleetTripsPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [runs, setRuns] = useState<RunRow[]>([])
  const [from, setFrom] = useState(() => {
    const [y, m, d] = pktToday().split('-').map(Number)
    return new Date(Date.UTC(y, m - 1, d - 13)).toISOString().slice(0, 10)
  })
  const [to, setTo] = useState(today())
  const [selectedRunId, setSelectedRunId] = useState<string | null>(null)
  const [detail, setDetail] = useState<RunDetail | null>(null)
  const [loadingDetail, setLoadingDetail] = useState(false)

  const loadRuns = async () => {
    setLoading(true)
    const { data, error } = await supabase.rpc('my_recent_route_runs', { p_from: from, p_to: to })
    setLoading(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    setRuns((data ?? []) as RunRow[])
  }
  useEffect(() => { if (user) loadRuns() }, [user, from, to]) // eslint-disable-line react-hooks/exhaustive-deps

  const openRun = async (id: string) => {
    setSelectedRunId(id)
    setLoadingDetail(true)
    const { data, error } = await supabase.rpc('route_run_detail', { p_route_run_id: id })
    setLoadingDetail(false)
    if (error) { toast.error(friendlyError(error, undefined, isUrdu)); return }
    setDetail(data as RunDetail)
  }

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>

  if (selectedRunId) {
    return (
      <div className="flex flex-col gap-3">
        <button onClick={() => { setSelectedRunId(null); setDetail(null) }} className="flex items-center gap-1.5 font-sans text-[12px] font-semibold text-[#166534] cursor-pointer">
          <ArrowLeft size={15} className={isUrdu ? 'rotate-180' : ''} /> {t('th.backToListBtn')}
        </button>
        {loadingDetail || !detail ? (
          <div className="text-center py-12"><LoadingDots /></div>
        ) : (
          <div className="flex flex-col gap-3">
            <div>
              <h1 className="font-bold text-[16px] text-[#1e293b]">{detail.owner_name} · {detail.vehicle_type}</h1>
              <p className="font-sans text-[13px] text-[#64748b] mt-0.5"><RouteLabel from={detail.origin} to={detail.destination} /> · {detail.travel_date}</p>
            </div>

            <TripCorrectionPanel
              routeRunId={detail.route_run_id} startedAt={detail.started_at} endedAt={detail.ended_at}
              onCorrected={() => openRun(detail.route_run_id)}
            />

            {detail.planned_path && detail.planned_path.length > 0 && (
              <LeafletMap pins={[]} route={detail.planned_path} height={200} className="rounded-xl" />
            )}

            <div>
              <p className="font-sans text-[10.5px] font-bold uppercase tracking-[0.06em] text-[#64748b] mb-1.5 flex items-center gap-1"><UserCog size={12} /> {t('th.driverTimelineHeading')}</p>
              <div className="bg-white border border-[#e5e2d0] rounded-lg divide-y divide-[#f1f5f9]">
                {detail.driver_timeline.map((d, i) => (
                  <div key={i} className="p-2.5 flex items-center justify-between">
                    <span className="font-sans text-[12.5px] font-semibold text-[#1e293b]">{d.owner_name}</span>
                    <span className="font-sans text-[10.5px] text-[#64748b]">
                      {d.reason === 'regular' ? t('th.regularDriverLabel')
                        : d.reason === 'shift' ? `${fmtDateTime(d.created_at)} → ${d.ended_at ? fmtDateTime(d.ended_at) : t('th.stillOnDutyLabel')}`
                        : fmtDateTime(d.created_at)}
                    </span>
                  </div>
                ))}
              </div>
            </div>
          </div>
        )}
      </div>
    )
  }

  return (
    <div className="flex flex-col gap-3">
      <div className="flex items-center gap-2">
        <Link href="/portal/fleet" className="p-1 -ms-1 text-[#64748b]"><ChevronLeft size={18} className={isUrdu ? 'rotate-180' : ''} /></Link>
        <h1 className="font-bold text-[18px] text-dp-primary flex items-center gap-2"><History size={17} /> {t('mv.tripsHeading')}</h1>
      </div>

      <div className="flex gap-2">
        <input type="date" value={from} onChange={(e) => setFrom(e.target.value)} className="flex-1 px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
        <input type="date" value={to} onChange={(e) => setTo(e.target.value)} className="flex-1 px-3 py-2 border border-[#e5e2d0] rounded-lg font-sans text-[13px] ltr-num" />
      </div>

      {runs.length === 0 ? (
        <p className="font-sans text-[12px] text-[#94a3b8] text-center py-6">{t('th.noRunsHint')}</p>
      ) : (
        <div className="flex flex-col gap-2">
          {runs.map((r) => (
            <button key={r.id} onClick={() => openRun(r.id)} className="w-full text-start bg-white border border-[#e5e2d0] rounded-xl p-3.5 cursor-pointer">
              <p className="font-sans text-[13.5px] font-semibold text-[#1e293b] truncate">{r.owner_name} <span className="font-normal text-[#64748b]">· {r.vehicle_type}</span></p>
              <p className="font-sans text-[12px] text-[#64748b] truncate"><RouteLabel from={r.origin} to={r.destination} /> · {r.direction}</p>
              <p className="font-sans text-[11px] text-[#64748b]">{fmtDateTime(r.started_at)}{r.ended_at ? ` – ${fmtDateTime(r.ended_at)}` : ` · ${t('th.inProgressLabel')}`}</p>
            </button>
          ))}
        </div>
      )}
    </div>
  )
}
