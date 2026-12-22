// Fix-list, 2026-12-22: the "آپ گاڑی چلا رہے ہیں" shift bar
// (DriverShuffleFloatingButton) only re-checks its own status on a
// 60s poll, with no link back to whatever screen actually ended the
// trip (drive/page.tsx, RouteGroupPanel.tsx) -- so it stayed up for
// up to a minute after a trip really ended, reading as "needs a
// reload." A plain window event is enough: no new React context, no
// prop drilling across two unrelated call sites and one unrelated
// globally-mounted button.
const TRIP_ENDED_EVENT = 'dp:trip-ended'

export function notifyTripEnded() {
  window.dispatchEvent(new Event(TRIP_ENDED_EVENT))
}

export function onTripEnded(handler: () => void) {
  window.addEventListener(TRIP_ENDED_EVENT, handler)
  return () => window.removeEventListener(TRIP_ENDED_EVENT, handler)
}
