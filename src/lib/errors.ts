// Turns a raw Supabase/Postgres error into something a committee member can
// actually act on.
//
// Before this, 144 call sites passed the raw `error.message` straight to
// toast.error(), so a viewer who clicked Edit saw:
//   new row violates row-level security policy for table "consumers"
// which tells them nothing and looks like the app broke. The app's own
// RAISE EXCEPTION messages ("Only an admin can cancel a meeting.") are
// already written for humans, so those pass through untouched — this only
// rewrites the machine-generated ones.
//
// Urdu: an optional third argument. A driver on the adda/vehicle-marketplace
// pages sees these RAISE EXCEPTION messages constantly (check-in geofence,
// operating hours, seat limits...) and the app is otherwise fully bilingual
// there — an English-only alert in the middle of an Urdu screen reads as
// broken. ADDA_TRANSLATIONS below is a curated table for that specific
// cluster of messages (adda_check_in/mark_departed/pass_turn/claim_front/
// leave_queue, book_adda_seat, adda_update_seats, the trip-offer/live-share
// RPCs, propose/respond_trip_fare) — not a general SQL-message-to-Urdu
// pipeline. A message outside this table still falls back to its English
// text rather than showing nothing, exactly as before this change.

interface PgLikeError {
  message?: string
  code?: string
  details?: string | null
  hint?: string | null
}

const PERMISSION_MESSAGE = "You don't have permission to do this. Ask an admin if you need access."
const PERMISSION_MESSAGE_UR = 'آپ کو یہ کرنے کی اجازت نہیں ہے۔ رسائی کے لیے ایڈمن سے رابطہ کریں۔'

export function friendlyError(error: unknown, fallback = 'Something went wrong. Please try again.', isUrdu = false): string {
  if (!error) return isUrdu ? 'کچھ غلط ہو گیا۔ دوبارہ کوشش کریں۔' : fallback

  const e = (typeof error === 'object' ? error : {}) as PgLikeError
  const raw = (e.message ?? (typeof error === 'string' ? error : '')).trim()
  const code = e.code ?? ''
  const lower = raw.toLowerCase()

  // Permission / RLS — by far the most common confusing one.
  if (
    code === '42501' ||
    lower.includes('row-level security') ||
    lower.includes('row level security') ||
    lower.includes('permission denied') ||
    lower.includes('insufficient_privilege')
  ) return isUrdu ? PERMISSION_MESSAGE_UR : PERMISSION_MESSAGE

  // Not authenticated / session expired.
  if (code === 'PGRST301' || lower.includes('jwt expired') || lower.includes('invalid token')) {
    return isUrdu ? 'آپ کا سیشن ختم ہو گیا ہے۔ دوبارہ لاگ ان کریں۔' : 'Your session has expired. Please log in again.'
  }

  // Constraint violations, in plain language.
  if (code === '23505' || lower.includes('duplicate key')) {
    return isUrdu ? 'یہ پہلے سے موجود ہے — یہ ایک ڈپلیکیٹ لگتا ہے۔' : 'This already exists — it looks like a duplicate.'
  }
  if (code === '23503' || lower.includes('violates foreign key')) {
    return isUrdu
      ? 'اسے حذف نہیں کیا جا سکتا کیونکہ دوسرے ریکارڈ اب بھی اس سے جڑے ہیں۔ پہلے انہیں حذف یا تبدیل کریں۔'
      : "This can't be removed because other records still refer to it. Delete or reassign those first."
  }
  if (code === '23502' || lower.includes('null value in column')) {
    return isUrdu ? 'ایک ضروری خانہ خالی ہے۔' : 'A required field is missing.'
  }
  if (code === '23514' || lower.includes('violates check constraint')) {
    return isUrdu ? 'یہ قدر یہاں درست نہیں ہے۔ فارم چیک کر کے دوبارہ کوشش کریں۔' : "That value isn't allowed here. Please check the form and try again."
  }

  // Network / offline.
  if (lower.includes('failed to fetch') || lower.includes('networkerror') || lower.includes('load failed')) {
    return isUrdu ? 'سرور تک نہیں پہنچ سکے۔ اپنا انٹرنیٹ کنکشن چیک کر کے دوبارہ کوشش کریں۔' : 'Could not reach the server. Check your internet connection and try again.'
  }

  // Our own RAISE EXCEPTION text from the SQL functions is already
  // human-readable and specific — show it as-is rather than burying it.
  // Postgres prefixes nothing to these, and they read like sentences.
  if (raw && !looksMachineGenerated(raw)) {
    if (isUrdu) {
      const translated = translateAddaMessage(raw)
      if (translated) return translated
    }
    return raw
  }

  return isUrdu ? 'کچھ غلط ہو گیا۔ دوبارہ کوشش کریں۔' : fallback
}

