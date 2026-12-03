import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:opennutritracker/core/utils/secure_app_storage_provider.dart';

/// The user's own USDA FoodData Central API key (free from
/// https://fdc.nal.usda.gov/api-key-signup).
///
/// It lives in the platform's secure storage on the device only: it is never
/// compiled into the app, written to the Hive boxes, or included in an
/// export. When a key is stored, the reference-food search goes straight to
/// the FoodData Central API instead of the Supabase backend.
class FdcApiKeyStorage {
  static const _keyTag = 'FdcApiKeyTag';

  final FlutterSecureStorage _storage;

  FdcApiKeyStorage({FlutterSecureStorage? storage})
    : _storage = storage ?? SecureAppStorageProvider.secureAppStorage;

  /// The stored key, or null when none is set.
  Future<String?> read() async {
    final value = (await _storage.read(key: _keyTag))?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  Future<bool> hasKey() async => await read() != null;

  /// Stores [key] after trimming it; an empty value removes the key.
  Future<void> write(String key) async {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return clear();
    await _storage.write(key: _keyTag, value: trimmed);
  }

  Future<void> clear() => _storage.delete(key: _keyTag);
}
