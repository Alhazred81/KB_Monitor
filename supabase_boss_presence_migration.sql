-- ============================================================================
-- SUPABASE MIGRATION: HYBRID "BOSS ON SITE" MAINTENANCE PRESENCE TABLE & RPC
-- ============================================================================
-- Purpose: Creates `public.apiary_presence` and the lightweight `is_boss_present`
-- RPC so the SIM7000G gateway and cloud alerting logic can suppress false
-- theft/tamper alarms while an authorized beekeeper is working at or
-- approaching the apiary.
-- Run in the Supabase Dashboard -> SQL Editor (idempotent, safe to re-run).
-- ============================================================================

-- 1. `apiary_presence` table:
-- Stores active presence windows per device (phone / local BLE / Hall magnet)
-- so the SIM7000G gateway and cloud services know an authorized beekeeper is on site.
CREATE TABLE IF NOT EXISTS public.apiary_presence (
  device_id TEXT PRIMARY KEY,
  owner_label TEXT NOT NULL DEFAULT 'Főni',
  auth_source TEXT NOT NULL DEFAULT 'gps_pre_arrival',
  -- Supported `auth_source` values:
  --   'ble_verified'     : Local cryptographic (HMAC-SHA256) BLE handshake directly at the hive (high confidence)
  --   'wifi_ap_verified' : Local Wi-Fi AP HMAC handshake with the gateway server (high confidence)
  --   'hall_magnet'      : Hidden Hall-effect magnet code on the gateway enclosure (high confidence)
  --   'gps_pre_arrival'  : Pre-arrival GPS check-in sent while en route (<= 5 km while 4G signal is available)
  --   'manual_pre_arm'   : Field work session manually activated in the mobile app before departure
  latitude DOUBLE PRECISION,
  longitude DOUBLE PRECISION,
  nearest_hive_mac TEXT,
  distance_meters DOUBLE PRECISION,
  started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  valid_until TIMESTAMPTZ NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Table metadata comment and index for fast active-window queries
COMMENT ON TABLE public.apiary_presence IS
  'A méhész (Főni) aktív telephelyi vagy megközelítési jelenléte a vakriasztások intelligens elnyomásához.';

CREATE INDEX IF NOT EXISTS idx_apiary_presence_valid_until
  ON public.apiary_presence (valid_until DESC);

-- Enable Row Level Security for anon / authenticated clients (Flutter app + SIM7000G modem)
ALTER TABLE public.apiary_presence ENABLE ROW LEVEL SECURITY;

-- Remove legacy overly permissive policies; centralized RLS rules enforce read/write checks
DROP POLICY IF EXISTS allow_all_apiary_access ON public.apiary_presence;
DROP POLICY IF EXISTS "allow_all_apiary_access" ON public.apiary_presence;

-- Conditionally create read/write RLS policies if they do not already exist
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

-- 2. Lightweight RPC for the SIM7000G gateway (compact JSON response < 180 bytes):
-- Invoked via POST /rest/v1/rpc/is_boss_present
-- Parameters:
--   max_distance_m: Maximum distance in meters allowed for `gps_pre_arrival` presence records.
-- Returns: JSONB object indicating whether an active verified or pre-armed presence window exists,
--          prioritizing local cryptographic/hardware verifications over GPS pre-arrival records.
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
  -- Select the highest-priority unexpired presence record (excluding static BLE keys)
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

  -- No active presence: allow armed theft/tamper alarms
  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'present', false,
      'msg', 'Nincs aktív jelenlét – éles riasztás engedélyezve!'
    );
  END IF;

  -- Active presence found: suppress false alarms and report remaining minutes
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
