'use client'

// Second fix-list, item 6 (floating buttons cleanup) — real overlap found
// live: FloatingBookingsHub is mounted on every /portal/(dashboard) page
// and FloatingWhatsAppButton is mounted on every page in the app, both in
// the same bottom-right corner at the same z-index. The Hub's own
// pathname-exclusion trick (used for my-vehicle/marketplace/drive) can't
// cover this, since the Hub's visibility is data-driven (it only renders
// once it actually has an active booking/job to show), not something a
// static route list can predict. This tiny context lets the Hub announce
// "I'm actually on screen right now" to anything that needs to get out of
// its way, wherever that happens to be.
import { createContext, useContext, useState, useMemo, type ReactNode } from 'react'

interface FloatingDockState {
  bookingsHubVisible: boolean
  setBookingsHubVisible: (visible: boolean) => void
}

const FloatingDockContext = createContext<FloatingDockState | null>(null)

export function FloatingDockProvider({ children }: { children: ReactNode }) {
  const [bookingsHubVisible, setBookingsHubVisible] = useState(false)
  const value = useMemo(() => ({ bookingsHubVisible, setBookingsHubVisible }), [bookingsHubVisible])
  return <FloatingDockContext.Provider value={value}>{children}</FloatingDockContext.Provider>
}

export function useFloatingDock() {
  const ctx = useContext(FloatingDockContext)
  // Falls back to "nothing's showing" rather than throwing — keeps every
  // consumer safe even if it's ever rendered outside the provider (e.g. in
  // an isolated test), instead of crashing the whole page over a corner-
  // button layout concern.
  return ctx ?? { bookingsHubVisible: false, setBookingsHubVisible: () => {} }
}
