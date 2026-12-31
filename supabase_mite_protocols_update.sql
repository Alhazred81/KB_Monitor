-- ============================================================================
-- KB MONITOR — VARROA MITE TREATMENT PROTOCOLS UPDATE FOR SUPABASE
-- Idempotent migration script intended to be run once in the Supabase SQL
-- Editor. It upserts the 5 Varroa mite-control ('atkairtas') templates in
-- public.workflow_templates and replaces their corresponding inspection and
-- follow-up steps in public.workflow_steps (synced by the mobile/desktop app).
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. UPSERT THE 5 MITE-CONTROL WORKFLOW TEMPLATES
-- Uses ON CONFLICT (code) DO UPDATE so existing template metadata, names,
-- descriptions, and display sort orders are refreshed in place.
-- ----------------------------------------------------------------------------
INSERT INTO public.workflow_templates (code, name, category, mode, description, sort_order)
VALUES
  ('oxalsav_sorozat', 'Anyazárkázás + 3–4× Oxálsavas Sorozatszublimálás', 'atkairtas', 'schedule_plan',
   '4 napos közökkel 4× szublimálás, minden kör előtt hullám-rögzítéssel, majd +3–4, +7–10 és +14–21 napos záró kontrollokkal.', 50),
  ('oxalsav_egyszeri', 'Oxálsavas Szublimálás (Egyszeri / Rövid)', 'atkairtas', 'schedule_plan',
   'Egyszeri szublimálás + gyors jelzés (+3 nap), fő utó-kontroll (+8 nap) és maradék ellenőrzés (+14 nap).', 60),
  ('oxalsav_csurgatas', 'Oxálsavas Záró Csurgatás (Fiasításmentes)', 'atkairtas', 'schedule_plan',
   'Késő őszi/téli fiasításmentes záró csurgatás + első ellenőrzés (+7 nap) és fő lezáró hullásszámolás (+17 nap).', 65),
  ('hangyasav', 'Hangyasavas Atkairtó Kezelés & Kontroll', 'atkairtas', 'schedule_plan',
   'Hangyasavas párologtatás +3/+7 napos rész-ellenőrzéssel, eltávolítással (+10 nap), fő utó-kontrollal (+18 nap) és opcionális mintavétellel (+27 nap).', 70),
  ('tarto_hordozo', 'Tartós Hordozós Atkairtó Csík (6 hét)', 'atkairtas', 'schedule_plan',
   'Tartós hordozó +7/+14 napos köztes kontrollal, eltávolítással (+42 nap) és záró hullás-ellenőrzéssel (+50 nap).', 80)
ON CONFLICT (code) DO UPDATE SET
  name = EXCLUDED.name,
  category = EXCLUDED.category,
  mode = EXCLUDED.mode,
  description = EXCLUDED.description,
  sort_order = EXCLUDED.sort_order,
  updated_at = now();

-- ----------------------------------------------------------------------------
-- 2. REPLACE PROTOCOL STEPS FOR THE 5 UPDATED WORKFLOWS
-- Delete existing steps first so obsolete or reordered step_keys are cleanly
-- removed before inserting the updated schedules below.
-- ----------------------------------------------------------------------------
DELETE FROM public.workflow_steps
WHERE workflow_code IN (
  'oxalsav_sorozat',
  'oxalsav_egyszeri',
  'oxalsav_csurgatas',
  'hangyasav',
  'tarto_hordozo'
);

-- Insert updated step timelines (delay_hours from start, step_gap_hours since
-- prior step, duration_hours of action/effect, preferred_hour of day, whether
-- step 1 auto-completes on start, and optional UI urgency_override flags).
INSERT INTO public.workflow_steps
  (workflow_code, step_order, step_key, title, description, button_label, delay_hours, step_gap_hours, duration_hours, preferred_hour, auto_complete_on_start, urgency_override)
