import { ImageResponse } from 'next/og'
import { createClient } from '@/lib/supabase/server'
import { getPublicSiteContext } from '@/lib/publicSite'
import { getEffectiveTenantId } from '@/lib/tenant'
import { T } from '@/components/i18n/T'
import { shapeUrduLines } from '@/lib/ogArabicShape'

// Next's opengraph-image convention only allows `alt` as a static string
// export (no per-request function) -- genuinely can't be made tenant-aware.
export const alt = `Village Project`
export const size = { width: 1200, height: 630 }
export const contentType = 'image/png'

const STATUS_LABEL: Record<string, string> = {
  upcoming: 'Open for Voting', announced: 'Awaiting Confirmation', ongoing: 'Ongoing',
  reviewing: 'Committee Reviewing', completed: 'Completed', rejected: 'Not Approved',
}

// Generated fresh per share (not a static upload) so it's always accurate —
// title, category, status, and budget baked right into the preview image,
// so the compulsory pre-vote info shows up even before someone clicks
// through. English/numeric only by design: Satori (the renderer behind
// next/og) has unreliable Arabic/Urdu shaping, so project titles etc. are
// assumed Latin-script here — the real on-page content is unaffected.
export default async function Image({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params
  const supabase = await createClient()
  const site = await getPublicSiteContext(supabase, await getEffectiveTenantId(supabase))
  const { data: project } = await supabase.from('projects')
    .select('title, display_name, category, budget_pkr, status, proposal_image_url, after_image_url, before_image_url').eq('id', id).maybeSingle()

  // This PNG is exactly what shows up as the link preview on WhatsApp/
  // Facebook — arguably the single most-seen surface a shared link has,
  // so it gets the same display_name (364) preference as everything else.
  //
  // Real report, 2026-09-25: an Urdu title rendered as disconnected,
  // reordered letters — Satori draws text exactly as given, with no
  // Arabic joining or bidi reordering of its own (see ogArabicShape.ts).
  // A single shapeUrdu() call fixed letter-joining but a LONG title that
  // wraps onto 2 lines still came out scrambled: reversing one long string
  // for RTL display only reads correctly on one line — Satori's own
  // (left-to-right) wrapping then breaks that already-reversed string at
  // the wrong point and the line ORDER ends up wrong too. shapeUrduLines()
  // wraps by word first, then shapes+reverses each line on its own, and
  // each line renders as its own row below. An already-Latin title passes
  // through as a single line, untouched.
  const rawTitle = project?.display_name || project?.title || 'Village Project'
  const isUrduTitle = /[؀-ۿ]/.test(rawTitle)
  const titleLines = isUrduTitle ? shapeUrduLines(rawTitle, 26) : [rawTitle]
  const category = (project?.category ?? 'project').toUpperCase()
  const budget = project?.budget_pkr ? `${Number(project.budget_pkr).toLocaleString()}` : null
  const statusLabel = STATUS_LABEL[project?.status ?? ''] ?? ''
  // Prefer a real submitted/documented photo over the generated card —
  // proposer's photo first, then staff-documented after/before progress shots.
  const photo = project?.proposal_image_url ?? project?.after_image_url ?? project?.before_image_url ?? null

  return new ImageResponse(
    (
      <div style={{ height: '100%', width: '100%', display: 'flex', flexDirection: 'column', background: '#0d3b2e', padding: 64, color: 'white', position: 'relative' }}>
        {photo && (
          // eslint-disable-next-line @next/next/no-img-element
          <img src={photo} alt="" width={size.width} height={size.height} style={{ position: 'absolute', inset: 0, width: '100%', height: '100%', objectFit: 'cover' }} />
        )}
        {photo && (
          <div style={{ position: 'absolute', inset: 0, display: 'flex', background: 'linear-gradient(to top, rgba(13,59,46,0.95), rgba(13,59,46,0.15) 55%, rgba(13,59,46,0.55))' }} />
        )}
        <div style={{ display: 'flex', alignItems: 'baseline', gap: 12, position: 'relative' }}>
          <div style={{ fontSize: 30, fontWeight: 700 }}>{site.name}</div>
          <div style={{ fontSize: 18, opacity: 0.7 }}>{site.shortCommittee}</div>
        </div>
        <div style={{ display: 'flex', marginTop: 'auto', flexDirection: 'column', position: 'relative' }}>
          <div style={{ display: 'flex', gap: 10, marginBottom: 24 }}>
            <div style={{ display: 'flex', background: '#2e7d32', padding: '8px 18px', borderRadius: 6, fontSize: 18, fontWeight: 700 }}>{category}</div>
            {statusLabel && <div style={{ display: 'flex', background: 'rgba(255,255,255,0.15)', padding: '8px 18px', borderRadius: 999, fontSize: 18, fontWeight: 600 }}>{statusLabel}</div>}
          </div>
          <div style={{ display: 'flex', flexDirection: 'column', maxWidth: 1000 }}>
            {titleLines.map((line, i) => (
              <div key={i} style={{ display: 'flex', fontSize: 56, fontWeight: 800, lineHeight: 1.15, justifyContent: isUrduTitle ? 'flex-end' : 'flex-start' }}>{line}</div>
            ))}
          </div>
          {budget && (
            <div style={{ display: 'flex', marginTop: 32, alignItems: 'baseline', gap: 14 }}>
              <div style={{ display: 'flex', fontSize: 22, opacity: 0.75, textTransform: 'uppercase', letterSpacing: 2 }}>Requested Budget</div>
              <div style={{ display: 'flex', fontSize: 42, fontWeight: 800, color: '#7fd99a' }}>{budget}</div>
            </div>
          )}
        </div>
      </div>
    ),
    { ...size }
  )
}
