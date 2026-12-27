-- S11: vehicle_compliance_documents / vehicle_expense_receipts read
-- policies checked "does ANY fleet exist owned by me" / "am I ANY fleet's
-- staff anywhere" / "do I own ANY vehicle anywhere" -- none of them
-- compared against the SPECIFIC fleet/vehicle the file actually belongs
-- to, so any fleet owner, any fleet staff member, or any vehicle owner on
-- the whole platform could read every other fleet's compliance documents
-- and expense receipts. Their INSERT policies had no check at all beyond
-- the bucket name (not even an authenticated-role check). images/
-- thumbnails/videos let any authenticated user upload AND delete any
-- object with no ownership check and no size/type limit at all.
drop policy if exists "Fleet managers can read vehicle compliance documents" on storage.objects;
create policy "Fleet managers can read vehicle compliance documents" on storage.objects for select
using (bucket_id = 'vehicle_compliance_documents' and exists (
  select 1 from vehicle_documents vd where vd.file_url = storage.objects.name and (is_vehicle_operator(vd.vehicle_id) or is_admin_of_vehicle_village(vd.vehicle_id))
));

drop policy if exists "Fleet managers can read vehicle expense receipts" on storage.objects;
create policy "Fleet managers can read vehicle expense receipts" on storage.objects for select
using (bucket_id = 'vehicle_expense_receipts' and exists (
  select 1 from vehicle_expenses ve where ve.receipt_url = storage.objects.name and (is_vehicle_operator(ve.vehicle_id) or is_admin_of_vehicle_village(ve.vehicle_id))
));

drop policy if exists "Portal users can upload vehicle compliance documents" on storage.objects;
create policy "Portal users can upload vehicle compliance documents" on storage.objects for insert
with check (bucket_id = 'vehicle_compliance_documents' and auth.role() = 'authenticated');

drop policy if exists "Portal users can upload vehicle expense receipts" on storage.objects;
create policy "Portal users can upload vehicle expense receipts" on storage.objects for insert
with check (bucket_id = 'vehicle_expense_receipts' and auth.role() = 'authenticated');

drop policy if exists "Auth delete images" on storage.objects;
create policy "Auth delete images" on storage.objects for delete
using (bucket_id = any (array['images','thumbnails','videos']) and auth.role() = 'authenticated' and owner = auth.uid());

update storage.buckets set file_size_limit = 10485760, allowed_mime_types = array['image/jpeg','image/png','image/webp','image/gif'] where id in ('images', 'thumbnails');
update storage.buckets set file_size_limit = 104857600, allowed_mime_types = array['video/mp4','video/webm','video/quicktime'] where id = 'videos';
update storage.buckets set file_size_limit = 10485760, allowed_mime_types = array['image/jpeg','image/png','image/webp','image/gif','application/pdf'] where id in ('vehicle_compliance_documents', 'vehicle_expense_receipts');

-- S12: portal_users_update_own had no column restriction at all -- a
-- rider could PATCH their own row directly and set consumer_id,
-- cnic_verified, phone_verified, is_village_resident, manual_badge_tier,
-- donor_account_id or email_verified_at themselves. Every legitimate
-- write to these columns already goes through a SECURITY DEFINER RPC
-- (admin_link_portal_account, confirm_donation, set_donor_manual_badge,
-- etc.), which runs as the table owner and is unaffected by RLS -- so
-- tightening this policy's own WITH CHECK is the whole fix, no RPC
-- changes needed. The self-join below reads the pre-update row from
-- inside the same transaction's WITH CHECK evaluation.
drop policy if exists portal_users_update_own on portal_users;
create policy portal_users_update_own on portal_users for update
using (tenant_id = my_tenant_id() and auth_user_id = auth.uid())
with check (
  tenant_id = my_tenant_id() and auth_user_id = auth.uid()
  and consumer_id is not distinct from (select old.consumer_id from portal_users old where old.id = portal_users.id)
  and cnic_verified is not distinct from (select old.cnic_verified from portal_users old where old.id = portal_users.id)
  and phone_verified is not distinct from (select old.phone_verified from portal_users old where old.id = portal_users.id)
  and is_village_resident is not distinct from (select old.is_village_resident from portal_users old where old.id = portal_users.id)
  and manual_badge_tier is not distinct from (select old.manual_badge_tier from portal_users old where old.id = portal_users.id)
  and donor_account_id is not distinct from (select old.donor_account_id from portal_users old where old.id = portal_users.id)
  and email_verified_at is not distinct from (select old.email_verified_at from portal_users old where old.id = portal_users.id)
);