VALUES
  -- 1. Single / short oxalic acid sublimation (0h start + +3d, +8d, +14d controls)
  ('oxalsav_egyszeri', 1, 'ox_1', 'Oxálsavas egyszeri szublimálás (tálca nullázva)', 'Előtte tálca/ragacsos lap csere (nullázás), majd egyszeri oxálsavas szublimálás.', 'Szublimálás kész', 0, 0, 72, 9, true, NULL),
  ('oxalsav_egyszeri', 2, 'ox_1_fast_3', 'Gyors jelzés: phoretikus atkahullás csúcsa (+2–4 nap)', 'Phoretikus atkahullás csúcsának ellenőrzése (korai riasztás, ha extrém magas).', 'Gyors kontroll kész', 72, 72, 120, 10, false, NULL),
  ('oxalsav_egyszeri', 3, 'ox_1_main_8', 'Fő utó-kontroll: szublimálás utáni atkahullás (+7–10 nap)', 'A szublimálás utáni fő hullám lezárása — ezt célszerű fő utó-kontrollként menteni.', 'Fő kontroll mentve', 192, 120, 144, 10, false, NULL),
  ('oxalsav_egyszeri', 4, 'ox_1_rem_14', 'Maradék ellenőrzés (+14 nap, ha volt fiasítás)', 'Tájékoztató ellenőrzés a kelő fiasításból kijövő atkák miatt; további döntéshez méhminta ajánlott.', 'Ellenőrizve', 336, 144, 0, 10, false, NULL),

  -- 2. Long-acting miticide strip (6-week / 1008h placement with +7d, +14d, +42d removal, +50d final check)
  ('tarto_hordozo', 1, 'strip_0', 'Tartós hordozós csík behelyezése (tálca tisztítva)', 'Tálca tisztítása, család- és fiasításállapot rögzítése, hordozócsíkok behelyezése.', 'Behelyezve', 0, 0, 168, 9, true, NULL),
  ('tarto_hordozo', 2, 'strip_7', 'Tartós hordozó köztes kontroll (+7 nap): lapcsere & hullásütem', 'Törmelék/hangya miatti lapcsere és a tartós atkahullás ütemének naplózása.', '+7 nap kontroll kész', 168, 168, 168, 10, false, NULL),
  ('tarto_hordozo', 3, 'strip_14', 'Tartós hordozó köztes kontroll (+14 nap): lapcsere & hullásütem', 'Második köztes kontrollpont: tálca tisztítása és a tartós hullás ütemének naplózása.', '+14 nap kontroll kész', 336, 168, 672, 10, false, NULL),
  ('tarto_hordozo', 4, 'strip_42', 'Tartós hordozós csíkok eltávolítása + tálca nullázása (6 hét)', 'A 6 hetes ciklus lejárt (T_end): hordozó kivétele és tálca nullázása a záró kontrollhoz!', 'Csíkok eltávolítva', 1008, 672, 192, 10, false, 'flashing_orange'),
  ('tarto_hordozo', 5, 'strip_50', 'Tartós hordozó: záró hullás-ellenőrzés (T_end + 7–10 nap)', 'Záró atkahullás-ellenőrzés a hordozó kivétele és a hatás lecsengése után.', 'Záró kontroll kész', 1200, 192, 0, 10, false, NULL),

  -- 3. Queen caging + 3-4x oxalic acid sublimation series (every 4 days / 96h + post-treatment controls)
  ('oxalsav_sorozat', 1, 'ox_ser_1', '1/4. Oxálsavas szublimálás indulás (tálca nullázva)', 'Kiinduló állapot rögzítése, tálca nullázása és 1. szublimálás elvégzése.', '1. kör kész', 0, 0, 96, 9, true, NULL),
  ('oxalsav_sorozat', 2, 'ox_ser_2', '2/4. Szublimálás előtt: előző hullám rögzítése + tálcatisztítás', 'Előző hullám rögzítése és tálca tisztítása (hogy ne keveredjenek a ciklusok), majd 2. szublimálás.', '2. kör kész', 96, 96, 96, 9, false, NULL),
  ('oxalsav_sorozat', 3, 'ox_ser_3', '3/4. Szublimálás előtt: előző hullám rögzítése + tálcatisztítás', 'Előző hullám rögzítése és tálca tisztítása, majd 3. szublimálás.', '3. kör kész', 192, 96, 96, 9, false, NULL),
  ('oxalsav_sorozat', 4, 'ox_ser_4', '4/4. (Utolsó) szublimálás + tálca nullázása', 'Előző hullám rögzítése, tálca nullázása és az utolsó szublimálási kör elvégzése.', '4. kör kész', 288, 96, 96, 9, false, NULL),
  ('oxalsav_sorozat', 5, 'ox_ser_post_4', 'Utóhullás-ellenőrzés (+3–4 nap az utolsó szublimálás után)', 'Gyors utóhullás-ellenőrzés a sorozat utolsó szublimálása után.', 'Ellenőrizve', 384, 96, 96, 10, false, NULL),
  ('oxalsav_sorozat', 6, 'ox_ser_post_8', 'Fő utó-kontroll (+7–10 nap — maradék fertőzöttség)', 'Fő utó-kontroll: a fiasításmentes ablak miatt ez már megbízhatóan mutatja a maradék fertőzöttséget.', 'Fő kontroll kész', 480, 96, 192, 10, false, NULL),
  ('oxalsav_sorozat', 7, 'ox_ser_post_16', 'Záró méhminta / kontroll (+14–21 nap, téliesítés előtt)', 'Méhmintás záró ellenőrzés a téli felkészülés véglegesítése előtt.', 'Minta rögzítve', 672, 192, 0, 10, false, NULL),

  -- 4. Broodless late-autumn/winter oxalic acid trickle/dribble (+7d and +17d drop counts)
  ('oxalsav_csurgatas', 1, 'ox_drip_0', 'Oxálsavas záró csorgatás (tálca nullázva)', 'Fiasításmentes késő őszi/téli záró csorgatás, előzetes tálca-nullázással.', 'Csorgatás kész', 0, 0, 168, 10, true, NULL),
  ('oxalsav_csurgatas', 2, 'ox_drip_7', 'Záró csorgatás: első ellenőrzés (+7 nap)', 'Első tájékoztató atkahullás-ellenőrzés a csorgatás után (hűvös időben a hullás még elhúzódhat).', '1. kontroll kész', 168, 168, 240, 11, false, NULL),
  ('oxalsav_csurgatas', 3, 'ox_drip_17', 'Záró csorgatás: fő lezáró hullásszámolás (+14–21 nap)', 'Fő lezáró atkahullás-számolás a téli csorgatás után.', 'Záró számolás kész', 408, 240, 0, 11, false, NULL),

  -- 5. Formic acid evaporation treatment (+3d, +7d interim checks, +10d removal, +18d main control, +27d optional sample)
  ('hangyasav', 1, 'formic_0', 'Hangyasavas kezelés indítása (tálca tiszta, hőm. OK)', 'Tálca tisztítása, hőmérsékleti/állapot-előfeltétel rögzítése és párologtatás indítása.', 'Elindítva', 0, 0, 72, 9, true, NULL),
  ('hangyasav', 2, 'formic_3', 'Hangyasav rész-ellenőrzés (+3–4 nap — folyamatban)', 'Törmelék, hangya és a párolgás egyenletességének ellenőrzése (számok még folyamatban státuszúak).', 'Rész-kontroll kész', 72, 72, 96, 10, false, NULL),
  ('hangyasav', 3, 'formic_7', 'Hangyasav rész-ellenőrzés (+7 nap — párolgás & tálca)', 'Párolgás ütemének, méhanya meglétének és tálca tisztaságának ellenőrzése.', 'Rész-kontroll kész', 168, 96, 72, 10, false, NULL),
  ('hangyasav', 4, 'formic_end_10', 'Hangyasav lap/párologtató kivétele + tálca nullázása', 'Kezelés lezárása: párologtató kivétele és aljdeszka tálca nullázása (T_end).', 'Párologtató kivéve', 240, 72, 192, 10, false, 'flashing_orange'),
  ('hangyasav', 5, 'formic_post_18', 'Hangyasav fő utó-kontroll (T_end + 7–10 nap)', 'Fő utó-kontroll a kezelés utáni elnyújtott hullás lecsengése után.', 'Fő kontroll kész', 432, 192, 216, 10, false, NULL),
  ('hangyasav', 6, 'formic_post_27', 'Hangyasav opcionális megerősítő mintavétel (T_end + 14–21 nap)', 'Opcionális megerősítő méhminta, ha a hullás alapján bizonytalan a maradék terhelés.', 'Mintavétel kész', 648, 216, 0, 10, false, NULL);
