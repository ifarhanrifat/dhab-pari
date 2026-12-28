import { StatusPill } from './StatusPill'
import { statusFor, type StatusCode } from '@/lib/status'

// Design order D0.2's own `<StatusPill code=…/>` ergonomic, kept as a
// separate component (not a rename of StatusPill.tsx) since that
// literal name is already used by 9+ marketplace/negotiation screens
// with a different tone-and-label API. This is the one call every
// transport/booking screen should use instead of resolving tone/icon/
// label by hand per call site.
export function TripStatusPill({ code, isUrdu, className }: { code: StatusCode; isUrdu: boolean; className?: string }) {
  const s = statusFor(code)
  const Icon = s.icon
  return <StatusPill tone={s.tone} label={isUrdu ? s.wordUr : s.wordEn} icon={<Icon size={12} strokeWidth={2} />} className={className} />
}
