-- ============================================================================
-- FELHASZNÁLÓKEZELÉS (SUPABASE AUTH + 3 SZEREPKÖR) ÉS MONITOR BLE-KULCSOK
-- Futtasd a Supabase Dashboard -> SQL Editor felületén!
-- Szerepkörök:
--   'admin'  = Főni (teljes hozzáférés + felhasználókezelés + BLE riasztás-feloldás)
--   'helper' = Segítő / Méhész (kaptárkezelés + BLE riasztás-feloldás)
--   'viewer' = Megfigyelő (csak olvasás, NEM kap BLE riasztás-feloldó kulcsot!)
-- ============================================================================

-- 1. Felhasználói profilok tábla (a natív auth.users kiegészítése szerepkörrel)
CREATE TABLE IF NOT EXISTS public.user_profiles (
    id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    email text NOT NULL,
    display_name text NOT NULL DEFAULT 'Méhész',
    role text NOT NULL DEFAULT 'viewer' CHECK (role IN ('admin', 'helper', 'viewer')),
    is_active boolean NOT NULL DEFAULT true,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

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

-- 3. Monoton verziószámláló tábla, hogy a Szerver és a Monitorok tudják, mikor változott a kulcslista
CREATE TABLE IF NOT EXISTS public.ble_keyring_meta (
    id integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    version bigint NOT NULL DEFAULT 1,
    updated_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.ble_keyring_meta (id, version)
VALUES (1, 1)
ON CONFLICT (id) DO NOTHING;

-- Segédfüggvény: kulcslista verzió léptetése bármilyen szerepkör/aktív/eszköz változáskor
CREATE OR REPLACE FUNCTION public.bump_ble_keyring_version()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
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
AFTER UPDATE OF role, is_active OR DELETE ON public.user_profiles
FOR EACH STATEMENT EXECUTE FUNCTION public.bump_ble_keyring_version();

-- 4. Automatikus profil-létrehozás regisztrációkor:
-- Az ELSŐ regisztráló felhasználó automatikusan 'admin' (Főni) lesz,
-- minden további regisztráló 'viewer' (Megfigyelő), amíg a Főni át nem állítja!
CREATE OR REPLACE FUNCTION public.handle_new_auth_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    has_admin boolean;
    assigned_role text;
    raw_name text;
BEGIN
    SELECT EXISTS (
        SELECT 1 FROM public.user_profiles WHERE role = 'admin'
    ) INTO has_admin;

    assigned_role := CASE WHEN has_admin THEN 'viewer' ELSE 'admin' END;
    raw_name := COALESCE(
        NULLIF(TRIM(NEW.raw_user_meta_data->>'display_name'), ''),
        SPLIT_PART(COALESCE(NEW.email, 'Méhész'), '@', 1)
    );

    INSERT INTO public.user_profiles (id, email, display_name, role, is_active)
    VALUES (NEW.id, COALESCE(NEW.email, ''), raw_name, assigned_role, true)
    ON CONFLICT (id) DO NOTHING;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
AFTER INSERT ON auth.users
FOR EACH ROW EXECUTE FUNCTION public.handle_new_auth_user();

-- Ha már voltak korábban regisztrált auth.users sorok, pótoljuk a profiljukat:
INSERT INTO public.user_profiles (id, email, display_name, role, is_active)
SELECT
    u.id,
    COALESCE(u.email, ''),
    COALESCE(NULLIF(TRIM(u.raw_user_meta_data->>'display_name'), ''), SPLIT_PART(COALESCE(u.email, 'Főni'), '@', 1)),
    CASE WHEN ROW_NUMBER() OVER (ORDER BY u.created_at ASC) = 1
              AND NOT EXISTS (SELECT 1 FROM public.user_profiles WHERE role = 'admin')
         THEN 'admin'
         ELSE 'viewer'
    END,
    true
FROM auth.users u
ON CONFLICT (id) DO NOTHING;

-- 5. RLS (Row Level Security) szabályok
ALTER TABLE public.user_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.authorized_ble_devices ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.ble_keyring_meta ENABLE ROW LEVEL SECURITY;

-- Segédfüggvény rekurziómentes admin-ellenőrzéshez
CREATE OR REPLACE FUNCTION public.is_current_user_admin()
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = public
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.user_profiles
        WHERE id = auth.uid() AND role = 'admin' AND is_active = true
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
WITH CHECK (user_id = auth.uid() OR public.is_current_user_admin());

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

-- 6. RPC a SIM7000G Szerver számára (a szokásos jelentéseknél hívja):
-- KIZÁRÓLAG az aktív 'admin' (Főni) és 'helper' (Segítő) felhasználók engedélyezett
-- telefonjainak BLE-kulcsait adja vissza, tömör JSON formátumban!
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
    SELECT version INTO curr_ver FROM public.ble_keyring_meta WHERE id = 1;
    curr_ver := COALESCE(curr_ver, 1);

    -- Ha a szervernek már megvan pontosan ez a verzió, nem küldjük feleslegesen újra a tömböt (2G adatspórolás!)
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
      AND p.role IN ('admin', 'helper');

    RETURN jsonb_build_object(
        'ver', curr_ver,
        'unchanged', false,
        'keys', keys_arr
    );
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_active_ble_keys(bigint) TO anon, authenticated, service_role;
