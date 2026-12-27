// A3, Dec 27 deep retest: every rate-limit/OTP route in this codebase
// used to take the caller's IP from the first value of x-forwarded-for,
// falling back to x-real-ip. On Vercel, x-forwarded-for is the raw
// proxy chain -- a client can set that header itself before it ever
// reaches Vercel's edge, so ".split(',')[0]" can just be whatever the
// caller put there, not the real client IP. x-vercel-forwarded-for is
// the one Vercel's edge sets itself and a client cannot override; x-
// real-ip is also edge-set. Bare x-forwarded-for stays only as a last
// resort for local dev, where neither Vercel header exists at all.
export function getRequestIp(req: Request): string | null {
  const h = req.headers
  return h.get('x-vercel-forwarded-for')?.split(',')[0]?.trim()
    || h.get('x-real-ip')?.trim()
    || h.get('x-forwarded-for')?.split(',')[0]?.trim()
    || null
}
