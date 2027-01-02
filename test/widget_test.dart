import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:camperboss/core/services/home_cockpit_service.dart';
import 'package:camperboss/core/services/weather_service.dart';
import 'package:camperboss/core/services/geocoding_service.dart';
import 'package:camperboss/core/state/selected_location.dart';
import 'package:camperboss/shared/widgets/weather_summary_card.dart';
import 'package:camperboss/data/models/trip_plan.dart';
import 'package:camperboss/features/trip/presentation/trip_planner_screen.dart';
import 'package:camperboss/shared/widgets/action_tile.dart';
import 'package:camperboss/features/home/presentation/home_screen.dart';

import 'test_localization.dart';

class _RecordingNavigatorObserver extends NavigatorObserver {
  Route<dynamic>? latestPush;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    latestPush = route;
  }
}

class FakeHomeCockpitService extends HomeCockpitService {
  FakeHomeCockpitService({this.trip});

  final TripPlan? trip;

  @override
  Future<HomeCockpitSnapshot> load() async {
    return HomeCockpitSnapshot(
      vehicle: null,
      checklistTotal: 0,
      checklistCompleted: 0,
      documentCount: 0,
      expiredDocuments: 0,
      documentsDueSoon: 0,
      maintenanceCount: 0,
      overdueMaintenance: 0,
      maintenanceDueSoon: 0,
      activeTrip: trip,
      readinessScore: null,
      readinessCoverage: trip == null ? 0 : 10,
      actions: [],
    );
  }
}

class FakeWeatherService extends WeatherService {
  const FakeWeatherService();

  @override
  Future<WeatherSnapshot> fetchCurrent({
    double? latitude,
    double? longitude,
    String? location,
  }) async {
    return WeatherSnapshot(
      location: location ?? 'Test location',
      temperature: 22,
      apparentTemperature: 23,
      humidity: 61,
      windSpeed: 8,
      windGusts: 18,
      precipitation: 0,
      weatherCode: 1,
      time: '2026-06-13T12:00',
    );
  }
}

class _DeferredWeatherService extends WeatherService {
  final requests = <({double? latitude, double? longitude, String? location})>[];
  final pending = <Completer<WeatherSnapshot>>[];

  @override
  Future<WeatherSnapshot> fetchCurrent({
    double? latitude,
    double? longitude,
    String? location,
  }) {
    requests.add((latitude: latitude, longitude: longitude, location: location));
    final result = Completer<WeatherSnapshot>();
    pending.add(result);
    return result.future;
  }

  void complete(int index, int temperature) {
    pending[index].complete(WeatherSnapshot(
      location: requests[index].location!,
      temperature: temperature.toDouble(),
      apparentTemperature: temperature.toDouble(),
      humidity: 61,
      windSpeed: 8,
      windGusts: 18,
      precipitation: 0,
      weatherCode: 0,
      time: '2026-06-13T12:00',
    ));
  }
}

const _locationA =
    GeoLocationResult(name: 'Fixture A', latitude: 0, longitude: 0, country: '');
const _renamedLocationA =
    GeoLocationResult(name: 'Renamed fixture A', latitude: 0, longitude: 0, country: '');
const _locationB =
    GeoLocationResult(name: 'Fixture B', latitude: 1, longitude: 1, country: '');
const _blankLocationA =
    GeoLocationResult(name: ' ', latitude: 0, longitude: 0, country: '');

