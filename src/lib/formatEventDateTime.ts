// Real bug: village-event dates/times were rendered with bare
// .toLocaleString() -- no locale argument, so each visitor's own
// device/browser locale decided the format (US MM/DD/YYYY on one
// phone, something else on another), never Pakistan's own convention,
// and the long default format ran past the space available and got
// visibly cut off. Same ur-PK/en-PK day+time convention already used
// in driverRequestRows.ts, applied here instead of ad hoc per page.
export function formatEventDateTime(iso: string, isUrdu: boolean): string {
  const d = new Date(iso)
  if (isNaN(d.getTime())) return ''
  const l = isUrdu ? 'ur-PK' : 'en-PK'
  const day = d.toLocaleDateString(l, { weekday: 'short', day: 'numeric', month: 'short', year: 'numeric' })
  const time = d.toLocaleTimeString(l, { hour: 'numeric', minute: '2-digit' })
  return `${day} · ${time}`
}
