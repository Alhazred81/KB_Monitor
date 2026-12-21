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

  testWidgets(
    'Nehéz stresszteszt: 70 kaptár + 1400 keret + 500 szenzoradat + UI kínzás',
    (tester) async {
      final List<FlutterErrorDetails> flutterErrors = [];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        flutterErrors.add(details);
        prevOnError?.call(details);
      };

      try {
        final repo = HiveRepository.instance;
        const int totalHives = 70;
        const int framesPerHive = 20;
        const double baseLat = 47.5000;
        const double baseLng = 19.0500;

        final swBuild = Stopwatch()..start();
        for (int i = 1; i <= totalHives; i++) {
          final String hex = i.toRadixString(16).toUpperCase().padLeft(2, '0');
          final String id = 'TEST:70:00:00:00:$hex';
          final int row = (i - 1) ~/ 10;
          final int col = (i - 1) % 10;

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
            BoxElement(
              name: 'Anyarács',
              code: '${id}_EXCL',
              type: 'queen_excluder',
              size: 'dadant',
              isActive: true,
            ),
            for (int s = 1; s <= 3; s++)
              BoxElement(
                name: 'Méztér',
                code: '${id}_HONEY_$s',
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
              name: 'Nehéz #$i. Család',
              location: LatLng(baseLat + row * 0.00012, baseLng + col * 0.00012),
              status: 'green',
              familyFunction: i.isEven ? 'méz' : 'tartalék',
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

          // 20 SLIX keret kaptáranként -> összesen 1 400 keret!
          for (int k = 1; k <= framesPerHive; k++) {
            final String fHex = k.toRadixString(16).toUpperCase().padLeft(2, '0');
            repo.frames.add(
              BeeFrame(
                nfcUid: 'SLIX_${hex}_$fHex',
                code: 'F-$i-$k',
                functionType: k <= 10 ? 'feszek' : 'mezter',
                frameSize: k <= 10 ? 'dadant' : 'fel_dadant',
                status: 'kaptarban',
                currentHiveId: id,
                currentBoxCode: k <= 10 ? '${id}_BROOD' : '${id}_HONEY_1',
                slotIndex: k,
              ),
            );
          }
        }

        // 500 sűrű szenzor-idősor pont az 1. tesztkaptárra (30 napra visszamenőleg)
        final now = DateTime.now();
        for (int p = 0; p < 500; p++) {
          repo.historyLogs.add(
            HistoryLogEntry(
              localId: 'STRESS_M_$p',
              monitorMac: 'TEST:70:00:00:00:01',
              eventType: 'automata_meres',
              description: 'Stressz szenzormérés #$p',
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
        swBuild.stop();
        debugPrint(
          '[STRESS-HEAVY] Seed kész: ${swBuild.elapsedMilliseconds} ms '
          '(${repo.hives.length} kaptár, ${repo.frames.length} keret, ${repo.historyLogs.length} napló)',
        );

        // 1. Gyors tömeges funkcióváltás + toronymódosítás
        final swMut = Stopwatch()..start();
        for (int i = 1; i <= 20; i++) {
          final String hex = i.toRadixString(16).toUpperCase().padLeft(2, '0');
          final h = repo.getHiveById('TEST:70:00:00:00:$hex')!;
          h.familyFunction = (i % 3 == 0) ? 'propolisz' : 'méz';
          repo.updateHive(h, skipRelapseCheck: true);
        }
        swMut.stop();
        debugPrint(
          '[STRESS-HEAVY] 20 tömeges updateHive(): ${swMut.elapsedMilliseconds} ms',
        );

        // 2. Teljes mentési idő 70 kaptár + 1400 keret + 500 napló mellett
        final swSave = Stopwatch()..start();
        await repo.saveHivesBoxesLocally(immediate: true);
        swSave.stop();
        debugPrint(
          '[STRESS-HEAVY] saveHivesBoxesLocally (70 kaptár + 1400 keret + 500 log): ${swSave.elapsedMilliseconds} ms',
        );

        // 3. UI kínzás: HiveDetailSheet + 10× Useless button + torony + méztér-köteg
        final uiHive = repo.getHiveById('TEST:70:00:00:00:01')!;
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

        final swUi = Stopwatch()..start();
        final switchFinder = find.byType(Switch);
        if (switchFinder.evaluate().isNotEmpty) {
          await tester.ensureVisible(switchFinder.first);
          for (int k = 0; k < 10; k++) {
            await tester.tap(switchFinder.first);
            await tester.pump(const Duration(milliseconds: 60));
          }
          await tester.pump(const Duration(milliseconds: 950));
        }

        // Torony megnyitás -> Méztér (3 db fiók) kibontás -> összecsukás -> vissza
        final towerFinder = find.textContaining('Torony felépítése');
        await tester.ensureVisible(towerFinder.first);
        await tester.tap(towerFinder.first);
        await tester.pumpAndSettle();

        final honeyStack = find.textContaining('Méztér (3 db fiók)');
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

        await tester.tap(find.text('Vissza a kaptár menübe'));
        await tester.pumpAndSettle();

        // 4. UI kínzás: SensorHistoryChartSheet 500 ponttal × 25 váltás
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
          for (final r in ['Napi', 'Heti', 'Havi', 'Éves', 'Összes']) {
            await tester.tap(find.text(r));
            await tester.pump();
          }
        }
        swUi.stop();
        debugPrint(
          '[STRESS-HEAVY] Teljes UI kínzás (25 grafikon újrarajzolás 500 ponttal): ${swUi.elapsedMilliseconds} ms',
        );

        // Keretstátusz ellenőrzés
        final validStatuses =
            BeeFrame.statusOptions.map((o) => o['code']).toSet();
        for (final f in repo.frames) {
          expect(validStatuses.contains(f.status), isTrue);
        }

        debugPrint(
          '[STRESS-HEAVY] KÉSZ! FlutterError / overflow hibák: ${flutterErrors.length}',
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