void main() {
  testWidgets('weather memoizes across rebuilds and clears stale snapshots',
      (tester) async {
    final original = _DeferredWeatherService();
    final replacement = _DeferredWeatherService();
    WeatherService service = original;
    GeoLocationResult location = _locationA;
    late StateSetter rebuild;
    await pumpLocalizedHome(tester, home: Scaffold(
      body: StatefulBuilder(builder: (context, setState) {
        rebuild = setState;
        return WeatherSummaryCard(location: location, service: service);
      }),
    ));
    expect(original.requests, hasLength(1));

    rebuild(() {});
    await tester.pump();
    expect(original.requests, hasLength(1));
    original.complete(0, 10);
    await tester.pumpAndSettle();
    expect(find.text('10 C, Clear, wind 8 km/h'), findsOneWidget);
    expect(find.text('Last retrieved data'), findsOneWidget);
    expect(find.text('Live'), findsNothing);

    rebuild(() { location = _renamedLocationA; });
    await tester.pumpAndSettle();
    expect(original.requests, hasLength(1));
    expect(find.text('Renamed fixture A'), findsOneWidget);
    expect(find.text('10 C, Clear, wind 8 km/h'), findsOneWidget);

    rebuild(() { location = _locationB; });
    await tester.pumpAndSettle();
    expect(original.requests, hasLength(2));
    expect(original.requests.last.latitude, 1);
    expect(find.text('Fixture B'), findsOneWidget);
    expect(find.text('10 C, Clear, wind 8 km/h'), findsNothing);
    expect(find.text('Loading live weather...'), findsOneWidget);

    rebuild(() { service = replacement; });
    await tester.pumpAndSettle();
    expect(replacement.requests, hasLength(1));
    original.complete(1, 20);
    await tester.pumpAndSettle();
    expect(find.text('20 C, Clear, wind 8 km/h'), findsNothing);
    expect(find.text('Loading live weather...'), findsOneWidget);
    replacement.complete(0, 30);
    await tester.pumpAndSettle();
    expect(find.text('30 C, Clear, wind 8 km/h'), findsOneWidget);
    rebuild(() {});
    await tester.pumpAndSettle();
    expect(replacement.requests, hasLength(1));
  });

  testWidgets('blank label transitions invalidate same-coordinate weather',
      (tester) async {
    final service = _DeferredWeatherService();
    GeoLocationResult location = _locationA;
    late StateSetter rebuild;
    await pumpLocalizedHome(tester, home: Scaffold(
      body: StatefulBuilder(builder: (context, setState) {
        rebuild = setState;
        return WeatherSummaryCard(location: location, service: service);
      }),
    ));
    service.complete(0, 10);
    await tester.pumpAndSettle();
    expect(find.text('10 C, Clear, wind 8 km/h'), findsOneWidget);

    rebuild(() { location = _blankLocationA; });
    await tester.pumpAndSettle();
    expect(service.requests, hasLength(2));
    expect(service.requests.last.location!.trim(), isEmpty);
    expect(find.text('10 C, Clear, wind 8 km/h'), findsNothing);
    service.pending[1].completeError(ArgumentError('A real location is required'));
    await tester.pumpAndSettle();
    expect(find.text('Live weather unavailable.'), findsOneWidget);

    rebuild(() { location = _renamedLocationA; });
    await tester.pumpAndSettle();
    expect(service.requests, hasLength(3));
    expect(find.text('Live weather unavailable.'), findsNothing);
    service.complete(2, 20);
    await tester.pumpAndSettle();
    expect(find.text('20 C, Clear, wind 8 km/h'), findsOneWidget);
    expect(find.text('Last retrieved data'), findsOneWidget);
  });

  testWidgets('weather failure does not retry on unrelated rebuild',
      (tester) async {
    final service = _DeferredWeatherService();
    late StateSetter rebuild;
    await pumpLocalizedHome(tester, home: Scaffold(
      body: StatefulBuilder(builder: (context, setState) {
        rebuild = setState;
        return WeatherSummaryCard(location: _locationA, service: service);
      }),
    ));
    service.pending.single.completeError(StateError('Provider disabled fixture'));
    await tester.pumpAndSettle();
    expect(find.text('Live weather unavailable.'), findsOneWidget);
    rebuild(() {});
    await tester.pumpAndSettle();
    expect(service.requests, hasLength(1));
    expect(find.text('Live weather unavailable.'), findsOneWidget);
  });

  testWidgets('no selected location never requests weather and clear removes data',
      (tester) async {
    selectedLocationController.clear();
    addTearDown(selectedLocationController.clear);
    final service = _DeferredWeatherService();
    await pumpLocalizedHome(tester, home: Scaffold(
      body: SelectedLocationWeatherCard(service: service),
    ));
    expect(service.requests, isEmpty);
    expect(find.text('Choose a location for weather'), findsOneWidget);
    selectedLocationController.value = _locationA;
    await tester.pumpAndSettle();
    expect(service.requests, hasLength(1));
    selectedLocationController.clear();
    service.complete(0, 10);
    await tester.pumpAndSettle();
    expect(find.text('Choose a location for weather'), findsOneWidget);
    expect(find.text('10 C, Clear, wind 8 km/h'), findsNothing);
    expect(service.requests, hasLength(1));
  });

  testWidgets('home explicit refresh re-requests weather for the same location',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    selectedLocationController.value = _locationA;
    addTearDown(selectedLocationController.clear);
    final service = _DeferredWeatherService();
    await pumpLocalizedHome(tester, home: HomeScreen(
      weatherService: service,
      cockpitService: FakeHomeCockpitService(trip: TripPlan(
        id: 42, title: 'Fixture trip', summary: '', progress: 0,
      )),
    ));
    expect(service.requests, hasLength(1));
    service.complete(0, 10);
    await tester.pumpAndSettle();
    await tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh();
    await tester.pumpAndSettle();
    expect(service.requests, hasLength(2));
    expect(service.requests.first, service.requests.last);
    service.complete(1, 20);
    await tester.pumpAndSettle();
    expect(service.requests, hasLength(2));
  });


  testWidgets('CamperBoss opens the home dashboard', (tester) async {
    await pumpLocalizedHome(
      tester,
      home: HomeScreen(
        weatherService: const FakeWeatherService(),
        cockpitService: FakeHomeCockpitService(),
      ),
    );

    expect(find.text('Camper cockpit'), findsOneWidget);
    expect(find.text('Guided setup'), findsWidgets);
    expect(find.text('Boss Readiness'), findsNothing);
    expect(find.text('Fresh water'), findsNothing);
  });

  for (final tripId in <int?>[42, null]) {
    testWidgets('trip-only cockpit routes by persisted id ($tripId)',
        (tester) async {
      final observer = _RecordingNavigatorObserver();
      await pumpLocalizedHome(
        tester,
        home: HomeScreen(
          weatherService: const FakeWeatherService(),
          cockpitService: FakeHomeCockpitService(
            trip: TripPlan(
              id: tripId,
              title: 'Weekend on the road',
              summary: '',
              progress: 0,
              stageDetails: const [
                TripStage(name: 'Verona'),
                TripStage(name: 'Mantova'),
              ],
            ),
          ),
        ),
        navigatorObservers: [observer],
      );

      expect(find.text('Camper cockpit'), findsOneWidget);
      expect(find.text('Boss Readiness'), findsOneWidget);
      final card = find.widgetWithText(ActionTile, 'Weekend on the road');
      await tester.scrollUntilVisible(
        card,
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Weekend on the road'), findsOneWidget);
      expect(find.text('2 stages saved locally'), findsOneWidget);

      final tile = tester.widget<ActionTile>(card);
      if (tripId == null) {
        expect(tile.onTap, isNull);
      } else {
        final originalRoute = observer.latestPush;
        await tester.ensureVisible(card);
        await tester.pumpAndSettle();
        await tester.tap(card);
        final pushed = observer.latestPush;
        expect(pushed, isNot(same(originalRoute)));
        expect(pushed, isA<MaterialPageRoute<void>>());
        final route = pushed! as MaterialPageRoute<void>;
        // Inspect the actual pushed page before mounting its DB-backed state.
        final planner = route.builder(tester.element(find.byType(HomeScreen)));
        expect(planner, isA<TripPlannerScreen>());
        expect((planner as TripPlannerScreen).initialTripId, tripId);
        route.navigator!.removeRoute(route);
        await tester.pumpAndSettle();
      }
    });
  }
}
