'use client'

// Real bug, 2026-12-09: the server page used to print title+title_ur and
// content+content_ur stacked one after another, always, regardless of
// site language — every article read as if it were posted twice, once
// per language. The list page (/news) already picks one language per
// the site's display_language setting; this pulls the same logic into a
// client component (useLocale needs 'use client', which the server page
// that fetches the post can't be) so the detail page finally matches.

import { Calendar, User, Eye } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { DonorBadge } from '@/components/public/DonorBadge'
import type { DonorBadgeTier } from '@/lib/donorBadges'

interface Post {
  title: string; title_ur: string | null; content: string; content_ur: string | null
  category: string | null; author: string; views: number; published_at: string | null
}
interface CategoryInfo { label_en: string; label_ur: string | null; icon: string | null }

const categoryColors: Record<string, { bg: string; text: string }> = {
  sports: { bg: 'bg-emerald-100', text: 'text-emerald-700' },
  education: { bg: 'bg-blue-100', text: 'text-blue-700' },
  health: { bg: 'bg-rose-100', text: 'text-rose-700' },
  environment: { bg: 'bg-green-100', text: 'text-green-700' },
  social: { bg: 'bg-purple-100', text: 'text-purple-700' },
  announcement: { bg: 'bg-amber-100', text: 'text-amber-700' },
  event: { bg: 'bg-indigo-100', text: 'text-indigo-700' },
  editorial: { bg: 'bg-slate-100', text: 'text-slate-700' },
  poetry: { bg: 'bg-fuchsia-100', text: 'text-fuchsia-700' },
  blog: { bg: 'bg-cyan-100', text: 'text-cyan-700' },
}

function formatDate(dateStr: string | null) {
  if (!dateStr) return ''
  return new Date(dateStr).toLocaleDateString('en-US', { weekday: 'long', month: 'long', day: 'numeric', year: 'numeric' })
}

export function NewsArticleBody({ post, category, authorBadge }: { post: Post; category: CategoryInfo | null; authorBadge: DonorBadgeTier | null }) {
  const { t, isUrdu } = useLocale()
  const colors = categoryColors[post.category ?? ''] ?? { bg: 'bg-dp2-surface', text: 'text-dp2-primary-dark' }
  const title = (isUrdu && post.title_ur) || post.title
  const content = (isUrdu && post.content_ur) || post.content
  const categoryLabel = category ? ((isUrdu && category.label_ur) || category.label_en) : post.category

  return (
    <>
      <span className={`inline-block text-[11.5px] font-bold uppercase tracking-widest font-sans px-3 py-1 rounded-full mb-4 ${colors.bg} ${colors.text}`}>
        {category?.icon ? `${category.icon} ` : ''}{categoryLabel}
      </span>

      <h1 dir="auto" className="text-start font-heading text-[20px] md:text-[28px] font-bold leading-snug text-dp2-primary mb-5">
        {title}
      </h1>

      <div className="flex flex-wrap items-center gap-x-4 gap-y-2 text-slate-500 text-[13px] font-sans font-semibold mb-6 pb-6 md:mb-8 md:pb-8 border-b border-dp2-card-border">
        <span className="flex items-center gap-1">
          <Calendar size={15} />
          {formatDate(post.published_at)}
        </span>
        <span className="flex items-center gap-1">
          <User size={15} />
          {post.author}
          <DonorBadge tier={authorBadge} size="sm" iconOnly />
        </span>
        <span className="flex items-center gap-1">
          <Eye size={15} />
          {post.views} {t('x.views')}
        </span>
      </div>

      <div className="prose-dp">
        {content.split('\n').map((paragraph: string, i: number) => (
          <p key={i} dir="auto" className="text-start text-slate-800 font-sans text-[15px] leading-relaxed mb-4" style={isUrdu ? { fontFamily: 'var(--font-urdu-ui)', lineHeight: '1.7' } : undefined}>
            {paragraph}
          </p>
        ))}
      </div>
    </>
  )
}
