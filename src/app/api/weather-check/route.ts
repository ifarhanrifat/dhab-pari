import { NextRequest, NextResponse } from 'next/server'
import { createAdminClient } from '@/lib/supabase/admin'
import { SITE } from '@/lib/constants'

// Called twice a day by the pg_cron job in migration 544 (trigger_weather_check(),
// fire-and-forget via pg_net — same pattern as dispatch_push_notification, 348).
// Same threshold as the /weather page's own on-page banner (rain >=70% or
// wind >=40 km/h, next 3 days) — one source of truth for "what counts as
// severe" would be nice, but the banner reads live client-side data and this
// reads a fresh server-side fetch, so the two constants are kept in sync by
// comment rather than shared code.
export async function POST(req: NextRequest) {
  const auth = req.headers.get('authorization')
  if (auth !== `Bearer ${process.env.PUSH_TRIGGER_SECRET}`) {
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 })
  }

  const url = `https://api.open-meteo.com/v1/forecast?latitude=${SITE.lat}&longitude=${SITE.lng}&daily=precipitation_probability_max,wind_speed_10m_max&timezone=auto&forecast_days=3`
  const res = await fetch(url)
  if (!res.ok) return NextResponse.json({ ok: false, note: 'weather fetch failed' }, { status: 502 })
  const data = await res.json()

  const days: { date: string; rainChance: number; windMax: number }[] = data.daily.time.map((d: string, i: number) => ({
    date: d,
    rainChance: data.daily.precipitation_probability_max[i] ?? 0,
    windMax: Math.round(data.daily.wind_speed_10m_max[i] ?? 0),
  }))
  const tripped = days.filter((d) => d.rainChance >= 70 || d.windMax >= 40)
  if (tripped.length === 0) return NextResponse.json({ ok: true, note: 'no severe weather' })

  const worst = tripped.reduce((a, b) => (b.rainChance > a.rainChance || b.windMax > a.windMax ? b : a))

  // Real ask, 2026-12-09: "from Thursday to Friday rain is expected" --
  // the old wording never said WHICH day(s) a forecast covers, just a
  // vague "heavy rain expected" with no date attached. Open-Meteo
  // already returns each day in order; tripped's first/last member is
  // the real covered range (a single day when only one trips).
  const WEEKDAYS_EN = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday']
  const WEEKDAYS_UR = ['اتوار', 'پیر', 'منگل', 'بدھ', 'جمعرات', 'جمعہ', 'ہفتہ']
  // Open-Meteo's daily.time strings are local-timezone dates (timezone=auto
  // above) in plain YYYY-MM-DD form -- parsing as UTC-midnight and reading
  // getUTCDay() avoids this server's own timezone shifting which weekday
  // a given date string lands on.
  const weekdayOf = (dateStr: string) => new Date(`${dateStr}T00:00:00Z`).getUTCDay()
  const firstDay = tripped[0]
  const lastDay = tripped[tripped.length - 1]
  const dayRangeEn = firstDay.date === lastDay.date
    ? WEEKDAYS_EN[weekdayOf(firstDay.date)]
    : `${WEEKDAYS_EN[weekdayOf(firstDay.date)]} to ${WEEKDAYS_EN[weekdayOf(lastDay.date)]}`
  const dayRangeUr = firstDay.date === lastDay.date
    ? WEEKDAYS_UR[weekdayOf(firstDay.date)]
    : `${WEEKDAYS_UR[weekdayOf(firstDay.date)]} سے ${WEEKDAYS_UR[weekdayOf(lastDay.date)]} تک`

  const partsEn: string[] = []
  const partsUr: string[] = []
  if (worst.rainChance >= 70) { partsEn.push(`heavy rain expected (${worst.rainChance}% chance)`); partsUr.push(`تیز بارش متوقع ہے (${worst.rainChance}% امکان)`) }
  if (worst.windMax >= 40) { partsEn.push(`strong winds expected (${worst.windMax} km/h)`); partsUr.push(`تیز ہوائیں متوقع ہیں (${worst.windMax} کلومیٹر فی گھنٹہ)`) }
  const bodyEn = `Weather alert for ${SITE.name}: from ${dayRangeEn}, ${partsEn.join(' and ')}. Please take precautions.`
  const bodyUr = `${SITE.nameUrdu ?? SITE.name} کے لیے موسمی انتباہ: ${dayRangeUr} ${partsUr.join(' اور ')}۔ براہ کرم احتیاط کریں۔`

  // Real ask, 2026-12-09: "it should disappear after Friday... or get a
  // fresh update directly from the forecast" -- end of the LAST severe
  // day (23:59:59 PKT = 18:59:59 UTC), not a flat 48h from whenever the
  // twice-daily cron happened to fire. The next cron run that still
  // finds severe weather creates a fresh alert anyway (a new calendar
  // day in weather_alerts_log's own dedupe key), so an expired belt row
  // naturally gets replaced by an up-to-date one, never stuck stale.
  const expiresAt = new Date(`${lastDay.date}T18:59:59Z`)

  const supabase = createAdminClient()
  const { data: alertId, error } = await supabase.rpc('broadcast_weather_alert', {
    p_body_en: bodyEn, p_body_ur: bodyUr, p_rain_chance: worst.rainChance, p_wind_kph: worst.windMax,
    // Hardcoded, same as SITE.lat/lng above -- this route's forecast
    // call is already specific to one village, not genuinely tenant-
    // generic, so the tenant it broadcasts to is pinned the same way.
    p_tenant_id: 'bf9e4815-4104-472a-ab32-114171b7e34d',
    p_expires_at: expiresAt.toISOString(),
  })
  if (error) return NextResponse.json({ ok: false, error: error.message }, { status: 500 })
  return NextResponse.json({ ok: true, sent: alertId != null, alertId })
}
