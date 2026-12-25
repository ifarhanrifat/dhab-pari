-- Two real gaps found on the same live terminal-staff QA pass as 1203:
-- 1) A terminal staff member who sends a cash remittance has no page
--    anywhere to look back at what they sent and when -- the only list
--    on the Cash Settlements page (fleet_pending_counter_remittances)
--    only shows pending ones, and only to the receiver/owner/accountant,
--    never the sender. New fleet_counter_remittance_history(p_fleet_id)
--    covers both pending and confirmed, visible to whoever sent or
--    received each one (plus owner/accountant, fleet-wide).
-- 2) There is no way to record a cost incurred AT a terminal itself
--    (rent, electricity, cleaning, a guard's wage) -- only per-VEHICLE
--    expenses exist (vehicle_expenses/record_vehicle_expense), and
--    terminal_staff is explicitly blocked from those. New
--    fleet_counter_expenses table + record_counter_expense/
--    fleet_counter_expense_history, gated by the same per-role
--    permission system 885 already built for cash/bookings/schedule --
--    a role only gets this once the owner grants the new 'expenses'
--    module, same as every other delegated capability.

create table public.fleet_counter_expenses (
  id uuid primary key default gen_random_uuid(),
  counter_id uuid not null references public.fleet_counters(id) on delete cascade,
  category varchar not null check (category in ('rent', 'electricity', 'cleaning', 'security', 'staff', 'maintenance', 'other')),
  amount_pkr numeric not null check (amount_pkr > 0),
  note text,
  expense_date date not null default ((now() at time zone 'Asia/Karachi')::date),
  recorded_by_portal_user_id uuid not null references public.portal_users(id),
  created_at timestamptz not null default now()
);
alter table public.fleet_counter_expenses enable row level security;
-- Zero policies, same as every other fleet financial table here --
-- access only through the SECURITY DEFINER RPCs below.

create index fleet_counter_expenses_counter_id_idx on public.fleet_counter_expenses(counter_id);

-- 885's permission matrix gained a 4th module ('staff_payroll', 'cash',
-- 'bookings', 'schedule') the day this file was last touched; 'expenses'
-- is the 5th. fleet_staff_role_has_permission() itself needs no change --
-- it already falls through to the generic fleet_role_permissions lookup
-- for any module it doesn't special-case (only 'cash'+'accountant' is
-- hardcoded true there), so a role simply has no expense access until
-- the owner explicitly grants it, exactly like 'bookings'/'schedule'.

alter table public.fleet_role_permissions drop constraint fleet_role_permissions_module_check;
alter table public.fleet_role_permissions add constraint fleet_role_permissions_module_check
  check (module in ('staff_payroll', 'cash', 'bookings', 'schedule', 'expenses'));

create or replace function public.set_fleet_role_permission(p_fleet_id uuid, p_role character varying, p_module character varying, p_can_edit boolean)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
DECLARE v_portal_user_id uuid := current_portal_user_id();
BEGIN
  IF NOT EXISTS (SELECT 1 FROM fleets WHERE id = p_fleet_id AND owning_portal_user_id = v_portal_user_id) THEN
    RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF p_role NOT IN ('terminal_staff', 'accountant') THEN RAISE EXCEPTION 'Unknown role.' USING ERRCODE = 'P0001'; END IF;
  IF p_module NOT IN ('staff_payroll', 'cash', 'bookings', 'schedule', 'expenses') THEN RAISE EXCEPTION 'Unknown module.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO fleet_role_permissions (fleet_id, role, module, can_edit, granted_by_portal_user_id)
  VALUES (p_fleet_id, p_role, p_module, p_can_edit, v_portal_user_id)
  ON CONFLICT (fleet_id, role, module) DO UPDATE SET can_edit = EXCLUDED.can_edit, granted_at = now(), granted_by_portal_user_id = EXCLUDED.granted_by_portal_user_id;
END;
$function$;

create or replace function public.fleet_role_permissions_matrix(p_fleet_id uuid)
 returns table(role character varying, module character varying, can_edit boolean)
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  SELECT r.role, m.module,
    CASE WHEN r.role = 'accountant' AND m.module = 'cash' THEN true ELSE COALESCE(p.can_edit, false) END
  FROM (VALUES ('terminal_staff'), ('accountant')) AS r(role)
  CROSS JOIN (VALUES ('staff_payroll'), ('cash'), ('bookings'), ('schedule'), ('expenses')) AS m(module)
  LEFT JOIN fleet_role_permissions p ON p.fleet_id = p_fleet_id AND p.role = r.role AND p.module = m.module
  WHERE EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id());
$function$;

-- Same shape as can_edit_cash right above it -- true for the owner, or
-- for a role the owner has granted the 'expenses' module to.
create or replace function public.my_managed_fleet()
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  SELECT jsonb_build_object(
    'fleet_id', f.id, 'name', f.name, 'is_owner', f.owning_portal_user_id = current_portal_user_id(),
    'role', (SELECT fs.role FROM fleet_staff fs WHERE fs.fleet_id = f.id AND fs.portal_user_id = current_portal_user_id() LIMIT 1),
    'can_edit_cash', f.owning_portal_user_id = current_portal_user_id()
      OR fleet_staff_role_has_permission(f.id, (SELECT fs.role FROM fleet_staff fs WHERE fs.fleet_id = f.id AND fs.portal_user_id = current_portal_user_id() LIMIT 1), 'cash'),
    'can_edit_expenses', f.owning_portal_user_id = current_portal_user_id()
      OR fleet_staff_role_has_permission(f.id, (SELECT fs.role FROM fleet_staff fs WHERE fs.fleet_id = f.id AND fs.portal_user_id = current_portal_user_id() LIMIT 1), 'expenses')
  )
  FROM fleets f
  WHERE f.owning_portal_user_id = current_portal_user_id()
     OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = f.id AND fs.portal_user_id = current_portal_user_id() AND fs.role != 'driver')
  ORDER BY (f.owning_portal_user_id = current_portal_user_id()) DESC
  LIMIT 1;
