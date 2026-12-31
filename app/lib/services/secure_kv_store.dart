// Encrypted key-value storage abstraction backed by FlutterSecureStorage (Android Keystore /
// EncryptedSharedPreferences). Transparently migrates legacy plaintext SharedPreferences keys
// and provides a safe test-only fallback when native platform plugins are unavailable.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Secure key-value store backed by Android Keystore / EncryptedSharedPreferences.
///
/// - Automatically migrates legacy plaintext [SharedPreferences] keys into encrypted storage.
/// - In headless `flutter test` / desktop environments ([MissingPluginException]), safely
///   falls back to [SharedPreferences] in non-release builds so unit tests can execute.
class SecureKvStore {
  SecureKvStore._();

  /// Global singleton instance of [SecureKvStore].
  static final SecureKvStore instance = SecureKvStore._();

  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  /// Reads the value associated with [key] from encrypted storage.
  ///
  /// If [legacyPrefsKey] is supplied:
  /// - Deletes any leftover plaintext copy once a secure entry already exists.
  /// - Migrates a legacy plaintext value into secure storage and removes the old key.
  /// Returns `null` if absent or if Keystore access fails.
  Future<String?> read(String key, {String? legacyPrefsKey}) async {
    try {
      final secureVal = await _storage.read(key: key);
      if (secureVal != null) {
        // Purge any remaining plaintext legacy entry now that secure storage holds the value.
        if (legacyPrefsKey != null) {
          final prefs = await SharedPreferences.getInstance();
          if (prefs.containsKey(legacyPrefsKey)) {
            await prefs.remove(legacyPrefsKey);
          }
        }
        return secureVal;
      }

      // One-time transparent migration from legacy SharedPreferences to secure storage.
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
      debugPrint('SecureKvStore Keystore read error ($key): $e');
      return null;
    } catch (e) {
      debugPrint('SecureKvStore read error ($key): $e');
      return null;
    }
  }

  /// Writes [value] for [key] into encrypted storage and optionally removes [removeLegacyPrefsKey].
  ///
  /// On [PlatformException] (e.g., corrupted Keystore entry after backup restore), deletes and
  /// retries the secure write without ever downgrading to plaintext storage in release builds.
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
      // Fallback permitted exclusively in non-release (e.g., headless flutter test) environments.
      if (!kReleaseMode) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(removeLegacyPrefsKey ?? key, value);
      }
    } on PlatformException catch (e) {
      // Recover from corrupted/invalidated Keystore key material by deleting and rewriting.
      debugPrint('SecureKvStore Keystore reset & retry ($key): $e');
      try {
        await _storage.delete(key: key);
        await _storage.write(key: key, value: value);
        if (removeLegacyPrefsKey != null) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.remove(removeLegacyPrefsKey);
        }
      } catch (retryErr) {
        debugPrint('SecureKvStore write failed without plaintext fallback ($key): $retryErr');
      }
    }
  }

  /// Deletes [key] from encrypted storage as well as from [SharedPreferences] (including [removeLegacyPrefsKey]).
  Future<void> delete(String key, {String? removeLegacyPrefsKey}) async {
    try {
      await _storage.delete(key: key);
    } on MissingPluginException {
      // Safe to ignore in headless test environments without native plugins.
    } on PlatformException catch (e) {
      debugPrint('SecureKvStore delete error ($key): $e');
    }

    // Ensure any matching legacy or fallback SharedPreferences entries are also cleared.
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(key);
    if (removeLegacyPrefsKey != null && removeLegacyPrefsKey != key) {
      await prefs.remove(removeLegacyPrefsKey);
    }
  }

  // Test/desktop fallback reader used only when FlutterSecureStorage throws MissingPluginException.
  Future<String?> _readFallback(String key, {String? legacyPrefsKey}) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(legacyPrefsKey ?? key);
  }
}
