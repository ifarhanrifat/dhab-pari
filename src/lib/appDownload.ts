// Public download URL for the native Android app (APK) — uploaded to
// the existing public `attachments` Supabase Storage bucket (the same
// bucket other public files in this app already live in). See android/
// for the Capacitor project this gets built from, and CLAUDE.md/memory
// for the release-signing setup (dhabpari-release.keystore) —
// rebuilding requires JDK 21 (`JAVA_HOME=... ./gradlew assembleRelease`
// from android/), not whatever JDK is the machine's system default. Do
// a `clean` build after touching anything under node_modules/@capacitor
// (including scripts/patch-capacitor-camera.js's own postinstall patch)
// — Gradle's incremental build has been seen to silently keep a stale
// compiled copy of a capacitor-* module otherwise.
//
// The filename itself is now versioned (dhab-pari-v8.apk, not
// dhab-pari.apk?v=8) — a real report came back with a rebuilt,
// re-uploaded, hash-verified-fresh file still installing as the OLD
// version (Settings > Apps showed the previous versionName), on a link
// that had already been fetched before under the old ?v= number. A
// query-string cache-buster only works if whatever's in the middle
// actually keys its cache on the full URL including the query string —
// a mobile carrier's transparent proxy, a CDN edge tier, or the phone's
// own browser cache can all coalesce by path alone and silently ignore
// the query entirely. A genuinely new path can't hit any of those stale
// entries no matter how they key their cache, because nothing has ever
// fetched that exact path before. APK_VERSION must still match
// android/app/build.gradle's versionCode/versionName on every rebuild —
// bump all three together, and upload the new build to the new
// `app/dhab-pari-v${N}.apk` path rather than overwriting the old one.
// Exported (not just used locally) so AppUpdateRequiredModal.tsx can compare
// it against the currently-running native app's own build number
// (@capacitor/app's App.getInfo().build, the Android versionCode) — the
// only reliable "is this install out of date" signal there is, since a
// website has no access to installed-package info from outside the app.
export const APK_VERSION = 22
export const APK_DOWNLOAD_URL = `${process.env.NEXT_PUBLIC_SUPABASE_URL}/storage/v1/object/public/attachments/app/dhab-pari-v${APK_VERSION}.apk`
// Real bug, 2026-12-11: a device downloaded a byte-identical, correctly-
// content-typed APK as a .zip anyway -- the Storage object had no
// Content-Disposition header, and some Android browsers sniff the raw
// bytes (a ZIP signature, since an APK genuinely is one) to decide how
// to save a download when that header's missing. /api/download-apk
// proxies the real file and sets both headers explicitly itself, so
// this is what every download link should actually point at.
export const APK_PROXY_URL = '/api/download-apk'
