import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:camperboss/core/services/home_cockpit_service.dart';
import 'package:camperboss/core/services/weather_service.dart';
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

void main() {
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
