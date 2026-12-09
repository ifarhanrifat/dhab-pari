'use client'

// A one-line prompt on the portal dashboard — the page every portal user
// (driver, rider, donor) actually lands on repeatedly — pointing to the
// native Android app.
//
// Rizwan reported not seeing this at all and asked for it visible
// unconditionally ("make it visible for any condition") — this used to be
// hidden on iOS, inside the native app itself, and permanently per-device
// once dismissed once (localStorage), any of which could explain that
// report. All three gates were removed on his explicit request.
//
// Real report, 2026-12-09, the opposite problem: "I already installed the
// app but that notification still appears." The native-app gate (removed
// above) is the one that actually matters here — someone already running
// this page *inside* the native Android app obviously has it installed,
// so telling them to download it is simply wrong, not a preference either
// way. Restored just that one check (Capacitor.isNativePlatform(), the
// same detection every other native-aware file in this app already uses)
// — iOS visibility and no-persistent-dismiss both stay exactly as asked.
import { useEffect, useState } from 'react'
import { Download, X, Smartphone, Share } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { APK_DOWNLOAD_URL } from '@/lib/appDownload'

export function DownloadAppBanner() {
  const { t, isUrdu } = useLocale()
  const [show, setShow] = useState(true)
  // Real report, 2026-09-25: this banner offered an Android APK to every
  // visitor, iPhone included — a download that does nothing on iOS. Same
  // detection PwaProvider.tsx already uses for its own iOS hint (kept
  // separate rather than shared: that one is a floating, dismiss-for-weeks
  // banner; this is the always-visible dashboard prompt, different enough
  // UI that duplicating the ~3 lines of detection was simpler than forcing
  // one component to serve both shapes).
  const [isIos, setIsIos] = useState(false)
  const [isNative, setIsNative] = useState(false)

  useEffect(() => {
    const ua = window.navigator.userAgent
    setIsIos(/iPad|iPhone|iPod/.test(ua) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1))
    import('@capacitor/core').then(({ Capacitor }) => setIsNative(Capacitor.isNativePlatform()))
  }, [])

  if (!show || isNative) return null

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'} className="flex items-start gap-3 bg-dp-secondary-container/40 border border-dp-secondary/25 rounded-lg px-4 py-3 mb-6 flex-wrap">
      <div className="shrink-0 w-9 h-9 rounded-full bg-dp-secondary text-white flex items-center justify-center"><Smartphone size={17} /></div>
      {isIos ? (
        <>
          <div className="min-w-0 flex-1">
            <p className="font-sans text-[13.5px] font-bold text-dp-on-surface">{t('y.addHomeScreen')}</p>
            <p className="font-sans text-[11.5px] text-dp-on-surface-variant leading-relaxed mt-0.5">{t('y.iosNoAppNeeded')}</p>
            <ol className="mt-1.5 space-y-0.5 font-sans text-[11.5px] text-dp-on-surface-variant list-decimal ps-4">
              <li>{t('y.iosStep1')} <Share size={11} className="inline align-[-1px] ms-0.5" /></li>
              <li>{t('y.iosStep2')}</li>
              <li>{t('y.iosStep3')}</li>
            </ol>
          </div>
        </>
      ) : (
        <>
          <div className="min-w-0 flex-1">
            <p className="font-sans text-[13.5px] font-bold text-dp-on-surface">{t('p.downloadAppTitle')}</p>
            <p className="font-sans text-[11.5px] text-dp-on-surface-variant">{t('p.downloadAppHint')}</p>
          </div>
          <a href={APK_DOWNLOAD_URL} download className="shrink-0 flex items-center gap-1.5 px-3 py-2 rounded-lg font-sans text-[12.5px] font-bold cursor-pointer bg-dp-secondary text-white hover:bg-dp-primary transition-colors">
            <Download size={13} /> {t('p.downloadAppBtn')}
          </a>
        </>
      )}
      <button onClick={() => setShow(false)} className="shrink-0 text-dp-on-surface-variant hover:text-dp-on-surface cursor-pointer p-1"><X size={14} /></button>
    </div>
  )
}
