import type { NextConfig } from "next";

const isDev = process.env.NODE_ENV === "development";

// Security retest item A4, 2026-12-27: Report-Only for now (not enforcing) --
// visibility first, a later pass tightens this and flips it to enforcing.
// 'unsafe-inline' on script-src is required because src/proxy.ts has no
// nonce plumbing: without it, every Next.js RSC/hydration inline <script>
// tag (not just the one hand-written inline script in app/layout.tsx) would
// violate the policy and spam reports. 'unsafe-eval' is dev-only -- React's
// dev-mode error-stack reconstruction needs it; production React/Next.js
// don't call eval (confirmed via node_modules/next/dist/docs's own CSP
// guide). style-src needs 'unsafe-inline' too: this app uses plenty of
// React inline `style={{...}}` props, which render as inline style=""
// attributes and are governed by style-src, same as <style> tags.
const cspHeader = `
  default-src 'self';
  script-src 'self' 'unsafe-inline'${isDev ? " 'unsafe-eval'" : ""};
  style-src 'self' 'unsafe-inline';
  img-src 'self' data: blob: https://*.supabase.co https://lh3.googleusercontent.com https://server.arcgisonline.com https://i.ytimg.com;
  font-src 'self' data:;
  connect-src 'self' https://*.supabase.co wss://*.supabase.co;
  frame-src 'self' https://www.youtube-nocookie.com https://www.youtube.com https://embed.windy.com;
  frame-ancestors 'none';
  object-src 'none';
  base-uri 'self';
  form-action 'self' https://payments.jazzcash.com.pk https://sandbox.jazzcash.com.pk https://easypay.easypaisa.com.pk https://easypaystg.easypaisa.com.pk;
`
  .replace(/\s{2,}/g, " ")
  .trim();

const securityHeaders = [
  { key: "Content-Security-Policy-Report-Only", value: cspHeader },
  // Enforcing now (not report-only) -- confirmed nothing embeds this site in
  // an iframe anywhere; the app's own iframes (YouTube/Windy embeds, see
  // frame-src above) are this site embedding others, which this header
  // doesn't affect.
  { key: "X-Frame-Options", value: "DENY" },
  { key: "X-Content-Type-Options", value: "nosniff" },
  { key: "Referrer-Policy", value: "strict-origin-when-cross-origin" },
  // geolocation: live GPS tracking ("catch this ride"); camera: QR/barcode
  // scanning (BarcodeScannerModal, @zxing/browser) -- both same-origin uses
  // only, never iframed from elsewhere. microphone: unused, locked to none.
  {
    key: "Permissions-Policy",
    value: "geolocation=(self), camera=(self), microphone=()",
  },
  // No `preload` -- that's a separate, hard-to-reverse decision (submission
  // to browsers' built-in preload lists), not part of this item.
  {
    key: "Strict-Transport-Security",
    value: "max-age=63072000; includeSubDomains",
  },
];

const nextConfig: NextConfig = {
  async headers() {
    return [{ source: "/(.*)", headers: securityHeaders }];
  },
  // Dev-only: lets the HMR websocket connect when the dev server is reached
  // via 127.0.0.1 (e.g. `adb reverse` tunneling a connected phone's Chrome
  // to this machine's dev server) instead of "localhost" — otherwise
  // Turbopack's dev client keeps retrying/reloading forever, which looked
  // like a real hydration failure (infinite loading spinner) until this
  // was traced to the blocked-origin warning in the server's own log.
  allowedDevOrigins: ['127.0.0.1'],
  // /accounts was renamed to /marketplace, 2026-09-27 — the marketplace
  // rewrite (phase 5) had already repurposed the route's content, but the
  // URL itself still said "accounts" everywhere (nav, homepage links, the
  // committee-note feature-link picker). Old bookmarks/shared links still
  // need to land somewhere real.
  async redirects() {
    return [
      { source: '/accounts', destination: '/marketplace', permanent: true },
    ]
  },
  images: {
    // Every upload in this app gets a unique timestamped filename and
    // nothing is ever overwritten in place (see components/admin/*Upload),
    // so a given image URL never changes content. Keeping each resized copy
    // for 30 days instead of the 4-hour default means a photo is optimized
    // once, not again for whoever happens to visit after the cache lapsed
    // -- the "some photos show instantly, some take ages" pattern on the
    // committee and project pages.
    minimumCacheTTL: 2592000,
    remotePatterns: [
      {
        protocol: 'https',
        hostname: '*.supabase.co',
      },
      {
        protocol: 'https',
        hostname: 'lh3.googleusercontent.com',
      },
    ],
  },
};

export default nextConfig;