-- S14: redeem_fleet_staff_invite checked only that the code matched an
-- unredeemed, unexpired row -- never that the signed-in redeemer's own
-- phone matched the invited_phone the owner actually set, and never
-- capped repeated attempts against a known code. A leaked or guessed
-- code let ANYONE join the fleet with the role/counter meant for someone
-- else's phone number.
alter table fleet_staff_invites add column if not exists attempts int not null default 0;

create or replace function public.redeem_fleet_staff_invite(p_code character varying)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_portal_user_id uuid := current_portal_user_id(); inv fleet_staff_invites%ROWTYPE; v_fleet_name varchar; v_my_mobile varchar;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO inv FROM fleet_staff_invites WHERE code = trim(coalesce(p_code, '')) FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That code is invalid or has expired.' USING ERRCODE = 'P0001'; END IF;
  IF inv.attempts >= 8 THEN RAISE EXCEPTION 'That code is invalid or has expired.' USING ERRCODE = 'P0001'; END IF;

  SELECT mobile INTO v_my_mobile FROM portal_users WHERE id = v_portal_user_id;
  IF inv.redeemed_at IS NOT NULL OR inv.expires_at <= now()
    OR regexp_replace(coalesce(v_my_mobile, ''), '[^0-9]', '', 'g') <> regexp_replace(coalesce(inv.invited_phone, ''), '[^0-9]', '', 'g')
  THEN
    UPDATE fleet_staff_invites SET attempts = attempts + 1 WHERE id = inv.id;
    RAISE EXCEPTION 'That code is invalid or has expired.' USING ERRCODE = 'P0001';
  END IF;

  UPDATE fleet_staff_invites SET redeemed_by_portal_user_id = v_portal_user_id, redeemed_at = now() WHERE id = inv.id;
  -- The role (and counter) are whatever the OWNER set at invite time
  -- (inv.role / inv.counter_id), never a client-supplied parameter here.
  INSERT INTO fleet_staff (fleet_id, portal_user_id, role, counter_id) VALUES (inv.fleet_id, v_portal_user_id, inv.role, inv.counter_id)
    ON CONFLICT (fleet_id, portal_user_id) DO UPDATE SET role = EXCLUDED.role, counter_id = EXCLUDED.counter_id;
  SELECT name INTO v_fleet_name FROM fleets WHERE id = inv.fleet_id;
  PERFORM log_fleet_action(inv.fleet_id, 'staff_invite_redeemed', jsonb_build_object('portal_user_id', v_portal_user_id, 'role', inv.role));
  RETURN jsonb_build_object('fleet_id', inv.fleet_id, 'fleet_name', v_fleet_name, 'role', inv.role);
END;
$function$;

