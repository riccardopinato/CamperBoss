import 'dart:async';

import 'package:camperboss/core/services/document_services_models.dart';
import 'package:camperboss/core/services/reminder_coordinator.dart';
import 'package:camperboss/data/models/finance_models.dart';
import 'package:camperboss/data/models/route_preview.dart';
import 'package:camperboss/data/models/trip_plan.dart';
import 'package:camperboss/data/models/vehicle_document.dart';
import 'package:camperboss/data/models/vehicle_profile.dart';
import 'package:camperboss/data/repositories/local_finance_repository.dart';
import 'package:camperboss/data/repositories/local_route_preview_repository.dart';
import 'package:camperboss/data/repositories/local_trip_repository.dart';
import 'package:camperboss/data/repositories/local_vehicle_document_repository.dart';
import 'package:camperboss/data/repositories/local_vehicle_profile_repository.dart';
import 'package:camperboss/features/finance/presentation/finance_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_localization.dart';

class FakeFinanceRepository implements FinanceRepository {
  FakeFinanceRepository({
    required this.expenses,
    required this.fuelEntries,
    required this.bookings,
    this.budget,
  });

  final List<Expense> expenses;
  final List<FuelEntry> fuelEntries;
  final List<TripBooking> bookings;
  TripBudget? budget;

  @override
  Future<void> deleteBooking(String id) async {}

  @override
  Future<void> deleteExpense(String id) async {}

  @override
  Future<void> deleteFuelEntry(String id) async {}

  @override
  Future<void> deleteTripBudget(int tripId) async {}

  @override
  Future<List<TripBooking>> listBookings() async => bookings;

  @override
  Future<List<Expense>> listExpenses() async => expenses;

  @override
  Future<List<FuelEntry>> listFuelEntries() async => fuelEntries;

  @override
  Future<TripBudget?> loadTripBudget(int tripId) async => budget;

  @override
  Future<TripBooking> saveBooking(TripBooking booking) async => booking;

  @override
  Future<Expense> saveExpense(Expense expense) async => expense;

  @override
  Future<FuelEntry> saveFuelEntry(FuelEntry entry) async => entry;

  @override
  Future<void> saveTripBudget(TripBudget budget) async {
    this.budget = budget;
  }
}

class DelayedBudgetFinanceRepository extends FakeFinanceRepository {
  DelayedBudgetFinanceRepository()
      : super(
          expenses: [],
          fuelEntries: [],
          bookings: [],
          budget: const TripBudget(
            tripId: 1,
            plannedAmountMinor: 11100,
            currencyCode: 'EUR',
          ),
        );

  final second = Completer<TripBudget?>();
  final third = Completer<TripBudget?>();

  @override
  Future<TripBudget?> loadTripBudget(int tripId) {
    if (tripId == 2) return second.future;
    if (tripId == 3) return third.future;
    return Future.value(budget);
  }
}

class BudgetSaveRaceRepository extends FakeFinanceRepository {
  BudgetSaveRaceRepository()
      : super(
          expenses: [
            Expense(
              id: 'expense-1',
              scope: ExpenseScope.trip,
              tripId: 1,
              category: ExpenseCategory.food,
              amountMinor: 100,
              currencyCode: 'EUR',
              occurredAt: DateTime(2026, 8, 1),
              title: 'Expense fixture',
            ),
          ],
          fuelEntries: [],
          bookings: [],
          budget: const TripBudget(
            tripId: 1,
            plannedAmountMinor: 11100,
            currencyCode: 'EUR',
          ),
        );

  final saveGate = Completer<void>();
  final staleReload = Completer<TripBudget?>();
  int budgetReads = 0;
  bool saveStarted = false;

  @override
  Future<TripBudget?> loadTripBudget(int tripId) {
    budgetReads++;
    if (budgetReads == 2) return staleReload.future;
    return Future.value(budget);
  }

  @override
  Future<void> saveTripBudget(TripBudget budget) async {
    saveStarted = true;
    await saveGate.future;
    this.budget = budget;
  }

  @override
  Future<void> deleteExpense(String id) async {
    expenses.removeWhere((expense) => expense.id == id);
  }
}

class FakeTripRepository implements TripRepository {
  FakeTripRepository(this.trips);

  final List<TripPlan> trips;

  @override
  Future<void> deleteTrip(int id) async {}

  @override
  Future<List<TripPlan>> listTrips() async => trips;

  @override
  Future<TripPlan> saveTrip(TripPlan trip) async => trip;
}

class FakeRoutePreviewRepository implements RoutePreviewRepository {
  FakeRoutePreviewRepository(this.route);

  final RouteResult? route;

  @override
  Future<List<RouteResult>> listRoutes() async =>
      route == null ? const [] : [route!];

  @override
  Future<void> deleteRouteForTrip(int tripId) async {}

