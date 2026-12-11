import { NextResponse } from 'next/server'
import { APK_DOWNLOAD_URL, APK_VERSION } from '@/lib/appDownload'

// Real bug found live, 2026-12-11: a re-uploaded APK (correct bytes,
// confirmed checksum-identical to the local build) still downloaded as
// a .zip on a real device even after the Supabase object's own
// Content-Type was fixed and reverified multiple times, and after the
// user cleared every local/app-level cache. The Storage object had no
// Content-Disposition header at all -- some Android browsers, lacking
// an explicit attachment filename+type, fall back to sniffing the raw
// bytes to decide how to save a download, and an APK's first bytes are
// a standard ZIP signature (an APK genuinely is a ZIP container), so it
// gets saved as one. This proxies the real file through our own route
// so both headers are always set explicitly and correctly here,
// independent of whatever Supabase Storage's own metadata ends up
// being on any future re-upload.
export async function GET() {
  const upstream = await fetch(APK_DOWNLOAD_URL, { cache: 'no-store' })
  if (!upstream.ok || !upstream.body) {
    return NextResponse.json({ error: 'APK not found' }, { status: 502 })
  }
  return new NextResponse(upstream.body, {
    headers: {
      'Content-Type': 'application/vnd.android.package-archive',
      'Content-Disposition': `attachment; filename="dhab-pari-v${APK_VERSION}.apk"`,
      'Cache-Control': 'no-store',
    },
  })
}
