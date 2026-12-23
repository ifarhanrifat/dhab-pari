import type { Metadata, Viewport } from "next";
import { cache } from "react";
import { Inter, Noto_Nastaliq_Urdu, Noto_Naskh_Arabic } from "next/font/google";
import { Geist_Mono } from "next/font/google";
import { Toaster } from "sonner";
import { FloatingWhatsAppButton } from "@/components/layout/FloatingWhatsAppButton";
import { PwaProvider } from "@/components/layout/PwaProvider";
import { AppIntro } from "@/components/layout/AppIntro";
import { NativePushNavigator } from "@/components/layout/NativePushNavigator";
import { DriverPendingRequestGate } from "@/components/mobility/DriverPendingRequestGate";
import { PullToRefresh } from "@/components/layout/PullToRefresh";
import { AppUpdateRequiredModal } from "@/components/layout/AppUpdateRequiredModal";
import { LocaleProvider } from "@/lib/i18n/LocaleProvider";
import { SiteProvider } from "@/components/layout/SiteProvider";
import { FloatingDockProvider } from "@/components/layout/FloatingDockContext";
import { getPublicSiteContext } from "@/lib/publicSite";
import { getEffectiveTenantId } from "@/lib/tenant";
import { createClient } from "@/lib/supabase/server";
import { SITE } from "@/lib/constants";
import "./globals.css";

// Memoized per request (React's cache(), the standard App Router pattern
// for sharing one async result between generateMetadata() and the page
// body) — both need the same tenant's identity, and this is the one
// place it's resolved, so it's only ever fetched once per request
// regardless of how many call sites ask for it.
const resolveSite = cache(async () => {
  const supabase = await createClient();
  const tenantId = await getEffectiveTenantId(supabase);
  return getPublicSiteContext(supabase, tenantId);
});

// Phase 1 of the card-based redesign, 2026-10-12: Source Sans 3 (body)
// and Playfair Display (headings) replaced with Inter for both -- the
// new design's own font choice -- feeding the SAME --font-source-sans
// CSS variable both font-sans and font-heading already resolved to
// (globals.css), so every existing font-sans/font-heading class picks
// it up with no call-site changes. Nastaliq is used both for prose/
// printed documents and (per a later revert) UI chrome; Naskh is only
// for the Quran verse.
const inter = Inter({
  variable: "--font-source-sans",
  subsets: ["latin"],
  weight: ["400", "500", "600", "700", "800"],
});

// Nastaliq is preloaded (unlike Naskh/mono below) because the 2026-12-03
// revert (globals.css, --font-urdu-ui) made it the main Urdu UI font on
// every page, not just printed receipts/documents. With preload:false,
// next/font's default font-display:swap meant the browser rendered Urdu
// text in the system fallback font (visually close to the old,
// pre-revert Noto Sans Arabic) on first paint, then swapped to the real
// Nastaliq webfont once it finished downloading a moment later — a real
// flash-of-old-font reported live. Preloading puts the font file in a
// <link rel="preload"> in <head> so it's fetched in parallel with the
// page instead of discovered after layout, closing that window.
//
// subsets lists only "latin" deliberately -- "arabic" is this font's own
// default subset per next/font's Google Fonts data and is always included
// regardless of what's listed here (verified: adding it explicitly to this
// array produces byte-identical generated @font-face rules). Listing it
// again would be a no-op, not a fix for anything.
const notoNastaliq = Noto_Nastaliq_Urdu({
  variable: "--font-noto-nastaliq",
  subsets: ["latin"],
  weight: ["400", "700"],
  preload: true,
});

// preload: false on these two -- each is still used on only a few screens
// (Naskh: the homepage ayah; mono: account codes), so by default next/font
// preloads every font on every page, so a phone on a slow connection
// downloaded all of them before anything rendered. They still load
// (font-display: swap) the moment a page actually uses them.

// Quranic Arabic uses a Naskh-style script (proper for a Mushaf quotation),
// not Nastaliq (that's the Urdu calligraphic style used everywhere else on
// this site) — a separate font, only for the homepage ayah banner.
const notoNaskhArabic = Noto_Naskh_Arabic({
  variable: "--font-noto-naskh",
  subsets: ["arabic"],
  weight: ["400", "700"],
  preload: false,
});

const geistMono = Geist_Mono({
  variable: "--font-geist-mono",
  subsets: ["latin"],
  preload: false,
});

// SITE.domain stays a deployment-wide constant deliberately — every
// tenant is reached through the same dhabpari.com domain (subdomain-
// resolved), so metadataBase never varies per tenant the way the title/
// description text does.
export async function generateMetadata(): Promise<Metadata> {
  const site = await resolveSite();
  return {
    title: {
      default: site.fullName,
      template: `%s | ${site.name}`,
    },
    description: site.location
      ? `Official portal for ${site.fullName}, ${site.location}.`
      : `Official portal for ${site.fullName}.`,
    metadataBase: new URL(`https://${SITE.domain}`),
    openGraph: {
      siteName: site.fullName,
      locale: "en_US",
      type: "website",
    },
    // iOS ignores the web manifest's icons and display mode — these are the
    // only things that make an installed home-screen app look right on iPhone.
    appleWebApp: {
      capable: true,
      title: site.name,
      statusBarStyle: "black-translucent",
    },
    icons: {
      icon: [{ url: "/icons/favicon-32.png", sizes: "32x32", type: "image/png" }],
      apple: [{ url: "/icons/apple-touch-icon.png", sizes: "180x180", type: "image/png" }],
    },
    other: {
      // Next emits the modern `mobile-web-app-capable`, which only iOS 15.4+
      // honours. Plenty of phones in the village will be older than that, and
      // without this legacy tag those launch in a Safari window with the address
      // bar instead of full-screen. Harmless duplication on new devices.
      "apple-mobile-web-app-capable": "yes",
    },
  };
}

