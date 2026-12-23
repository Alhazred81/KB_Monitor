-- ============================================================================
-- Supabase migráció: Hibrid "Főni a telephelyen" (Karbantartási Jelenlét) tábla és RPC
-- Futtasd le a Supabase Dashboard -> SQL Editor felületén (idempotens, többször futtatható)!
-- ============================================================================

-- 1. APIARY_PRESENCE tábla:
-- Tárolja a gazda (telefon / helyi BLE / Hall-mágnes) érvényes jelenléti ablakát,
-- hogy a SIM7000G szerver és a felhő riasztáskor tudja: "Nyugi, a főni dolgozik a kaptáraknál!"
CREATE TABLE IF NOT EXISTS public.apiary_presence (
  device_id TEXT PRIMARY KEY,
  owner_label TEXT NOT NULL DEFAULT 'Főni',
  auth_source TEXT NOT NULL DEFAULT 'gps_pre_arrival',
  -- Lehetséges auth_source értékek:
  --   'ble_verified'      : Helyi kriptográfiai (HMAC-SHA256) BLE kézfogás közvetlenül a kaptárnál (100% biztos)
  --   'wifi_ap_verified'  : Helyi Wi-Fi AP HMAC kézfogás a szerverrel (100% biztos)
  --   'hall_magnet'       : Rejtett Hall-mágnes kód a szerver dobozán (100% biztos)
  --   'gps_pre_arrival'   : Útközben (amíg még volt 4G térerő, <= 5 km-en belül) küldött előzetes GPS bejelentkezés
  --   'manual_pre_arm'    : Indulás előtt az appban kézzel aktivált terepi munkamenet
  latitude DOUBLE PRECISION,
  longitude DOUBLE PRECISION,
  nearest_hive_mac TEXT,
  distance_meters DOUBLE PRECISION,
  started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  valid_until TIMESTAMPTZ NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.apiary_presence IS
  'A méhész (Főni) aktív telephelyi vagy megközelítési jelenléte a vakriasztások intelligens elnyomásához.';

CREATE INDEX IF NOT EXISTS idx_apiary_presence_valid_until
  ON public.apiary_presence (valid_until DESC);

-- RLS engedélyezése anon / authenticated klienseknek (Flutter app + SIM7000G modem)
ALTER TABLE public.apiary_presence ENABLE ROW LEVEL SECURITY;

-- Korábbi túlságosan engedékeny policy eltávolítása; a szigorítást a supabase_enable_rls_all_tables.sql végzi
DROP POLICY IF EXISTS allow_all_apiary_access ON public.apiary_presence;
DROP POLICY IF EXISTS "allow_all_apiary_access" ON public.apiary_presence;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'apiary_presence'
      AND policyname = 'apiary_presence_read_policy'
  ) THEN
    CREATE POLICY apiary_presence_read_policy
      ON public.apiary_presence
      FOR SELECT
      TO anon, authenticated
      USING (public.can_read_apiary_data());
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'apiary_presence'
      AND policyname = 'apiary_presence_write_policy'
  ) THEN
    CREATE POLICY apiary_presence_write_policy
      ON public.apiary_presence
      FOR ALL
      TO anon, authenticated
      USING (public.can_write_apiary_data())
      WITH CHECK (public.can_write_apiary_data());
  END IF;
END $$;

-- 2. Könnyűsúlyú RPC függvény a SIM7000G szerver számára (egyetlen apró JSON válasz < 180 bájt!):
-- POST /rest/v1/rpc/is_boss_present
CREATE OR REPLACE FUNCTION public.is_boss_present(
  max_distance_m DOUBLE PRECISION DEFAULT 5000.0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  rec RECORD;
BEGIN
  SELECT
    device_id,
    owner_label,
    auth_source,
    nearest_hive_mac,
    distance_meters,
    valid_until,
    GREATEST(0, EXTRACT(EPOCH FROM (valid_until - now()))::INT / 60) AS remaining_min
  INTO rec
  FROM public.apiary_presence
  WHERE valid_until > now()
    AND device_id <> 'STATIC_BLE_KEY'
    AND COALESCE(auth_source, '') <> 'static_ble_key'
    AND (
      auth_source IN ('ble_verified', 'wifi_ap_verified', 'hall_magnet', 'manual_pre_arm')
      OR distance_meters IS NULL
      OR distance_meters <= max_distance_m
    )
  ORDER BY
    CASE
      WHEN auth_source IN ('ble_verified', 'wifi_ap_verified', 'hall_magnet') THEN 1
      WHEN auth_source = 'manual_pre_arm' THEN 2
      ELSE 3
    END,
    valid_until DESC
  LIMIT 1;

  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'present', false,
      'msg', 'Nincs aktív jelenlét – éles riasztás engedélyezve!'
    );
  END IF;

  RETURN jsonb_build_object(
    'present', true,
    'owner', rec.owner_label,
    'source', rec.auth_source,
    'local_verified', rec.auth_source IN ('ble_verified', 'wifi_ap_verified', 'hall_magnet'),
    'remaining_min', rec.remaining_min,
    'msg', 'Nyugi, a főni van itt!'
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.is_boss_present(DOUBLE PRECISION) TO anon, authenticated;