$function$;

-- record_counter_remittance's own access rule, reused exactly: owner
-- always; accountant always (once granted, same as cash's hardcoded
-- always-on); any other granted role only on their own assigned counter
-- (fleet_staff.counter_id) -- never fleet-wide, mirroring 1160's "a
-- terminal_staff's cash permission was only ever meant to cover their
-- own counter" rule for this new module too.
create or replace function public.record_counter_expense(p_counter_id uuid, p_category character varying, p_amount_pkr numeric, p_note text default null::text, p_expense_date date default null::date)
 returns uuid
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_id uuid;
  v_fleet_id uuid;
  v_is_owner boolean;
  v_role varchar;
  v_my_counter_id uuid;
BEGIN
  SELECT c.fleet_id INTO v_fleet_id FROM fleet_counters c WHERE c.id = p_counter_id;
  IF v_fleet_id IS NULL THEN RAISE EXCEPTION 'Counter not found.' USING ERRCODE = 'P0001'; END IF;

  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = v_fleet_id AND f.owning_portal_user_id = v_portal_user_id);
  SELECT fs.role, fs.counter_id INTO v_role, v_my_counter_id FROM fleet_staff fs WHERE fs.fleet_id = v_fleet_id AND fs.portal_user_id = v_portal_user_id;

  IF NOT (
    v_is_owner
    OR (fleet_staff_role_has_permission(v_fleet_id, v_role, 'expenses') AND (v_role = 'accountant' OR v_my_counter_id = p_counter_id))
  ) THEN
    RAISE EXCEPTION 'You do not have expense-recording access on this counter.' USING ERRCODE = 'P0001';
  END IF;

  IF p_category NOT IN ('rent', 'electricity', 'cleaning', 'security', 'staff', 'maintenance', 'other') THEN
    RAISE EXCEPTION 'Invalid expense category.' USING ERRCODE = 'P0001';
  END IF;
  IF p_amount_pkr IS NULL OR p_amount_pkr <= 0 THEN RAISE EXCEPTION 'Enter a real amount.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO fleet_counter_expenses (counter_id, category, amount_pkr, note, expense_date, recorded_by_portal_user_id)
  VALUES (p_counter_id, p_category, p_amount_pkr, nullif(trim(coalesce(p_note, '')), ''), coalesce(p_expense_date, (now() AT TIME ZONE 'Asia/Karachi')::date), v_portal_user_id)
  RETURNING id INTO v_id;
  PERFORM log_fleet_action(v_fleet_id, 'counter_expense_recorded', jsonb_build_object('counter_id', p_counter_id, 'category', p_category, 'amount_pkr', p_amount_pkr));
  RETURN v_id;
END;
$function$;

create or replace function public.fleet_counter_expense_history(p_fleet_id uuid, p_limit integer default 50)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
DECLARE v_is_owner boolean; v_role varchar; v_my_counter_id uuid;
BEGIN
  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id());
  SELECT fs.role, fs.counter_id INTO v_role, v_my_counter_id FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  IF NOT (v_is_owner OR v_role IS NOT NULL) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(row ORDER BY sort_time DESC) FROM (
      SELECT jsonb_build_object(
        'id', e.id, 'category', e.category, 'amount_pkr', e.amount_pkr, 'note', e.note,
        'expense_date', e.expense_date, 'created_at', e.created_at,
        'counter_label', fc.city || COALESCE(' · ' || fc.name, ''),
        'recorded_by_name', pu.full_name
      ) AS row, e.created_at AS sort_time
      FROM fleet_counter_expenses e
      JOIN fleet_counters fc ON fc.id = e.counter_id
      LEFT JOIN portal_users pu ON pu.id = e.recorded_by_portal_user_id
      WHERE fc.fleet_id = p_fleet_id
        AND (v_is_owner OR v_role = 'accountant' OR e.counter_id = v_my_counter_id)
      ORDER BY e.created_at DESC
      LIMIT p_limit
    ) sub
  ), '[]'::jsonb);
END;
$function$;

create or replace function public.fleet_counter_remittance_history(p_fleet_id uuid, p_limit integer default 50)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
DECLARE v_is_owner boolean; v_role varchar;
BEGIN
  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id());
  SELECT fs.role INTO v_role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  IF NOT (v_is_owner OR v_role IS NOT NULL) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(row ORDER BY sort_time DESC) FROM (
      SELECT jsonb_build_object(
        'id', r.id, 'amount_pkr', r.amount_pkr, 'note', r.note, 'status', r.status,
        'created_at', r.created_at, 'confirmed_at', r.confirmed_at,
        'counter_label', fc.city || COALESCE(' · ' || fc.name, ''),
        'recorded_by_name', pu.full_name, 'received_by_name', pu2.full_name
      ) AS row, r.created_at AS sort_time
      FROM fleet_counter_remittances r
      JOIN fleet_counters fc ON fc.id = r.counter_id
      LEFT JOIN portal_users pu ON pu.id = r.recorded_by_portal_user_id
      LEFT JOIN portal_users pu2 ON pu2.id = r.received_by_portal_user_id
      WHERE fc.fleet_id = p_fleet_id
        AND (
          v_is_owner OR v_role = 'accountant'
          OR r.recorded_by_portal_user_id = current_portal_user_id()
          OR r.received_by_portal_user_id = current_portal_user_id()
        )
      ORDER BY r.created_at DESC
      LIMIT p_limit
    ) sub
  ), '[]'::jsonb);
END;
$function$;
