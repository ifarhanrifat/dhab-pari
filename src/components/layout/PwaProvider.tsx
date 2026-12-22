'use client'

import { useEffect, useState } from 'react'
import { usePathname } from 'next/navigation'
import { Download, X, Share } from 'lucide-react'
import { useSite } from '@/components/layout/SiteProvider'
import { useLocale } from '@/lib/i18n/LocaleProvider'

// Chrome/Edge/Android fire this so the site can show its own install button.
// Not in TypeScript's DOM lib yet, hence the local shape.
interface BeforeInstallPromptEvent extends Event {
  prompt: () => Promise<void>
  userChoice: Promise<{ outcome: 'accepted' | 'dismissed' }>
}

const DISMISS_KEY = 'dp_install_dismissed'
// iOS has no install button at all — this banner's iOS branch is a
// villager's *only* path to finding out Add to Home Screen exists. A
// permanent one-tap dismiss (like the Android button gets, where Chrome's
// own menu is still a fallback) would mean one curious tap of the ✕ loses
// that guidance forever. Instead it comes back after two weeks.
const IOS_DISMISS_KEY = 'dp_ios_hint_dismissed_at'
const IOS_RESURFACE_MS = 14 * 24 * 60 * 60 * 1000

export function PwaProvider() {
  const { t, isUrdu } = useLocale()
  const site = useSite()
  const [deferred, setDeferred] = useState<BeforeInstallPromptEvent | null>(null)
  const [showIosHint, setShowIosHint] = useState(false)
  const [iosNeedsSafari, setIosNeedsSafari] = useState(false)
  const [isIos, setIsIos] = useState(false)
  const [dismissed, setDismissed] = useState(true) // assume dismissed until localStorage is read (avoids a flash)
  const pathname = usePathname()

  // Never float this over a form someone is trying to fill in. On the admin
  // login it sat directly on top of the password field and the Sign In
  // button. Staff/portal auth screens are working surfaces, not places to
  // advertise the app — the service worker below still registers everywhere.
  //
  // Real overlap found live, 2026-12-23: this sits at bottom-36 on mobile
  // "to clear the bottom nav and the floating WhatsApp bubble" (see below),
  // but never accounted for DriverShuffleFloatingButton, which sits at that
  // exact same bottom-36/right-4 spot on /portal/drive — this full-width
  // banner covered it outright. FloatingWhatsAppButton already excludes
  // that same route for the same reason; this now matches.
  const suppressed = pathname?.startsWith('/admin') || pathname?.startsWith('/portal/login')
    || pathname?.startsWith('/portal/signup') || pathname?.startsWith('/portal/drive')

  useEffect(() => {
    if (!('serviceWorker' in navigator)) return

    // A service worker has no business running against a dev server. It used to
    // register everywhere, and its cache-first rule for /_next/static/ — safe in
    // production, where those filenames are content-hashed and immutable — served
    // dead HMR chunks in dev after every recompile. The resulting ChunkLoadError
    // made Next reload the page, which hit the same dead chunk, which reloaded
    // again: an endless refresh loop with nothing ever rendering.
    //
    // So: register only in production, and in dev actively tear down any worker
    // a previous run installed. Without that teardown a browser that already has
    // the old worker keeps looping no matter what this file says, because the
    // installed worker — not this code — is what answers the fetch.
    if (process.env.NODE_ENV !== 'production') {
      navigator.serviceWorker.getRegistrations()
        .then((regs) => Promise.all(regs.map((r) => r.unregister())))
        .then(() => (typeof caches !== 'undefined' ? caches.keys() : Promise.resolve([])))
        .then((keys) => Promise.all(keys.map((k) => caches.delete(k))))
        .catch(() => {})
      return
    }

    // Real ask: "5 minutes gone till you push the new update and it's still
    // not showing" — a new worker installing (see sw.js's skipWaiting() /
    // clients.claim()) doesn't do much good if the already-open page never
    // finds out and keeps running whatever JS it already loaded. This is
    // the standard fix: the moment a new worker actually takes control of
    // this page, reload once to pick it up.
    //
    // Real bug, caught live: controllerchange also fires on someone's very
    // FIRST visit with no worker installed yet at all — sw.js's own
    // clients.claim() makes the brand-new worker claim the page that's
    // still loading, which is a controllerchange with nothing to actually
    // reload onto. Without the hadController guard below this reloaded the
    // page unconditionally, and a reload mid-render on a page that hadn't
    // finished its first paint could itself trigger another claim/reload —
    // an actual loop, caught by watching the page reload itself 4 times in
    // under 2 seconds. Only a controllerchange where the page was ALREADY
    // controlled by something is a genuine new-version takeover worth
    // reloading for.
    let hadController = !!navigator.serviceWorker.controller
    let reloaded = false
    navigator.serviceWorker.addEventListener('controllerchange', () => {
      if (!hadController) { hadController = true; return }
      if (reloaded) return
      reloaded = true
      window.location.reload()
    })

    // Browsers already auto-check for a new sw.js on navigation, but
    // throttle how often — an app someone keeps open for a while (very much
    // the common case here) could otherwise go a long time before it next
    // checks on its own. An explicit check right after registering, and
    // again every few minutes while the app stays open, is what actually
    // gets a long-lived session onto a just-shipped fix in reasonable time
    // instead of whenever the browser's own schedule gets to it.
    let updateInterval: ReturnType<typeof setInterval> | undefined

    // Registered after load so it never competes with the first paint.
    //
    // Real ask, 2026-10-20: "after reinstalling the app it's now shown
    // the committee message... this bug should be cleared once for
    // all." Confirmed the page itself and sw.js are both served fully
    // uncacheable (checked live: `Cache-Control: no-store` on the page,
    // `max-age=0, must-revalidate` on sw.js) — so a reinstall fixing it
    // when nothing else did means something below the Fetch API was
    // holding a stale copy of sw.js itself: a device's underlying
    // WebView/browser disk cache serving an old sw.js to the update
    // check, which then (correctly, given what it was shown) decided
    // "no update" and kept running the old worker forever — the
    // 5-minute reg.update() loop below was comparing against stale
    // bytes the whole time, never actually a no-op.
    // `updateViaCache: 'none'` is the spec-level fix for exactly this:
    // it tells the browser to never use ANY http cache (not the
    // Service Worker's own, a layer below that) when fetching sw.js to
    // check for a new version — the only thing that provably prevents
    // this specific failure mode from ever recurring, rather than
    // another workaround that could be defeated the same way again.
    let activeReg: ServiceWorkerRegistration | null = null
    // The 5-minute interval above only matters if the app actually
    // stays open and foregrounded that long — Android suspends JS
    // timers in a backgrounded WebView, so for the far more common
    // case (open the app, glance at it, close it) that timer may never
    // fire even once in a whole session. Checking on every re-foreground
    // targets the exact moment a real person reopens the app instead.
    const onVisible = () => {
      if (document.visibilityState === 'visible') activeReg?.update().catch(() => {})
    }
    document.addEventListener('visibilitychange', onVisible)

    const onLoad = () => {
      navigator.serviceWorker.register('/sw.js', { updateViaCache: 'none' }).then((reg) => {
        activeReg = reg
        reg.update().catch(() => {})
        updateInterval = setInterval(() => reg.update().catch(() => {}), 5 * 60 * 1000)
      }).catch(() => {})
    }
    if (document.readyState === 'complete') onLoad()
    else window.addEventListener('load', onLoad)
    return () => {
      window.removeEventListener('load', onLoad)
      document.removeEventListener('visibilitychange', onVisible)
      if (updateInterval) clearInterval(updateInterval)
    }
  }, [])

  useEffect(() => {
    // Already installed and running standalone — nothing to prompt.
    const isStandalone = window.matchMedia('(display-mode: standalone)').matches
      || (window.navigator as Navigator & { standalone?: boolean }).standalone === true
    if (isStandalone) return

    // Real report, 2026-12-09: "I already installed the app but that
    // notification still appears... in the main webpage" -- a Capacitor
    // WebView doesn't report display-mode: standalone (that's a browser-
    // PWA concept, not a native-app one), so isStandalone above never
    // catches someone already using the real native Android app. Same
    // Capacitor.isNativePlatform() detection used everywhere else in this
    // app that needs to know "are we inside the native app right now."
    let cancelled = false
    import('@capacitor/core').then(({ Capacitor }) => {
      if (!cancelled && Capacitor.isNativePlatform()) setDismissed(true)
    })

    // iOS never fires beforeinstallprompt — there is no programmatic install
    // at all, the user must use Share → Add to Home Screen. Worse, only
    // *Safari* can install: Chrome/Firefox/Edge on iOS are all Safari's engine
    // in a different wrapper and cannot add to the home screen. This first
    // showed the hint only to iOS Safari, so someone browsing in Chrome on an
    // iPhone saw nothing at all and had no idea why. Now every iOS browser
    // gets a hint — and non-Safari ones are told to switch to Safari.
    const ua = window.navigator.userAgent
    const iosDetected = /iPad|iPhone|iPod/.test(ua) ||
      // iPadOS 13+ reports itself as desktop Safari; touch points give it away.
      (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1)
    setIsIos(iosDetected)

    // Two different dismiss rules: Android's install-button case has
    // Chrome's own menu as a permanent fallback, so a one-tap dismiss can
    // stay permanent. iOS has nothing else — dismissing loses the only
    // guidance this site ever gives, so it resurfaces after two weeks
    // instead of vanishing for good.
    if (iosDetected) {
      const dismissedAt = Number(localStorage.getItem(IOS_DISMISS_KEY) ?? 0)
      if (dismissedAt && Date.now() - dismissedAt < IOS_RESURFACE_MS) return
    } else {
      if (localStorage.getItem(DISMISS_KEY) === '1') return
    }
    setDismissed(false)

    const handler = (e: Event) => {
      e.preventDefault() // stop Chrome's own mini-infobar; we show our own button
      setDeferred(e as BeforeInstallPromptEvent)
    }
    window.addEventListener('beforeinstallprompt', handler)

    const isIosNonSafari = /CriOS|FxiOS|EdgiOS|OPiOS/.test(ua)
    if (iosDetected) {
      setShowIosHint(true)
      setIosNeedsSafari(isIosNonSafari)
    }

    return () => window.removeEventListener('beforeinstallprompt', handler)
  }, [])

  const dismiss = () => {
    if (isIos) localStorage.setItem(IOS_DISMISS_KEY, String(Date.now()))
    else localStorage.setItem(DISMISS_KEY, '1')
    setDismissed(true)
    setDeferred(null)
    setShowIosHint(false)
  }

  const install = async () => {
    if (!deferred) return
    await deferred.prompt()
    await deferred.userChoice
    // Either way the prompt is spent — Chrome won't re-fire it this session.
    dismiss()
  }

  if (suppressed) return null
  if (dismissed) return null
  if (!deferred && !showIosHint) return null

  return (
    // bottom-36 on mobile clears BOTH the bottom nav and the floating WhatsApp
    // bubble (which sits at bottom-20 right-4) — at bottom-20 this banner
    // covered the chat button completely.
    <div className="fixed inset-x-3 bottom-36 md:inset-x-auto md:right-6 md:bottom-24 md:w-[360px] z-[80] print:hidden">
      <div className="bg-dp-primary text-white rounded-xl shadow-2xl border border-white/10 p-4 flex items-start gap-3">
        <img src="/icons/icon-192.png" alt="" className="w-10 h-10 rounded-lg shrink-0 bg-white" />
        <div className="min-w-0 flex-1">
          <p className="font-sans text-[14px] font-bold leading-[20px]">Install {site.name}</p>
          {showIosHint ? (
            <>
              {iosNeedsSafari && (
                <p className={`font-sans text-[12.5px] text-white/75 mt-1 ${isUrdu ? 'leading-[21px]' : 'leading-[18px]'}`}>
                  {t('y.iosSwitchSafari')}
                </p>
              )}
              <ol className={`mt-1.5 space-y-1 font-sans text-[12.5px] text-white/90 list-decimal ps-4 ${isUrdu ? 'leading-[21px]' : 'leading-[18px]'}`}>
                <li>{t('y.iosStep1')} <Share size={12} className="inline align-[-1px] ms-0.5" /></li>
                <li>{t('y.iosStep2')}</li>
                <li>{t('y.iosStep3')}</li>
              </ol>
            </>
          ) : (
            <>
              <p className="font-sans text-[12.5px] text-white/75 leading-[18px] mt-1">
                Add it to your home screen for quick access to bills and donations.
              </p>
              <button
                onClick={install}
                className="mt-2.5 inline-flex items-center gap-1.5 bg-[#1D9E75] hover:bg-[#17835f] text-white px-3.5 py-1.5 rounded-lg font-sans text-[13px] font-semibold transition-all active:scale-95 cursor-pointer"
              >
                <Download size={14} /> {t('y.install')}
              </button>
            </>
          )}
        </div>
        <button onClick={dismiss} aria-label="Dismiss" className="text-white/50 hover:text-white shrink-0 cursor-pointer">
          <X size={18} />
        </button>
      </div>
    </div>
  )
}
