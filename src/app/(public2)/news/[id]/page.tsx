import { createClient } from '@/lib/supabase/server'
import { notFound } from 'next/navigation'

// A published article rarely changes and isn't per-visitor -- this page is
// still cached for 5 minutes, but the real view count now comes from
// ViewPing below, which fires client-side on every real page load
// independent of this server-side cache.
export const revalidate = 300
import Link from 'next/link'
import { ArrowLeft } from 'lucide-react'
import { T } from '@/components/i18n/T'
import { ImageSlot2 } from '@/components/design2/ImageSlot2'
import { NewsComments } from '@/components/public/NewsComments'
import { NewsArticleBody } from '@/components/public/NewsArticleBody'
import { ViewPing } from '@/components/public/ViewPing'
import type { DonorBadgeTier } from '@/lib/donorBadges'

const categoryEmojis: Record<string, string> = {
  sports: '⚽', education: '🎓', health: '🩺', environment: '🌿', social: '🤝',
  announcement: '📢', event: '🎉', editorial: '✍️', poetry: '🖋️', blog: '📝',
}

export default async function NewsDetailPage({
  params,
}: {
  params: Promise<{ id: string }>
}) {
  const { id } = await params
  const supabase = await createClient()

  const { data: post } = await supabase
    .from('news_posts')
    .select('*')
    .eq('id', id)
    .eq('is_published', true)
    .single()

  if (!post) notFound()

  // Donor-authored posts (migration 312) carry their author's badge.
  let authorBadge: DonorBadgeTier | null = null
  if (post.submitted_by_portal_user_id) {
    const { data } = await supabase.rpc('donor_badge_tier', { p_portal_user_id: post.submitted_by_portal_user_id })
    authorBadge = (data ?? null) as DonorBadgeTier | null
  }

  // Real gap, 2026-12-09: this page showed the raw English category key
  // (post.category) with no translation at all, same bug the /news list
  // page had — fixed there via post_categories.label_ur (migration 1002),
  // fixed here the same way.
  const { data: category } = post.category
    ? await supabase.from('post_categories').select('label_en, label_ur, icon').eq('key', post.category).maybeSingle()
    : { data: null }

  return (
    <div className="max-w-[1200px] mx-auto py-10">
      <ViewPing contentType="news_post" contentId={post.id} />
      {/* Back link */}
      <Link
        href="/news"
        className="inline-flex items-center gap-2 text-dp2-primary-dark font-sans text-[15px] font-semibold tracking-[0.05em] hover:underline mb-8"
      >
        <ArrowLeft size={16} />
        <T k="x.backToNews" />
      </Link>

      <article className="max-w-3xl mx-auto">
        {/* Cover area — doesn't need the language split, stays here */}
        <div className="relative w-full h-48 md:h-80 rounded-xl overflow-hidden flex items-center justify-center mb-6 md:mb-8 bg-dp2-surface">
          {post.cover_image_url ? (
            <ImageSlot2 src={post.cover_image_url} sizes="(min-width: 768px) 800px, 100vw" priority />
          ) : (
            <span className="text-[64px] md:text-[80px]">
              {categoryEmojis[post.category ?? ''] ?? '📰'}
            </span>
          )}
        </div>

        <NewsArticleBody post={post} category={category} authorBadge={authorBadge} />

        <NewsComments newsPostId={post.id} />
      </article>
    </div>
  )
}
