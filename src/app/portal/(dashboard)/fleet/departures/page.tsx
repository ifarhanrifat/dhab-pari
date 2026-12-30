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
import { useRouter } from 'next/navigation'
import { useCallback, useEffect, useState } from 'react'
import { ChevronLeft, Building2, Ticket, CalendarX2, User, Users, Bell, Wallet } from 'lucide-react'
import { FleetPanel } from '@/components/portal/FleetPanel'
import { createClient } from '@/lib/supabase/client'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import { RouteLabel } from '@/components/transport/RouteLabel'
import { formatMinutesDuration, fmtTime12, formatPkr } from '@/lib/urduFormat'
import { ROUTE_RUN_STATE_STYLE, hasDepartedToday as sharedHasDepartedToday } from '@/lib/mobility/routeRunState'
import { today as pktToday, pktNowTimeHHMM } from '@/lib/dateRangePresets'

interface Departure {
  vehicle_id: string; vehicle_type: string; vehicle_number: string | null; total_seats: number | null
  route_id: string; origin: string; destination: string; origin_ur?: string | null; destination_ur?: string | null
  departure_time: string | null; return_departure_time: string | null; days_of_week: number[]
  is_two_way: boolean; state: string; delay_minutes: number | null; delay_auto_detected: boolean
  current_driver_name: string | null
  seats_booked_count: number; boarded_count: number
}
interface Board {
  counter_id: string | null; counter_city: string | null; counter_name: string | null
  // Round 5 retest, item E: mig 1376 -- this board's heading stayed
  // English even in Urdu mode (fleet_counters.city_ur/name_ur already
  // existed and were populated, the RPC just never returned them).
  counter_city_ur: string | null; counter_name_ur: string | null
  departures: Departure[]
  // B16, Dec 29 fix order: owner/manager/accountant have no fixed
  // counter_id the way terminal_staff do -- my_terminal_departures_board
  // (1349) now also returns every one of the fleet's terminals (for a
  // filter dropdown) and whether the caller is genuinely fixed to one.
  counters: { id: string; city: string; name: string | null; city_ur: string | null; name_ur: string | null }[]
  fixed_to_counter: boolean
}

// 2.1, 2026-12-24: now a shared import (src/lib/mobility/routeRunState)
// instead of a hand-kept copy of /portal/fleet/page.tsx's own table —
// dispatch/page.tsx reads the same one now too.
const STATE_STYLE = ROUTE_RUN_STATE_STYLE

// Recheck, 2026-12-23: times read as raw 24h English AM/PM even on the
// Urdu interface ("7:00 AM") — this board's own time column never had
// an Urdu-period-word path the way /portal/drive's departure times
// already do (formatUrduTime12, same دوپہر/شام/رات boundaries). Now the
// one shared urduFormat.ts export (round 5 retest, item E).
const fmtTime = fmtTime12

// Same day-of-week + Asia/Karachi math /portal/drive's minutesUntil
// Departure already uses for its own job calendar, just local to this
// file rather than a shared import for one five-line pure function.
function minutesUntilDeparture(departureTime: string | null): number | null {
  if (!departureTime) return null
  const nowKhi = new Date(new Date().toLocaleString('en-US', { timeZone: 'Asia/Karachi' }))
  const [h, m] = departureTime.split(':').map(Number)
  const dep = new Date(nowKhi); dep.setHours(h, m, 0, 0)
  return Math.round((dep.getTime() - nowKhi.getTime()) / 60000)
}
// How many days ahead (1-7) a route next runs, given today's weekday —
// for the empty-state "next departure" hint below, so an empty board
// still tells a clerk something useful instead of just "nothing today."
function daysUntilNextRun(daysOfWeek: number[], todayDow: number): number | null {
  for (let i = 1; i <= 7; i++) { if (daysOfWeek.includes((todayDow + i) % 7)) return i }
  return null
}