// Heuristic: internal Postgres errors mention SQL machinery (relations,
// columns, types, functions). A message written by us in a RAISE EXCEPTION
// doesn't.
function looksMachineGenerated(message: string): boolean {
  const lower = message.toLowerCase()
  return (
    lower.includes('relation "') ||
    lower.includes('column "') ||
    lower.includes('function ') ||
    lower.includes('syntax error') ||
    lower.includes('does not exist') ||
    lower.includes('sqlstate') ||
    lower.includes('constraint')
  )
}

// True when the failure was specifically an authorization problem — lets a
// caller show a different UI (e.g. hide the button) rather than just toast.
export function isPermissionError(error: unknown): boolean {
  return friendlyError(error) === PERMISSION_MESSAGE
}

// ─── Adda / vehicle-marketplace RAISE EXCEPTION → Urdu ─────────────────
// Exact-text messages first (fast map lookup), then a handful with a
// Postgres-interpolated number/time baked into the final string (regex,
// captured and re-inserted — digits and times stay as-is, same convention
// the rest of this app's Urdu strings already use for {amount}-style values).
const ADDA_EXACT: Record<string, string> = {
  // Dec 29 third retest item 5: this RAISE EXCEPTION text (878 and
  // every manual/ride booking RPC since) came through untranslated at
  // the counter -- same wording mp.wrongDayError already uses for the
  // rider-facing version of this exact error.
  'This route does not run on that day.': 'یہ روٹ اس دن نہیں چلتا — کوئی اور تاریخ منتخب کریں۔',
  'The return leg does not run on that day.': 'واپسی کا سفر اس دن نہیں چلتا — کوئی اور تاریخ منتخب کریں۔',
  'This adda is not available.': 'یہ اڈا دستیاب نہیں ہے۔',
  'This vehicle is not available.': 'یہ گاڑی دستیاب نہیں ہے۔',
  'You do not manage this vehicle.': 'آپ اس گاڑی کے منتظم نہیں ہیں۔',
  "You do not manage this booking's vehicle.": 'آپ اس بکنگ کی گاڑی کے منتظم نہیں ہیں۔',
  "This vehicle's wallet balance is too low to join the queue — top up first.": 'اس گاڑی کے والٹ میں قطار میں شامل ہونے کے لیے کافی رقم نہیں ہے — پہلے بیلنس بھریں۔',
  'Top up your wallet before checking in — an adda slot needs a positive balance.': 'چیک ان سے پہلے اپنا والٹ بھریں — اڈے کی جگہ کے لیے مثبت بیلنس ضروری ہے۔',
  "Turn on your location to check in — we need to confirm you're at the adda.": 'چیک ان کے لیے اپنی لوکیشن آن کریں — ہمیں تصدیق کرنی ہے کہ آپ اڈے پر موجود ہیں۔',
  'This vehicle is already in a queue today.': 'یہ گاڑی آج پہلے ہی قطار میں شامل ہے۔',
  'Invalid fare mode.': 'کرایہ موڈ درست نہیں ہے۔',
  'This adda has no fare set yet — ask the committee to set one first.': 'اس اڈے کا کرایہ ابھی مقرر نہیں ہوا — پہلے کمیٹی سے کرایہ مقرر کروائیں۔',
  'Queue entry not found.': 'قطار کی انٹری نہیں ملی۔',
  'This vehicle is not currently at the front of the queue.': 'یہ گاڑی فی الحال قطار کے آگے نہیں ہے۔',
  'This vehicle is not waiting in this queue.': 'یہ گاڑی اس قطار میں انتظار نہیں کر رہی۔',
  'A vehicle ahead of you in line can claim the front first.': 'آپ سے آگے کی گاڑی پہلے آگے کی باری لے سکتی ہے۔',
  'Only a waiting vehicle can leave the queue this way.': 'صرف انتظار کرنے والی گاڑی اس طرح قطار چھوڑ سکتی ہے۔',
  'This vehicle is no longer waiting at the adda.': 'یہ گاڑی اب اڈے پر انتظار نہیں کر رہی۔',
  'Trip offer not found.': 'سفر کی پیشکش نہیں ملی۔',
  'You do not manage this trip.': 'آپ اس سفر کے منتظم نہیں ہیں۔',
  'Live sharing is not active for this trip.': 'اس سفر کے لیے لائیو لوکیشن شیئرنگ فعال نہیں ہے۔',
  'Sign in first.': 'پہلے سائن ان کریں۔',
  'This vehicle is no longer taking bookings.': 'یہ گاڑی اب بکنگ قبول نہیں کر رہی۔',
  'This vehicle takes ride requests, not fixed-fare bookings — propose a fare instead.': 'یہ گاڑی رائیڈ ریکویسٹ لیتی ہے، مقررہ کرایہ بکنگ نہیں — اس کے بجائے کرایہ تجویز کریں۔',
  'Pick at least one seat.': 'کم از کم ایک نشست منتخب کریں۔',
  'Upload your payment slip.': 'اپنی ادائیگی کی رسید اپ لوڈ کریں۔',
  'This vehicle is temporarily unable to take new bookings.': 'یہ گاڑی فی الحال نئی بکنگ قبول نہیں کر سکتی۔',
  "This vehicle's wallet balance is too low to cover this booking's commission — the driver needs to top up first.": 'اس گاڑی کے والٹ میں اس بکنگ کا کمیشن پورا کرنے کے لیے کافی رقم نہیں — ڈرائیور کو پہلے بیلنس بھرنا ہوگا۔',
  'Enter the fixed fare per seat.': 'فی نشست مقررہ کرایہ درج کریں۔',
  'A ride-request vehicle should not set a fixed fare.': 'رائیڈ ریکویسٹ گاڑی کے لیے مقررہ کرایہ درج نہ کریں۔',
  'Booking not found': 'بکنگ نہیں ملی۔',
  'This booking is not awaiting confirmation.': 'یہ بکنگ تصدیق کی منتظر نہیں ہے۔',
  'Not authorized': 'اجازت نہیں ہے۔',
  'Pick a date in the future.': 'آئندہ کی کوئی تاریخ منتخب کریں۔',
  'Enter how many seats are free.': 'بتائیں کتنی نشستیں خالی ہیں۔',
  'This trip is no longer available.': 'یہ سفر اب دستیاب نہیں ہے۔',
  'Enter a fare to offer.': 'پیش کرنے کے لیے کرایہ درج کریں۔',
  'This offer is no longer pending.': 'یہ پیشکش اب زیر التوا نہیں ہے۔',
  'This trip no longer has enough free seats.': 'اس سفر میں مزید خالی نشستیں نہیں ہیں۔',
  'Enter a counter-offer amount.': 'جوابی پیشکش کی رقم درج کریں۔',
  'Invalid action.': 'یہ عمل درست نہیں ہے۔',
  'This counter-offer is no longer available.': 'یہ جوابی پیشکش اب دستیاب نہیں ہے۔',
  'Nothing to withdraw.': 'واپس لینے کے لیے کچھ نہیں ہے۔',
  'This trip is not awaiting completion.': 'یہ سفر تکمیل کا منتظر نہیں ہے۔',
  'This trip is not active.': 'یہ سفر فعال نہیں ہے۔',
  'You are not part of this trip.': 'آپ اس سفر کا حصہ نہیں ہیں۔',
  "Go online first — you can't check in to the queue while offline.": 'پہلے آن لائن ہوں — آف لائن ہوتے ہوئے آپ قطار میں چیک ان نہیں کر سکتے۔',
  "Go online first — you can't post a new trip while offline.": 'پہلے آن لائن ہوں — آف لائن ہوتے ہوئے آپ نیا سفر پوسٹ نہیں کر سکتے۔',
  "Your vehicle's class is not enabled for rides — ask the committee.": 'آپ کی گاڑی کی قسم کو سواری کے لیے اجازت نہیں — کمیٹی سے پوچھیں۔',
  "Your vehicle's class is not enabled for intercity delivery — ask the committee.": 'آپ کی گاڑی کی قسم کو انٹرسٹی ڈیلیوری کے لیے اجازت نہیں — کمیٹی سے پوچھیں۔',
  'You already have an active route posted — close it before posting a new one.': 'آپ کا پہلے سے ایک فعال روٹ پوسٹ ہے — نیا روٹ پوسٹ کرنے سے پہلے اسے بند کریں۔',
  // A1, Dec 27 retest: place_ride_booking/book_standalone_return_seat's
  // new reserved_unpaid gating (migrations 1288/1289).
  'Pay at boarding is not available on this route. Pay online, or book at the terminal instead.': 'اس روٹ پر سوار ہوتے وقت ادائیگی دستیاب نہیں ہے۔ آن لائن ادائیگی کریں، یا ٹرمینل سے بکنگ کروائیں۔',
  'Pay-at-boarding holds are limited to 4 seats — pay online or book at the terminal for more.': 'سوار ہوتے وقت ادائیگی کے ساتھ زیادہ سے زیادہ 4 نشستیں بک کی جا سکتی ہیں — زیادہ کے لیے آن لائن ادائیگی کریں یا ٹرمینل سے بکنگ کروائیں۔',
  'You already have 2 unpaid seat holds open — pay or cancel one before reserving another.': 'آپ کی پہلے سے 2 غیر ادا شدہ نشستیں محفوظ ہیں — نئی محفوظ کرنے سے پہلے ایک کی ادائیگی کریں یا اسے منسوخ کریں۔',
  'You already have an unpaid seat hold on this trip.': 'اس سفر پر آپ کی پہلے سے ایک غیر ادا شدہ نشست محفوظ ہے۔',
  // H2, overnight order Dec 28: the account-less ticket+mobile lookup
  // (1257) — no portal session here, so an English-only error stood
  // out against an otherwise bilingual screen.
  'No booking found for that ticket number and mobile number.': 'اس ٹکٹ نمبر اور موبائل نمبر کے لیے کوئی بکنگ نہیں ملی۔',
  // Retest 1.3/1.4, Dec 28: start_route_run's day-of-week and vehicle-
  // check guards (1317) — the driver home screen is otherwise Urdu.
  'This route is not scheduled to run today.': 'یہ روٹ آج نہیں چلتا۔',
  'Submit a passing vehicle check for today before starting.': 'شروع کرنے سے پہلے آج کی گاڑی چیک مکمل اور پاس کریں۔',
  // Section 4, item 4.1 (Dec 28 design pass), "driver block message":
  // close_route_stop_challan (true-latest: 1178) -- a driver reaching a
  // stop that has its own dedicated terminal staff gets blocked from
  // closing boarding there themselves. None of its messages had a
  // translation at all.
  'You can only close boarding for your own assigned terminal.': 'آپ صرف اپنے مقرر کردہ ٹرمینل کے لیے بورڈنگ بند کر سکتے ہیں۔',
  'This stop has its own terminal staff — only they can close boarding here.': 'اس اسٹاپ کا اپنا ٹرمینل عملہ ہے — صرف وہی یہاں بورڈنگ بند کر سکتے ہیں۔',
  'This stop has already been closed for this departure.': 'اس روانگی کے لیے یہ اسٹاپ پہلے ہی بند کیا جا چکا ہے۔',
  'That stop does not belong to this route.': 'یہ اسٹاپ اس روٹ کا حصہ نہیں ہے۔',
  'Accountants do not handle bookings on this fleet.': 'اکاؤنٹنٹ اس فلیٹ کی بکنگ نہیں سنبھالتے۔',
  // Generic enough to recur across many functions (not just the chalan
  // close-out flow above) -- real gaps, same audit.
  'Route not found.': 'روٹ نہیں ملا۔',
  'You do not manage this route.': 'آپ اس روٹ کے منتظم نہیں ہیں۔',
}

