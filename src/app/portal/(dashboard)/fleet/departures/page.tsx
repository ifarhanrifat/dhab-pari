'use client'

// 2026-12-23: second fix-list item 5 — Terminal Staff's own real landing
// screen (Section 2's redirect previously pointed them at the general
// Bookings page as a placeholder since this didn't exist yet). Scoped to
// the signed-in staff member's own counter only — today both a Karachi
// counter and the Peshawar terminal staff saw every fleet route,
// unrelated ones included. Reuses fleet_vehicle_schedule's already-
// correct state/delay logic (my_terminal_departures_board just filters
// and adds seat counts), same as the main /portal/fleet overview does,
// so "on the way"/"waiting"/delay all mean the same thing here as they
// do everywhere else in the app.

import Link from 'next/link'
import { useEffect, useState } from 'react'
import { ChevronLeft, Building2, Ticket, CalendarX2 } from 'lucide-react'
import { FleetPanel } from '@/components/portal/FleetPanel'
import { createClient } from '@/lib/supabase/client'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { RouteLabel } from '@/components/transport/RouteLabel'

interface Departure {
  vehicle_id: string; vehicle_type: string; vehicle_number: string | null; total_seats: number | null
  route_id: string; origin: string; destination: string; departure_time: string | null; return_departure_time: string | null
  is_two_way: boolean; state: string; delay_minutes: number | null; delay_auto_detected: boolean
  seats_booked_count: number; boarded_count: number
}
interface Board { counter_id: string | null; counter_city: string | null; counter_name: string | null; departures: Departure[] }

// Mirrors /portal/fleet/page.tsx's own STATE_STYLE exactly — same state
// names, same colors — so a trip reads the same way on both screens.
const STATE_STYLE: Record<string, { label: string; bg: string; fg: string }> = {
  not_scheduled_today: { label: 'mv.scheduleNotScheduledToday', bg: '#F1F5F9', fg: '#94a3b8' },
  not_started: { label: 'mv.scheduleNotStarted', bg: '#F1F5F9', fg: '#64748b' },
  outbound_in_progress: { label: 'mv.scheduleOutboundInProgress', bg: '#EFF6FF', fg: '#1d4ed8' },
  waiting_at_destination: { label: 'mv.scheduleWaitingAtDestination', bg: '#FFFBEB', fg: '#b45309' },
  return_in_progress: { label: 'mv.scheduleReturnInProgress', bg: '#EFF6FF', fg: '#1d4ed8' },
  completed_today: { label: 'mv.scheduleCompletedToday', bg: '#F0FDF4', fg: '#166534' },
  closed: { label: 'mv.scheduleClosedLabel', bg: '#FEF2F2', fg: '#b91c1c' },
}

function fmtTime(t: string | null) {
  if (!t) return null
  const [h, m] = t.split(':')
  const hour = Number(h)
  const ampm = hour >= 12 ? 'PM' : 'AM'
  const h12 = hour % 12 === 0 ? 12 : hour % 12
  return `${h12}:${m} ${ampm}`
}

