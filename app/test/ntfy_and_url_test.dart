import 'package:app/services/hive_repository.dart';
import 'package:app/services/ntfy_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('HiveRepository.normalizeSupabaseUrl', () {
    test('strips /rest/v1/ suffix and trailing slashes', () {
      expect(
        HiveRepository.normalizeSupabaseUrl(
          'https://abc.supabase.co/rest/v1/',
        ),
        'https://abc.supabase.co',
      );
      expect(
        HiveRepository.normalizeSupabaseUrl('  https://abc.supabase.co/  '),
        'https://abc.supabase.co',
      );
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
