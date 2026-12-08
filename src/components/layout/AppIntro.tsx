'use client'

import { useEffect, useState } from 'react'
import Image from 'next/image'

// Real report: "very very laggy loading when I restart the app... black
// screen appears for few seconds then the front page appears with old
// urdu language style then after 1 second the new urdu fonts appearing."
//
// Root cause (this app's native shell, capacitor.config.ts): the Android
// app is a bare WebView pointed at the live production URL — there is no
// bundled copy of the site in the APK, so every cold start does a real,
// uncached network round trip (DNS+TLS+HTTP, then a fresh server render,
// then JS hydration) before anything can paint. The service worker
// (public/sw.js) deliberately caches nothing at all — a prior incident
// where a cached shell kept serving a stale homepage after every
// redeploy, no matter how many fixes shipped, so that's a considered
// tradeoff, not an oversight, and isn't touched here. The Urdu font flash
// is the same root cause from a different angle: Nastaliq is a real
// webfont download (already `preload: true`, layout.tsx), and on a cold,
// just-opened connection that download finishes visibly after the
// fallback font has already painted, no matter how early the browser is
// told to start fetching it.
//
// None of that round-trip time can be eliminated without either bundling
// the site into the APK (a much bigger architectural change — would lose
// the "ship a fix without a new APK release" property this shell is
// built around) or loosening what the service worker caches (a real
// option, but reopens the exact incident the comment above describes,
// so it needs its own explicit decision, not a silent change here).
//
// What this component does instead: cover that unavoidable wait with a
// deliberate, branded animation — appears only inside the native app
// (Capacitor.isNativePlatform()), hands off seamlessly from the native
// splash screen (same #0B3B2E background as capacitor.config.ts's
// SplashScreen.backgroundColor and this file's own <meta theme-color>),
// and only fades away once the real page's fonts have actually finished
// loading (document.fonts.ready) — so the font-swap flash happens
// UNDER this overlay, never in view, instead of trying to race it.
const MIN_VISIBLE_MS = 2200
const MAX_WAIT_MS = 4000

export function AppIntro() {
  const [isNative, setIsNative] = useState(false)
  const [stage, setStage] = useState<'hidden' | 'showing' | 'leaving'>('hidden')

  useEffect(() => {
    let cancelled = false
    import('@capacitor/core').then(({ Capacitor }) => {
      if (cancelled || !Capacitor.isNativePlatform()) return
      setIsNative(true)
      setStage('showing')

      // Hand off from the native splash screen (held open by
      // launchAutoHide: false) the instant this overlay has actually
      // mounted and painted, so there is no gap where neither one is
      // covering the WebView.
      import('@capacitor/splash-screen').then(({ SplashScreen }) => SplashScreen.hide()).catch(() => {})

      const start = Date.now()
      const fontsReady = typeof document !== 'undefined' && 'fonts' in document
        ? document.fonts.ready
        : Promise.resolve()
      const timeout = new Promise<void>((resolve) => setTimeout(resolve, MAX_WAIT_MS))

      Promise.race([fontsReady, timeout]).then(() => {
        if (cancelled) return
        const elapsed = Date.now() - start
        const remaining = Math.max(0, MIN_VISIBLE_MS - elapsed)
        setTimeout(() => { if (!cancelled) setStage('leaving') }, remaining)
      })
    })
    return () => { cancelled = true }
  }, [])

  if (!isNative || stage === 'hidden') return null

  return (
    <div
      className={`fixed inset-0 z-[9999] flex flex-col items-center justify-center bg-[#0B3B2E] transition-opacity duration-500 ${stage === 'leaving' ? 'opacity-0 pointer-events-none' : 'opacity-100'}`}
      aria-hidden="true"
    >
      <div className="dp-intro-logo w-24 h-24 rounded-full overflow-hidden ring-2 ring-white/15 shadow-lg">
        <Image src="/icons/icon-512.png" alt="" width={96} height={96} className="w-full h-full object-cover" priority />
      </div>
      <p className="dp-intro-name mt-5 font-sans text-[26px] font-bold tracking-wide text-white">
        ڈھاب پڑی
      </p>
      <p className="dp-intro-credit mt-2 font-sans text-[12.5px] text-white/60 tracking-wide">
        Designed and developed by Rizwan Iqbal
      </p>
    </div>
  )
}