  @override
  Future<RouteResult?> loadRouteForTrip(int tripId) async => route;

  @override
  Future<RouteResult> saveRoute(RouteResult route) async => route;
}

class FakeVehicleProfileStore implements VehicleProfileStore {
  FakeVehicleProfileStore(this.profile);

  final VehicleProfile? profile;

  @override
  Future<void> deleteProfile() async {}

  @override
  Future<VehicleProfile?> loadProfile() async => profile;

  @override
  Future<VehicleProfile> saveProfile(VehicleProfile vehicleProfile) async =>
      vehicleProfile;
}

class FakeDocumentRepository implements VehicleDocumentRepository {
  FakeDocumentRepository(this.documents);

  final List<VehicleDocument> documents;

  @override
  Future<void> deleteDocument(VehicleDocument document) async {}

  @override
  Future<List<VehicleDocument>> listDocuments() async => documents;

  @override
  Future<VehicleDocument> saveDocument(VehicleDocument document) async =>
      document;
}

class FakeReminderService implements ReminderSyncService {
  @override
  Future<void> deleteBookingReminders(String sourceId) async {}

  @override
  Future<void> deleteDocumentReminders(String sourceId) async {}

  @override
  Future<void> deleteMaintenanceReminders(String sourceId) async {}

  @override
  Future<void> syncBooking(TripBooking booking) async {}

  @override
  Future<void> syncDocument(VehicleDocument document) async {}

  @override
  Future<void> syncMaintenance(record) async {}
}

