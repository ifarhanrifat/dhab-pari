// Small Urdu-digit/date/time formatting helpers, split out of the old
// MeetingNoticeDocument (PNG notice) so the meeting-notice feature can keep
// using them for its now-text-only WhatsApp message.

const MONTH_UR = [
  'جنوری', 'فروری', 'مارچ', 'اپریل', 'مئی', 'جون',
  'جولائی', 'اگست', 'ستمبر', 'اکتوبر', 'نومبر', 'دسمبر',
]
const DIGIT_UR = ['۰', '۱', '۲', '۳', '۴', '۵', '۶', '۷', '۸', '۹']
export const toUrduDigits = (n: string | number) => String(n).replace(/[0-9]/g, (d) => DIGIT_UR[+d])

// meeting_date is a plain date (YYYY-MM-DD) — parse manually rather than
// via `new Date()` to avoid any UTC-offset day-shift.
export function formatUrduDate(isoDate: string): string {
  const [y, m, d] = isoDate.split('-').map(Number)
  return `${toUrduDigits(d)} ${MONTH_UR[m - 1]} ${toUrduDigits(y)}`
}
// meeting_time is a plain time (HH:MM[:SS]) from a Postgres `time` column.
export function formatUrduTime(time: string): string {
  const [hStr, mStr] = time.split(':')
  let h = Number(hStr)
  const suffix = h >= 12 ? 'شام' : 'صبح'
  h = h % 12 || 12
  return `${toUrduDigits(h)}:${mStr} ${suffix}`
}

// Same 7 day names Section 5's terminal-schedule board already uses via
// i18n (mv.dayShort.0..6) -- kept here too, as a plain array, for call
// sites that only have a JS Date and no t() handy (reusing the i18n key
// elsewhere; this isn't a competing second source of the same strings,
// just the non-React-context version of the identical wording).
const WEEKDAY_UR = ['اتوار', 'پیر', 'منگل', 'بدھ', 'جمعرات', 'جمعہ', 'ہفتہ']

const WEEKDAY_EN = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']
const MONTH_EN = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']

// 2026-12-25: real report — this used to spell out the Urdu month name
// and Urdu digits ("22 دسمبر"), which read as unfamiliar "Arabic" numerals
// to a real user even with the app in English mode. Rizwan's standing
// rule is dates stay English everywhere; only times get Urdu wording
// (formatUrduTime/formatUrduTime12 below, untouched) — so this now always
// renders English weekday/month names and Latin digits, regardless of the
// app's own language toggle. toLocaleDateString(undefined, ...) is still
// avoided for the reason the old comment gave: it silently follows the
// device's OS locale rather than this app's own policy.
export function formatUrduDateShort(date: Date, withWeekday = false, withYear = false): string {
  let out = `${date.getDate()} ${MONTH_EN[date.getMonth()]}`
  if (withYear) out += ` ${date.getFullYear()}`
  return withWeekday ? `${WEEKDAY_EN[date.getDay()]}, ${out}` : out
}

// Design-brief rule: times read "9:00 PM" in Latin/ltr-num on an Urdu
// screen (tabular figures, same convention the rest of the app already
// uses for numbers) -- distinct from formatUrduTime above, which spells
// the half out in Urdu (شام/صبح) for narrative/document text.
export function formatTime12(date: Date): string {
  let h = date.getHours()
  const suffix = h >= 12 ? 'PM' : 'AM'
  h = h % 12 || 12
  return `${h}:${String(date.getMinutes()).padStart(2, '0')} ${suffix}`
}

// Design-brief rule: times on an Urdu screen read with the day-period
// word spelled out ("دوپہر 2:00"), not a bare AM/PM suffix -- for a
// `time` column (HH:MM[:SS], no date) rather than a full Date, where
// formatTime12 above doesn't apply. Boundaries match the four periods
// already used elsewhere in the app (src/lib/i18n/messages.ts's
// p.period*/br.period* keys): صبح 00-11, دوپہر 12-15, شام 16-18, رات 19-23.
export function formatUrduTime12(time: string): string {
  const [hStr, mStr] = time.split(':')
  let h = Number(hStr)
  const period = h < 12 ? 'صبح' : h < 16 ? 'دوپہر' : h < 19 ? 'شام' : 'رات'
  h = h % 12 || 12
  return `${period} ${h}:${mStr}`
}

