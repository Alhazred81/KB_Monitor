-- ============================================================================
-- FULL SUPABASE SCHEMA MIGRATION FOR KB MONITOR APIARY MANAGEMENT
-- Covers hive configuration (monitors), hive tower bodies, queens, treatments,
-- syrup pump stations, audit/history logs, ESP32/SIM7000G sensor telemetry,
-- weather station logs, office catalogs, and honey-processing containers.
-- Safe and idempotent: designed to be executed repeatedly in the Supabase
-- Dashboard SQL Editor without breaking existing tables or data.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. MONITORS (Full hive configuration, telemetry cache, feeding & health state)
-- Extends the base monitors table with colony role, GPS map position, sensor
-- readings, ultrasonic feeder calibration, automatic feeding schedule, queen
-- replacement state, hive locks, acoustic sentinel settings, and JSONB logs.
-- ----------------------------------------------------------------------------
ALTER TABLE public.monitors
  ADD COLUMN IF NOT EXISTS status TEXT DEFAULT 'green',
  ADD COLUMN IF NOT EXISTS family_function TEXT DEFAULT 'gyujto_mez',
  ADD COLUMN IF NOT EXISTS selected_for_migration BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS protocol TEXT,
  ADD COLUMN IF NOT EXISTS latitude DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS longitude DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS entrance_heading DOUBLE PRECISION DEFAULT 180.0,
  ADD COLUMN IF NOT EXISTS temp DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS humidity DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS weight DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS zcr DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS swarm_index DOUBLE PRECISION DEFAULT 0.0,
  ADD COLUMN IF NOT EXISTS daily_varroa_drop DOUBLE PRECISION DEFAULT 0.0,
  ADD COLUMN IF NOT EXISTS syrup_liters DOUBLE PRECISION DEFAULT 0.0,
  ADD COLUMN IF NOT EXISTS feeding_mode TEXT DEFAULT 'off',
  ADD COLUMN IF NOT EXISTS feeding_max_liters DOUBLE PRECISION DEFAULT 1.0,
  ADD COLUMN IF NOT EXISTS feeding_interval_hours INTEGER DEFAULT 6,
  ADD COLUMN IF NOT EXISTS feeding_interval_days INTEGER DEFAULT 1,
  ADD COLUMN IF NOT EXISTS feeding_stop_sunset_min INTEGER DEFAULT 90,
  ADD COLUMN IF NOT EXISTS feeding_portion_liters DOUBLE PRECISION DEFAULT 0.2,
  ADD COLUMN IF NOT EXISTS feeder_level_percent DOUBLE PRECISION DEFAULT 0.0,
  ADD COLUMN IF NOT EXISTS feeder_calib_empty_mm INTEGER DEFAULT 200,
  ADD COLUMN IF NOT EXISTS feeder_calib_full_mm INTEGER DEFAULT 30,
  ADD COLUMN IF NOT EXISTS feeder_raw_distance_mm INTEGER DEFAULT 120,
  ADD COLUMN IF NOT EXISTS paired_tank_id TEXT,
  ADD COLUMN IF NOT EXISTS is_auto_paired BOOLEAN DEFAULT false,
  ADD COLUMN IF NOT EXISTS queen_id TEXT,
  ADD COLUMN IF NOT EXISTS queen_replacement_state TEXT,
  ADD COLUMN IF NOT EXISTS queen_introduced_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS locked_until TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS lock_reason TEXT,
  ADD COLUMN IF NOT EXISTS acoustic_sentinel_active BOOLEAN DEFAULT false,
  ADD COLUMN IF NOT EXISTS acoustic_sample_interval_min INTEGER DEFAULT 60,
  ADD COLUMN IF NOT EXISTS last_strengthened_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS strengthening_count INTEGER DEFAULT 0,
  ADD COLUMN IF NOT EXISTS weight_at_strengthening DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS has_relapsed BOOLEAN DEFAULT false,
  ADD COLUMN IF NOT EXISTS relapse_reason TEXT,
  ADD COLUMN IF NOT EXISTS reported_diseases JSONB DEFAULT '[]'::jsonb,
  ADD COLUMN IF NOT EXISTS evaluation JSONB DEFAULT '{}'::jsonb,
  ADD COLUMN IF NOT EXISTS notes TEXT,
  ADD COLUMN IF NOT EXISTS tower_updated_at TIMESTAMPTZ DEFAULT now(),
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ DEFAULT now();

-- Data normalization: backfill empty/NULL status values to 'green'.
UPDATE public.monitors
SET status = 'green'
WHERE status IS NULL OR TRIM(status) = '';

-- Data normalization: clean up legacy display suffix on hive #2.
UPDATE public.monitors
SET hive_number = '2. Család'
WHERE hive_number = '2. Család (Bővülő)';

