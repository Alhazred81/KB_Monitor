-- ============================================================================
-- RLS (ROW-LEVEL SECURITY) BEKAPCSOLÁSA AZ ÖSSZES PUBLIC TÁBLÁN
-- Megszünteti a Supabase Security Advisor "rls_disabled_in_public" hibáit!
--
-- Működés:
-- • Amíg az appban a Felhasználókezelés KI van kapcsolva (strict_auth_only = false),
--   az app belépés nélkül ÉS az ESP32 SIM7000G modem is zavartalanul működik.
-- • Amint bekapcsolod a Felhasználókezelést (strict_auth_only = true), a kaptárak
--   adatait KIZÁRÓLAG jóváhagyott (is_approved = true) belépett felhasználók látják
--   (Főni/Segítő írhat is, Megfigyelő csak olvashat), a SIM7000G modem pedig
--   anon kulccsal csak új mérési adatot (hive_meters / weather_logs) szúrhat be!
-- ============================================================================

-- 1. Központi RLS szigorúsági kapcsoló tábla
CREATE TABLE IF NOT EXISTS public.app_security_config (
    id integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    strict_auth_only boolean NOT NULL DEFAULT false,
    updated_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.app_security_config (id, strict_auth_only)
VALUES (1, false)
ON CONFLICT (id) DO NOTHING;

ALTER TABLE public.app_security_config ENABLE ROW LEVEL SECURITY;

-- Biztonsági segédfüggvények (ha a user_profiles migráció már lefutott, azt használják)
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
    RETURN EXISTS (
        SELECT 1 FROM public.user_profiles
        WHERE id = auth.uid() AND is_active = true AND is_approved = true
    );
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

-- 2. Automatikus RLS bekapcsolás ÉS szabály-létrehozás a public séma ÖSSZES üzleti tábláján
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
        -- RLS engedélyezése az adott táblán (megszünteti az rls_disabled_in_public hibát)
        EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY;', tbl.tablename);

        -- Korábbi automatikus ÉS régi nyitott (allow_all_apiary_access, Anon ... read/write) szabályok törlése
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

        -- Olvasás (SELECT): kompatibilis módban nyitott, szigorú módban csak jóváhagyott belépett user (Főni/Segítő/Megfigyelő)
        EXECUTE format(
            'CREATE POLICY "apiary_read_policy" ON public.%I FOR SELECT TO anon, authenticated USING (public.can_read_apiary_data());',
            tbl.tablename
        );

        -- Telemetria táblákba (hive_meters, weather_logs) a SIM7000G modem szigorú módban is beküldhet mérést (INSERT),
        -- de törölni vagy átírni már csak Főni / Segítő tud!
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

        -- Módosítás (UPDATE) és Törlés (DELETE): szigorú módban kizárólag jóváhagyott Főni és Segítő!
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
