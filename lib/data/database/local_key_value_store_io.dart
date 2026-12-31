import 'package:shared_preferences/shared_preferences.dart';

import 'local_key_value_store_base.dart';

LocalKeyValueStore createLocalKeyValueStore({bool verifyWrites = false}) {
  return SharedPreferencesKeyValueStore(verifyWrites: verifyWrites);
}

class SharedPreferencesKeyValueStore implements LocalKeyValueStore {
  SharedPreferencesKeyValueStore({this.verifyWrites = false});

  final bool verifyWrites;

  // Legacy SharedPreferences instances share an optimistic cache. Serialize
  // access through this adapter so a recovery reload cannot race another
  // adapter mutation, including ordinary reads/writes from other instances.
  static Future<void> _tail = Future<void>.value();
  static bool _cacheNeedsReload = false;

  Future<T> _run<T>(Future<T> Function(SharedPreferences) operation) {
    final result = _tail.then((_) async {
      final preferences = await SharedPreferences.getInstance();
      if (_cacheNeedsReload) {
        await preferences.reload();
        _cacheNeedsReload = false;
      }
      return operation(preferences);
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  @override
  Future<String?> read(String key) {
    return _run((preferences) async {
      // Backup capture/merge must not interpret a previous unconfirmed
      // ordinary mutation as persisted simply because it is in memory.
      if (verifyWrites) await preferences.reload();
      return preferences.getString(key);
    });
  }

  @override
  Future<void> write(String key, String value) =>
      _mutate((preferences) => preferences.setString(key, value));

  @override
  Future<void> remove(String key) =>
      _mutate((preferences) => preferences.remove(key));

  Future<void> _mutate(Future<bool> Function(SharedPreferences) mutation) {
    return _run((preferences) async {
      if (!verifyWrites) {
        // Keep ordinary UI callers' existing acknowledgement semantics.
        await mutation(preferences);
        return;
      }

      _cacheNeedsReload = true;
      try {
        if (!await mutation(preferences)) {
          throw StateError('Preference mutation was not confirmed');
        }
        _cacheNeedsReload = false;
      } catch (error, stackTrace) {
        // The plugin updates its cache before the platform returns. Recover
        // actual state but preserve the original mutation failure. If reload
        // also fails, later adapter operations may not read the stale cache.
        try {
          await preferences.reload();
          _cacheNeedsReload = false;
        } catch (_) {
          // The next adapter access must successfully reload first.
        }
        Error.throwWithStackTrace(error, stackTrace);
      }
    });
  }
}