-- ----------------------------------------------------------------------------
-- 2. BODIES (Hive tower boxes, bottom boards, traps, and accessories)
-- Adds naming, hardware/inventory codes, status color, and quarantine state.
-- ----------------------------------------------------------------------------
ALTER TABLE public.bodies
  ADD COLUMN IF NOT EXISTS name TEXT,
  ADD COLUMN IF NOT EXISTS code TEXT,
  ADD COLUMN IF NOT EXISTS secondary_code TEXT,
  ADD COLUMN IF NOT EXISTS status TEXT DEFAULT 'green',
  ADD COLUMN IF NOT EXISTS is_quarantined BOOLEAN DEFAULT false,
  ADD COLUMN IF NOT EXISTS status_updated_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ DEFAULT now();

-- ----------------------------------------------------------------------------
-- 3. QUEENS (Queen bee lineage, vintage, survival, and replacement tracking)
-- Creates the table if missing and ensures pedigree/replacement columns exist.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.queens (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  queen_number TEXT UNIQUE NOT NULL,
  origin TEXT,
  vintage TEXT,
  birth_year INTEGER,
  status TEXT DEFAULT 'Aktív',
  is_alive BOOLEAN DEFAULT true,
  needs_replacement BOOLEAN DEFAULT false,
  breeder TEXT,
  mother_line TEXT,
  father_line TEXT,
  updated_at TIMESTAMPTZ DEFAULT now()
);

ALTER TABLE public.queens
  ADD COLUMN IF NOT EXISTS vintage TEXT,
  ADD COLUMN IF NOT EXISTS is_alive BOOLEAN DEFAULT true,
  ADD COLUMN IF NOT EXISTS needs_replacement BOOLEAN DEFAULT false,
  ADD COLUMN IF NOT EXISTS breeder TEXT,
  ADD COLUMN IF NOT EXISTS mother_line TEXT,
  ADD COLUMN IF NOT EXISTS father_line TEXT,
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ DEFAULT now();

-- ----------------------------------------------------------------------------
-- 4. TREATMENTS (Scheduled and completed colony treatments / tasks)
-- Adds category classification and modification timestamp.
-- ----------------------------------------------------------------------------
ALTER TABLE public.treatments
  ADD COLUMN IF NOT EXISTS category TEXT,
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ DEFAULT now();

-- ----------------------------------------------------------------------------
-- 5. SYRUP_PUMPS (Central syrup pump, tank level, interlock & GPS position)
-- Tracks tank fill percentage, cumulative volume pumped, safety interlocks,
-- emergency stop reasons, and map coordinates.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.syrup_pumps (
  id TEXT PRIMARY KEY,
  name TEXT,
  status TEXT DEFAULT 'green',
  tank_level_percent DOUBLE PRECISION DEFAULT 85.0,
  total_pumped_liters DOUBLE PRECISION DEFAULT 0.0,
  is_interlocked BOOLEAN DEFAULT false,
  emergency_reason TEXT,
  last_operation_status TEXT,
  latitude DOUBLE PRECISION,
  longitude DOUBLE PRECISION,
  updated_at TIMESTAMPTZ DEFAULT now()
);

ALTER TABLE public.syrup_pumps
  ADD COLUMN IF NOT EXISTS name TEXT,
  ADD COLUMN IF NOT EXISTS status TEXT DEFAULT 'green',
  ADD COLUMN IF NOT EXISTS tank_level_percent DOUBLE PRECISION DEFAULT 85.0,
  ADD COLUMN IF NOT EXISTS total_pumped_liters DOUBLE PRECISION DEFAULT 0.0,
  ADD COLUMN IF NOT EXISTS is_interlocked BOOLEAN DEFAULT false,
  ADD COLUMN IF NOT EXISTS emergency_reason TEXT,
  ADD COLUMN IF NOT EXISTS last_operation_status TEXT,
  ADD COLUMN IF NOT EXISTS latitude DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS longitude DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ DEFAULT now();

-- ----------------------------------------------------------------------------
-- 6. HISTORY_LOGS (Full event and configuration audit log with JSONB metadata)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.history_logs (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  monitor_mac TEXT NOT NULL,
  event_type TEXT NOT NULL,
  description TEXT NOT NULL,
  metadata JSONB,
  created_at TIMESTAMPTZ DEFAULT now()
);

ALTER TABLE public.history_logs
  ADD COLUMN IF NOT EXISTS metadata JSONB,
  ADD COLUMN IF NOT EXISTS created_at TIMESTAMPTZ DEFAULT now();

-- Drop the strict FK to monitors(mac_address) so site-wide and infrastructure
-- events ('OFFICE', 'PROCESSING_ROOM', 'MAP_LAYOUT', 'ESP32_SERVER') can also
-- be recorded in history_logs without requiring a matching monitor row.
ALTER TABLE public.history_logs
  DROP CONSTRAINT IF EXISTS history_logs_monitor_mac_fkey;

