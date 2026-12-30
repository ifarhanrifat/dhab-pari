'use client'

// Live camera barcode reader — a fundamentally different interaction
// from the AI photo-scan buttons elsewhere in the shop portal (Camera
// icon buttons): those take ONE snapshot and send it to Gemini; a
// barcode read needs a continuous decode loop over the live video feed
// until a code is actually found, since there's no way to know in
// advance which single frame will have the barcode in focus.
//
// @zxing/browser (pure JS/WASM, works in any modern browser — Safari's
// own native BarcodeDetector support is too inconsistent across iOS
// versions to rely on, and this app's iPhone users are web-only, see
// appDownload.ts) rather than the browser's native BarcodeDetector API,
// so one code path works identically on the native Android app's
// Chromium WebView and on Safari.
//
// Deliberately its own modal, not folded into the existing scan-photo
// <input type="file" capture> buttons — those are a single tap that
// hands off to the OS camera app/chooser; this needs to keep a live
// <video> element on screen while ZXing decodes frame after frame, so
// it has to own its own camera permission + stream lifecycle instead.
import { useEffect, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import { X, Loader2, Barcode, Flashlight, FlashlightOff } from 'lucide-react'
import { BrowserMultiFormatReader } from '@zxing/browser'
import type { IScannerControls } from '@zxing/browser'
import { useLocale } from '@/lib/i18n/LocaleProvider'

export function BarcodeScannerModal({ onDetected, onClose }: { onDetected: (code: string) => void; onClose: () => void }) {
  const { t } = useLocale()
  const videoRef = useRef<HTMLVideoElement>(null)
  const controlsRef = useRef<IScannerControls | null>(null)
  const [error, setError] = useState<string | null>(null)
  // H8, overnight order Dec 28: sk.barcodeCameraUnavailable already
  // says "type the barcode by hand instead" (and barcodeCameraDenied
  // always has that same option too, once a driver walks over to
  // settings and back) -- there was never actually a box to type it
  // into, just the sentence saying one existed.
  const [manualCode, setManualCode] = useState('')
  // Part E Stage E2, D4.3: "below it a ticket-code box with 'تلاش' and
  // a toggle for the flashlight" -- the manual-entry box above only
  // ever showed once the camera had already failed; this is its own,
  // always-visible companion box next to a working camera too, for a
  // ticket that's damp/torn/glared-out rather than fully unreadable.
  const [codeBoxValue, setCodeBoxValue] = useState('')
  const [torchOn, setTorchOn] = useState(false)
  const [torchSupported, setTorchSupported] = useState(false)

  useEffect(() => {
    let cancelled = false
    const reader = new BrowserMultiFormatReader()
    reader.decodeFromConstraints(
      { video: { facingMode: 'environment' } },
      videoRef.current ?? undefined,
      (result) => {
        // ZXing calls this callback every frame, even ones with no code
        // found (its own `err` param is just a plain "not found" on
        // those — expected, not a real failure) — only a genuine
        // `result` means an actual read.
        if (cancelled || !result) return
        controlsRef.current?.stop()
        onDetected(result.getText())
      }
    ).then((controls) => {
      controlsRef.current = controls
      // Torch support check: streamVideoCapabilitiesGet (same
      // @experimental surface switchTorch itself comes from) reports a
      // 'torch' capability only on a device/browser that actually
      // exposes one -- no point showing a button that would silently
      // do nothing on, say, a laptop webcam or most iOS Safari builds.
      try {
        const caps = controls.streamVideoCapabilitiesGet?.((t) => [t])
        if (caps && 'torch' in caps) setTorchSupported(true)
      } catch { /* experimental API, not present everywhere -- no torch button is the safe fallback */ }
      // A real leak found live: closing this modal before the very
      // first per-frame callback had fired left controlsRef.current
      // still null, so the cleanup below's `?.stop()` was a no-op —
      // getUserMedia's camera stream was never released. On Android
      // that's a real hardware lock: the OS camera can only be held by
      // one client, so the NEXT thing that tried to use it (the AI
      // photo-scan buttons' native camera intent) silently couldn't
      // open at all, for the rest of the session, not just this modal.
      // The resolved promise here fires as soon as the stream itself is
      // attached — well before any per-frame decode result — so it's
      // the one place guaranteed to eventually hold a real controls
      // reference; if the modal was already closed by the time this
      // resolves, stop it immediately instead of leaving it dangling.
      if (cancelled) controls.stop()
    }).catch((err) => {
      if (cancelled) return
      // The one real failure mode worth naming specifically: camera
      // permission refused. Everything else (no camera at all, etc.)
      // falls back to a plain message pointing at manual entry.
      const msg = err instanceof Error ? err.message : String(err)
      setError(/NotAllowedError|Permission/i.test(msg) ? t('sk.barcodeCameraDenied') : t('sk.barcodeCameraUnavailable'))
    })
    return () => {
      cancelled = true
      controlsRef.current?.stop()
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  const toggleTorch = async () => {
    try {
      await controlsRef.current?.switchTorch?.(!torchOn)
      setTorchOn((v) => !v)
    } catch {
      // @experimental per zxing's own types -- fails silently on a
      // device that advertised the capability but can't actually
      // drive it; the camera view itself still works either way.
    }
  }

  // No SSR-mount gate needed — this component only ever renders once a
  // parent screen flips a client-side "show scanner" state to true (a
  // button click), so `document` is always available by then.
  return createPortal(
    <div className="fixed inset-0 z-[100] bg-black flex flex-col">
      <div className="flex items-center justify-between px-4 py-3 text-white">
        <p className="font-sans text-[14px] font-semibold flex items-center gap-2"><Barcode size={18} /> {t('sk.scanBarcodeTitle')}</p>
        <div className="flex items-center gap-1">
          {/* D4.3: "a toggle for the flashlight" -- only shown once the
              stream itself reports a torch capability (checked above);
              no point offering a button that would silently do nothing. */}
          {!error && torchSupported && (
            <button onClick={toggleTorch} aria-label={t('sk.toggleFlashlightBtn')} className={`p-1.5 rounded-full cursor-pointer ${torchOn ? 'bg-white text-black' : ''}`}>
              {torchOn ? <FlashlightOff size={18} /> : <Flashlight size={18} />}
            </button>
          )}
          <button onClick={onClose} className="p-1.5 cursor-pointer"><X size={20} /></button>
        </div>
      </div>
      <div className="flex-1 relative flex items-center justify-center overflow-hidden">
        {error ? (
          <div className="flex flex-col items-center gap-3 px-8 w-full max-w-[320px]">
            <p className="text-white/90 font-sans text-[13px] text-center">{error}</p>
            <form onSubmit={(e) => { e.preventDefault(); if (manualCode.trim()) onDetected(manualCode.trim()) }} className="w-full flex flex-col gap-2">
              <input autoFocus value={manualCode} onChange={(e) => setManualCode(e.target.value)}
                placeholder={t('sk.barcodeManualPlaceholder')}
                className="w-full px-3 py-2.5 rounded-lg font-sans text-[14px] bg-white/10 border border-white/30 text-white placeholder:text-white/50 ltr-num" />
              <button type="submit" disabled={!manualCode.trim()} className="w-full py-2.5 rounded-lg font-sans text-[13px] font-bold bg-white text-black disabled:opacity-40 cursor-pointer">
                {t('sk.barcodeManualSubmitBtn')}
              </button>
            </form>
          </div>
        ) : (
          <>
            <video ref={videoRef} className="w-full h-full object-cover" muted playsInline />
            <div className="absolute inset-x-10 top-1/2 -translate-y-1/2 h-24 border-2 border-white/80 rounded-lg pointer-events-none" />
            <p className="absolute bottom-8 inset-x-4 text-center text-white/80 font-sans text-[12.5px]">{t('sk.scanBarcodeHint')}</p>
          </>
        )}
      </div>
      {!error && (
        <div className="flex flex-col gap-2 px-4 pb-4">
          <div className="flex items-center justify-center gap-2 py-1 text-white/60 font-sans text-[11px]"><Loader2 size={12} className="animate-spin" /> {t('sk.scanBarcodeSearching')}</div>
          {/* D4.3: "below it a ticket-code box with 'تلاش'" -- always
              available alongside a working camera, not just once the
              camera has already failed (that's the error-state manual
              box above, kept as-is for the no-camera-at-all case). */}
          <form onSubmit={(e) => { e.preventDefault(); if (codeBoxValue.trim()) onDetected(codeBoxValue.trim()) }} className="flex gap-2">
            <input value={codeBoxValue} onChange={(e) => setCodeBoxValue(e.target.value)} placeholder={t('sk.barcodeManualPlaceholder')}
              className="flex-1 px-3 py-2 rounded-lg font-sans text-[13px] bg-white/10 border border-white/30 text-white placeholder:text-white/50 ltr-num" />
            <button type="submit" disabled={!codeBoxValue.trim()} className="px-4 py-2 rounded-lg font-sans text-[12.5px] font-bold bg-white text-black disabled:opacity-40 cursor-pointer">
              {t('sk.ticketCodeSearchBtn')}
            </button>
          </form>
        </div>
      )}
    </div>,
    document.body
  )
}