// Colours the Android status bar / iOS notch area to match the site header
// so the installed app doesn't show a white strip above the green header.
// viewportFit: 'cover' is the other half of that — without it iOS never
// extends the page under the notch/home-indicator area at all, so every
// env(safe-area-inset-*) value silently reads 0 and a fixed bottom bar
// (BottomNav) sits flush against the very edge of the screen instead of
// clearing the home-indicator gesture strip, which is what "the page
// isn't displaying full" looks like on an iPhone.
// maximumScale/userScalable explicit rather than left to Next's defaults --
// a real ask, 2026-09-28: reports/statements need to be pinch-zoomable to
// read small print-density text (see globals.css's print font-size
// reduction), and without an explicit maximumScale some mobile browsers'
// own default viewport heuristics can still end up capping zoom on a page
// that never opted into it either way.
export const viewport: Viewport = {
  themeColor: "#0B3B2E",
  viewportFit: "cover",
  maximumScale: 5,
  userScalable: true,
};

export default async function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  const site = await resolveSite();
  return (
    <html
      // Matches LocaleProvider's own initial state (useState<Locale>('ur')),
      // not hardcoded "en" as this line used to read. Real bug found live,
      // 2026-12-04: the server already renders Urdu TEXT by default (that
      // provider default), but this attribute said "en" until client JS
      // hydrated and a useEffect corrected it a moment later -- every
      // html[lang='ur'] rule in globals.css (font-size tables, line-height,
      // the whole Urdu correction system) plus the browser's own locale-
      // aware font substitution for Arabic-script glyphs don't apply until
      // that attribute is right, so every load showed an uncorrected/wrong-
      // font render of the Urdu text for about a second, then snapped to
      // the right one the instant hydration ran. Safe to match now because
      // `dir` is a separate, independently hardcoded attribute below (see
      // its own comment) -- this was never actually an RTL-mirroring risk.
      lang="ur"
      // Written on the server so the very first paint is left-to-right. The
      // locale provider updates `lang` for the font, but no longer touches
      // `dir` — an earlier build did, and a browser holding that bundle could
      // leave the shell rotated with the sidebar stranded on the right.
      dir="ltr"
      className={`${inter.variable} ${notoNastaliq.variable} ${notoNaskhArabic.variable} ${geistMono.variable} h-full antialiased`}
    >
      <head>
        {/* Blocking on purpose — must run during HTML parsing, before
            <body> (and the real page content inside it) is even reached,
            let alone painted. window.Capacitor is injected by Capacitor's
            own addDocumentStartJavaScript before any page content loads
            at all (confirmed: capacitor.config.ts's own comment on that
            exact mechanism), so this is reliably set in time for
            globals.css's `html:not(.dp-native) .dp-app-intro` rule to
            gate AppIntro's very first paint — not a useEffect, which
            runs after hydration, after the real page has already
            painted once (the actual bug reported live: the real page
            flashed up first, the intro caught up a moment later).
            sessionStorage's dp_intro_shown is the other real bug
            reported live: navigating between the public site/portal/
            admin sections (any hard navigation, not just a true app
            cold start) re-ran this layout and showed the intro again
            every time. sessionStorage survives from page load to page
            load within the same running app process but is gone on the
            next true cold start, which is exactly the "once per app
            open" boundary asked for — AppIntro.tsx sets this the
            instant it actually decides to show, not only once the
            animation finishes, so navigating away mid-animation still
            counts as shown. */}
        <script
          dangerouslySetInnerHTML={{
            __html: `(function(){try{if(window.Capacitor&&window.Capacitor.isNativePlatform&&window.Capacitor.isNativePlatform()&&!sessionStorage.getItem('dp_intro_shown')){document.documentElement.classList.add('dp-native');}}catch(e){}})();`,
          }}
        />
      </head>
      <body className="min-h-full flex flex-col">
        {/* Covers the native app's cold-start wait with a branded
            animation instead of a blank/black WebView — see its own
            header comment for the full analysis. Mounted unconditionally
            (true app root); it renders nothing at all outside the
            native app. */}
        <AppIntro />
        {/* Wraps everything — public site, portal and admin — so a committee
            member who reads Urdu gets Urdu wherever they are, not only on the
            public pages. The provider also sets lang/dir on <html>, which is
            what makes the logical CSS properties mirror the whole layout. */}
        <SiteProvider site={site}>
        <LocaleProvider>
        <FloatingDockProvider>
        <PullToRefresh />
        {children}
        <PwaProvider />
        <NativePushNavigator />
        {/* True app root, not just /portal/(dashboard) — see its own
            header comment for why this had to move here: a driver
            browsing the public site (outside the portal account) was
            getting no popup at all, since this component simply didn't
            exist in that page's tree before. */}
        <DriverPendingRequestGate />
        <FloatingWhatsAppButton />
        </FloatingDockProvider>
        </LocaleProvider>
        </SiteProvider>
        <AppUpdateRequiredModal />
        <Toaster
          position="top-center"
          richColors
          closeButton
          containerAriaLabel="اطلاعات"
          className="dp-toaster-center"
          toastOptions={{
            duration: 3500,
            closeButtonAriaLabel: 'بند کریں',
            classNames: {
              toast: 'dp-toast',
              title: 'dp-toast-title',
            },
          }}
        />
      </body>
    </html>
  );
}
