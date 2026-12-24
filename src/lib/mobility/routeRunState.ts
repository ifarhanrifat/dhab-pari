// 2.1, Dec 24 review: fleet_vehicle_schedule's `state` enum was styled
// three separate times -- /portal/fleet/page.tsx's own STATE_STYLE,
// departures/page.tsx's byte-for-byte copy of it, and dispatch/page.tsx's
// entirely different DispatchStatus taxonomy whose catch-all branch
// silently swept closed/not_scheduled_today/ghost_delayed routes into
// "in_progress" too -- which is exactly how dispatch could show "4 on
// the road" while the overview (built straight off this same enum)
// correctly showed 0. One shared table now backs all three.
export type RouteRunState =
  | 'not_scheduled_today' | 'not_started' | 'ghost_delayed'
  | 'outbound_in_progress' | 'waiting_at_destination' | 'return_in_progress'
  | 'completed_today' | 'closed'

export const ROUTE_RUN_STATE_STYLE: Record<string, { label: string; bg: string; fg: string }> = {
  not_scheduled_today: { label: 'mv.scheduleNotScheduledToday', bg: '#F1F5F9', fg: '#94a3b8' },
  not_started: { label: 'mv.scheduleNotStarted', bg: '#F1F5F9', fg: '#64748b' },
  ghost_delayed: { label: 'mv.scheduleGhostDelayed', bg: '#FEF2F2', fg: '#b91c1c' },
  outbound_in_progress: { label: 'mv.scheduleOutboundInProgress', bg: '#EFF6FF', fg: '#1d4ed8' },
  waiting_at_destination: { label: 'mv.scheduleWaitingAtDestination', bg: '#FFFBEB', fg: '#b45309' },
  return_in_progress: { label: 'mv.scheduleReturnInProgress', bg: '#EFF6FF', fg: '#1d4ed8' },
  completed_today: { label: 'mv.scheduleCompletedToday', bg: '#F0FDF4', fg: '#166534' },
  closed: { label: 'mv.scheduleClosedLabel', bg: '#FEF2F2', fg: '#b91c1c' },
}

// The one definition of "actually out on the road right now" -- matches
// /portal/fleet's own onRoadCount exactly; every other screen counting
// active trips should filter through this instead of inventing its own.
export function isRouteOnRoad(state: string): boolean {
  return state === 'outbound_in_progress' || state === 'return_in_progress'
}
