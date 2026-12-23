import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Biztonságos kulcs-érték tároló Android Keystore / EncryptedSharedPreferences alapon.
/// - Automatikusan migrálja a korábbi nyílt szövegű SharedPreferences kulcsokat.
/// - Headless `flutter test` / asztali környezetben (MissingPluginException)
///   biztonságosan SharedPreferences-re esik vissza, hogy az egységtesztek is fussanak.
class SecureKvStore {
  SecureKvStore._();
  static final SecureKvStore instance = SecureKvStore._();

  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  Future<String?> read(String key, {String? legacyPrefsKey}) async {
    try {
      final secureVal = await _storage.read(key: key);
      if (secureVal != null) {
        if (legacyPrefsKey != null) {
          final prefs = await SharedPreferences.getInstance();
          if (prefs.containsKey(legacyPrefsKey)) {
            await prefs.remove(legacyPrefsKey);
          }
        }
        return secureVal;
      }

      if (legacyPrefsKey != null) {
        final prefs = await SharedPreferences.getInstance();
        final legacyVal = prefs.getString(legacyPrefsKey);
        if (legacyVal != null) {
          await _storage.write(key: key, value: legacyVal);
          await prefs.remove(legacyPrefsKey);
          return legacyVal;
        }
      }
      return null;
    } on MissingPluginException {
      return _readFallback(key, legacyPrefsKey: legacyPrefsKey);
    } on PlatformException catch (e) {
      debugPrint('SecureKvStore read fallback ($key): $e');
      return _readFallback(key, legacyPrefsKey: legacyPrefsKey);
    } catch (e) {
      debugPrint('SecureKvStore read error ($key): $e');
      return _readFallback(key, legacyPrefsKey: legacyPrefsKey);
    }
  }

  Future<void> write(
    String key,
    String value, {
    String? removeLegacyPrefsKey,
  }) async {
    try {
      await _storage.write(key: key, value: value);
      if (removeLegacyPrefsKey != null) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(removeLegacyPrefsKey);
      }
    } on MissingPluginException {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(removeLegacyPrefsKey ?? key, value);
    } on PlatformException catch (e) {
      debugPrint('SecureKvStore write fallback ($key): $e');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(removeLegacyPrefsKey ?? key, value);
    }
  }

  Future<void> delete(String key, {String? removeLegacyPrefsKey}) async {
    try {
      await _storage.delete(key: key);
    } on MissingPluginException {
      // Headless tesztkörnyezetben figyelmen kívül hagyható
    } on PlatformException catch (e) {
      debugPrint('SecureKvStore delete error ($key): $e');
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(key);
    if (removeLegacyPrefsKey != null && removeLegacyPrefsKey != key) {
      await prefs.remove(removeLegacyPrefsKey);
    }
  }

  Future<String?> _readFallback(String key, {String? legacyPrefsKey}) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(legacyPrefsKey ?? key);
  }
}
