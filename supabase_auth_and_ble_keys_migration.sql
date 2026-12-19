-- ============================================================================
-- EGYESÍTETT MIGRÁCIÓ: FELHASZNÁLÓKEZELÉS (SUPABASE AUTH + 3 SZEREPKÖR +
-- FŐNI-JÓVÁHAGYÁS) + MONITOR BLE-KULCSOK + ÖSSZES PUBLIC TÁBLA RLS VÉDELME
-- Egyetlen futtatással mindent létrehoz a helyes sorrendben!
-- ============================================================================

-- 1. Felhasználói profilok tábla (a natív auth.users kiegészítése szerepkörrel és jóváhagyással)
CREATE TABLE IF NOT EXISTS public.user_profiles (
    id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    email text NOT NULL,
    display_name text NOT NULL DEFAULT 'Méhész',
    role text NOT NULL DEFAULT 'viewer' CHECK (role IN ('admin', 'helper', 'viewer')),
    is_approved boolean NOT NULL DEFAULT false,
    is_active boolean NOT NULL DEFAULT true,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.user_profiles
    ADD COLUMN IF NOT EXISTS is_approved boolean NOT NULL DEFAULT false;

-- 2. Jogosult telefonok BLE-kulcs táblája (ezt rántja le a Szerver és adja tovább a Monitoroknak)
CREATE TABLE IF NOT EXISTS public.authorized_ble_devices (
    device_id text PRIMARY KEY,
    user_id uuid NOT NULL REFERENCES public.user_profiles(id) ON DELETE CASCADE,
    device_label text NOT NULL DEFAULT 'Telefon',
    tag_id text NOT NULL UNIQUE,          -- 8 hex karakter (4 bájt egyedi azonosító)
    ble_secret_hex text NOT NULL,         -- 32 hex karakter (16 bájt HMAC-SHA256 titkos kulcs)
    is_enabled boolean NOT NULL DEFAULT true,
    last_seen_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

-- 3. Monoton verziószámláló tábla
CREATE TABLE IF NOT EXISTS public.ble_keyring_meta (
    id integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    version bigint NOT NULL DEFAULT 1,
    updated_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.ble_keyring_meta (id, version)
VALUES (1, 1)
ON CONFLICT (id) DO NOTHING;

CREATE OR REPLACE FUNCTION public.bump_ble_keyring_version()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    UPDATE public.ble_keyring_meta
    SET version = GREATEST(version + 1, EXTRACT(EPOCH FROM now())::bigint),
        updated_at = now()
    WHERE id = 1;
    RETURN COALESCE(NEW, OLD);
END;
$$;

DROP TRIGGER IF EXISTS trg_bump_keyring_on_device ON public.authorized_ble_devices;
CREATE TRIGGER trg_bump_keyring_on_device
AFTER INSERT OR UPDATE OR DELETE ON public.authorized_ble_devices
FOR EACH STATEMENT EXECUTE FUNCTION public.bump_ble_keyring_version();

DROP TRIGGER IF EXISTS trg_bump_keyring_on_profile ON public.user_profiles;
CREATE TRIGGER trg_bump_keyring_on_profile
AFTER UPDATE OF role, is_active, is_approved OR DELETE ON public.user_profiles
FOR EACH STATEMENT EXECUTE FUNCTION public.bump_ble_keyring_version();

-- 4. Automatikus profil-létrehozás regisztrációkor:
-- • Az 1. regisztráló felhasználó automatikusan 'admin' (Főni) ÉS azonnal jóváhagyott (is_approved = true)!
-- • Minden további regisztráló jóváhagyásra vár (is_approved = false), amíg a Főni be nem engedi!
CREATE OR REPLACE FUNCTION public.handle_new_auth_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    has_admin boolean;
    assigned_role text;
    auto_approved boolean;
    raw_name text;
BEGIN
    SELECT EXISTS (
        SELECT 1 FROM public.user_profiles WHERE role = 'admin'
    ) INTO has_admin;

    assigned_role := CASE WHEN has_admin THEN 'viewer' ELSE 'admin' END;
    auto_approved := NOT has_admin;
    raw_name := COALESCE(
        NULLIF(TRIM(NEW.raw_user_meta_data->>'display_name'), ''),
        SPLIT_PART(COALESCE(NEW.email, 'Méhész'), '@', 1)
    );

    INSERT INTO public.user_profiles (id, email, display_name, role, is_approved, is_active)
    VALUES (NEW.id, COALESCE(NEW.email, ''), raw_name, assigned_role, auto_approved, true)
    ON CONFLICT (id) DO NOTHING;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
AFTER INSERT ON auth.users
FOR EACH ROW EXECUTE FUNCTION public.handle_new_auth_user();

INSERT INTO public.user_profiles (id, email, display_name, role, is_approved, is_active)
SELECT
    u.id,
    COALESCE(u.email, ''),
    COALESCE(NULLIF(TRIM(u.raw_user_meta_data->>'display_name'), ''), SPLIT_PART(COALESCE(u.email, 'Főni'), '@', 1)),
    CASE WHEN ROW_NUMBER() OVER (ORDER BY u.created_at ASC) = 1
              AND NOT EXISTS (SELECT 1 FROM public.user_profiles WHERE role = 'admin')
         THEN 'admin'
         ELSE 'viewer'
    END,
    CASE WHEN ROW_NUMBER() OVER (ORDER BY u.created_at ASC) = 1
              AND NOT EXISTS (SELECT 1 FROM public.user_profiles WHERE role = 'admin')
         THEN true
         ELSE false
    END,
    true
FROM auth.users u
ON CONFLICT (id) DO NOTHING;

UPDATE public.user_profiles SET is_approved = true WHERE role = 'admin';

-- 5. RLS a felhasználókezelő táblákon
ALTER TABLE public.user_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.authorized_ble_devices ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.ble_keyring_meta ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.is_current_user_admin()
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = public
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.user_profiles
        WHERE id = auth.uid() AND role = 'admin' AND is_active = true AND is_approved = true
    );
$$;

CREATE OR REPLACE FUNCTION public.is_current_user_approved()
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = public
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.user_profiles
        WHERE id = auth.uid() AND is_active = true AND is_approved = true
    );
$$;

DROP POLICY IF EXISTS "profiles_select_authenticated" ON public.user_profiles;
CREATE POLICY "profiles_select_authenticated"
ON public.user_profiles FOR SELECT
TO authenticated
USING (id = auth.uid() OR public.is_current_user_admin());

DROP POLICY IF EXISTS "profiles_update_self_or_admin" ON public.user_profiles;
CREATE POLICY "profiles_update_self_or_admin"
ON public.user_profiles FOR UPDATE
TO authenticated
USING (public.is_current_user_admin())
WITH CHECK (public.is_current_user_admin());

DROP POLICY IF EXISTS "devices_select_own_or_admin" ON public.authorized_ble_devices;
CREATE POLICY "devices_select_own_or_admin"
ON public.authorized_ble_devices FOR SELECT
TO authenticated
USING (user_id = auth.uid() OR public.is_current_user_admin());

DROP POLICY IF EXISTS "devices_upsert_own" ON public.authorized_ble_devices;
CREATE POLICY "devices_upsert_own"
ON public.authorized_ble_devices FOR INSERT
TO authenticated
WITH CHECK ((user_id = auth.uid() AND public.is_current_user_approved()) OR public.is_current_user_admin());

DROP POLICY IF EXISTS "devices_update_own_or_admin" ON public.authorized_ble_devices;
CREATE POLICY "devices_update_own_or_admin"
ON public.authorized_ble_devices FOR UPDATE
TO authenticated
USING (user_id = auth.uid() OR public.is_current_user_admin())
WITH CHECK (user_id = auth.uid() OR public.is_current_user_admin());

DROP POLICY IF EXISTS "devices_delete_own_or_admin" ON public.authorized_ble_devices;
CREATE POLICY "devices_delete_own_or_admin"
ON public.authorized_ble_devices FOR DELETE
TO authenticated
USING (user_id = auth.uid() OR public.is_current_user_admin());

DROP POLICY IF EXISTS "keyring_meta_read_all" ON public.ble_keyring_meta;
CREATE POLICY "keyring_meta_read_all"
ON public.ble_keyring_meta FOR SELECT
TO anon, authenticated
USING (true);

-- 6. RPC a SIM7000G Szerver számára (szigorú RLS módban anonim hívó nem kaphatja meg a titkos BLE kulcsokat!)
CREATE OR REPLACE FUNCTION public.get_active_ble_keys(client_ver bigint DEFAULT 0)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    curr_ver bigint;
    keys_arr jsonb;
BEGIN
    -- Szigorú módban (strict_auth_only = true) csak jóváhagyott belépett felhasználó vagy service_role kérheti le
    IF auth.role() <> 'service_role' AND NOT public.can_read_apiary_data() THEN
        RAISE EXCEPTION 'Unauthorized: strict_auth_only is enabled'
            USING ERRCODE = '42501';
    END IF;

    SELECT version INTO curr_ver FROM public.ble_keyring_meta WHERE id = 1;
    curr_ver := COALESCE(curr_ver, 1);

    IF client_ver = curr_ver THEN
        RETURN jsonb_build_object(
            'ver', curr_ver,
            'unchanged', true
        );
    END IF;

    SELECT COALESCE(
        jsonb_agg(
            jsonb_build_object(
                't', UPPER(SUBSTRING(d.tag_id FROM 1 FOR 8)),
                's', UPPER(SUBSTRING(d.ble_secret_hex FROM 1 FOR 32)),
                'r', CASE WHEN p.role = 'admin' THEN 'F' ELSE 'S' END,
                'n', LEFT(p.display_name, 14)
            )
            ORDER BY d.updated_at DESC
        ),
        '[]'::jsonb
    )
    INTO keys_arr
    FROM public.authorized_ble_devices d
    JOIN public.user_profiles p ON p.id = d.user_id
    WHERE d.is_enabled = true
      AND p.is_active = true
      AND p.is_approved = true
      AND p.role IN ('admin', 'helper');

    RETURN jsonb_build_object(
        'ver', curr_ver,
        'unchanged', false,
        'keys', keys_arr
    );
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_active_ble_keys(bigint) TO anon, authenticated, service_role;

-- 7. Központi RLS szigorúsági kapcsoló ÉS az ÖSSZES public tábla RLS védelme
CREATE TABLE IF NOT EXISTS public.app_security_config (
    id integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    strict_auth_only boolean NOT NULL DEFAULT false,
    updated_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.app_security_config (id, strict_auth_only)
VALUES (1, false)
ON CONFLICT (id) DO NOTHING;

ALTER TABLE public.app_security_config ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.is_strict_auth_enabled()
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = public
AS $$
    SELECT COALESCE(
        (SELECT strict_auth_only FROM public.app_security_config WHERE id = 1),
        false
    );
$$;

CREATE OR REPLACE FUNCTION public.can_read_apiary_data()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = public
AS $$
BEGIN
    IF NOT public.is_strict_auth_enabled() THEN
        RETURN true;
    END IF;
    RETURN public.is_current_user_approved();
END;
$$;

CREATE OR REPLACE FUNCTION public.can_write_apiary_data()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = public
AS $$
BEGIN
    IF NOT public.is_strict_auth_enabled() THEN
        RETURN true;
    END IF;
    RETURN EXISTS (
        SELECT 1 FROM public.user_profiles
        WHERE id = auth.uid()
          AND is_active = true
          AND is_approved = true
          AND role IN ('admin', 'helper')
    );
END;
$$;

DROP POLICY IF EXISTS "security_cfg_select" ON public.app_security_config;
CREATE POLICY "security_cfg_select"
ON public.app_security_config FOR SELECT
TO anon, authenticated
USING (true);

DROP POLICY IF EXISTS "security_cfg_update" ON public.app_security_config;
CREATE POLICY "security_cfg_update"
ON public.app_security_config FOR UPDATE
TO anon, authenticated
USING (NOT public.is_strict_auth_enabled() OR public.is_current_user_admin())
WITH CHECK (NOT public.is_strict_auth_enabled() OR public.is_current_user_admin());

DO $$
DECLARE
    tbl record;
BEGIN
    FOR tbl IN
        SELECT t.tablename
        FROM pg_tables t
        JOIN pg_class c ON c.relname = t.tablename
        JOIN pg_namespace n ON n.oid = c.relnamespace AND n.nspname = t.schemaname
        WHERE t.schemaname = 'public'
          AND t.tablename NOT IN (
              'user_profiles',
              'authorized_ble_devices',
              'ble_keyring_meta',
              'app_security_config',
              'spatial_ref_sys'
          )
          AND NOT EXISTS (
              SELECT 1
              FROM pg_depend d
              WHERE d.classid = 'pg_class'::regclass
                AND d.objid = c.oid
                AND d.deptype = 'e'
          )
    LOOP
        EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY;', tbl.tablename);

        EXECUTE format('DROP POLICY IF EXISTS allow_all_apiary_access ON public.%I;', tbl.tablename);
        EXECUTE format('DROP POLICY IF EXISTS "allow_all_apiary_access" ON public.%I;', tbl.tablename);
        EXECUTE format('DROP POLICY IF EXISTS "apiary_read_policy" ON public.%I;', tbl.tablename);
        EXECUTE format('DROP POLICY IF EXISTS "apiary_insert_policy" ON public.%I;', tbl.tablename);
        EXECUTE format('DROP POLICY IF EXISTS "apiary_update_policy" ON public.%I;', tbl.tablename);
        EXECUTE format('DROP POLICY IF EXISTS "apiary_delete_policy" ON public.%I;', tbl.tablename);

        EXECUTE format(
            'CREATE POLICY "apiary_read_policy" ON public.%I FOR SELECT TO anon, authenticated USING (public.can_read_apiary_data());',
            tbl.tablename
        );

        IF tbl.tablename IN ('hive_meters', 'weather_logs') THEN
            EXECUTE format(
                'CREATE POLICY "apiary_insert_policy" ON public.%I FOR INSERT TO anon, authenticated WITH CHECK (true);',
                tbl.tablename
            );
        ELSE
            EXECUTE format(
                'CREATE POLICY "apiary_insert_policy" ON public.%I FOR INSERT TO anon, authenticated WITH CHECK (public.can_write_apiary_data());',
                tbl.tablename
            );
        END IF;

        EXECUTE format(
            'CREATE POLICY "apiary_update_policy" ON public.%I FOR UPDATE TO anon, authenticated USING (public.can_write_apiary_data()) WITH CHECK (public.can_write_apiary_data());',
            tbl.tablename
        );
        EXECUTE format(
            'CREATE POLICY "apiary_delete_policy" ON public.%I FOR DELETE TO anon, authenticated USING (public.can_write_apiary_data());',
            tbl.tablename
        );
    END LOOP;
END;
$$;