-- S15: board_ride_bookings didn't check the booking's travel_date was
-- today's, and is_route_operator only covers the driver/co-driver/
-- substitute -- the origin terminal's own staff had no way to board an
-- app-ticket holder at the counter the way they already can for a
-- manual ticket (board_manual_ticket).
create or replace function public.board_ride_bookings(p_booking_ids uuid[], p_luggage_note character varying DEFAULT NULL::character varying)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_id uuid; b ride_bookings%ROWTYPE; v_owner_ok boolean; v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
BEGIN
  FOREACH v_id IN ARRAY p_booking_ids LOOP
    SELECT * INTO b FROM ride_bookings WHERE id = v_id FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;
    IF b.status NOT IN ('announced', 'confirmed') OR b.boarded_at IS NOT NULL THEN CONTINUE; END IF;
    IF b.travel_date != v_today THEN CONTINUE; END IF;

    IF b.route_id IS NOT NULL THEN
      v_owner_ok := is_route_operator(b.route_id) OR is_terminal_incharge_or_admin(route_origin_counter_id(b.route_id));
    ELSE
      SELECT EXISTS (SELECT 1 FROM adda_queue_entries e JOIN vehicles v ON v.id = e.vehicle_id WHERE e.id = b.adda_queue_entry_id AND v.portal_user_id = current_portal_user_id()) INTO v_owner_ok;
    END IF;
    IF NOT v_owner_ok THEN RAISE EXCEPTION 'You do not manage this booking''s vehicle.' USING ERRCODE = 'P0001'; END IF;

    IF b.status = 'announced' THEN
      PERFORM post_ride_booking_commission(v_id);
    END IF;

    UPDATE ride_bookings SET boarded_at = now(), luggage_note = COALESCE(nullif(trim(coalesce(p_luggage_note, '')), ''), luggage_note) WHERE id = v_id;
    DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = v_id;
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (b.portal_user_id, 'rider_boarded', 'You''re on board', 'The driver has marked you as boarded.',
      CASE WHEN b.route_id IS NOT NULL THEN '/portal/marketplace/route/' || b.route_id ELSE '/portal/marketplace/buses' END);
  END LOOP;
END;
$function$;

-- S16: route_participants_self_insert / route_live_locations_self_insert
-- (and their matching update/delete policies) only ever checked
-- portal_user_id = current_portal_user_id() -- no requirement that the
-- caller have any real relationship (a booking, or an operating role) to
-- the specific route_id in the row. Nothing in the app ever writes these
-- tables directly (every real write is a SECURITY DEFINER RPC, which
-- bypasses RLS entirely) -- these policies have no legitimate caller at
-- all, so tightening them carries no risk of breaking the real app:
-- anyone signed in could otherwise join any route's live-tracking group,
-- or inject a fake GPS position onto any route, with no booking on it.
create or replace function public.has_real_route_relationship(p_route_id uuid)
 returns boolean language sql stable security definer set search_path to 'public'
as $function$
  select is_route_operator(p_route_id) or exists (
    select 1 from ride_bookings rb where rb.route_id = p_route_id and rb.portal_user_id = current_portal_user_id()
  );
$function$;

drop policy if exists route_participants_self_insert on route_participants;
create policy route_participants_self_insert on route_participants for insert
with check (portal_user_id = current_portal_user_id() and has_real_route_relationship(route_id));

drop policy if exists route_participants_self_update on route_participants;
create policy route_participants_self_update on route_participants for update
using (portal_user_id = current_portal_user_id())
with check (portal_user_id = current_portal_user_id() and has_real_route_relationship(route_id));

drop policy if exists route_live_locations_self_insert on route_live_locations;
create policy route_live_locations_self_insert on route_live_locations for insert
with check (portal_user_id = current_portal_user_id() and has_real_route_relationship(route_id));

drop policy if exists route_live_locations_self_update on route_live_locations;
create policy route_live_locations_self_update on route_live_locations for update
using (portal_user_id = current_portal_user_id())
with check (portal_user_id = current_portal_user_id() and has_real_route_relationship(route_id));

-- S17: fleet_bus_detail / vehicle_dashboard_summary / vehicles_masked all
-- gated on can_manage_vehicle (any fleet_staff of any role), exposing
-- owner_mobile, bank/easypaisa numbers, wallet balance and earnings to a
-- terminal_staff or accountant with no connection to that specific bus.
create or replace function public.fleet_bus_detail(p_vehicle_id uuid)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
declare
  v_today date := (now() at time zone 'Asia/Karachi')::date;
  v_route_id uuid;
  v_account_id uuid;
  v_tenant_id uuid;
  v_result jsonb;