const ADDA_PATTERNS: Array<{ re: RegExp; ur: (m: RegExpMatchArray) => string }> = [
  // Restored alongside the return-leg cutoff itself in 1317 (see that
  // migration's note) — the outbound half was already live and
  // untranslated too, so both get a pattern here together.
  { re: /^Too early to start — (.+?) departs at (.+?), up to 2 hours before is allowed\.$/, ur: (m) => `ابھی جلدی ہے — ${m[1]} سے روانگی ${m[2]} پر ہے، 2 گھنٹے پہلے تک شروع کیا جا سکتا ہے۔` },
  { re: /^Too early to start the return — (.+?) departs at (.+?), up to 2 hours before is allowed\.$/, ur: (m) => `واپسی کے لیے ابھی جلدی ہے — ${m[1]} سے روانگی ${m[2]} پر ہے، 2 گھنٹے پہلے تک شروع کیا جا سکتا ہے۔` },
  // Retest 2.5, Dec 28: place_ride_booking's new not-started-and-late
  // cutoff (1320) — the rider booking panel is otherwise Urdu.
  { re: /^Today's (.+?) departure at (.+?) has not started and is past its (\d+)-minute selling window — pick a different date, or try again once the driver starts the trip\.$/, ur: (m) => `آج کی ${m[1]} روانگی (${m[2]}) ابھی شروع نہیں ہوئی اور اس کی ${m[3]} منٹ کی فروخت کی مہلت ختم ہو چکی ہے — کوئی اور تاریخ منتخب کریں، یا ڈرائیور کے سفر شروع کرنے کے بعد دوبارہ کوشش کریں۔` },
  { re: /^You need to be at the adda to check in — you appear to be ([\d.]+) km away\.$/, ur: (m) => `چیک ان کے لیے آپ کا اڈے پر ہونا ضروری ہے — آپ تقریباً ${m[1]} کلومیٹر دور معلوم ہوتے ہیں۔` },
  { re: /^Enter how many seats are actually free \(1 to (\d+)\)\.$/, ur: (m) => `بتائیں کتنی نشستیں واقعی خالی ہیں (1 سے ${m[1]} تک)۔` },
  { re: /^This adda only runs (.+?) to (.+?) — check in during those hours, or ask the committee about night service\.$/, ur: (m) => `یہ اڈا صرف ${m[1]} سے ${m[2]} تک چلتا ہے — انہی اوقات میں چیک ان کریں، یا رات کی سروس کے بارے میں کمیٹی سے پوچھیں۔` },
  { re: /^The current vehicle still has (\d+) minute\(s\) left on its turn\.$/, ur: (m) => `موجودہ گاڑی کی باری میں ابھی ${m[1]} منٹ باقی ہیں۔` },
  { re: /^Only (\d+) seat\(s\) left on this vehicle\.$/, ur: (m) => `اس گاڑی میں صرف ${m[1]} نشست(یں) باقی ہیں۔` },
  { re: /^Only (\d+) seat\(s\) available on this trip\.$/, ur: (m) => `اس سفر میں صرف ${m[1]} نشست(یں) دستیاب ہیں۔` },
  { re: /^Already (\d+) seat\(s\) booked — can't set free seats below that\.$/, ur: (m) => `پہلے ہی ${m[1]} نشست(یں) بک ہو چکی ہیں — خالی نشستیں اس سے کم نہیں کی جا سکتیں۔` },
  // Section 4, Dec 28 design pass: record_manual_booking/record_manual_
  // return_booking (976/977/979) raise this in plain English for a
  // van-kind vehicle sold with no seat numbers -- the driver walk-up
  // form auto-assigns seats now so this rarely fires there anymore, but
  // the message itself was never translated and can still surface from
  // any other caller.
  { re: /^Pick exactly (\d+) seat\(s\)\.$/, ur: (m) => `${m[1]} نشست(یں) درست تعداد میں منتخب کریں۔` },
  // Round 7, item 10: set_route_day_driver/set_route_day_co_driver's
  // rest-gap block (1393) -- was raw English with no Urdu, and its own
  // day-crossing display bug (fixed in the same migration) is kept
  // out of this pattern since the corrected text format is what
  // actually reaches here now. City names stay in Latin script within
  // the Urdu sentence, same as every other pattern in this file.
  { re: /^This driver needs at least (.+?)h rest around (.+?) → (.+?), (.+?) — pick a different driver, or override with a reason\.$/,
    ur: (m) => `اس ڈرائیور کو کم از کم ${m[1]} گھنٹے آرام چاہیے — ${m[2]} → ${m[3]}، ${m[4]} — کوئی اور ڈرائیور منتخب کریں، یا وجہ کے ساتھ اوور رائیڈ کریں۔` },
]

function translateAddaMessage(raw: string): string | null {
  if (ADDA_EXACT[raw]) return ADDA_EXACT[raw]
  for (const { re, ur } of ADDA_PATTERNS) {
    const m = raw.match(re)
    if (m) return ur(m)
  }
  return null
}
