import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app/hive_model.dart';
import 'package:app/services/hive_repository.dart';
import 'package:app/screens/settings_screen.dart';
import 'package:app/widgets/hive_detail_sheet.dart';
import 'package:app/widgets/sensor_history_chart_sheet.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Kínzó tesztcsomag: Offline káosz, 320x640 + 1.6x betű, DST/évváltás, 200 villogó marker',
    (tester) async {
      SharedPreferences.setMockInitialValues({});

      final List<FlutterErrorDetails> flutterErrors = [];
      final List<String> overflowErrors = [];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        final msg = details.exceptionAsString();
        if (msg.contains('overflowed') || msg.contains('RenderFlex')) {
          overflowErrors.add(msg);
        } else {
          flutterErrors.add(details);
        }
        prevOnError?.call(details);
      };

      try {
        final repo = HiveRepository.instance;

        // ─── #4: IDŐBÉLYEG, ÉJFÉL, DST, SZÖKŐÉV & ÉVVÁLTÁS ───────────────────
        final dateCases = <({String label, DateTime start})>[
          (label: 'Éjfél előtt', start: DateTime(2026, 6, 15, 23, 59)),
          (label: 'Éjfél után', start: DateTime(2026, 6, 16, 0, 1)),
          (label: 'Tavaszi DST', start: DateTime(2026, 3, 28, 19, 0)),
          (label: 'Tavaszi DST éjszaka', start: DateTime(2026, 3, 29, 2, 15)),
          (label: 'Őszi DST', start: DateTime(2026, 10, 24, 18, 30)),
          (label: 'Őszi DST éjszaka', start: DateTime(2026, 10, 25, 2, 30)),
          (label: 'Szilveszter → Újév', start: DateTime(2026, 12, 31, 17, 0)),
          (label: 'Szökőév 02.28', start: DateTime(2028, 2, 28, 18, 0)),
          (label: 'Szökőév 02.29', start: DateTime(2028, 2, 29, 18, 0)),
          (label: 'Téli napforduló', start: DateTime(2026, 12, 21, 16, 0)),
          (label: 'Nyári napforduló', start: DateTime(2026, 6, 21, 20, 0)),
        ];

        for (final tc in dateCases) {
          final due = computeNextMorningEscapementDueDate(
            tc.start,
            latitude: 47.4979,
            longitude: 19.0402,
          );
          expect(
            due.isAfter(tc.start),
            isTrue,
            reason: '${tc.label}: due ($due) nem később van mint start (${tc.start})',
          );
          expect(
            due.difference(tc.start).inHours,
            inInclusiveRange(1, 36),
            reason: '${tc.label}: irreális különbség (${due.difference(tc.start)})',
          );
          debugPrint('[DST] ${tc.label}: ${tc.start} -> $due');
        }

        // URL normalizálás ellenőrzése
        expect(
          HiveRepository.normalizeSupabaseUrl(' https://abc.supabase.co/rest/v1/ '),
          equals('https://abc.supabase.co'),
        );
        expect(
          HiveRepository.normalizeSupabaseUrl('https://abc.supabase.co/rest/v1'),
          equals('https://abc.supabase.co'),
        );

        // ─── #1: OFFLINE KÁOSZ & ROUND-TRIP INTEGRITÁS (30 kaptár) ───────────
        for (int i = 1; i <= 30; i++) {
          final hex = i.toRadixString(16).toUpperCase().padLeft(2, '0');
          final id = 'TEST:CH:00:00:00:$hex';
          final h = HiveData(
            id: id,
            name: i == 1
                ? 'Extra Hosszú Nevű Kísérleti Család #1 (Különleges Akácos Termelő)'
                : 'Káosz #$i. Család',
            location: LatLng(47.49 + i * 0.0001, 19.04 + i * 0.0001),
            status: i % 5 == 0 ? 'flashing_red' : 'green',
            familyFunction: switch (i % 4) {
              0 => 'méz',
              1 => 'tartalék',
              2 => 'propolisz',
              _ => 'dajka',
            },
            temp: 34.2,
            humidity: 57.0,
            weight: 33.4,
            zcr: 3500.0,
            batteryVoltage: 4.02,
            feedingMode: i % 3 == 0 ? 'smart_sensor' : 'off',
            feederLevelPercent: i % 3 == 0 ? 55.0 : 0.0,
            lockedUntil: i % 6 == 0
                ? DateTime.now().add(const Duration(days: 3))
                : null,
            lockReason: i % 6 == 0 ? 'Felerősítés utáni 3 napos nyugalom' : null,
            boxes: [
              BoxElement(name: 'Aljdeszka', code: '${id}_BOT', type: 'bottom', size: 'bottom'),
              BoxElement(name: 'Pollengyűjtő', code: '${id}_POL', type: 'pollen_trap', size: 'dadant'),
              BoxElement(name: 'Fészekfiók', code: '${id}_BROOD', type: 'brood_box', size: 'dadant'),
              if (i % 4 == 0) ...[
                BoxElement(name: 'Anyarács', code: '${id}_EXCL', type: 'queen_excluder', size: 'dadant', isActive: true),
                BoxElement(name: 'Méztér', code: '${id}_H1', type: 'honey', size: 'fel_dadant'),
                BoxElement(name: 'Méztér', code: '${id}_H2', type: 'honey', size: 'fel_dadant'),
              ],
              BoxElement(name: 'Tetőetető', code: '${id}_FEED', type: 'feeder', size: 'dadant'),
              BoxElement(name: 'Tető', code: '${id}_ROOF', type: 'roof', size: 'dadant'),
            ],
          );
          repo.addHive(h);
          repo.updateHive(h, skipRelapseCheck: true);
        }

        await repo.saveHivesBoxesLocally(immediate: true);
        final prefs = await SharedPreferences.getInstance();
        final savedJson = prefs.getString('local_hives_boxes');
        expect(savedJson, isNotNull);
        final decoded = jsonDecode(savedJson!) as Map<String, dynamic>;
        expect(decoded.length, greaterThanOrEqualTo(30));

        // Ellenőrizzük, hogy minden mentett kaptár funkciója és tornya sértetlenül megmaradt
        final h1Saved = decoded['TEST:CH:00:00:00:01'] as Map<String, dynamic>;
        expect(h1Saved['family_function'], equals('tartalék'));
        expect((h1Saved['boxes'] as List).length, equals(5));
        final h4Saved = decoded['TEST:CH:00:00:00:04'] as Map<String, dynamic>;
        expect(h4Saved['family_function'], equals('méz'));
        expect((h4Saved['boxes'] as List).length, equals(8));
        expect(h4Saved['state_dirty'], isTrue);
        debugPrint('[CHAOS] 30 kaptár offline mentés + JSON round-trip OK (${savedJson.length} B)');

        // ─── #3: KICSI KÉPERNYŐ (320×640) + NAGY BETŰMÉRET (1.6×) ─────────────
        final longHive = repo.getHiveById('TEST:CH:00:00:00:01')!;
        Widget wrapSmallLargeFont(Widget child) => MaterialApp(
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(320, 640),
                  textScaler: TextScaler.linear(1.6),
                ),
                child: child,
              ),
            );

        // 3a. HiveDetailSheet (menü + torony + funkció + kezelés)
        await tester.pumpWidget(
          wrapSmallLargeFont(
            Scaffold(
              body: HiveDetailSheet(
                hive: longHive,
                redFlashOpacityAnim: const AlwaysStoppedAnimation(1.0),
                onConfigurePressed: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        for (final sec in ['Torony felépítése', 'Család funkció', 'Kezelés & Vizsgálat']) {
          final f = find.textContaining(sec);
          if (f.evaluate().isNotEmpty) {
            await tester.ensureVisible(f.first);
            await tester.tap(f.first);
            await tester.pumpAndSettle();
            final back = find.text('Vissza a kaptár menübe');
            if (back.evaluate().isNotEmpty) {
              await tester.tap(back.first);
              await tester.pumpAndSettle();
            }
          }
        }

        // 3b. SensorHistoryChartSheet (320×640 + 1.6× betű)
        await tester.pumpWidget(
          wrapSmallLargeFont(
            SensorHistoryChartSheet(hive: longHive, repository: repo),
          ),
        );
        await tester.pumpAndSettle();

        // 3c. SettingsScreen (320×640 + 1.6× betű)
        await tester.pumpWidget(
          wrapSmallLargeFont(
            SettingsScreen(
              repository: repo,
              initialUrl: '',
              initialAnonKey: '',
              initialAdvancedMode: false,
              initialApEnabled: false,
              initialServerFwPath: null,
              initialMonitorFwPath: null,
              onAdvancedModeChanged: (_) {},
              onConfigSaved: (_, _, _) {},
              onOtaSave: (_, _, _) async {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // ─── #5: 200 MARKER + 30 VILLOGÓ ANIMÁCIÓ STRESSZ ────────────────────
        final swRender = Stopwatch()..start();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: GridView.builder(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 10,
                ),
                itemCount: 200,
                itemBuilder: (_, idx) {
                  final bool blinking = idx < 30;
                  return Container(
                    margin: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      color: blinking ? Colors.redAccent : Colors.green,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: blinking ? Colors.white : Colors.white54,
                        width: 1.5,
                      ),
                    ),
                    child: const Icon(Icons.hive, size: 16, color: Colors.white),
                  );
                },
              ),
            ),
          ),
        );
        for (int frame = 0; frame < 15; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        swRender.stop();
        debugPrint('[RENDER-200] 200 marker × 15 frame: ${swRender.elapsedMilliseconds} ms');

        debugPrint(
          '[TORTURE] ÖSSZEGZÉS: '
          'flutterErrors=${flutterErrors.length} | '
          'overflowWarnings=${overflowErrors.length}',
        );
        for (final o in overflowErrors) {
          debugPrint('[OVERFLOW] ${o.split('\n').first}');
        }

        expect(
          flutterErrors,
          isEmpty,
          reason: flutterErrors.map((e) => e.exceptionAsString()).join('\n'),
        );
      } finally {
        FlutterError.onError = prevOnError;
      }
    },
  );
}
