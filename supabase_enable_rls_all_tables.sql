-- ============================================================================
-- ENABLE ROW-LEVEL SECURITY (RLS) ACROSS ALL PUBLIC APIARY TABLES
-- Resolves Supabase Security Advisor "rls_disabled_in_public" warnings.
--
-- Behavior:
-- - While User Management is DISABLED in the app (strict_auth_only = false),
--   both unauthenticated app clients and the ESP32 SIM7000G modem operate normally.
-- - Once User Management is ENABLED (strict_auth_only = true), hive/apiary data
--   is readable ONLY by active, approved authenticated users (admin/helper can
--   also write; observer is read-only), while the SIM7000G modem using the anon
--   key can still INSERT new telemetry rows into hive_meters and weather_logs.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. CENTRAL RLS STRICTNESS TOGGLE TABLE
-- Singleton configuration table (id = 1 enforced by CHECK constraint) storing
-- whether strict authenticated access control is active.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.app_security_config (
    id integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    strict_auth_only boolean NOT NULL DEFAULT false,
    updated_at timestamptz NOT NULL DEFAULT now()
);

-- Seed the singleton row in permissive compatibility mode if not yet present.
INSERT INTO public.app_security_config (id, strict_auth_only)
VALUES (1, false)
ON CONFLICT (id) DO NOTHING;

ALTER TABLE public.app_security_config ENABLE ROW LEVEL SECURITY;

-- ----------------------------------------------------------------------------
-- SECURITY HELPER FUNCTIONS
-- Executed with SECURITY DEFINER and pinned search_path = public so RLS policies
-- can safely inspect app_security_config and user_profiles regardless of caller.
-- ----------------------------------------------------------------------------

-- Returns true if strict authentication mode is currently enabled (defaults to false).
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

-- Returns true if the caller may read apiary data: always allowed when strict
-- mode is off, otherwise requires an active, approved row in public.user_profiles.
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
    RETURN EXISTS (
        SELECT 1 FROM public.user_profiles
        WHERE id = auth.uid() AND is_active = true AND is_approved = true
    );
END;
$$;

-- Returns true if the caller may insert/update/delete apiary data: always allowed
-- when strict mode is off, otherwise requires an active, approved 'admin' or 'helper'.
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

-- Allow both anon and authenticated clients to read the security mode flag
-- so the app knows whether login is required before authenticating.
DROP POLICY IF EXISTS "security_cfg_select" ON public.app_security_config;
CREATE POLICY "security_cfg_select"
ON public.app_security_config FOR SELECT
TO anon, authenticated
USING (true);

-- Allow toggling strict_auth_only openly before strict mode is enabled,
-- and restrict subsequent updates to active, approved administrators only.
DROP POLICY IF EXISTS "security_cfg_update" ON public.app_security_config;
CREATE POLICY "security_cfg_update"
ON public.app_security_config FOR UPDATE
TO anon, authenticated
USING (
    NOT public.is_strict_auth_enabled()
    OR EXISTS (
        SELECT 1 FROM public.user_profiles
        WHERE id = auth.uid() AND role = 'admin' AND is_active = true AND is_approved = true
    )
)
WITH CHECK (
    NOT public.is_strict_auth_enabled()
    OR EXISTS (
        SELECT 1 FROM public.user_profiles
        WHERE id = auth.uid() AND role = 'admin' AND is_active = true AND is_approved = true
    )
);

-- ----------------------------------------------------------------------------
-- 2. AUTOMATIC RLS ENABLEMENT & POLICY PROVISIONING FOR ALL BUSINESS TABLES
-- Iterates over every non-excluded table in the public schema (skipping auth,
-- device/keyring, gateway, notification, and extension-owned tables) to enable
-- RLS, remove legacy permissive policies, and apply uniform read/write rules.
-- ----------------------------------------------------------------------------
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
          -- Exclude tables that manage their own dedicated RLS policies or system metadata.
          AND t.tablename NOT IN (
              'user_profiles',
              'authorized_ble_devices',
              'ble_keyring_meta',
              'app_security_config',
              'gateway_tokens',
              'ntfy_site_channels',
              'spatial_ref_sys'
          )
          -- Exclude tables owned by installed PostgreSQL extensions (deptype = 'e').
          AND NOT EXISTS (
              SELECT 1
              FROM pg_depend d
              WHERE d.classid = 'pg_class'::regclass
                AND d.objid = c.oid
                AND d.deptype = 'e'
          )
    LOOP
        -- Enable Row-Level Security on the table (clears rls_disabled_in_public).
        EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY;', tbl.tablename);

        -- Drop legacy wide-open policies and any previously generated apiary policies for idempotency.
        EXECUTE format('DROP POLICY IF EXISTS allow_all_apiary_access ON public.%I;', tbl.tablename);
        EXECUTE format('DROP POLICY IF EXISTS "allow_all_apiary_access" ON public.%I;', tbl.tablename);
        EXECUTE format('DROP POLICY IF EXISTS "Anon monitors read/write" ON public.%I;', tbl.tablename);
        EXECUTE format('DROP POLICY IF EXISTS "Anon bodies read/write" ON public.%I;', tbl.tablename);
        EXECUTE format('DROP POLICY IF EXISTS "Anon treatments read/write" ON public.%I;', tbl.tablename);
        EXECUTE format('DROP POLICY IF EXISTS "Anon history read/write" ON public.%I;', tbl.tablename);
        EXECUTE format('DROP POLICY IF EXISTS "Anon pumps read/write" ON public.%I;', tbl.tablename);
        EXECUTE format('DROP POLICY IF EXISTS "Anon queens read/write" ON public.%I;', tbl.tablename);
        EXECUTE format('DROP POLICY IF EXISTS "apiary_read_policy" ON public.%I;', tbl.tablename);
        EXECUTE format('DROP POLICY IF EXISTS "apiary_insert_policy" ON public.%I;', tbl.tablename);
        EXECUTE format('DROP POLICY IF EXISTS "apiary_update_policy" ON public.%I;', tbl.tablename);
        EXECUTE format('DROP POLICY IF EXISTS "apiary_delete_policy" ON public.%I;', tbl.tablename);

        -- SELECT: open in compatibility mode; restricted to approved active users in strict mode.
        EXECUTE format(
            'CREATE POLICY "apiary_read_policy" ON public.%I FOR SELECT TO anon, authenticated USING (public.can_read_apiary_data());',
            tbl.tablename
        );

        -- INSERT: telemetry tables (hive_meters, weather_logs) always accept anon inserts
        -- from the SIM7000G modem even in strict mode, while updates/deletes stay restricted.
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

        -- UPDATE and DELETE: restricted to approved active 'admin' and 'helper' roles in strict mode.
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
