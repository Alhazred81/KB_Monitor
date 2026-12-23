import 'package:app/services/auth_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('AuthService PIN v2 hashing, 5-attempt lockout, and signOut cleanup', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final auth = AuthService.instance;
    await auth.signOut();

    // 1. PIN beállítása -> v2:<salt>:<hash> formátumban mentődik
    await auth.setFieldPin('1234');
    final prefs = await SharedPreferences.getInstance();
    final storedHash = prefs.getString('auth_pin_sha256') ?? '';
    expect(storedHash.startsWith('v2:'), isTrue);
    expect(storedHash.contains('1234'), isFalse);

    // 2. Helyes PIN nyit, hibás PIN nem nyit
    expect(auth.unlockWithPin('1234'), isTrue);
    expect(auth.unlockWithPin('9999'), isFalse);
    expect(auth.failedPinAttempts, 1);

    // 3. Összesen 5 hibás próbálkozás után zárolás aktiválódik
    expect(auth.unlockWithPin('0000'), isFalse);
    expect(auth.unlockWithPin('1111'), isFalse);
    expect(auth.unlockWithPin('2222'), isFalse);
    expect(auth.unlockWithPin('3333'), isFalse);
    expect(auth.failedPinAttempts, 5);
    expect(auth.isPinLockedOut, isTrue);
    expect(auth.pinLockoutRemainingSeconds, greaterThan(0));

    // Zárolás alatt a helyes PIN sem nyit
    expect(auth.unlockWithPin('1234'), isFalse);

    // 4. signOut törli a PIN és lockout adatokat
    await auth.signOut();
    expect(auth.isPinLockedOut, isFalse);
    expect(auth.failedPinAttempts, 0);
    expect(prefs.getString('auth_pin_sha256'), isNull);
    expect(prefs.getInt('auth_pin_failed_attempts'), isNull);
    expect(prefs.getString('auth_pin_lockout_until'), isNull);
  });
}
