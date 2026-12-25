import 'dart:convert';
import 'dart:io';

import 'package:camperboss/core/services/reminder_coordinator.dart';
import 'package:camperboss/data/models/finance_models.dart';
import 'package:camperboss/data/models/vehicle_document.dart';
import 'package:camperboss/data/models/maintenance_record.dart';
import 'package:camperboss/data/repositories/local_maintenance_repository.dart';
import 'package:camperboss/features/maintenance/presentation/maintenance_screen.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeMaintenanceRepository implements MaintenanceRepository {
  final records = <MaintenanceRecord>[];

  @override
  Future<void> deleteRecord(int id) async {
    records.removeWhere((record) => record.id == id);
  }

  @override
  Future<List<MaintenanceRecord>> listRecords() async => records;

  @override
  Future<MaintenanceRecord> saveRecord(MaintenanceRecord record) async {
    final saved = record.copyWith(id: record.id ?? records.length + 1);
    final index = records.indexWhere((item) => item.id == saved.id);
    if (index == -1) {
      records.add(saved);
    } else {
      records[index] = saved;
    }
    return saved;
  }
}

class FakeReminderSyncService implements ReminderSyncService {
  FakeReminderSyncService({this.failMaintenanceSync = false});

  bool failMaintenanceSync;
  final syncedMaintenance = <MaintenanceRecord>[];
  final deletedMaintenance = <String>[];

  @override
  Future<void> deleteDocumentReminders(String sourceId) async {}

  @override
  Future<void> deleteMaintenanceReminders(String sourceId) async {
    deletedMaintenance.add(sourceId);
  }

  @override
  Future<void> syncDocument(VehicleDocument document) async {}

  @override
  Future<void> syncMaintenance(MaintenanceRecord record) async {
    if (failMaintenanceSync) throw StateError('forced reminder failure');
    syncedMaintenance.add(record);
  }

  @override
  Future<void> syncBooking(TripBooking booking) async {}

  @override
  Future<void> deleteBookingReminders(String sourceId) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await EasyLocalization.ensureInitialized();
  });

  testWidgets('maintenance screen saves service records with due intervals',
      (tester) async {
    final repository = FakeMaintenanceRepository();
    final reminders = FakeReminderSyncService();

    await tester.pumpWidget(
      EasyLocalization(
        supportedLocales: const [Locale('en')],
        path: 'assets/translations',
        fallbackLocale: const Locale('en'),
        startLocale: const Locale('en'),
        child: Builder(
          builder: (context) => MaterialApp(
            locale: context.locale,
            supportedLocales: context.supportedLocales,
            localizationsDelegates: context.localizationDelegates,
            home: Scaffold(
              body: MaintenanceScreen(
                repository: repository,
                reminderService: reminders,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add service'));
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'Oil service');
    await tester.enterText(fields.at(1), '24000');
    await tester.enterText(fields.at(2), '210');
    await tester.enterText(fields.at(3), 'Garage Rossi');
    await tester.enterText(fields.at(4), '12');
    await tester.enterText(fields.at(5), '15000');
    await tester.enterText(fields.at(7), 'Use approved oil.');

    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.text('Oil service'), findsOneWidget);
    expect(repository.records.single.intervalMonths, 12);
    expect(repository.records.single.intervalKilometers, 15000);
    expect(repository.records.single.nextDueMileage, 39000);
    expect(repository.records.single.attachmentPaths, isEmpty);
    expect(reminders.syncedMaintenance.single.title, 'Oil service');

    reminders.failMaintenanceSync = true;
    await tester.tap(find.text('Add service'));
    await tester.pumpAndSettle();

    final failureFields = find.byType(TextField);
    await tester.enterText(failureFields.at(0), 'Committed service');
    await tester.enterText(failureFields.at(1), '25000');
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(repository.records, hasLength(2));
    expect(repository.records.last.title, 'Committed service');
    expect(find.text('Committed service'), findsOneWidget);
  });

  for (final existingDueDate in <DateTime?>[null, DateTime(2027, 3, 3)]) {
    testWidgets(
      existingDueDate == null
          ? 'saved service due date clamps Jan 31 and syncs the same date'
          : 'editing retains a previously saved due date and reminder date',
      (tester) async {
        final repository = FakeMaintenanceRepository()
          ..records.add(
            MaintenanceRecord(
              id: 42,
              category: 'Oil',
              title: 'Oil service',
              date: DateTime(2027, 1, 31),
              mileage: 24000,
              intervalMonths: 1,
              nextDueDate: existingDueDate,
            ),
          );
        final reminders = FakeReminderSyncService();
        await _openExistingService(tester, repository, reminders);

        await tester.ensureVisible(find.text('Save'));
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();

        final expected = existingDueDate ?? DateTime(2027, 2, 28);
        final saved = repository.records.single;
        expect(saved.id, 42);
        expect(saved.date, DateTime(2027, 1, 31));
        expect(saved.intervalMonths, 1);
        expect(saved.nextDueDate, expected);
        expect(reminders.syncedMaintenance.single.nextDueDate, expected);
      },
    );
  }

  testWidgets('out-of-range inferred interval does not save or sync reminders',
      (tester) async {
    final original = MaintenanceRecord(
      id: 42,
      category: 'Oil',
      title: 'Oil service',
      date: DateTime(2027, 1, 31),
      mileage: 24000,
      intervalMonths: 1,
    );
    final repository = FakeMaintenanceRepository()..records.add(original);
    final reminders = FakeReminderSyncService();
    await _openExistingService(tester, repository, reminders);

    final interval = find.byType(TextField).at(4);
    await tester.ensureVisible(interval);
    await tester.enterText(interval, '1000000');
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.text('Enter a valid number.'), findsOneWidget);
    expect(repository.records.single, same(original));
    expect(reminders.syncedMaintenance, isEmpty);
  });
}

// Reuse the production English translations, but eliminate asset-channel I/O
// during the widget test's simulated async clock.
class _FixtureTranslations extends AssetLoader {
  _FixtureTranslations()
      : _translations = jsonDecode(
          File('assets/translations/en.json').readAsStringSync(),
        ) as Map<String, dynamic>;

  final Map<String, dynamic> _translations;

  @override
  Future<Map<String, dynamic>?> load(String path, Locale locale) =>
      SynchronousFuture<Map<String, dynamic>?>(_translations);
}

Future<void> _openExistingService(
  WidgetTester tester,
  FakeMaintenanceRepository repository,
  FakeReminderSyncService reminders,
) async {
  await tester.pumpWidget(
    EasyLocalization(
      supportedLocales: const [Locale('en')],
      path: 'assets/translations',
      assetLoader: _FixtureTranslations(),
      saveLocale: false,
      fallbackLocale: const Locale('en'),
      startLocale: const Locale('en'),
      child: Builder(
        builder: (context) => MaterialApp(
          locale: context.locale,
          supportedLocales: context.supportedLocales,
          localizationsDelegates: context.localizationDelegates,
          home: Scaffold(
            body: MaintenanceScreen(
              repository: repository,
              reminderService: reminders,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.byType(MaintenanceScreen), findsOneWidget,
      reason: 'The localization fixture must render the maintenance screen.');
  expect(find.byType(ListView), findsOneWidget);
  final edit = find.byIcon(Icons.edit_outlined);
  // The history is a lazy ListView; target its outer scrollable.
  final history = find.descendant(
    of: find.byType(ListView),
    matching: find.byType(Scrollable),
  ).first;
  await tester.scrollUntilVisible(edit, 150, scrollable: history);
  expect(edit, findsOneWidget);
  await tester.tap(edit);
  await tester.pumpAndSettle();
}