export default function FleetDeparturesBoardPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [board, setBoard] = useState<Board | null>(null)

  useEffect(() => {
    if (!user) return
    supabase.rpc('my_terminal_departures_board').then(({ data }) => {
      setBoard(data as Board)
      setLoading(false)
    })
  }, [user])

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>

  const header = (
    <div className="flex items-center gap-2">
      <Link href="/portal/fleet" aria-label={t('action.back')} className="min-w-[44px] min-h-[44px] flex items-center justify-center -ms-2.5 text-[#64748b]"><ChevronLeft size={18} className={isUrdu ? 'rotate-180' : ''} /></Link>
      <h1 className="font-bold text-[18px] text-dp-primary flex items-center gap-2">
        <Building2 size={17} />
        {board?.counter_id ? (board.counter_name ? `${board.counter_city} · ${board.counter_name}` : board.counter_city) : t('mv.departuresBoardHeading')}
      </h1>
    </div>
  )

  if (!board?.counter_id) {
    return (
      <div className="tr-shell flex flex-col gap-3">
        {header}
        <div className="bg-white border border-[#e5e2d0] rounded-2xl p-4 flex flex-col items-center gap-2">
          <CalendarX2 size={22} style={{ color: '#94a3b8' }} />
          <p className="font-sans text-[12.5px] text-[#64748b] text-center py-2">{t('mv.noCounterAssignedToYouHint')}</p>
        </div>
      </div>
    )
  }

  return (
    <div className="tr-shell flex flex-col gap-3">
      {header}
      <p className="font-sans text-[11px] text-[#64748b] -mt-2">{t('mv.departuresBoardHint')}</p>

      {board.departures.length === 0 ? (
        <div className="bg-white border border-[#e5e2d0] rounded-2xl p-4 flex flex-col items-center gap-2">
          <CalendarX2 size={22} style={{ color: '#94a3b8' }} />
          <p className="font-sans text-[12.5px] text-[#94a3b8] text-center py-2">{t('mv.noDeparturesTodayHint')}</p>
        </div>
      ) : (
        <FleetPanel>
          <div className="flex flex-col divide-y divide-[#f1f5f9]">
            {board.departures.map((d) => {
              const style = STATE_STYLE[d.state] ?? STATE_STYLE.not_started
              const seatsLeft = d.total_seats != null ? Math.max(0, d.total_seats - d.seats_booked_count) : null
              const time = fmtTime(d.departure_time) ?? fmtTime(d.return_departure_time)
              // A trip that never left is "not started," not "late" —
              // showing a manually-entered or auto-detected delay badge
              // on top of that reads as an absurd number for a stale
              // test route that never ran at all (real complaint: "1010
              // minutes late"). Delay only means something once a trip
              // is actually under way.
              const showDelay = d.delay_minutes != null && d.state !== 'not_started' && d.state !== 'not_scheduled_today'
              return (
                <div key={d.route_id} className="px-3.5 py-3">
                  <div className="flex items-start justify-between gap-2">
                    <div className="min-w-0">
                      <p className="font-sans text-[13px] font-bold text-[#1e293b] flex items-center gap-1 min-w-0">
                        <span className="ltr-num shrink-0" dir="auto">{d.vehicle_number || d.vehicle_type}</span>
                        <span>·</span>
                        <RouteLabel from={d.origin} to={d.destination} className="min-w-0" />
                      </p>
                      {time && <p className="font-sans text-[12px] text-[#64748b] mt-0.5 ltr-num" dir="auto">{time}</p>}
                    </div>
                    <div className="shrink-0 flex flex-col items-end gap-1">
                      <span className="px-2 py-1 rounded-full font-sans text-[10px] font-bold" style={{ background: style.bg, color: style.fg }}>{t(style.label)}</span>
                      {showDelay && (
                        <span className="px-2 py-0.5 rounded-full bg-[#FEF2F2] text-[#b91c1c] font-sans text-[9.5px] font-bold ltr-num">
                          {t('mv.delayedBadge').replace('{n}', String(d.delay_minutes))}{d.delay_auto_detected ? ` · ${t('mv.delayAutoDetectedTag')}` : ''}
                        </span>
                      )}
                    </div>
                  </div>
                  <div className="flex items-center justify-between mt-2 pt-2 border-t border-[#f1f5f9]">
                    <span className="font-sans text-[11px] text-[#64748b] ltr-num">
                      {seatsLeft != null && t('mv.seatsLeftLabel').replace('{n}', String(seatsLeft))}
                      {d.boarded_count > 0 && ` · ${t('mv.boardedCountLabel')} ${d.boarded_count}`}
                    </span>
                    <Link href={`/portal/fleet/bookings?route=${d.route_id}&vehicle=${d.vehicle_id}`}
                      className="min-h-[44px] flex items-center gap-1 px-3 rounded-lg bg-[#166534] text-white font-sans text-[11px] font-bold">
                      <Ticket size={12} /> {t('mv.sellBoardBtn')}
                    </Link>
                  </div>
                </div>
              )
            })}
          </div>
        </FleetPanel>
      )}
    </div>
  )
}