-- ----------------------------------------------------------------------------
-- 6/B. HIVE_METERS (Time-series sensor telemetry from ESP32 / SIM7000G)
-- Populated automatically by firmware (see src/supabase_sync.cpp) and indexed
-- by (monitor_mac, created_at DESC) for fast per-hive chart queries.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.hive_meters (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  monitor_mac TEXT NOT NULL,
  inner_temp DOUBLE PRECISION,
  humidity DOUBLE PRECISION,
  noise DOUBLE PRECISION,
  weight DOUBLE PRECISION,
  pressure DOUBLE PRECISION,
  battery_voltage DOUBLE PRECISION,
  created_at TIMESTAMPTZ DEFAULT now()
);

ALTER TABLE public.hive_meters
  ADD COLUMN IF NOT EXISTS inner_temp DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS humidity DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS noise DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS weight DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS pressure DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS battery_voltage DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS created_at TIMESTAMPTZ DEFAULT now();

CREATE INDEX IF NOT EXISTS idx_hive_meters_mac_created ON public.hive_meters(monitor_mac, created_at DESC);

-- ----------------------------------------------------------------------------
-- 6/C. WEATHER_LOGS (Hourly / time-series weather station telemetry)
-- Stores SHT/AHT20 temperature & humidity, BMP280 pressure, LTR390 UV & lux,
-- and RS485 wind speed/direction and rain gauge measurements.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.weather_logs (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  station_id TEXT NOT NULL DEFAULT 'WEATHER_01',
  temp_c DOUBLE PRECISION,
  humidity_pct DOUBLE PRECISION,
  pressure_hpa DOUBLE PRECISION,
  wind_speed_ms DOUBLE PRECISION,
  wind_direction TEXT,
  wind_direction_deg DOUBLE PRECISION,
  rain_mm DOUBLE PRECISION DEFAULT 0.0,
  uv_index DOUBLE PRECISION DEFAULT 0.0,
  light_lux DOUBLE PRECISION DEFAULT 0.0,
  battery_voltage DOUBLE PRECISION,
  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_weather_logs_station_created ON public.weather_logs(station_id, created_at DESC);

-- ----------------------------------------------------------------------------
-- 7. CATALOGS (Office master data for custom box, feeder, and apiary types)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.catalogs (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  category TEXT NOT NULL,
  code TEXT NOT NULL,
  label TEXT NOT NULL,
  default_size TEXT,
  icon_name TEXT,
  color_hex TEXT,
  created_at TIMESTAMPTZ DEFAULT now()
);

-- ----------------------------------------------------------------------------
-- 8. HONEY_CONTAINERS (Extraction / processing room drum & bucket inventory)
-- Tracks container tare/net/max weights, moisture, Brix sugar content, sensory
-- taste/consistency ratings, batch codes, and fill status.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.honey_containers (
  id TEXT PRIMARY KEY,
  container_type TEXT,
  honey_type TEXT,
  tare_kg DOUBLE PRECISION DEFAULT 1.1,
  net_kg DOUBLE PRECISION DEFAULT 0.0,
  max_capacity_kg DOUBLE PRECISION DEFAULT 28.0,
  avg_moisture DOUBLE PRECISION DEFAULT 17.0,
  avg_sugar_brix DOUBLE PRECISION DEFAULT 0.0,
  taste_rating INTEGER DEFAULT 5,
  consistency_rating INTEGER DEFAULT 5,
  batch_code TEXT,
  status TEXT DEFAULT 'Töltés alatt',
  updated_at TIMESTAMPTZ DEFAULT now()
);

ALTER TABLE public.honey_containers
  ADD COLUMN IF NOT EXISTS avg_sugar_brix DOUBLE PRECISION DEFAULT 0.0,
  ADD COLUMN IF NOT EXISTS taste_rating INTEGER DEFAULT 5,
  ADD COLUMN IF NOT EXISTS consistency_rating INTEGER DEFAULT 5;

-- Additional feeding schedule window and anti-robbing guard columns on monitors.
ALTER TABLE public.monitors
  ADD COLUMN IF NOT EXISTS feeding_from_date TEXT,
  ADD COLUMN IF NOT EXISTS feeding_until_date TEXT,
  ADD COLUMN IF NOT EXISTS anti_robbing BOOLEAN DEFAULT false;

-- ----------------------------------------------------------------------------
-- 9. ROW-LEVEL SECURITY HARDENING
-- Enables RLS on all migrated tables and drops any legacy open
-- allow_all_apiary_access policies without re-creating permissive bypasses
-- (granular policies are managed by supabase_enable_rls_all_tables.sql).
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  tbl TEXT;
BEGIN
  FOREACH tbl IN ARRAY ARRAY['monitors', 'bodies', 'queens', 'treatments', 'syrup_pumps', 'history_logs', 'hive_meters', 'weather_logs', 'catalogs', 'honey_containers']
  LOOP
    IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = tbl) THEN
      EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', tbl);
      EXECUTE format('DROP POLICY IF EXISTS allow_all_apiary_access ON public.%I', tbl);
      EXECUTE format('DROP POLICY IF EXISTS "allow_all_apiary_access" ON public.%I', tbl);
    END IF;
  END LOOP;
END $$;
