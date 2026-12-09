-- Real ask, 2026-12-09: "the alert should disappear after Friday" --
-- broadcast_weather_alert only ever used a flat 48h window from
-- whenever the twice-daily cron happened to fire, with no connection
-- at all to which day(s) the forecast actually covers. A new optional
-- p_expires_at lets the caller (api/weather-check, updated alongside
-- this) pass the real "end of the last severe day" instead, falling
-- back to the existing config-based default for any other caller.
--
-- Real bug found live while investigating, deeply, why this has never
-- actually fired once (zero rows in weather_alerts_log, ever): TWO
-- live overloads of this function exist right now -- the true original
-- 4-arg version (544/550) was never dropped when 612 added tenant_id as
-- a 5th parameter, the same overload-duplication bug 894 already had to
-- clean up once elsewhere. api/weather-check's own call (4 named args,
-- no p_tenant_id) is ambiguous between them. Dropping the stale 4-arg
-- version for good and building on top of 612's real, tenant-aware one
-- -- every tenant-scoped insert it added (weather_alerts_log, appeals,
-- news_ticker, portal_notifications) is preserved exactly as-is here,
-- nothing about multi-tenancy regresses.
DROP FUNCTION IF EXISTS broadcast_weather_alert(text, text, int, int);
DROP FUNCTION IF EXISTS broadcast_weather_alert(text, text, int, int, uuid);

CREATE OR REPLACE FUNCTION broadcast_weather_alert(
  p_body_en text, p_body_ur text, p_rain_chance int, p_wind_kph int,
  p_tenant_id uuid DEFAULT NULL, p_expires_at timestamptz DEFAULT NULL
) RETURNS uuid AS $$
DECLARE
  v_tenant_id uuid := COALESCE(p_tenant_id, my_tenant_id());
  v_id uuid; v_ticker uuid;
  v_expires_at timestamptz := COALESCE(p_expires_at, now() + (get_alert_expiry_hours('weather_alert', v_tenant_id) || ' hours')::interval);
BEGIN
  INSERT INTO weather_alerts_log (alert_date, rain_chance, wind_kph, tenant_id) VALUES (current_date, p_rain_chance, p_wind_kph, v_tenant_id)
  ON CONFLICT (tenant_id, alert_date) DO NOTHING;
  IF NOT FOUND THEN RETURN NULL; END IF;

  INSERT INTO appeals (kind, severity, title_en, title_ur, body_en, body_ur, audience, audience_countries, is_public, expires_at, tenant_id)
  VALUES ('weather', 'important', 'Weather Alert', 'موسم کی وارننگ', p_body_en, p_body_ur, 'everyone', '{}', true, v_expires_at, v_tenant_id)
  RETURNING id INTO v_id;

  INSERT INTO news_ticker (message, message_ur, is_active, display_order, expires_at, is_appeal_mirror, tenant_id)
  VALUES (p_body_en, p_body_ur, true, -100, v_expires_at, true, v_tenant_id)
  RETURNING id INTO v_ticker;
  UPDATE appeals SET ticker_id = v_ticker WHERE id = v_id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
  SELECT id, 'weather_alert', 'Weather Alert', p_body_ur || chr(10) || p_body_en, '/weather', v_tenant_id
  FROM portal_users WHERE is_active = true AND notify_weather_alerts = true AND tenant_id = v_tenant_id;

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION broadcast_weather_alert(text, text, int, int, uuid, timestamptz) FROM PUBLIC, anon, authenticated;