export default function FleetDeparturesBoardPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const supabase = createClient()
  const router = useRouter()

  const [loading, setLoading] = useState(true)
  const [board, setBoard] = useState<Board | null>(null)
  const [role, setRole] = useState<string | null>(null)
  // B16: '' means "all terminals" for a caller not fixed to one.
  const [counterFilter, setCounterFilter] = useState('')
  // Part E D4.1: "Counter cash strip... + auto-refresh every 60s with
  // 'آخری تازہ کاری: HH:MM' in the header" -- null stays null for a
  // caller with no fixed counter (my_terminal_counter_cash_today
  // itself returns null then; nothing to show).
  const [counterCashToday, setCounterCashToday] = useState<number | null>(null)
  const [lastRefreshed, setLastRefreshed] = useState<Date | null>(null)

  const loadBoard = useCallback(() => {
    supabase.rpc('my_terminal_departures_board', { p_counter_id: counterFilter || null }).then(({ data }) => {
      setBoard(data as Board)
      setLoading(false)
      setLastRefreshed(new Date())
    })
    supabase.rpc('my_terminal_counter_cash_today').then(({ data }) => {
      setCounterCashToday((data as { cash_in_hand_today_pkr?: number } | null)?.cash_in_hand_today_pkr ?? null)
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [counterFilter])

  useEffect(() => {
    if (!user) return
    loadBoard()
    // S1 fix, 2026-12-24: this is terminal_staff's own landing page
    // (no page above it in their nav), so its back chevron pointing at
    // the owner-only /portal/fleet overview was a dead end for them —
    // drop it only for that role, other roles reaching this board (e.g.
    // a fleet_manager checking a specific terminal) keep the back link.
    supabase.rpc('my_fleet_landing_role').then(({ data }) => setRole(data as string | null))
    const iv = setInterval(loadBoard, 60000)
    return () => clearInterval(iv)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user, counterFilter])

  if (userLoading || loading) return <div className="text-center py-12"><LoadingDots /></div>

  const header = (
    <div className="flex items-center justify-between gap-2">
      <div className="flex items-center gap-2 min-w-0">
        {role !== 'terminal_staff' && (
          <Link href="/portal/fleet" aria-label={t('action.back')} className="min-w-[44px] min-h-[44px] flex items-center justify-center -ms-2.5 text-[#64748b]"><ChevronLeft size={18} className={isUrdu ? 'rotate-180' : ''} /></Link>
        )}
        <h1 className="font-bold text-[18px] text-dp-primary flex items-center gap-2 min-w-0">
          <Building2 size={17} className="shrink-0" />
          <span className="truncate">{board?.counter_id ? (() => {
            const city = isUrdu && board.counter_city_ur ? board.counter_city_ur : board.counter_city
            const name = isUrdu && board.counter_name_ur ? board.counter_name_ur : board.counter_name
            return name ? `${city} · ${name}` : city
          })() : t('mv.departuresBoardHeading')}</span>
        </h1>
      </div>
      {/* Recheck, 2026-12-23, item 1: this board's own green top bar
          (MobilityHeader) now drops out at lg+ since it had nothing in
          it but this same bell -- carried into this page's own header
          row instead, at the same breakpoint, so desktop keeps a way
          to reach notifications. */}
      <Link href="/portal/marketplace/notifications" aria-label={t('g.notifications')} className="hidden lg:flex shrink-0 w-9 h-9 rounded-full bg-[#166534] text-white items-center justify-center">
        <Bell size={15} />
      </Link>
    </div>
  )

  // B16, Dec 29 fix order: this used to be a dead end for every caller
  // with no fixed counter_id -- an owner/fleet_manager/accountant, not
  // just an unassigned terminal_staff member. A terminal_staff member
  // who genuinely has no counter assigned yet still needs this real
  // dead-end (there's nothing for them to see or pick); everyone else
  // now gets the full board below instead, with a terminal filter.
  if (role === 'terminal_staff' && !board?.fixed_to_counter) {
    return (
      <div className="tr-shell flex flex-col gap-3" dir={isUrdu ? 'rtl' : 'ltr'}>
        {header}
        <div className="bg-white border border-[#e5e2d0] rounded-2xl p-4 flex flex-col items-center gap-2">
          <CalendarX2 size={22} style={{ color: '#94a3b8' }} />
          <p className="font-sans text-[12.5px] text-[#64748b] text-center py-2">{t('mv.noCounterAssignedToYouHint')}</p>
        </div>
      </div>
    )
  }

  if (!board) return null

  // Recheck, 2026-12-23, item C14: fleet_vehicle_schedule() (which this
  // board's own RPC wraps) deliberately returns EVERY route at the fleet,
  // including ones not running today at all (state 'not_scheduled_today')
  // — correct for the owner's full-fleet dashboard, which wants to show
  // every route's current state, but wrong for a board titled "today's
  // departures": a clerk saw 3 rows all saying "Not today" and still
  // offering to sell/board them. Filtering here, not in the RPC, keeps
  // that shared function's own contract (every route, every state) intact
  // for its other caller. A closed route is excluded the same way — it
  // isn't running today either, whatever day of the week it is.
  const todayDow = new Date(new Date().toLocaleString('en-US', { timeZone: 'Asia/Karachi' })).getDay()
  const todaysDepartures = board.departures.filter((d) => d.state !== 'not_scheduled_today' && d.state !== 'closed')
  const nextRunDaysAhead = todaysDepartures.length === 0
    ? board.departures.reduce((min: number | null, d) => {
        const n = daysUntilNextRun(d.days_of_week, todayDow)
        return n != null && (min == null || n < min) ? n : min
      }, null)
    : null
  const nextRunDate = nextRunDaysAhead != null ? new Date(Date.now() + nextRunDaysAhead * 86400000) : null

  return (
    <div className="tr-shell flex flex-col gap-3" dir={isUrdu ? 'rtl' : 'ltr'}>
      {header}
      {/* B16, Dec 29 fix order: "through your terminal only" read wrong
          once this could also show every terminal at once; and an
          owner/manager/accountant (never fixed to one counter) gets an
          actual filter here instead of the old dead-end redirect. */}
      <div className="flex items-center justify-between gap-2 -mt-2">
        <p className="font-sans text-[11px] text-[#64748b]">{t(board.fixed_to_counter ? 'mv.departuresBoardHint' : 'mv.departuresBoardAllTerminalsHint')}</p>
        {/* D4.1: "auto-refresh every 60s with 'آخری تازہ کاری: HH:MM'
            in the header" -- lastRefreshed is set by loadBoard, which
            now also re-runs on a 60s interval. */}
        {lastRefreshed && (
          <p className="font-sans text-[10px] text-[#94a3b8] shrink-0">{t('mv.lastRefreshedLabel')}: <span className="ltr-num">{fmtTime12(`${lastRefreshed.getHours()}:${lastRefreshed.getMinutes()}`, isUrdu)}</span></p>
        )}
      </div>
      {/* D4.1: "Counter cash strip (one line card): 'آج کاؤنٹر پر نقدی
          ₨34,600' + 'حوالگی' link" -- only ever meaningful for a caller
          actually fixed to one counter (my_terminal_counter_cash_today
          returns null for everyone else). */}
      {board.fixed_to_counter && counterCashToday != null && (
        <div className="flex items-center justify-between gap-2 bg-white border border-[#e5e2d0] rounded-xl px-3.5 py-2.5">
          <span className="font-sans text-[12px] font-semibold text-[#1e293b] flex items-center gap-1.5">
            <Wallet size={13} className="text-[#64748b]" /> {t('mv.counterCashTodayLabel')} <span className="ltr-num font-bold text-[#166534]">{formatPkr(counterCashToday)}</span>
          </span>
          <Link href="/portal/fleet/cash" className="shrink-0 font-sans text-[11.5px] font-bold text-[#166534]">{t('mv.remittanceLinkLabel')}</Link>
        </div>
      )}
      {!board.fixed_to_counter && board.counters.length > 0 && (
        <select value={counterFilter} onChange={(e) => setCounterFilter(e.target.value)}
          className="-mt-1 px-2.5 py-1.5 border border-[#e5e2d0] rounded-lg font-sans text-[11.5px] self-start">
          <option value="">{t('mv.allTerminalsOption')}</option>
          {board.counters.map((c) => {
            const city = isUrdu && c.city_ur ? c.city_ur : c.city
            const name = isUrdu && c.name_ur ? c.name_ur : c.name
            return <option key={c.id} value={c.id}>{name ? `${city} · ${name}` : city}</option>
          })}
        </select>
      )}

      {todaysDepartures.length === 0 ? (
        <div className="bg-white border border-[#e5e2d0] rounded-2xl p-4 flex flex-col items-center gap-2">
          <CalendarX2 size={22} style={{ color: '#94a3b8' }} />
          <p className="font-sans text-[12.5px] text-[#94a3b8] text-center py-2">{t(board.fixed_to_counter || counterFilter ? 'mv.noDeparturesTodayHint' : 'mv.noDeparturesTodayAnyTerminalHint')}</p>
          {nextRunDate && (
            <p className="font-sans text-[11px] text-[#94a3b8]">
              {t('mv.nextDepartureDayLabel')} <span dir="auto">{nextRunDate.toLocaleDateString(isUrdu ? 'ur-PK' : 'en-GB', { weekday: 'short', day: 'numeric', month: 'short' })}</span>
            </p>
          )}
        </div>
      ) : (
        <>
          {/* Phone: one card per row (unchanged shape, richer content).
              md+: a real table -- recheck item C17, "three wide cards
              with empty middles" at desktop width, where this board's
              own phone-card layout left most of each row's width blank. */}
          <FleetPanel className="md:hidden">
            <div className="flex flex-col divide-y divide-[#f1f5f9]">
              {todaysDepartures.map((d) => {
                const style = STATE_STYLE[d.state] ?? STATE_STYLE.not_started
                const seatsSold = d.seats_booked_count
                const time = d.departure_time ?? d.return_departure_time
                const timeLeft = d.state === 'not_started' ? minutesUntilDeparture(time) : null
                // Round 5 retest, item B: fleet_vehicle_schedule's own
                // ghost_delayed/not_run states depend on the ghost-sweep
                // job having already run and confirmed it -- a real
                // window where this wall-clock check (the exact one the
                // counter's own Sell screen uses) already disagrees. Gate
                // on both so the two screens can't drift apart again.
                const departed = sharedHasDepartedToday(pktToday, pktNowTimeHHMM, pktToday(), time)
                // Item 5, 2026-12-24: fleet_vehicle_schedule now only
                // ever puts a trip in 'not_started' before it's actually
                // overdue, and switches it to 'ghost_delayed' (its own
                // red badge, capped delay_minutes) once it's genuinely
                // late — so the old blanket exclusion of 'not_started'
                // here (which hid the ever-growing "1010 minutes late"
                // bug) is no longer needed; the state itself now carries
                // that distinction.
                const showDelay = d.delay_minutes != null
                const originDisplay = isUrdu && d.origin_ur ? d.origin_ur : d.origin
                const destDisplay = isUrdu && d.destination_ur ? d.destination_ur : d.destination
                return (
                  // Round 6 live check, item 5 (dead taps): the "Sell
                  // board" link above only renders for a route that's
                  // still sellable today, leaving nothing tappable once
                  // a trip has run or ended -- the row itself now always
                  // opens the vehicle's own detail page as a fallback.
                  <div key={d.route_id} onClick={() => router.push(`/portal/fleet/bus/${d.vehicle_id}`)} className="px-3.5 py-3 flex flex-col gap-2 cursor-pointer active:bg-[#F9F9F6]">
                    <div className="flex items-start justify-between gap-2">
                      {/* Section 4, Dec 28 design pass: 20px read oversized
                          next to the rest of the fleet portal, where even
                          FleetStat's own "big number" display tops out at
                          18px. */}
                      <p className="font-bold text-[#1e293b] ltr-num" dir="auto" style={{ fontSize: 16, lineHeight: 1.3 }}>{time ? fmtTime(time, isUrdu) : '—'}</p>
                      <div className="shrink-0 flex flex-col items-end gap-1">
                        <span className="px-2 py-1 rounded-full font-sans text-[10px] font-bold" style={{ background: style.bg, color: style.fg }}>{t(style.label)}</span>
                        {showDelay && (
                          // Round 6 live check, item 7 (Round 5 leftover
                          // D): a long duration string (hours + minutes)
                          // had nowhere to go but wrap inside this pill on
                          // a narrow phone -- a rounded badge should never
                          // wrap across two lines.
                          <span className="px-2 py-0.5 rounded-full bg-[#FEF2F2] text-[#b91c1c] font-sans text-[9.5px] font-bold ltr-num whitespace-nowrap">
                            {/* Round 5 retest, item B: delay_auto_detected is
                                set by TWO different mechanisms (956/968) --
                                a real GPS-vs-schedule comparison while a
                                driver's phone is actively pinging location,
                                or the ghost-departure sweep's purely
                                wall-clock "nothing started today" check,
                                which has no GPS involved at all. state is
                                only ever 'ghost_delayed' for the second
                                case, so that's the one place this tag must
                                not claim GPS. */}
                            {t('mv.delayedBadge').replace('{dur}', formatMinutesDuration(d.delay_minutes!, t))}{d.delay_auto_detected && d.state !== 'ghost_delayed' ? ` · ${t('mv.delayAutoDetectedTag')}` : ''}
                          </span>
                        )}
                      </div>
                    </div>
                    <p className="font-sans text-[13px] font-bold text-[#1e293b] flex items-center gap-1 min-w-0">
                      <span className="ltr-num shrink-0" dir="auto">{d.vehicle_number || d.vehicle_type}</span>
                      <span className="mx-1.5 opacity-60 shrink-0">·</span>
                      <RouteLabel from={originDisplay} to={destDisplay} className="min-w-0" />
                    </p>
                    <div className="flex items-center justify-between gap-2">
                      <span className="font-sans text-[11px] text-[#64748b] flex items-center gap-1 min-w-0">
                        <User size={11} className="shrink-0" /> <span className="truncate">{d.current_driver_name ?? '—'}</span>
                      </span>
                      <span className="font-sans text-[11px] text-[#64748b] shrink-0 flex items-center gap-1">
                        {/* P3, 2026-12-24: a bare "0/32" gave no hint
                            which number was which. */}
                        {/* Round 5 retest, item D: forcing the whole phrase
                            ltr/dir=auto let the leading number ("0") get
                            swept to the wrong end once the page itself went
                            RTL -- isolating just the two numbers (bdi, same
                            as origin/destination names elsewhere) keeps the
                            Urdu words in their natural order. */}
                        <Users size={11} /> <span><bdi className="ltr-num">{seatsSold}</bdi> {t('mv.seatsBookedShort')} / <bdi className="ltr-num">{d.total_seats ?? '—'}</bdi> {t('mv.seatsSuffix')}</span>
                      </span>
                    </div>
                    <div className="flex items-center justify-between mt-1 pt-2 border-t border-[#f1f5f9]">
                      <span className="font-sans text-[11px] text-[#64748b]">
                        {timeLeft != null && timeLeft > 0 && <span>{t('mv.departsInLabel').replace('{n}', formatMinutesDuration(timeLeft, t))}</span>}
                        {d.boarded_count > 0 && <span>{timeLeft != null && timeLeft > 0 ? ' · ' : ''}{t('mv.boardedCountLabel')} <span className="ltr-num" dir="auto">{d.boarded_count}</span></span>}
                      </span>
                      {/* 2.5, Dec 24 review: a not_run departure is over
                          -- nothing left to sell or board. B1, Dec 27
                          deep retest: completed_today (both legs done
                          for the day, or the only leg on a one-way
                          route) is the same kind of over -- unlike
                          waiting_at_destination, which still has a
                          legitimate return leg to sell. */}
                      {/* Section 4, Dec 28 design pass: min-h-[44px] made
                          this button visibly taller/puffier than every
                          sibling action button in the fleet portal, none
                          of which force a touch-target height (py-1.5/2
                          padding alone already clears a comfortable tap
                          size). */}
                      {/* `departed` only ever blocks not_started/ghost_delayed
                          (nothing has run yet today) -- outbound_in_progress/
                          waiting_at_destination/return_in_progress keep their
                          existing state-only gate untouched, since `time`
                          here is whichever leg is listed first and isn't
                          necessarily the still-pending one in those states. */}
                      {d.state !== 'not_run' && d.state !== 'completed_today' &&
                       !((d.state === 'not_started' || d.state === 'ghost_delayed') && departed) ? (
                        <Link href={`/portal/fleet/bookings?route=${d.route_id}&vehicle=${d.vehicle_id}`} onClick={(e) => e.stopPropagation()}
                          className="flex items-center gap-1 px-3 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11px] font-bold">
                          <Ticket size={12} /> {t('mv.sellBoardBtn')}
                        </Link>
                      ) : (
                        // D4.1: "Past the sales cutoff the sell button is
                        // replaced by 'فروخت بند' text" -- it used to just
                        // vanish, leaving the row's action slot empty.
                        <span className="font-sans text-[11px] font-semibold text-[#94a3b8]">{t('mv.salesClosedLabel')}</span>
                      )}
                    </div>
                  </div>
                )
              })}
            </div>
          </FleetPanel>

          {/* Desktop table -- same rows, same data, laid out across
              columns instead of three mostly-empty stacked cards. */}
          {/* Part E continuation, Dec 28: FleetPanel's own base class
              hardcodes overflow-hidden (for its rounded corners) --
              appending overflow-x-auto here fought that instead of
              overriding it, so the last column (the sell/board button)
              was clipped at the card edge instead of scrolling into
              view. A dedicated inner scroll wrapper doesn't fight
              FleetPanel's own clip at all. */}
          <FleetPanel className="hidden md:block">
            <div className="overflow-x-auto">
            {/* Round 5 retest, item C: at 1280px, an unconstrained auto
                table let 8 columns' worth of driver names/route labels
                squeeze the last one (the Sell/Board link) down to a
                clipped sliver instead of the whole table scrolling
                (which the overflow-x-auto wrapper above already supports,
                just never had a reason to kick in). min-w gives every
                column room to breathe; the wrapper scrolls below it. */}
            <table className="w-full min-w-[980px] text-start">
              <thead>
                <tr className="border-b border-[#f1f5f9]">
                  {['mv.timeColumnLabel', 'mv.busColumnLabel', 'mv.routeColumnLabel', 'mv.timeLeftColumnLabel', 'mv.seatsColumnLabel', 'mv.driverColumnLabel', 'mv.statusColumnLabel', 'mv.actionColumnLabel'].map((k) => (
                    <th key={k} className="font-sans text-[10.5px] font-bold uppercase tracking-[0.04em] text-[#94a3b8] text-start px-3.5 py-2.5">{t(k)}</th>
                  ))}
                </tr>
              </thead>
              <tbody>
                {todaysDepartures.map((d) => {
                  const style = STATE_STYLE[d.state] ?? STATE_STYLE.not_started
                  const time = d.departure_time ?? d.return_departure_time
                  const timeLeft = d.state === 'not_started' ? minutesUntilDeparture(time) : null
                  const departed = sharedHasDepartedToday(pktToday, pktNowTimeHHMM, pktToday(), time)
                  // Item 5: same reasoning as the phone-card copy above.
                  const showDelay = d.delay_minutes != null
                  const originDisplay = isUrdu && d.origin_ur ? d.origin_ur : d.origin
                  const destDisplay = isUrdu && d.destination_ur ? d.destination_ur : d.destination
                  return (
                    // Round 6 live check, item 5 (dead taps): same fallback
                    // as the phone-card copy above -- the row always opens
                    // the vehicle's own detail page.
                    <tr key={d.route_id} onClick={() => router.push(`/portal/fleet/bus/${d.vehicle_id}`)} className="border-b border-[#f1f5f9] last:border-0 cursor-pointer hover:bg-[#F9F9F6]">
                      <td className="px-3.5 py-2.5 font-bold text-[#1e293b] whitespace-nowrap" style={{ fontSize: 15 }}><span className="ltr-num" dir="auto">{time ? fmtTime(time, isUrdu) : '—'}</span></td>
                      <td className="px-3.5 py-2.5 font-sans text-[12px] whitespace-nowrap"><span className="ltr-num" dir="auto">{d.vehicle_number || d.vehicle_type}</span></td>
                      <td className="px-3.5 py-2.5"><RouteLabel from={originDisplay} to={destDisplay} className="font-sans text-[12.5px] font-semibold" /></td>
                      <td className="px-3.5 py-2.5 font-sans text-[12px] text-[#64748b] whitespace-nowrap">
                        {timeLeft != null && timeLeft > 0 && <span className="ltr-num" dir="auto">{formatMinutesDuration(timeLeft, t)}</span>}
                        {showDelay && (
                          <span className="ms-1.5 px-2 py-0.5 rounded-full bg-[#FEF2F2] text-[#b91c1c] font-sans text-[10px] font-bold ltr-num">
                            {t('mv.delayedBadge').replace('{dur}', formatMinutesDuration(d.delay_minutes!, t))}
                          </span>
                        )}
                        {timeLeft == null && !showDelay && '—'}
                      </td>
                      <td className="px-3.5 py-2.5 font-sans text-[12px] whitespace-nowrap"><span><bdi className="ltr-num">{d.seats_booked_count}</bdi> {t('mv.seatsBookedShort')} / <bdi className="ltr-num">{d.total_seats ?? '—'}</bdi> {t('mv.seatsSuffix')}</span></td>
                      <td className="px-3.5 py-2.5 font-sans text-[12px] text-[#64748b] whitespace-nowrap">{d.current_driver_name ?? '—'}</td>
                      <td className="px-3.5 py-2.5 whitespace-nowrap">
                        <span className="px-2 py-1 rounded-full font-sans text-[10px] font-bold" style={{ background: style.bg, color: style.fg }}>{t(style.label)}</span>
                      </td>
                      <td className="px-3.5 py-2.5 whitespace-nowrap">
                        {d.state !== 'not_run' && d.state !== 'completed_today' &&
                         !((d.state === 'not_started' || d.state === 'ghost_delayed') && departed) ? (
                          <Link href={`/portal/fleet/bookings?route=${d.route_id}&vehicle=${d.vehicle_id}`} onClick={(e) => e.stopPropagation()}
                            className="inline-flex items-center gap-1 px-3 py-1.5 rounded-lg bg-[#166534] text-white font-sans text-[11px] font-bold">
                            <Ticket size={12} /> {t('mv.sellBoardBtn')}
                          </Link>
                        ) : (
                          <span className="font-sans text-[11px] font-semibold text-[#94a3b8]">{t('mv.salesClosedLabel')}</span>
                        )}
                      </td>
                    </tr>
                  )
                })}
              </tbody>
            </table>
            </div>
          </FleetPanel>
        </>
      )}
    </div>
  )
}
