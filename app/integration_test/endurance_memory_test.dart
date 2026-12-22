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
    'Endurance memória-teszt: 40 ciklus nyitás/zárás/mutáció/mentés + RSS figyelés',
    (tester) async {
      // Mockolt SharedPreferences: az emulátor éles adatait nem bántja!
      SharedPreferences.setMockInitialValues({});

      final List<FlutterErrorDetails> flutterErrors = [];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        flutterErrors.add(details);
        prevOnError?.call(details);
      };

      try {
        final repo = HiveRepository.instance;
        const int totalHives = 60;
        const int totalCycles = 40;
        final List<String> ids = [];

        for (int i = 1; i <= totalHives; i++) {
          final String hex = i.toRadixString(16).toUpperCase().padLeft(2, '0');
          final String id = 'TEST:END:00:00:00:$hex';
          ids.add(id);

          final boxes = <BoxElement>[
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
            BoxElement(
              name: 'Anyarács',
              code: '${id}_EXCL',
              type: 'queen_excluder',
              size: 'dadant',
              isActive: true,
            ),
            BoxElement(
              name: 'Méztér',
              code: '${id}_HONEY_1',
              type: 'honey',
              size: 'fel_dadant',
            ),
            BoxElement(
              name: 'Méztér',
              code: '${id}_HONEY_2',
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
              name: 'Endurance #$i',
              location: LatLng(
                37.4225 + (i ~/ 10) * 0.00012,
                -122.0845 + (i % 10) * 0.00012,
              ),
              status: 'green',
              familyFunction: i.isEven ? 'méz' : 'tartalék',
              temp: 33.5 + (i % 6) * 0.3,
              humidity: 54.0 + (i % 12),
              weight: 30.0 + (i % 15) * 0.8,
              zcr: 3300.0 + (i % 10) * 100.0,
              batteryVoltage: 3.85 + (i % 4) * 0.07,
              feedingMode: (i % 4 == 0) ? 'smart_sensor' : 'off',
              feederLevelPercent: (i % 4 == 0) ? 65.0 : 0.0,
              boxes: boxes,
            ),
          );

          for (int k = 1; k <= 20; k++) {
            repo.frames.add(
              BeeFrame(
                nfcUid: 'END_${hex}_$k',
                code: 'FE-$i-$k',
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

        final now = DateTime.now();
        for (int p = 0; p < 500; p++) {
          repo.historyLogs.add(
            HistoryLogEntry(
              localId: 'END_M_$p',
              monitorMac: ids.first,
              eventType: 'automata_meres',
              description: 'Endurance mérés #$p',
              createdAt: now.subtract(Duration(minutes: p * 60)),
              metadata: {
                'source': 'hive_meters',
                'inner_temp': 33.0 + (p % 10) * 0.2,
                'humidity': 50.0 + (p % 18) * 1.0,
                'weight': 31.0 + (p * 0.01),
                'zcr': 3200.0 + (p % 12) * 80.0,
                'battery_voltage': 4.12 - (p * 0.0003),
              },
            ),
          );
        }

        await repo.saveHivesBoxesLocally(immediate: true);

        final double rssStart = _rssMb();
        double rssWarmup = rssStart;
        double rssPeak = rssStart;
        final List<String> samples = [];
        final swTotal = Stopwatch()..start();

        debugPrint(
          '[ENDURANCE] Indulás: ${rssStart.toStringAsFixed(1)} MB RSS | '
          '${repo.hives.length} kaptár, ${repo.frames.length} keret, ${repo.historyLogs.length} log',
        );

        for (int c = 1; c <= totalCycles; c++) {
          final swCycle = Stopwatch()..start();
          final uiHive = repo.getHiveById(ids[(c - 1) % totalHives])!;

          // 1. HiveDetailSheet megnyitása, torony + méztér + Useless button + bezárás
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: HiveDetailSheet(
                  key: ValueKey('detail_$c'),
                  hive: uiHive,
                  redFlashOpacityAnim: const AlwaysStoppedAnimation(1.0),
                  onConfigurePressed: () {},
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          final towerFinder = find.textContaining('Torony felépítése');
          if (towerFinder.evaluate().isNotEmpty) {
            await tester.ensureVisible(towerFinder.first);
            await tester.tap(towerFinder.first);
            await tester.pump();
            final backBtn = find.text('Vissza a kaptár menübe');
            if (backBtn.evaluate().isNotEmpty) {
              await tester.tap(backBtn.first);
              await tester.pump();
            }
          }

          // 2. SensorHistoryChartSheet megnyitása, metrika/időtartam váltás
          await tester.pumpWidget(
            MaterialApp(
              home: SensorHistoryChartSheet(
                key: ValueKey('chart_$c'),
                hive: uiHive,
                repository: repo,
              ),
            ),
          );
          await tester.pump();
          final metric = SensorChartMetric.values[c % SensorChartMetric.values.length];
          final mFinder = find.text(metric.label);
          if (mFinder.evaluate().isNotEmpty) {
            await tester.tap(mFinder.first);
            await tester.pump();
          }
          final rangeLabel = const ['Napi', 'Heti', 'Havi', 'Éves', 'Összes'][c % 5];
          final rFinder = find.text(rangeLabel);
          if (rFinder.evaluate().isNotEmpty) {
            await tester.tap(rFinder.first);
            await tester.pump();
          }

          // 3. Teljes unmount/dispose ellenőrzése
          await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
          await tester.pump();

          // 4. Adatmutáció + naplózás + mentés (a historyLogs és offlineQueue növekedés figyeléséhez)
          uiHive.status = c.isOdd ? 'flashing_red' : 'green';
          uiHive.familyFunction = c.isEven ? 'méz' : 'tartalék';
          repo.updateHive(
            uiHive,
            historyEventType: 'endurance_ciklus',
            historyDescription: 'Endurance ciklus #$c',
            skipRelapseCheck: true,
          );
          await repo.saveHivesBoxesLocally(immediate: true);

          swCycle.stop();
          final double curRss = _rssMb();
          if (curRss > rssPeak) rssPeak = curRss;
          if (c == 5) rssWarmup = curRss;

          if (c == 1 || c % 5 == 0) {
            final line =
                'ciklus ${c.toString().padLeft(2)}: ${curRss.toStringAsFixed(1)} MB RSS '
                '(${swCycle.elapsedMilliseconds} ms, log=${repo.historyLogs.length})';
            samples.add(line);
            debugPrint('[ENDURANCE] $line');
          }
        }

        swTotal.stop();
        final double rssEnd = _rssMb();
        final double growthAfterWarmup = rssEnd - rssWarmup;

        debugPrint(
          '[ENDURANCE] ÖSSZEGZÉS (${swTotal.elapsedMilliseconds} ms): '
          'start=${rssStart.toStringAsFixed(1)} MB | '
          'warmup(5)=${rssWarmup.toStringAsFixed(1)} MB | '
          'end(40)=${rssEnd.toStringAsFixed(1)} MB | '
          'peak=${rssPeak.toStringAsFixed(1)} MB | '
          'növekedés(5→40)=${growthAfterWarmup.toStringAsFixed(1)} MB | '
          'historyLogs=${repo.historyLogs.length} | '
          'maxRss=${(ProcessInfo.maxRss / (1024 * 1024)).toStringAsFixed(1)} MB | '
          'hibák=${flutterErrors.length}',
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