begin
  select tenant_id into v_tenant_id from vehicles where id = p_vehicle_id;
  if not found then raise exception 'Vehicle not found.' using errcode = 'P0001'; end if;

  if not (is_vehicle_operator(p_vehicle_id) or is_admin_of_tenant(v_tenant_id)) then
    raise exception 'You do not manage this vehicle.' using errcode = 'P0001';
  end if;

  select vr.id into v_route_id from vehicle_routes vr where vr.vehicle_id = p_vehicle_id
  order by vr.is_active desc, vr.created_at desc nulls last limit 1;
  select a.id into v_account_id from accounts a where a.vehicle_id = p_vehicle_id;

  select jsonb_build_object(
    'vehicle', (select jsonb_build_object(
      'id', v.id, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type, 'model', v.model, 'color', v.color,
      'total_seats', v.total_seats, 'has_ac', v.has_ac, 'has_charging', v.has_charging, 'has_wifi', v.has_wifi,
      'has_toilet', v.has_toilet, 'is_sleeper', v.is_sleeper, 'is_electric', v.is_electric, 'model_year', v.model_year,
      'seat_layout', v.seat_layout, 'other_features', v.other_features,
      'owner_name', v.owner_name, 'owner_mobile', v.owner_mobile,
      'fleet_id', v.fleet_id, 'fleet_name', f.name
    ) from vehicles v join fleets f on f.id = v.fleet_id where v.id = p_vehicle_id),

    'photos', vehicle_photos_list(p_vehicle_id),

    'route', (select jsonb_build_object(
      'id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'departure_time', vr.departure_time, 'is_active', vr.is_active
    ) from vehicle_routes vr where vr.id = v_route_id),

    'today', (select jsonb_build_object(
      'delay_minutes', delay.delay_minutes, 'not_run', coalesce(delay.not_run, false), 'not_run_reason', delay.not_run_reason,
      'state', case
        when v_route_id is null then 'no_route'
        when last_run.id is null then 'not_started'
        when last_run.direction = 'outbound' and last_run.ended_at is null then 'outbound_in_progress'
        when last_run.direction = 'outbound' and last_run.ended_at is not null then 'waiting_at_destination'
        when last_run.direction = 'return' and last_run.ended_at is null then 'return_in_progress'
        else 'completed_today' end,
      'started_at', last_run.started_at, 'ended_at', last_run.ended_at
    ) from (select 1) one
      left join lateral (
        select id, direction, started_at, ended_at from route_runs where route_id = v_route_id and started_at::date = v_today
        order by started_at desc limit 1
      ) last_run on true
      left join route_day_delays delay on delay.route_id = v_route_id and delay.travel_date = v_today and delay.direction = coalesce(last_run.direction, 'outbound')
    ),

    'live_position', (select jsonb_build_object('lat', rll.lat, 'lng', rll.lng, 'updated_at', rll.updated_at)
      from route_live_locations rll where rll.route_id = v_route_id order by rll.updated_at desc limit 1),

    'driver', (select jsonb_build_object('name', coalesce(eff.driver_name, v.owner_name), 'mobile', coalesce(pu.mobile, v.owner_mobile))
      from vehicles v
      left join lateral effective_route_driver(v_route_id, v_today) eff on v_route_id is not null
      left join portal_users pu on pu.id = eff.portal_user_id
      where v.id = p_vehicle_id),

    'documents', coalesce((select jsonb_agg(jsonb_build_object(
      'document_type', vd.document_type, 'expiry_date', vd.expiry_date, 'file_url', vd.file_url,
      'days_remaining', (vd.expiry_date - v_today),
      'status', case
        when vd.expiry_date < v_today then 'expired'
        when vd.expiry_date <= v_today + 30 then 'expiring_soon'
        else 'valid' end
    ) order by vd.expiry_date) from vehicle_documents vd where vd.vehicle_id = p_vehicle_id), '[]'::jsonb),

    'trip_history', coalesce((select jsonb_agg(jsonb_build_object(
      'direction', r.direction, 'started_at', r.started_at, 'ended_at', r.ended_at
    ) order by r.started_at desc) from (
      select direction, started_at, ended_at from route_runs where route_id = v_route_id order by started_at desc limit 10
    ) r), '[]'::jsonb),

    'fuel_log', coalesce((select jsonb_agg(jsonb_build_object(
      'odometer_km', fl.odometer_km, 'litres', fl.litres, 'rate_pkr', fl.rate_pkr, 'total_pkr', fl.total_pkr, 'created_at', fl.created_at
    ) order by fl.created_at desc) from (
      select * from vehicle_fuel_log where vehicle_id = p_vehicle_id order by created_at desc limit 10
    ) fl), '[]'::jsonb),

    'repairs', coalesce((select jsonb_agg(jsonb_build_object(
      'amount_pkr', e.amount_pkr, 'note', e.note, 'expense_date', e.expense_date
    ) order by e.expense_date desc) from (
      select * from vehicle_expenses where vehicle_id = p_vehicle_id and category = 'maintenance' order by expense_date desc limit 10
    ) e), '[]'::jsonb),

    'income', jsonb_build_object(
      'wallet_balance_pkr', case when v_account_id is null then 0 else seller_account_balance(v_account_id) end,
      'commission_owed_pkr', case when v_account_id is null then 0 else greatest(0, -seller_account_balance(v_account_id)) end
    )
  ) into v_result;

  return v_result;
