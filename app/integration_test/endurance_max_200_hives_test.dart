import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app/hive_model.dart';
import 'package:app/services/hive_repository.dart';
import 'package:app/widgets/hive_detail_sheet.dart';
import 'package:app/widgets/sensor_history_chart_sheet.dart';

double _rssMb() => ProcessInfo.currentRss / (1024 * 1024);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'MAX endurance teszt: 200 kaptár × 5 fiók × 10 keret (10 000 keret!)',
    (tester) async {
      SharedPreferences.setMockInitialValues({});

      final List<FlutterErrorDetails> flutterErrors = [];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        flutterErrors.add(details);
        prevOnError?.call(details);
      };

      try {
        final repo = HiveRepository.instance;
        const int totalHives = 200;
        const int boxesPerHive = 5;
        const int framesPerBox = 10;
        const int totalCycles = 20;
        final List<String> ids = [];

        final swSeed = Stopwatch()..start();
        for (int i = 1; i <= totalHives; i++) {
          final String hex = i.toRadixString(16).toUpperCase().padLeft(3, '0');
          final String id = 'TEST:200:00:00:$hex';
          ids.add(id);

          final boxes = <BoxElement>[
            BoxElement(
              name: 'Aljdeszka',
              code: '${id}_BOT',
              type: 'bottom',
              size: 'bottom',
            ),
            // 5 keretes fiók (1 fészek + 4 méztér)
            BoxElement(
              name: 'Fészekfiók',
              code: '${id}_B1',
              type: 'brood_box',
              size: 'dadant',
            ),
            BoxElement(
              name: 'Anyarács',
              code: '${id}_EXCL',
              type: 'queen_excluder',
              size: 'dadant',
              isActive: true,
            ),
            for (int b = 2; b <= boxesPerHive; b++)
              BoxElement(
                name: 'Méztér',
                code: '${id}_B$b',
                type: 'honey',
                size: 'fel_dadant',
              ),
            BoxElement(
              name: 'Tetőetető',
              code: '${id}_FEEDER',
              type: 'feeder',
              size: 'dadant',
            ),
            BoxElement(
              name: 'Tető',
              code: '${id}_ROOF',
              type: 'roof',
              size: 'dadant',
            ),
          ];

          repo.addHive(
            HiveData(
              id: id,
              name: 'Max #$i. Család',
              location: LatLng(
                37.4200 + (i ~/ 20) * 0.00012,
                -122.0860 + (i % 20) * 0.00012,
              ),
              status: 'green',
              familyFunction: 'méz',
              temp: 33.5 + (i % 6) * 0.3,
              humidity: 54.0 + (i % 12),
              weight: 35.0 + (i % 20) * 0.9,
              zcr: 3300.0 + (i % 10) * 100.0,
              batteryVoltage: 3.80 + (i % 5) * 0.07,
              feedingMode: (i % 5 == 0) ? 'smart_sensor' : 'off',
              feederLevelPercent: (i % 5 == 0) ? 65.0 : 0.0,
              boxes: boxes,
            ),
          );

          // 5 fiók × 10 keret = 50 keret/kaptár -> összesen 10 000 SLIX keret!
          for (int b = 1; b <= boxesPerHive; b++) {
            final String boxCode = '${id}_B$b';
            for (int k = 1; k <= framesPerBox; k++) {
              repo.frames.add(
                BeeFrame(
                  nfcUid: 'M${hex}_${b}_$k',
                  code: 'FM-$i-$b-$k',
                  functionType: b == 1 ? 'feszek' : 'mezter',
                  frameSize: b == 1 ? 'dadant' : 'fel_dadant',
                  status: 'kaptarban',
                  currentHiveId: id,
                  currentBoxCode: boxCode,
                  slotIndex: k,
                ),
              );
            }
          }
        }

        final now = DateTime.now();
        for (int p = 0; p < 500; p++) {
          repo.historyLogs.add(
            HistoryLogEntry(
              localId: 'MAX_M_$p',
              monitorMac: ids.first,
              eventType: 'automata_meres',
              description: 'MAX mérés #$p',
              createdAt: now.subtract(Duration(minutes: p * 60)),
              metadata: {
                'source': 'hive_meters',
                'inner_temp': 33.0 + (p % 10) * 0.2,
                'humidity': 50.0 + (p % 18) * 1.0,
                'weight': 35.0 + (p * 0.01),
                'zcr': 3200.0 + (p % 12) * 80.0,
                'battery_voltage': 4.12 - (p * 0.0003),
              },
            ),
          );
        }
        swSeed.stop();

        final swFirstSave = Stopwatch()..start();
        await repo.saveHivesBoxesLocally(immediate: true);
        swFirstSave.stop();

        final double rssAfterSeed = _rssMb();
        debugPrint(
          '[MAX-200] Seed kész: ${swSeed.elapsedMilliseconds} ms | '
          'első save: ${swFirstSave.elapsedMilliseconds} ms | '
          'RSS=${rssAfterSeed.toStringAsFixed(1)} MB | '
          'kaptár=${repo.hives.length}, keret=${repo.frames.length}, log=${repo.historyLogs.length}',
        );

        double rssWarmup = rssAfterSeed;
        double rssPeak = rssAfterSeed;
        int totalSaveMs = 0;

        for (int c = 1; c <= totalCycles; c++) {
          final swCycle = Stopwatch()..start();
          final uiHive = repo.getHiveById(ids[(c * 9 - 1) % totalHives])!;

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: HiveDetailSheet(
                  key: ValueKey('max_detail_$c'),
                  hive: uiHive,
                  redFlashOpacityAnim: const AlwaysStoppedAnimation(1.0),
                  onConfigurePressed: () {},
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 30));

          final towerFinder = find.textContaining('Torony felépítése');
          if (towerFinder.evaluate().isNotEmpty) {
            await tester.ensureVisible(towerFinder.first);
            await tester.tap(towerFinder.first);
            await tester.pump();
            final stackFinder = find.textContaining('Méztér (4 db fiók)');
            if (stackFinder.evaluate().isNotEmpty) {
              await tester.ensureVisible(stackFinder.first);
              await tester.tap(stackFinder.first);
              await tester.pump();
            }
            final backBtn = find.text('Vissza a kaptár menübe');
            if (backBtn.evaluate().isNotEmpty) {
              await tester.tap(backBtn.first);
              await tester.pump();
            }
          }

          await tester.pumpWidget(
            MaterialApp(
              home: SensorHistoryChartSheet(
                key: ValueKey('max_chart_$c'),
                hive: uiHive,
                repository: repo,
              ),
            ),
          );
          await tester.pump();

          await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
          await tester.pump();

          uiHive.status = c.isOdd ? 'flashing_red' : 'green';
          repo.updateHive(
            uiHive,
            historyEventType: 'max_ciklus',
            historyDescription: 'MAX ciklus #$c',
            skipRelapseCheck: true,
          );
          final swSave = Stopwatch()..start();
          await repo.saveHivesBoxesLocally(immediate: true);
          swSave.stop();
          totalSaveMs += swSave.elapsedMilliseconds;

          swCycle.stop();
          final double curRss = _rssMb();
          if (curRss > rssPeak) rssPeak = curRss;
          if (c == 4) rssWarmup = curRss;

          if (c == 1 || c == 4 || c % 5 == 0) {
            debugPrint(
              '[MAX-200] ciklus ${c.toString().padLeft(2)}: '
              'RSS=${curRss.toStringAsFixed(1)} MB | '
              'save=${swSave.elapsedMilliseconds} ms | '
              'ciklus=${swCycle.elapsedMilliseconds} ms | '
              'log=${repo.historyLogs.length}',
            );
          }
        }

        final double rssEnd = _rssMb();
        debugPrint(
          '[MAX-200] ÖSSZEGZÉS: '
          'afterSeed=${rssAfterSeed.toStringAsFixed(1)} MB | '
          'warmup(4)=${rssWarmup.toStringAsFixed(1)} MB | '
          'end(20)=${rssEnd.toStringAsFixed(1)} MB | '
          'növekedés(4→20)=${(rssEnd - rssWarmup).toStringAsFixed(1)} MB | '
          'peak=${rssPeak.toStringAsFixed(1)} MB | '
          'maxRss=${(ProcessInfo.maxRss / (1024 * 1024)).toStringAsFixed(1)} MB | '
          'átlag save=${(totalSaveMs / totalCycles).toStringAsFixed(1)} ms | '
          'hibák=${flutterErrors.length}',
        );

        expect(repo.hives.length, equals(totalHives));
        expect(repo.frames.length, equals(totalHives * boxesPerHive * framesPerBox));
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
