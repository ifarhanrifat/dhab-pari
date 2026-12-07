'use client'
import Link from 'next/link'
import type { QuickTile } from './QuickTilesBelt'

// Real report, 2026-12-07: the original template's continuously
// auto-scrolling belt (QuickTilesBelt) hid more than half of these 20
// tiles off-screen at any moment — a visitor comparing against a
// reference design that shows every shortcut at once (a static grid)
// pointed out that our own most-used features (jobs, blood donors,
// the village job board) were exactly the ones easy to miss. Same
// per-tile look (icon chip + label) QuickTilesBelt already used, just
// laid out as a plain wrapping grid instead of an animated strip, so
// every tile is visible on load with no swipe/wait required.
export function QuickTilesGrid({ tiles }: { tiles: QuickTile[] }) {
  return (
    <div className="grid grid-cols-4 lg:grid-cols-8 gap-2">
      {tiles.map((tile, i) => {
        const inner = (
          <>
            <span className={`w-9 h-9 rounded-[10px] flex items-center justify-center shrink-0 ${tile.tint}`}><tile.emoji size={17} /></span>
            <span className="text-[10.5px] font-semibold text-center leading-tight w-full line-clamp-2">{tile.label}</span>
          </>
        )
        const cls = "bg-white border border-dp2-card-border rounded-2xl py-3 px-1.5 flex flex-col items-center gap-1.5"
        return tile.href ? (
          <Link key={i} href={tile.href} className={cls}>{inner}</Link>
        ) : (
          <button key={i} onClick={tile.action} className={`${cls} cursor-pointer`}>{inner}</button>
        )
      })}
    </div>
  )
}
