import 'dart:async';

import 'package:camperboss/core/services/user_state_backup_service.dart';
import 'package:camperboss/data/database/local_key_value_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// The locked platform interface is used only to inject host failures while
// the real shared_preferences legacy cache remains in the test path.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

const _key = 'camperboss.guideFavorites';
const _hostKey = 'flutter.$_key';

class _Host extends InMemorySharedPreferencesStore {
  _Host([Map<String, Object> initial = const {}]) : super.withData(initial);

  bool rejectWrite = false;
  bool rejectRemove = false;
  bool failReload = false;
  Object? writeError;
  Completer<void>? writeEntered;
  Completer<void>? releaseWrite;
  int writeCount = 0;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    writeCount++;
    writeEntered?.complete();
    await releaseWrite?.future;
    if (writeError != null) throw writeError!;
    if (rejectWrite && key == _hostKey) return false;
    return super.setValue(valueType, key, value);
  }

  @override
  Future<bool> remove(String key) async {
    if (rejectRemove && key == _hostKey) return false;
    return super.remove(key);
  }

  @override
  Future<Map<String, Object>> getAll() async {
    if (failReload) throw StateError('host reload failed');
    return super.getAll();
  }
}

Future<_Host> _host([Map<String, Object> initial = const {}]) async {
  SharedPreferences.setMockInitialValues({});
  final host = _Host(initial);
  SharedPreferencesStorePlatform.instance = host;
  // Establish the real plugin cache before injecting failures.
  await SharedPreferences.getInstance();
  return host;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'backup merge refuses a false acknowledgement and restores cache',
    () async {
      final host = await _host();
      final backup = UserStateBackupService();
      host.rejectWrite = true;

      await expectLater(
        backup.mergePreservingExisting({_key: '["entry"]'}),
        throwsStateError,
      );
      expect((await SharedPreferences.getInstance()).getString(_key), isNull);
      expect((await backup.capture()).containsKey(_key), isFalse);
      expect((await host.getAll()).containsKey(_hostKey), isFalse);

      host.rejectWrite = false;
      final result = await backup.mergePreservingExisting({_key: '["entry"]'});
      expect(result.restored, 1);
      expect((await host.getAll())[_hostKey], '["entry"]');
    },
  );

  test('replace-all backup restore rejects unconfirmed removal', () async {
    final host = await _host({_hostKey: '["old"]'});
    final backup = UserStateBackupService();
    host.rejectRemove = true;

    await expectLater(backup.restore({}), throwsStateError);
    expect((await SharedPreferences.getInstance()).getString(_key), '["old"]');
    expect((await host.getAll())[_hostKey], '["old"]');

    host.rejectRemove = false;
    await backup.restore({});
    expect(await host.getAll(), isNot(contains(_hostKey)));
  });

  test(
    'failed mutation and failed reload preserve cause and fence stale cache',
    () async {
      final host = await _host({_hostKey: '["old"]'});
      final backup = UserStateBackupService();
      final ordinary = createLocalKeyValueStore();
      final original = StateError('host write failed');
      host.writeError = original;
      host.failReload = true;

      await expectLater(
        backup.restore({_key: '["new"]'}),
        throwsA(same(original)),
      );
      // No stale optimistic result can leave the shared adapter while recovery
      // remains unavailable, even through a different store instance.
      await expectLater(ordinary.read(_key), throwsStateError);

      host.failReload = false;
      host.writeError = null;
      expect(await ordinary.read(_key), '["old"]');
      await backup.restore({_key: '["rollback"]'});
      expect((await host.getAll())[_hostKey], '["rollback"]');
    },
  );

  test(
    'strict backup capture excludes an ordinary unconfirmed cached value',
    () async {
      final host = await _host();
      host.rejectWrite = true;
      final ordinary = createLocalKeyValueStore();
      await ordinary.write(_key, '["ghost"]');
      expect(
        (await SharedPreferences.getInstance()).getString(_key),
        '["ghost"]',
      );
      expect(
        (await UserStateBackupService().capture()).containsKey(_key),
        isFalse,
      );
    },
  );

  test(
    'another adapter read/write waits for strict mutation reconciliation',
    () async {
      final host = await _host({_hostKey: '["old"]'});
      final strict = createLocalKeyValueStore(verifyWrites: true);
      final ordinary = createLocalKeyValueStore();
      host.rejectWrite = true;
      host.writeEntered = Completer<void>();
      host.releaseWrite = Completer<void>();
      final first = expectLater(
        strict.write(_key, '["bad"]'),
        throwsStateError,
      );
      await host.writeEntered!.future;
      var readCompleted = false;
      final read = ordinary.read(_key).then((value) {
        readCompleted = true;
        return value;
      });
      final next = ordinary.write('other', 'later');
      await Future<void>.delayed(Duration.zero);
      expect(readCompleted, isFalse);
      expect(host.writeCount, 1);

      final release = host.releaseWrite!;
      host.writeEntered = null;
      host.releaseWrite = null;
      // The strict write must still reject. Only a later write can succeed.
      release.complete();
      await first;
      host.rejectWrite = false;
      expect(await read, '["old"]');
      await next;
      expect((await host.getAll())['flutter.other'], 'later');
    },
  );
}