void main() {
  testWidgets('finance screen shows local summaries and bookings', (
    tester,
  ) async {
    await pumpLocalizedHome(
      tester,
      home: Scaffold(
        body: FinanceScreen(
            financeRepository: FakeFinanceRepository(
              expenses: [
                Expense(
                  id: 'e1',
                  scope: ExpenseScope.trip,
                  tripId: 9,
                  category: ExpenseCategory.food,
                  amountMinor: 2500,
                  currencyCode: 'EUR',
                  occurredAt: DateTime(2026, 8, 1),
                  title: 'Groceries',
                  documentId: 101,
                ),
              ],
              fuelEntries: [
                FuelEntry(
                  id: 'f1',
                  vehicleId: 1,
                  tripId: 9,
                  date: DateTime(2026, 8, 2),
                  odometerKm: 12000,
                  volumeMilliLitres: 40000,
                  totalCostMinor: 7200,
                  currencyCode: 'EUR',
                  fullTank: true,
                  station: 'Station A',
                ),
              ],
              bookings: [
                TripBooking(
                  id: 'b1',
                  tripId: 9,
                  type: BookingType.campsite,
                  status: BookingStatus.confirmed,
                  title: 'Lake Camp',
                  startsAt: DateTime(2026, 8, 3),
                  costMinor: 10000,
                  currencyCode: 'EUR',
                  address: 'Via Lago 1',
                  documentId: 101,
                ),
              ],
              budget: const TripBudget(
                tripId: 9,
                plannedAmountMinor: 30000,
                currencyCode: 'EUR',
              ),
            ),
            tripRepository: FakeTripRepository([
              TripPlan(
                id: 9,
                title: 'August trip',
                summary: 'Weekend',
                progress: 0.5,
                startDate: DateTime(2026, 8, 1),
                endDate: DateTime(2026, 8, 3),
              ),
            ]),
            routePreviewRepository: FakeRoutePreviewRepository(
              RouteResult(
                tripId: 9,
                waypointFingerprint: 'route-9',
                geometry: [],
                totalDistanceMeters: 100000,
                totalDurationSeconds: 7200,
                legs: [],
                provider: 'test',
                calculatedAt: DateTime(2026, 8, 1),
              ),
            ),
            profileRepository: LocalVehicleProfileRepository(
              store: FakeVehicleProfileStore(
                const VehicleProfile(
                  id: 1,
                  vehicleType: 'Motorhome',
                  brand: 'Fiat',
                  model: 'Ducato',
                  year: 2023,
                  length: 7.0,
                  width: 2.3,
                  height: 3.0,
                  weight: 3100,
                  maxMass: 3500,
                  seats: 4,
                  fuelType: 'Diesel',
                  mileage: 12000,
                ),
              ),
            ),
            documentRepository: FakeDocumentRepository([
              VehicleDocument(
                id: 101,
                category: 'invoice',
                title: 'Camping invoice',
                localFilePath: '/private/camping.pdf',
                mimeType: 'application/pdf',
                ocrStatus: DocumentOcrStatus.notRequested,
              ),
            ]),
            reminderService: FakeReminderService(),
            initialTripId: 9,
        ),
      ),
    );
    expect(find.text('Add fuel'), findsOneWidget);
    expect(find.text('Add expense'), findsOneWidget);
    expect(find.text('Add booking'), findsOneWidget);
  });

  testWidgets('out-of-order trip details cannot edit another trip budget', (
    tester,
  ) async {
    final finance = DelayedBudgetFinanceRepository();
    await pumpLocalizedHome(
      tester,
      home: Scaffold(
        body: FinanceScreen(
          financeRepository: finance,
          tripRepository: FakeTripRepository([
            for (final id in [1, 2, 3])
              TripPlan(
                id: id,
                title: 'Trip $id',
                summary: '',
                progress: 0,
              ),
          ]),
          routePreviewRepository: FakeRoutePreviewRepository(null),
          profileRepository: LocalVehicleProfileRepository(
            store: FakeVehicleProfileStore(null),
          ),
          documentRepository: FakeDocumentRepository([]),
          reminderService: FakeReminderService(),
          initialTripId: 1,
        ),
      ),
    );

    final selector = find.byType(DropdownButton<int>);
    final edit = find.widgetWithIcon(IconButton, Icons.savings_outlined);
    expect(tester.widget<IconButton>(edit).onPressed, isNotNull);

    // Drive the actual dropdown callback, allowing both repository requests
    // to remain outstanding in a deterministic order.
    tester.widget<DropdownButton<int>>(selector).onChanged!(2);
    await tester.pump();
    expect(tester.widget<IconButton>(edit).onPressed, isNull);

    tester.widget<DropdownButton<int>>(selector).onChanged!(3);
    await tester.pump();
    finance.third.complete(const TripBudget(
      tripId: 3,
      plannedAmountMinor: 33300,
      currencyCode: 'USD',
    ));
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(edit).onPressed, isNotNull);

    // The earlier selection resolves late; only Trip 3's details may remain.
    finance.second.complete(const TripBudget(
      tripId: 2,
      plannedAmountMinor: 22200,
      currencyCode: 'GBP',
    ));
    await tester.pumpAndSettle();
    await tester.ensureVisible(edit);
    await tester.tap(edit);
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    expect(tester.widget<TextField>(fields.at(0)).controller!.text, '333.00');
    expect(tester.widget<TextField>(fields.at(1)).controller!.text, 'USD');
    Navigator.of(tester.element(fields.first)).pop();
    await tester.pumpAndSettle();

    // Capture the editor for Trip 3, then change selection before the next
    // frame constructs its modal. Its initial value belongs to Trip 3.
    final selectTrip = tester.widget<DropdownButton<int>>(selector).onChanged!;
    final openBudget = tester.widget<IconButton>(edit).onPressed!;
    openBudget();
    selectTrip(2);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(fields.at(0)).controller!.text, '333.00');
    expect(tester.widget<TextField>(fields.at(1)).controller!.text, 'USD');
    expect(tester.takeException(), isNull);
  });

  testWidgets('budget save refresh supersedes a pending full reload', (
    tester,
  ) async {
    final finance = BudgetSaveRaceRepository();
    await pumpLocalizedHome(
      tester,
      home: Scaffold(
        body: FinanceScreen(
          financeRepository: finance,
          tripRepository: FakeTripRepository([
            const TripPlan(id: 1, title: 'Trip 1', summary: '', progress: 0),
          ]),
          routePreviewRepository: FakeRoutePreviewRepository(null),
          profileRepository: LocalVehicleProfileRepository(
            store: FakeVehicleProfileStore(null),
          ),
          documentRepository: FakeDocumentRepository([]),
          reminderService: FakeReminderService(),
          initialTripId: 1,
        ),
      ),
    );

    final edit = find.widgetWithIcon(IconButton, Icons.savings_outlined);
    final delete = find.widgetWithIcon(IconButton, Icons.delete_outline);
    await tester.scrollUntilVisible(
      delete,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    final deleteExpense = tester.widget<IconButton>(delete).onPressed!;
    await tester.scrollUntilVisible(
      edit,
      -250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(edit);
    await tester.tap(edit);
    await tester.pumpAndSettle();

    final amount = find.byType(TextField).first;
    await tester.enterText(amount, '444.00');
    final save = find.widgetWithText(FilledButton, 'Save');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(finance.saveStarted, isTrue);

    // Delete starts a real full-screen reload while the budget write waits.
    deleteExpense();
    await tester.pump();
    expect(finance.budgetReads, 2);

    // Commit the new budget; the pending full reload holds an old result.
    finance.saveGate.complete();
    await tester.pump();
    expect(finance.budgetReads, 3);

    finance.staleReload.complete(const TripBudget(
      tripId: 1,
      plannedAmountMinor: 11100,
      currencyCode: 'EUR',
    ));
    await tester.pumpAndSettle();
    await tester.ensureVisible(edit);
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(amount).controller!.text, '444.00');
    expect(tester.takeException(), isNull);
  });
}