end;
$function$;

create or replace function public.vehicle_dashboard_summary(p_vehicle_id uuid)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_vehicle vehicles%ROWTYPE;
  v_balance decimal := 0;
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_today_earnings decimal := 0; v_month_earnings decimal := 0;
  v_today_jobs int := 0; v_month_jobs int := 0;
  v_pending_bookings int;
  v_last_settle RECORD;
  v_avg_rating decimal;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in required.' USING ERRCODE = 'P0001'; END IF;
  IF NOT (is_vehicle_operator(p_vehicle_id) OR is_admin_of_vehicle_village(p_vehicle_id)) THEN RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = p_vehicle_id;

  v_balance := seller_account_balance(ensure_vehicle_account(p_vehicle_id));

  WITH jobs AS (
    SELECT b.total_amount_pkr AS amount, COALESCE(b.confirmed_at, b.seat_accepted_at, b.announced_at) AT TIME ZONE 'Asia/Karachi' AS at
    FROM ride_bookings b JOIN vehicle_routes r ON r.id = b.route_id
    WHERE r.vehicle_id = p_vehicle_id AND b.status = 'confirmed'
    UNION ALL
    SELECT mb.total_amount_pkr, mb.created_at AT TIME ZONE 'Asia/Karachi'
    FROM manual_ride_bookings mb JOIN vehicle_routes r ON r.id = mb.route_id
    WHERE r.vehicle_id = p_vehicle_id AND mb.status = 'confirmed'
    UNION ALL
    SELECT lb.fare_pkr, lb.created_at AT TIME ZONE 'Asia/Karachi'
    FROM route_luggage_bookings lb JOIN vehicle_routes r ON r.id = lb.route_id
    WHERE r.vehicle_id = p_vehicle_id AND lb.status != 'cancelled'
    UNION ALL
    SELECT b.total_amount_pkr, b.completed_at AT TIME ZONE 'Asia/Karachi'
    FROM vehicle_trip_bookings b
    WHERE b.vehicle_id = p_vehicle_id AND b.status = 'completed' AND b.completed_at IS NOT NULL
    UNION ALL
    SELECT coalesce(b.total_amount_pkr, b.base_amount_pkr), b.ended_at AT TIME ZONE 'Asia/Karachi'
    FROM hourly_bookings b
    WHERE b.vehicle_id = p_vehicle_id AND b.status_confirmed AND b.ended_at IS NOT NULL
    UNION ALL
    SELECT sr.advance_share_pkr, sr.paid_out_at AT TIME ZONE 'Asia/Karachi'
    FROM shadi_vehicle_requests sr
    WHERE sr.vehicle_id = p_vehicle_id AND sr.payout_voucher_id IS NOT NULL AND sr.paid_out_at IS NOT NULL
    UNION ALL
    SELECT o.delivery_fee_pkr, o.delivered_at AT TIME ZONE 'Asia/Karachi'
    FROM shop_orders o
    WHERE o.delivery_vehicle_id = p_vehicle_id AND o.fulfillment_status = 'delivered' AND o.delivered_at IS NOT NULL
    UNION ALL
    SELECT GREATEST(0, coalesce(c.total_pkr, 0) - coalesce(c.goods_budget_pkr, 0)), c.completed_at AT TIME ZONE 'Asia/Karachi'
    FROM dispatch_calls c
    WHERE c.accepted_vehicle_id = p_vehicle_id AND c.status = 'completed' AND c.completed_at IS NOT NULL
    UNION ALL
    SELECT b.total_amount_pkr, b.ended_at AT TIME ZONE 'Asia/Karachi'
    FROM equipment_bookings b
    WHERE b.vehicle_id = p_vehicle_id AND b.status_confirmed AND b.ended_at IS NOT NULL
    UNION ALL
    SELECT b.total_amount_pkr, b.ended_at AT TIME ZONE 'Asia/Karachi'
    FROM rental_bookings b
    WHERE b.vehicle_id = p_vehicle_id AND b.status_confirmed AND b.ended_at IS NOT NULL
  )
  SELECT
    COALESCE(SUM(amount) FILTER (WHERE at::date = v_today), 0),
    COALESCE(SUM(amount) FILTER (WHERE date_trunc('month', at) = date_trunc('month', v_today::timestamp)), 0),
    COUNT(*) FILTER (WHERE at::date = v_today),
    COUNT(*) FILTER (WHERE date_trunc('month', at) = date_trunc('month', v_today::timestamp))
  INTO v_today_earnings, v_month_earnings, v_today_jobs, v_month_jobs
  FROM jobs;

  SELECT count(*) INTO v_pending_bookings FROM ride_bookings b JOIN vehicle_routes r ON r.id = b.route_id
    WHERE r.vehicle_id = p_vehicle_id AND b.status = 'announced';

  SELECT settled_date, amount_pkr INTO v_last_settle FROM collector_settlements WHERE vehicle_id = p_vehicle_id ORDER BY settled_date DESC LIMIT 1;

  SELECT round(avg(r.stars)::numeric, 1) INTO v_avg_rating FROM ratings r WHERE r.target_party_type = 'vehicle' AND r.target_party_id = p_vehicle_id;

  RETURN jsonb_build_object(
    'balance_pkr', v_balance, 'commission_mode', v_vehicle.commission_mode, 'lumpsum_fee_pkr', v_vehicle.lumpsum_fee_pkr,
    'commission_pct', vehicle_commission_pct(v_vehicle.vehicle_type, 'intercity'),
    'today_earnings_pkr', v_today_earnings, 'month_earnings_pkr', v_month_earnings,
    'today_jobs_count', v_today_jobs, 'month_jobs_count', v_month_jobs,
    'pending_bookings_count', v_pending_bookings,
    'last_settlement_date', v_last_settle.settled_date, 'last_settlement_amount', v_last_settle.amount_pkr,
    'avg_rating', v_avg_rating
  );
