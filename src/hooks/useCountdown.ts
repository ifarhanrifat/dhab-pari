'use client'

// F3, Dec 27 fix order: a ticking mm:ss countdown to a fixed target
// timestamp (e.g. a booking's payment-hold deadline). Recomputes from
// Date.now() every tick rather than decrementing a counter, so it
// stays correct even if the tab was backgrounded/throttled.

import { useEffect, useState } from 'react'

export function useCountdown(targetIso: string | null | undefined): { minutes: number; seconds: number; expired: boolean; label: string } {
  const [now, setNow] = useState(() => Date.now())

  useEffect(() => {
    if (!targetIso) return
    const iv = setInterval(() => setNow(Date.now()), 1000)
    return () => clearInterval(iv)
  }, [targetIso])

  if (!targetIso) return { minutes: 0, seconds: 0, expired: false, label: '' }
  const remainingMs = new Date(targetIso).getTime() - now
  const expired = remainingMs <= 0
  const totalSeconds = Math.max(0, Math.floor(remainingMs / 1000))
  const minutes = Math.floor(totalSeconds / 60)
  const seconds = totalSeconds % 60
  const label = `${minutes}:${String(seconds).padStart(2, '0')}`
  return { minutes, seconds, expired, label }
}