// English AM/PM counterpart to formatUrduTime12, same `time` (HH:MM[:SS])
// shape, pulled out of departures/page.tsx's own file-local fmtTimeEn
// (round 5 retest, item E: fleet/bookings/page.tsx called
// formatUrduTime12 unconditionally, so its own counter trip list read
// Urdu period words -- "رات 9:00" -- even on the English interface).
export function formatTime12En(time: string): string {
  const [hStr, mStr] = time.split(':')
  const hour = Number(hStr)
  const ampm = hour >= 12 ? 'PM' : 'AM'
  const h12 = hour % 12 === 0 ? 12 : hour % 12
  return `${h12}:${mStr} ${ampm}`
}
// The one place that actually decides which of the two above to use.
export function fmtTime12(time: string | null, isUrdu: boolean): string | null {
  if (!time) return null
  return isUrdu ? formatUrduTime12(time) : formatTime12En(time)
}

// Design-brief rule: durations read "2 گھنٹے 10 منٹ", never raw minutes
// or a 21:00:00-style interval string.
export function formatUrduDuration(totalMinutes: number): string {
  const m = Math.max(0, Math.round(totalMinutes))
  const h = Math.floor(m / 60)
  const rem = m % 60
  if (h === 0) return `${toUrduDigits(rem)} منٹ`
  if (rem === 0) return `${toUrduDigits(h)} گھنٹے`
  return `${toUrduDigits(h)} گھنٹے ${toUrduDigits(rem)} منٹ`
}

// Bilingual version of the rule above, via the dr.hoursUnit/minUnit/
// daysUnit translation keys (Latin digits, this app's own convention for
// every other number) -- same hours/days-aware shape, usable anywhere a
// raw minute count would otherwise be shown directly (item 13, 2026-12-24:
// the departures board showed "244 منٹ میں" instead of "4 گھنٹے 4 منٹ").
// Round 5 retest, item D: these numbers were landing on the wrong side
// of the surrounding Urdu text ("گھنٹے کی تاخیر 13" instead of "13 گھنٹے
// کی تاخیر") wherever this plain string got embedded in an RTL sentence
// -- a bare digit run has no strong direction of its own, so the bidi
// algorithm was free to reorder it relative to the Urdu words around
// it. Isolating each number with FSI/PDI (U+2066/U+2069, the same thing
// <bdi> does, but as characters so it survives living inside a plain
// string) fixes it at the one shared source instead of every call site.
const FSI = '\u2066', PDI = '\u2069'
const iso = (n: number | string) => `${FSI}${n}${PDI}`
export function formatMinutesDuration(totalMinutes: number, t: (key: string, fallback?: string) => string): string {
  const m = Math.max(0, Math.round(totalMinutes))
  if (m < 60) return `${iso(m)} ${t('dr.minUnit')}`
  const days = Math.floor(m / 1440)
  const hours = Math.floor((m % 1440) / 60)
  const mins = m % 60
  if (days > 0) return `${iso(days)} ${t('dr.daysUnit')} ${iso(hours)} ${t('dr.hoursUnit')}`
  return mins > 0 ? `${iso(hours)} ${t('dr.hoursUnit')} ${iso(mins)} ${t('dr.minUnit')}` : `${iso(hours)} ${t('dr.hoursUnit')}`
}

// Design-brief rule: money reads "₨3,500" everywhere, tabular/ltr.
// Round 7, item 16: a negative balance read "₨-10,690" -- toLocaleString
// puts its own minus sign in front of the digits, landing it AFTER the
// already-prefixed ₨ instead of before the whole amount.
export function formatPkr(amount: number): string {
  const rounded = Math.round(amount)
  return rounded < 0 ? `-₨${Math.abs(rounded).toLocaleString('en-US')}` : `₨${rounded.toLocaleString('en-US')}`
}

// "Dates stay English" (Rizwan's standing rule, overrides the Dec 28
// design order's own Urdu-month-name date style where the two
// conflict) -- digits + English month abbreviation, no Urdu text.
// Lifted out of admin/transport/page.tsx's own local fmtDateEn, which
// duplicated this same five-line function once already; a second new
// admin screen needing it is the point past which it belongs here
// instead of a third copy.
export function formatDateEn(isoDate: string | null): string {
  if (!isoDate) return '—'
  return new Date(isoDate + 'T00:00:00').toLocaleDateString('en-US', { day: '2-digit', month: 'short', year: 'numeric' })
}