END;
$function$;

drop view if exists vehicles_masked;
create view vehicles_masked as
select id, owner_name, vehicle_type, vehicle_number, total_seats, is_active, created_by, created_at, commission_mode,
  lumpsum_fee_pkr, commission_mode_changed_at, portal_user_id, low_balance_warned_at, inactive_notified_at,
  night_booking_enabled, delivers, per_km_pkr, allows_out_of_city, color, model, has_ac, offers_hourly, offers_shadi,
  hourly_rate_pkr, hourly_included_km, hourly_overage_per_km_pkr, shadi_full_day_rate_pkr, is_online, tenant_id,
  offers_machinery, machinery_hourly_rate_pkr, machinery_min_hours, machinery_mobilization_fee_pkr, offers_tractor,
  offers_loader, loader_trip_rate_pkr, offers_rental, rental_base_pkr, rental_per_km_pkr, rental_wait_hour_pkr,
  shadi_vehicle_class, machinery_hourly_rate_min_pkr, machinery_hourly_rate_max_pkr, current_location_updated_at,
  category_id, rental_tier, base_lat, base_lng, model_year, engine_cc, is_electric, is_loader, is_luxury_declared,
  fleet_id, is_sleeper, logo_url, operator_marked_unavailable, operator_unavailable_reason, operator_unavailable_at,
  case when (is_vehicle_operator(id) or is_admin_of_tenant(tenant_id)) then owner_mobile else null::character varying end as owner_mobile,
  case when (is_vehicle_operator(id) or is_admin_of_tenant(tenant_id)) then owner_whatsapp else null::character varying end as owner_whatsapp,
  case when (is_vehicle_operator(id) or is_admin_of_tenant(tenant_id)) then current_lat else null::numeric end as current_lat,
  case when (is_vehicle_operator(id) or is_admin_of_tenant(tenant_id)) then current_lng else null::numeric end as current_lng,
  case when (is_vehicle_operator(id) or is_admin_of_tenant(tenant_id)) then bank_account_number else null::character varying end as bank_account_number,
  case when (is_vehicle_operator(id) or is_admin_of_tenant(tenant_id)) then bank_account_title else null::character varying end as bank_account_title,
  case when (is_vehicle_operator(id) or is_admin_of_tenant(tenant_id)) then bank_name else null::character varying end as bank_name,
  case when (is_vehicle_operator(id) or is_admin_of_tenant(tenant_id)) then easypaisa_number else null::character varying end as easypaisa_number,
  case when (is_vehicle_operator(id) or is_admin_of_tenant(tenant_id)) then easypaisa_account_title else null::character varying end as easypaisa_account_title
