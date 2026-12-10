-- Real bug found live, 2026-12-10: the weather push notification itself
-- (not just the belt) was hardcoded to an English title ('Weather
-- Alert') with a body of Urdu + English stacked together
-- (p_body_ur || chr(10) || p_body_en) -- inconsistent with
-- create_appeal()'s own notification, which already correctly uses
-- Urdu-only (v_title_ur / trim(p_body_ur)) for the emergency push.
-- Confirmed from a real device screenshot: the emergency notification
-- read clean and Urdu-only, the weather one looked "ugly" sitting right
-- next to it with an English title and both languages in the body.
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
  SELECT id, 'weather_alert', 'موسم کی وارننگ', p_body_ur, '/weather', v_tenant_id
  FROM portal_users WHERE is_active = true AND notify_weather_alerts = true AND tenant_id = v_tenant_id;

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION broadcast_weather_alert(text, text, int, int, uuid, timestamptz) FROM PUBLIC, anon, authenticated;
