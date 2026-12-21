import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:app/hive_model.dart';
import 'package:app/services/hive_repository.dart';
import 'package:app/widgets/hive_detail_sheet.dart';
import 'package:app/widgets/sensor_history_chart_sheet.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('60 kaptáros stresszteszt: UI, logika, grafikon és riasztások', (
    tester,
  ) async {
    final List<FlutterErrorDetails> flutterErrors = [];
    final prevOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      flutterErrors.add(details);
      prevOnError?.call(details);
    };

    try {
      final repo = HiveRepository.instance;
      const int totalTestHives = 60;
      const double baseLat = 47.4979;
      const double baseLng = 19.0402;

      final swSeed = Stopwatch()..start();
      final List<String> testIds = [];

      for (int i = 1; i <= totalTestHives; i++) {
        final String hex = i.toRadixString(16).toUpperCase().padLeft(2, '0');
        final String id = 'TEST:60:00:00:00:$hex';
        testIds.add(id);

        final int row = (i - 1) ~/ 10;
        final int col = (i - 1) % 10;
        final String fn = switch (i % 5) {
          0 => 'méz',
          1 => 'méz',
          2 => 'tartalék',
          3 => 'propolisz',
          _ => 'dajka',
        };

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
          final int superCount = (i % 3) + 1; // 1..3 db egymáson
          for (int s = 1; s <= superCount; s++) {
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

        if (i % 12 == 0) {
          boxes.add(
            BoxElement(
              name: 'Kinyalatandó fiók',
              code: '${id}_CLEAN',
              type: 'wet_cleaning',
              size: 'fel_dadant',
              isActive: true,
              statusUpdatedAt: DateTime.now(),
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
            name: 'Teszt #$i. Család',
            location: LatLng(baseLat + row * 0.00012, baseLng + col * 0.00012),
            status: 'green',
            familyFunction: fn,
            temp: 33.5 + (i % 6) * 0.4,
            humidity: 52.0 + (i % 15),
            weight: 28.0 + (i % 20) * 1.1,
            zcr: 3200.0 + (i % 10) * 110.0,
            batteryVoltage: 3.75 + (i % 5) * 0.08,
            feedingMode: (i % 4 == 0) ? 'smart_sensor' : 'off',
            feederLevelPercent: (i % 4 == 0) ? 60.0 : 0.0,
            boxes: boxes,
          ),
        );
      }

      swSeed.stop();
      debugPrint(
        '[STRESS-60] $totalTestHives tesztkaptár létrehozva ${swSeed.elapsedMilliseconds} ms alatt '
        '(összes kaptár: ${repo.hives.length}).',
      );
      expect(repo.hives.length, greaterThanOrEqualTo(totalTestHives));

      // 1. Lokális mentés sebességének mérése 60 kaptárral
      final swSave = Stopwatch()..start();
      await repo.saveHivesBoxesLocally(immediate: true);
      swSave.stop();
      debugPrint(
        '[STRESS-60] saveHivesBoxesLocally(60 kaptár): ${swSave.elapsedMilliseconds} ms',
      );

      // 2. Torony és adatmodell invariánsok
      expect(isFrameBoxType('wet_cleaning'), isTrue);
      expect(isFrameBoxType('cleaning_super'), isTrue);

      final cleanHive = repo.getHiveById('TEST:60:00:00:00:0C');
      expect(cleanHive, isNotNull);
      final removedClean = repo.finishCleaningSupers(cleanHive!);
      expect(removedClean, greaterThanOrEqualTo(1));

      // Minden keret státusza érvényes legyen a BeeFrame.statusOptions-ban
      final validStatuses =
          BeeFrame.statusOptions.map((o) => o['code']).toSet();
      for (final f in repo.frames) {
        expect(
          validStatuses.contains(f.status),
          isTrue,
          reason: 'Érvénytelen keretstátusz: ${f.status}',
        );
      }

      // Méztér fiókok levételekor az árva anyarácsnak is le kell kerülnie
      final honeyHive = repo.getHiveById('TEST:60:00:00:00:05');
      expect(honeyHive, isNotNull);
      expect(honeyHive!.hasQueenExcluder, isTrue);
      final honeyBoxes = honeyHive.boxes
          .where((b) => b.type == 'honey' && !isCleaningSuperBox(b))
          .toList();
      for (final hb in honeyBoxes) {
        repo.removeBoxFromHive(honeyHive, hb);
      }
      expect(honeyHive.hasQueenExcluder, isFalse);

      // 3. Lopásriasztás (kaptár + szirupadagoló + itató + időjárás-állomás)
      honeyHive.status = 'flashing_red';
      for (final p in repo.allSyrupPumps) {
        p.isTheftAlarm = true;
      }
      repo.waterer.isTheftAlarm = true;
      repo.weatherStation.isTheftAlarm = true;
      expect(repo.syrupPump.status, equals('blinking_red'));
      expect(repo.waterer.status, equals('blinking_red'));
      expect(repo.weatherStation.isTheftAlarm, isTrue);

      // Visszaállítás
      honeyHive.status = 'green';
      for (final p in repo.allSyrupPumps) {
        p.isTheftAlarm = false;
      }
      repo.waterer.isTheftAlarm = false;
      repo.weatherStation.isTheftAlarm = false;

      // 4. UI stressz: HiveDetailSheet + harmonika + méztér-köteg + Useless button
      final uiHive = repo.getHiveById('TEST:60:00:00:00:01')!;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => HiveDetailSheet(
                hive: uiHive,
                redFlashOpacityAnim: const AlwaysStoppedAnimation(1.0),
                onConfigurePressed: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Useless button spam-teszt
      final uselessSwitch = find.byType(Switch);
      if (uselessSwitch.evaluate().isNotEmpty) {
        await tester.ensureVisible(uselessSwitch.first);
        await tester.tap(uselessSwitch.first);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(milliseconds: 900));
      }

      // Torony megnyitása
      final towerFinder = find.textContaining('Torony felépítése');
      if (towerFinder.evaluate().isNotEmpty) {
        await tester.ensureVisible(towerFinder.first);
        await tester.tap(towerFinder.first);
        await tester.pumpAndSettle();

        // Vissza a kaptár menübe gomb ellenőrzése
        final backBtn = find.text('Vissza a kaptár menübe');
        expect(backBtn, findsOneWidget);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
      }

      // 5. UI stressz: teljes képernyős SensorHistoryChartSheet (összes metrika × időablak)
      await tester.pumpWidget(
        MaterialApp(
          home: SensorHistoryChartSheet(
            hive: uiHive,
            repository: repo,
          ),
        ),
      );
      await tester.pumpAndSettle();

      for (final m in SensorChartMetric.values) {
        await tester.tap(find.text(m.label).first);
        await tester.pump();
      }
      for (final r in ['Napi', 'Heti', 'Havi', 'Éves', 'Összes']) {
        await tester.tap(find.text(r));
        await tester.pump();
      }

      debugPrint(
        '[STRESS-60] KÉSZ! FlutterError / overflow hibák száma: ${flutterErrors.length}',
      );
      expect(
        flutterErrors,
        isEmpty,
        reason: flutterErrors.map((e) => e.exceptionAsString()).join('\n'),
      );
    } finally {
      FlutterError.onError = prevOnError;
    }
  });
}