from vehicles v;

-- S18: a ride booking's payment proof (ride_bookings.announced_proof_url)
-- uploads into the same donation_receipts bucket as a real donation
-- receipt (DonationReceiptUpload's default bucket, used with no explicit
-- bucket= prop by the bus "announce payment"/"go-home catch" flows), but
-- the bucket's staff read/delete policies only ever matched donors/
-- kafalat_*/pool_payments/sadqa_receipts -- fleet staff reviewing a
-- rider's payment claim had no RLS path to a signed URL for it at all.
drop policy if exists "Staff can read donation receipts" on storage.objects;
create policy "Staff can read donation receipts" on storage.objects for select
using (
  bucket_id = 'donation_receipts' and (
    (can_access_system('donors_projects') and exists (
      select 1 from donors where donors.payment_proof_url = objects.name and donors.tenant_id = my_tenant_id()
      union all select 1 from kafalat_disbursements where kafalat_disbursements.proof_url = objects.name and kafalat_disbursements.tenant_id = my_tenant_id()
      union all select 1 from kafalat_fee_payments where kafalat_fee_payments.proof_url = objects.name and kafalat_fee_payments.tenant_id = my_tenant_id()
      union all select 1 from kafalat_uniform_issues where kafalat_uniform_issues.proof_url = objects.name and kafalat_uniform_issues.tenant_id = my_tenant_id()
      union all select 1 from pool_payments where pool_payments.proof_url = objects.name and pool_payments.tenant_id = my_tenant_id()
      union all select 1 from sadqa_receipts where sadqa_receipts.proof_url = objects.name and sadqa_receipts.tenant_id = my_tenant_id()
    ))
    or exists (
      select 1 from ride_bookings rb where rb.announced_proof_url = objects.name
        and (is_route_administrator(rb.route_id) or is_route_operator(rb.route_id))
    )
  )
);

