import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app/hive_model.dart';
import 'package:app/services/hive_repository.dart';
import 'package:app/widgets/hive_detail_sheet.dart';
import 'package:app/widgets/sensor_history_chart_sheet.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    '160 kaptáros stresszteszt: átkonfigurálás, funkcióváltások, 3200 keret, UI',
    (tester) async {
      // Mockolt SharedPreferences, hogy ne írjuk felül az emulátor éles mentését!
      SharedPreferences.setMockInitialValues({});

      final List<FlutterErrorDetails> flutterErrors = [];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        flutterErrors.add(details);
        prevOnError?.call(details);
      };

      try {
        final repo = HiveRepository.instance;
        const int totalHives = 160;
        const int framesPerHive = 20;
        const double baseLat = 47.4500;
        const double baseLng = 19.0100;

        // ─── 1. 160 kaptár + 3 200 keret létrehozása ─────────────────────────
        final swSeed = Stopwatch()..start();
        final List<String> ids = [];
        for (int i = 1; i <= totalHives; i++) {
          final String hex = i.toRadixString(16).toUpperCase().padLeft(2, '0');
          final String id = 'TEST:160:00:00:00:$hex';
          ids.add(id);

          final int row = (i - 1) ~/ 16;
          final int col = (i - 1) % 16;
          final String fn = i <= 80
              ? 'tartalék'
              : (i <= 120 ? 'méz' : (i <= 140 ? 'propolisz' : 'dajka'));

          final List<BoxElement> boxes = [
            BoxElement(
              name: 'Aljdeszka',
              code: '${id}_BOT',
              type: 'bottom',
              size: 'bottom',
            ),
            BoxElement(
              name: 'Fészekfiók',
              code: '${id}_BROOD',
              type: 'brood_box',
              size: 'dadant',
            ),
          ];

          if (fn == 'méz') {
            boxes.add(
              BoxElement(
                name: 'Anyarács',
                code: '${id}_EXCL',
                type: 'queen_excluder',
                size: 'dadant',
                isActive: true,
              ),
            );
            for (int s = 1; s <= ((i % 3) + 1); s++) {
              boxes.add(
                BoxElement(
                  name: 'Méztér',
                  code: '${id}_HONEY_$s',
                  type: 'honey',
                  size: 'fel_dadant',
                ),
              );
            }
          } else if (fn == 'propolisz') {
            boxes.add(
              BoxElement(
                name: 'Propoliszháló',
                code: '${id}_PROP',
                type: 'propolis_grid',
                size: 'dadant',
                isActive: true,
              ),
            );
          }

          boxes.add(
            BoxElement(
              name: 'Tetőetető',
              code: '${id}_FEEDER',
              type: 'feeder',
              size: 'dadant',
            ),
          );
          boxes.add(
            BoxElement(
              name: 'Tető',
              code: '${id}_ROOF',
              type: 'roof',
              size: 'dadant',
            ),
          );

          repo.addHive(
            HiveData(
              id: id,
              name: 'Család #$i',
              location: LatLng(
                baseLat + row * 0.00012,
                baseLng + col * 0.00012,
              ),
              status: 'green',
              familyFunction: fn,
              temp: 33.0 + (i % 7) * 0.4,
              humidity: 50.0 + (i % 18),
              weight: 26.0 + (i % 25) * 0.9,
              zcr: 3000.0 + (i % 12) * 120.0,
              batteryVoltage: 3.65 + (i % 6) * 0.09,
              feedingMode: (i % 3 == 0) ? 'smart_sensor' : 'off',
              feederLevelPercent: (i % 3 == 0) ? 70.0 : 0.0,
              boxes: boxes,
            ),
          );

          for (int k = 1; k <= framesPerHive; k++) {
            final String fHex = k.toRadixString(16).toUpperCase().padLeft(2, '0');
            repo.frames.add(
              BeeFrame(
                nfcUid: 'S160_${hex}_$fHex',
                code: 'F160-$i-$k',
                functionType: k <= 10 ? 'feszek' : 'mezter',
                frameSize: k <= 10 ? 'dadant' : 'fel_dadant',
                status: 'kaptarban',
                currentHiveId: id,
                currentBoxCode: '${id}_BROOD',
                slotIndex: k,
              ),
            );
          }
        }

        // 500 szenzor-méréspont az 1. tesztkaptárra
        final now = DateTime.now();
        for (int p = 0; p < 500; p++) {
          repo.historyLogs.add(
            HistoryLogEntry(
              localId: 'S160_M_$p',
              monitorMac: ids.first,
              eventType: 'automata_meres',
              description: 'Szenzormérés #$p',
              createdAt: now.subtract(Duration(minutes: p * 86)),
              metadata: {
                'source': 'hive_meters',
                'inner_temp': 32.0 + (p % 15) * 0.25,
                'humidity': 48.0 + (p % 25) * 1.0,
                'weight': 30.0 + (p * 0.02),
                'zcr': 3100.0 + (p % 18) * 95.0,
                'battery_voltage': 4.18 - (p * 0.0005),
              },
            ),
          );
        }
        swSeed.stop();
        debugPrint(
          '[STRESS-160] Seed: ${swSeed.elapsedMilliseconds} ms '
          '(${repo.hives.length} kaptár, ${repo.frames.length} keret, ${repo.historyLogs.length} log)',
        );

        // ─── 2. Tömeges átkonfigurálás & funkcióváltások ─────────────────────
        final swReconf = Stopwatch()..start();

        // 40 tartalék -> méz (anyarács + 2..3 db 1/2 Dadant méztér)
        for (int i = 0; i < 40; i++) {
          final h = repo.getHiveById(ids[i])!;
          repo.addBoxToHive(
            h,
            BoxElement(
              name: 'Anyarács',
              code: '${h.id}_EXCL_UPG',
              type: 'queen_excluder',
              size: 'dadant',
              isActive: true,
            ),
          );
          final int nSupers = (i % 2) + 2;
          for (int s = 1; s <= nSupers; s++) {
            repo.addBoxToHive(
              h,
              BoxElement(
                name: 'Méztér',
                code: '${h.id}_HONEY_UPG_$s',
                type: 'honey',
                size: 'fel_dadant',
              ),
            );
          }
          h.familyFunction = 'méz';
          repo.updateHive(h, skipRelapseCheck: true);
        }

        // 20 tartalék -> propolisz
        for (int i = 40; i < 60; i++) {
          final h = repo.getHiveById(ids[i])!;
          repo.addBoxToHive(
            h,
            BoxElement(
              name: 'Propoliszháló',
              code: '${h.id}_PROP_UPG',
              type: 'propolis_grid',
              size: 'dadant',
              isActive: true,
            ),
          );
          h.familyFunction = 'propolisz';
          repo.updateHive(h, skipRelapseCheck: true);
        }

        // 15 kaptárra kinyalatandó fiók -> leszedés -> ellenőrzés
        for (int i = 60; i < 75; i++) {
          final h = repo.getHiveById(ids[i])!;
          repo.addBoxToHive(
            h,
            BoxElement(
              name: 'Anyarács',
              code: '${h.id}_EXCL_CLN',
              type: 'queen_excluder',
              size: 'dadant',
              isActive: true,
            ),
          );
          repo.addBoxToHive(
            h,
            BoxElement(
              name: 'Kinyalatandó fiók',
              code: '${h.id}_CLEAN_1',
              type: 'wet_cleaning',
              size: 'fel_dadant',
              isActive: true,
              statusUpdatedAt: now,
            ),
          );
          expect(repo.finishCleaningSupers(h), equals(1));
          expect(h.hasQueenExcluder, isFalse);
        }

        // 20 méztermelőről összes méztér levétele -> árva anyarács ellenőrzés
        for (int i = 80; i < 100; i++) {
          final h = repo.getHiveById(ids[i])!;
          expect(h.hasQueenExcluder, isTrue);
          final supers = h.boxes
              .where((b) => b.type == 'honey' && !isCleaningSuperBox(b))
              .toList();
          for (final hb in supers) {
            repo.removeBoxFromHive(h, hb);
          }
          expect(
            h.hasQueenExcluder,
            isFalse,
            reason: '${h.id}: árva anyarács fent maradt!',
          );
        }

        // 10 kaptár + eszközök lopásriasztás, majd visszaállítás
        for (int i = 100; i < 110; i++) {
          final h = repo.getHiveById(ids[i])!;
          h.status = 'flashing_red';
        }
        repo.syrupPump.isTheftAlarm = true;
        repo.waterer.isTheftAlarm = true;
        repo.weatherStation.isTheftAlarm = true;
        expect(repo.syrupPump.status, equals('blinking_red'));
        expect(repo.waterer.status, equals('blinking_red'));
        for (int i = 100; i < 110; i++) {
          repo.getHiveById(ids[i])!.status = 'green';
        }
        repo.syrupPump.isTheftAlarm = false;
        repo.waterer.isTheftAlarm = false;
        repo.weatherStation.isTheftAlarm = false;

        swReconf.stop();
        debugPrint(
          '[STRESS-160] Tömeges átkonfigurálás + invariánsok: ${swReconf.elapsedMilliseconds} ms',
        );

        // ─── 3. Lokális mentés mérése (160 kaptár + 3 200 keret + 500 log) ──
        final swSave = Stopwatch()..start();
        await repo.saveHivesBoxesLocally(immediate: true);
        swSave.stop();
        debugPrint(
          '[STRESS-160] saveHivesBoxesLocally (160 kaptár + 3200 keret + 500 log): ${swSave.elapsedMilliseconds} ms',
        );

        // ─── 4. Keretstátusz ellenőrzés ──────────────────────────────────────
        final validStatuses =
            BeeFrame.statusOptions.map((o) => o['code']).toSet();
        for (final f in repo.frames) {
          expect(validStatuses.contains(f.status), isTrue);
        }

        // ─── 5. UI stressz: HiveDetailSheet sticky vissza gomb + méztér-köteg ─
        final uiHive = repo.getHiveById(ids[0])!; // 2..3 db 1/2 Dadant méztér
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: HiveDetailSheet(
                hive: uiHive,
                redFlashOpacityAnim: const AlwaysStoppedAnimation(1.0),
                onConfigurePressed: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final towerFinder = find.textContaining('Torony felépítése');
        await tester.ensureVisible(towerFinder.first);
        await tester.tap(towerFinder.first);
        await tester.pumpAndSettle();

        // Sticky vissza gomb láthatóan a képernyőn van!
        final backBtn = find.text('Vissza a kaptár menübe');
        expect(backBtn, findsOneWidget);
        // Nyitott torony-fejlécen már nincs ott az "Összecsuk"
        expect(find.text('Összecsuk'), findsNothing);

        final honeyStack = find.textContaining('Méztér (');
        if (honeyStack.evaluate().isNotEmpty) {
          await tester.ensureVisible(honeyStack.first);
          await tester.tap(honeyStack.first);
          await tester.pumpAndSettle();
          final collapseHoney = find.textContaining('Méztér összecsukása');
          expect(collapseHoney, findsOneWidget);
          await tester.ensureVisible(collapseHoney.first);
          await tester.tap(collapseHoney.first);
          await tester.pumpAndSettle();
        }

        // Sticky vissza gomb görgetés után is közvetlenül megnyomható!
        await tester.tap(backBtn);
        await tester.pumpAndSettle();

        // ─── 6. Teljes képernyős grafikon 25× újrarajzolás 500 ponttal ────────
        await tester.pumpWidget(
          MaterialApp(
            home: SensorHistoryChartSheet(
              hive: uiHive,
              repository: repo,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final swChart = Stopwatch()..start();
        for (final m in SensorChartMetric.values) {
          await tester.tap(find.text(m.label).first);
          for (final r in ['Napi', 'Heti', 'Havi', 'Éves', 'Összes']) {
            await tester.tap(find.text(r));
            await tester.pump();
          }
        }
        swChart.stop();
        debugPrint(
          '[STRESS-160] 25 grafikon újrarajzolás (500 pont): ${swChart.elapsedMilliseconds} ms',
        );

        debugPrint(
          '[STRESS-160] KÉSZ! FlutterError / overflow hibák: ${flutterErrors.length}',
        );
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
