import 'package:app/hive_model.dart';
import 'package:app/services/hive_repository.dart';
import 'package:app/services/ntfy_service.dart';
import 'package:app/services/workflow_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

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
}