drop policy if exists "Staff can delete donation receipts" on storage.objects;
create policy "Staff can delete donation receipts" on storage.objects for delete
using (
  bucket_id = 'donation_receipts' and (
    (can_access_system('donors_projects') and exists (
      select 1 from donors where donors.payment_proof_url = objects.name and donors.tenant_id = my_tenant_id()
      union all select 1 from kafalat_disbursements where kafalat_disbursements.proof_url = objects.name and kafalat_disbursements.tenant_id = my_tenant_id()
      union all select 1 from kafalat_fee_payments where kafalat_fee_payments.proof_url = objects.name and kafalat_fee_payments.tenant_id = my_tenant_id()
      union all select 1 from kafalat_uniform_issues where kafalat_uniform_issues.proof_url = objects.name and kafalat_uniform_issues.tenant_id = my_tenant_id()
      union all select 1 from pool_payments where pool_payments.proof_url = objects.name and pool_payments.tenant_id = my_tenant_id()
      union all select 1 from sadqa_receipts where sadqa_receipts.proof_url = objects.name and sadqa_receipts.tenant_id = my_tenant_id()
    ))
    or exists (
      select 1 from ride_bookings rb where rb.announced_proof_url = objects.name
        and (is_route_administrator(rb.route_id) or is_route_operator(rb.route_id))
    )
  )
);

-- S20 (partial -- the specific "vehicle_media_update USING(true)" and
-- "fleet_ops_recipients/fleet_payment_recipients grants" items named in
-- the review could not be reproduced against the live schema as
-- described: vehicle_media's policies already carry a real condition
-- (not a bare true), and no fleet_ops_recipients/fleet_payment_recipients
-- table exists -- flagged to Rizwan as possibly stale rather than guessed
-- at. vehicle_media's policies DID still have the same two confirmed bug
-- patterns as everywhere else in this review though: an unscoped
-- current_admin_permission('manage_parties') and a bare can_manage_vehicle
-- (any fleet_staff) -- tightened those the same way as S2/S6/S17.
drop policy if exists vehicle_media_write on vehicle_media;
create policy vehicle_media_write on vehicle_media for insert
with check (is_admin_of_vehicle_village(vehicle_id) or exists (select 1 from vehicles v where v.id = vehicle_media.vehicle_id and v.portal_user_id = current_portal_user_id()) or is_vehicle_operator(vehicle_id));

drop policy if exists vehicle_media_delete on vehicle_media;
create policy vehicle_media_delete on vehicle_media for delete
using (is_admin_of_vehicle_village(vehicle_id) or exists (select 1 from vehicles v where v.id = vehicle_media.vehicle_id and v.portal_user_id = current_portal_user_id()) or is_vehicle_operator(vehicle_id));

drop policy if exists vehicle_media_update on vehicle_media;
create policy vehicle_media_update on vehicle_media for update
using (tenant_id = my_tenant_id() and (is_admin_of_vehicle_village(vehicle_id) or exists (select 1 from vehicles v where v.id = vehicle_media.vehicle_id and v.portal_user_id = current_portal_user_id()) or is_vehicle_operator(vehicle_id)))
with check (tenant_id = my_tenant_id() and (is_admin_of_vehicle_village(vehicle_id) or exists (select 1 from vehicles v where v.id = vehicle_media.vehicle_id and v.portal_user_id = current_portal_user_id()) or is_vehicle_operator(vehicle_id)));
