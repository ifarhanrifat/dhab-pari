import { CircleCheck, ClockAlert, CircleAlert, Navigation, CircleDashed, Venus } from 'lucide-react'
import type { LucideIcon } from 'lucide-react'
import type { StatusTone } from '@/components/ui/StatusPill'

// Design order D0.2 (docs/design-order-dec28.md, section 2.1): one
// source for every booking/trip status code, used everywhere a state
// is printed (ticket, My bookings, staff list, chalan, admin bookings,
// floating pill, notifications) so the same code never reads as four
// different words on four different screens. Renders through the
// existing <StatusPill tone label icon/> (src/components/ui/
// StatusPill.tsx) -- this file only owns the code -> {tone, icon,
// word} lookup, not a second pill component.
export type StatusCode =
  | 'reserved_unpaid' | 'pending_transfer' | 'confirmed' | 'boarded' | 'completed' | 'cancelled' | 'no_show'
  | 'trip_scheduled' | 'trip_boarding' | 'trip_departed' | 'trip_late' | 'trip_not_started' | 'trip_arrived' | 'trip_cancelled'

interface StatusEntry {
  tone: StatusTone
  icon: LucideIcon
  wordUr: string
  wordEn: string
}

const TONE_ICON: Record<StatusTone, LucideIcon> = {
  success: CircleCheck, warning: ClockAlert, danger: CircleAlert, info: Navigation, neutral: CircleDashed, ladies: Venus,
  requested: ClockAlert, quoted: ClockAlert, countered: ClockAlert, accepted: CircleCheck, progress: Navigation, completed: CircleDashed, cancelled: CircleAlert,
}

const entry = (tone: StatusTone, wordUr: string, wordEn: string): StatusEntry => ({ tone, icon: TONE_ICON[tone], wordUr, wordEn })

// Word/tone pairs straight from the order's own table (section 2.1).
// trip_late and trip_not_started carry a minutes suffix at the call
// site ("تاخیر · 25 منٹ") -- this map only owns the fixed part of the
// word.
// Part F (docs/fix-order-dec29.md): counter-clerk wording, not formal
// Urdu -- تصدیق شدہ/ادائیگی باقی/منسوخ/شروع نہیں ہوا replaced per its
// avoid/use table.
export const STATUS_MAP: Record<StatusCode, StatusEntry> = {
  reserved_unpaid: entry('warning', 'پیسے ابھی جمع نہیں ہوئے', 'Payment due'),
  pending_transfer: entry('warning', 'ادائیگی زیر جائزہ', 'Payment under review'),
  confirmed: entry('success', 'کنفرم', 'Confirmed'),
  boarded: entry('success', 'سوار ہو گئے', 'Boarded'),
  completed: entry('neutral', 'سفر مکمل', 'Completed'),
  cancelled: entry('danger', 'کینسل ہو گیا', 'Cancelled'),
  no_show: entry('danger', 'نہیں آئے', 'No-show'),
  trip_scheduled: entry('neutral', 'بس ابھی نہیں نکلی', 'Not started'),
  trip_boarding: entry('info', 'سواری جاری', 'Boarding'),
  trip_departed: entry('info', 'بس نکل گئی', 'Departed'),
  trip_late: entry('danger', 'تاخیر', 'Late'),
  trip_not_started: entry('danger', 'بس ابھی نہیں نکلی', 'Not started'),
  trip_arrived: entry('success', 'پہنچ گئی', 'Arrived'),
  trip_cancelled: entry('danger', 'سفر کینسل ہو گیا', 'Trip cancelled'),
}

export function statusFor(code: StatusCode): StatusEntry {
  return STATUS_MAP[code]
}

// Dec 29 third retest item 3: My bookings (trips/page.tsx's own
// tripStatusCode) and the floating pill (FloatingBookingsHub.tsx)
// each worked out a ride booking's StatusCode by hand, and drifted --
// a pay_at_boarding booking reads status='confirmed' immediately
// (place_ride_booking accepts it on the spot) but never gets a
// seat_accepted_at, so the pill's own check order fell past its
// boarded_at/seat_accepted_at cases straight to the generic
// "payment pending" label while the list correctly said "کنفرم".
// One rule, shared, instead of two hand-rolled copies that can
// re-diverge.
export function rideBookingStatusCode(b: { status: string; seat_accepted_at: string | null; boarded_at: string | null; dropped_off_at: string | null }): StatusCode | undefined {
  if (b.dropped_off_at) return 'completed'
  if (b.boarded_at) return 'boarded'
  if (b.status === 'reserved_unpaid') return 'reserved_unpaid'
  if (b.status === 'cancelled') return 'cancelled'
  if (b.status === 'announced' && !b.seat_accepted_at) return undefined
  const confirmedLike = ['confirmed', 'accepted', 'announced', 'in_progress', 'approved', 'picked_up', 'delivered']
  return confirmedLike.includes(b.status) ? 'confirmed' : undefined
}
