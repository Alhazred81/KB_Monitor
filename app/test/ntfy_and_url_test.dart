import 'package:app/hive_model.dart';
import 'package:app/services/hive_repository.dart';
import 'package:app/services/ntfy_service.dart';
import 'package:app/services/workflow_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('Mite treatment calendar check protocols', () {
    test('generates exact check checkpoints for all 5 mite protocols', () {
      final steps = DefaultBeeWorkflows.createDefaultSteps();
      List<int> daysFor(String code) => steps
          .where((s) => s.workflowCode == code)
          .map((s) => s.delayHours ~/ 24)
          .toList();

      expect(daysFor('oxalsav_egyszeri'), [0, 3, 8, 14]);
      expect(daysFor('tarto_hordozo'), [0, 7, 14, 42, 50]);
      expect(daysFor('oxalsav_sorozat'), [0, 4, 8, 12, 16, 20, 28]);
      expect(daysFor('oxalsav_csurgatas'), [0, 7, 17]);
      expect(daysFor('hangyasav'), [0, 3, 7, 10, 18, 27]);
    });
  });

  group('HiveData.hasBlockingBoxesForTreatment', () {
    test('allows multiple brood boxes without treatment warning', () {
      final hive = HiveData(
        id: 'AA:BB:CC:DD:EE:01',
        name: '1. Család',
        location: const LatLng(47.0, 19.0),
        status: 'green',
        temp: 34.5,
        humidity: 55.0,
        zcr: 3200.0,
        weight: 35.0,
        batteryVoltage: 4.1,
        boxes: [
          BoxElement(name: 'Aljdeszka', code: 'B0', type: 'bottom', size: 'dadant'),
          BoxElement(name: 'Fészekfiók 1', code: 'B1', type: 'brood_box', size: 'dadant'),
          BoxElement(name: 'Fészekfiók 2', code: 'B2', type: 'brood_box', size: 'dadant'),
          BoxElement(name: 'Tető', code: 'B3', type: 'roof', size: 'dadant'),
        ],
      );
      expect(hive.hasBlockingBoxesForTreatment, isFalse);
    });

    test('warns when queen excluder and honey super are present', () {
      final hive = HiveData(
        id: 'AA:BB:CC:DD:EE:02',
        name: '2. Család',
        location: const LatLng(47.0, 19.0),
        status: 'green',
        temp: 34.5,
        humidity: 55.0,
        zcr: 3200.0,
        weight: 45.0,
        batteryVoltage: 4.1,
        boxes: [
          BoxElement(name: 'Aljdeszka', code: 'B0', type: 'bottom', size: 'dadant'),
          BoxElement(name: 'Fészekfiók', code: 'B1', type: 'brood_box', size: 'dadant'),
          BoxElement(name: 'Anyarács', code: 'EX', type: 'queen_excluder', size: 'dadant'),
          BoxElement(name: 'Méztér', code: 'H1', type: 'honey', size: 'half_dadant'),
          BoxElement(name: 'Tető', code: 'B3', type: 'roof', size: 'dadant'),
        ],
      );
      expect(hive.hasBlockingBoxesForTreatment, isTrue);
    });
  });

  group('HiveRepository.normalizeSupabaseUrl', () {
    test('strips /rest/v1/ suffix, trailing slashes, and upgrades non-local http to https', () {
      expect(
        HiveRepository.normalizeSupabaseUrl(
          'https://abc.supabase.co/rest/v1/',
        ),
        'https://abc.supabase.co',
      );
      expect(
        HiveRepository.normalizeSupabaseUrl('  http://abc.supabase.co/  '),
        'https://abc.supabase.co',
      );
      expect(
        HiveRepository.normalizeSupabaseUrl('http://localhost:54321/rest/v1/'),
        'http://localhost:54321',
      );
    });
  });

  group('Active mite treatment prevents false weak-colony badge', () {
    test('35 kg hive under oxalsav_egyszeri with high post-treatment drop is orange, not weak', () {
      final hive = HiveData(
        id: 'AA:BB:CC:DD:EE:0A',
        name: '10. Család',
        location: const LatLng(47.5, 19.0),
        status: 'green',
        temp: 34.5,
        humidity: 60.0,
        extTemp: 20.0,
        extHumidity: 50.0,
        zcr: 3800.0,
        weight: 35.0,
        batteryVoltage: 4.1,
        dailyVarroaDrop: 100.0,
        protocol: 'oxalsav_egyszeri',
        boxes: [
          BoxElement(name: 'Aljdeszka', code: 'B0', type: 'bottom', size: 'dadant'),
          BoxElement(name: 'Fészekfiók', code: 'B1', type: 'brood_box', size: 'dadant'),
        ],
      );
      expect(hive.hasActiveMiteTreatment, isTrue);
      expect(hive.worstStatus, 'orange');
      expect(hive.isWeakOrSick, isFalse);
      expect(hive.isPoorPerformer, isFalse);
    });
  });

  group('NtfySiteChannel URL & topic hardening', () {
    test('upgrades http:// to https:// and ws:// to wss:// when authToken set', () {
      final ch = NtfySiteChannel(
        id: 'site_1',
        siteName: 'Telephely 1',
        serverUrl: 'http://ntfy.example.com',
        topic: 'kb_site_1',
        authToken: 'secret_bearer_token',
      );
      expect(ch.normalizedBaseUrl, 'https://ntfy.example.com');
      expect(ch.wsUri.scheme, 'wss');
    });

    test('strips unsafe characters from topic in wsUri', () {
      final ch = NtfySiteChannel(
        id: 'site_2',
        siteName: 'Telephely 2',
        serverUrl: 'https://ntfy.sh',
        topic: 'kb_test/../evil?x=1',
      );
      expect(
        ch.wsUri.pathSegments,
        contains('kb_testevilx1'),
      );
      for (final seg in ch.wsUri.pathSegments) {
        expect(RegExp(r'^[A-Za-z0-9_\-]+$').hasMatch(seg), isTrue);
      }
    });
  });

  group('End-of-season uniting & migration selection rules', () {
    test('egyesites_szezon_vegen ignores queen excluder and honey supers while egyesites_most warns', () {
      final hive = HiveData(
        id: 'AA:BB:CC:DD:EE:11',
        name: '11. Család',
        location: const LatLng(47.5, 19.0),
        status: 'green',
        temp: 34.5,
        humidity: 60.0,
        zcr: 3800.0,
        weight: 38.0,
        batteryVoltage: 4.1,
        familyFunction: 'méz',
        boxes: [
          BoxElement(name: 'Aljdeszka', code: 'B0', type: 'bottom', size: 'dadant'),
          BoxElement(name: 'Fészekfiók', code: 'B1', type: 'brood_box', size: 'dadant'),
          BoxElement(name: 'Anyarács', code: 'QE1', type: 'queen_excluder', size: 'dadant'),
          BoxElement(name: 'Méztér', code: 'H1', type: 'honey', size: 'fel_dadant'),
          BoxElement(name: 'Tető', code: 'R1', type: 'roof', size: 'dadant'),
        ],
      )..isSelectedForMigration = true;

      expect(hive.isSelectedForMigration, isTrue);
      expect(
        findExistingTowerMismatchesForFunction(hive, 'egyesites_szezon_vegen'),
        isEmpty,
      );
      expect(
        findExistingTowerMismatchesForFunction(hive, 'egyesites_most'),
        isNotEmpty,
      );

      hive.familyFunction = 'egyesites_szezon_vegen';
      expect(hive.isSelectedForMigration, isFalse);
      expect(
        evaluateFamilyFunctionBoxMismatch(hive: hive, boxType: 'queen_excluder'),
        isNull,
      );
      expect(
        evaluateFamilyFunctionBoxMismatch(hive: hive, boxType: 'honey'),
        isNull,
      );
    });

    test('handleDetectedHiveMovement screams only when >=1 hive is selected and a non-selected hive moves', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final repo = HiveRepository.instance;
      repo.pendingAppAlerts.clear();
      if (repo.hives.length < 2) {
        repo.addHive(
          HiveData(
            id: 'AA:BB:CC:DD:EE:01',
            name: '1. Család',
            location: const LatLng(47.5, 19.0),
            status: 'green',
            temp: 34.5,
            humidity: 60.0,
            zcr: 3800.0,
            weight: 36.0,
            batteryVoltage: 4.1,
            familyFunction: 'méz',
            boxes: [
              BoxElement(name: 'Fészekfiók', code: 'B1', type: 'brood_box', size: 'dadant'),
            ],
          ),
        );
        repo.addHive(
          HiveData(
            id: 'AA:BB:CC:DD:EE:02',
            name: '2. Család',
            location: const LatLng(47.5002, 19.0),
            status: 'green',
            temp: 34.5,
            humidity: 60.0,
            zcr: 3800.0,
            weight: 34.0,
            batteryVoltage: 4.1,
            familyFunction: 'dajka',
            boxes: [
              BoxElement(name: 'Fészekfiók', code: 'B2', type: 'brood_box', size: 'dadant'),
            ],
          ),
        );
      }
      for (final h in repo.hives) {
        h.isSelectedForMigration = false;
      }
      expect(repo.hives.length, greaterThanOrEqualTo(2));
      final migratingHive = repo.hives[0]..familyFunction = 'méz';
      final stayingHive = repo.hives[1]..familyFunction = 'dajka';

      // 1. No hive selected for migration -> moving any hive stays silent.
      expect(
        repo.handleDetectedHiveMovement(
          hiveMacOrId: stayingHive.id,
          tiltDeg: 20.0,
          isTest: true,
        ),
        isFalse,
      );

      // 2. Select migratingHive -> moving migratingHive itself stays silent.
      migratingHive.isSelectedForMigration = true;
      expect(
        repo.handleDetectedHiveMovement(
          hiveMacOrId: migratingHive.id,
          tiltDeg: 20.0,
          isTest: true,
        ),
        isFalse,
      );

      // 3. Moving stayingHive while migratingHive is selected triggers siren & alert!
      expect(
        repo.handleDetectedHiveMovement(
          hiveMacOrId: stayingHive.id,
          tiltDeg: 24.0,
          isTest: true,
        ),
        isTrue,
      );
      expect(repo.pendingAppAlerts, isNotEmpty);
      expect(repo.pendingAppAlerts.first.category, 'wrong_hive_migration');
      expect(repo.pendingAppAlerts.first.hiveId, stayingHive.id);

      repo.acknowledgeAlert(repo.pendingAppAlerts.first.id);
      migratingHive.isSelectedForMigration = false;
    });
  });
}
