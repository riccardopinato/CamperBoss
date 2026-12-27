import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:camperboss/core/services/home_cockpit_service.dart';
import 'package:camperboss/core/services/weather_service.dart';
import 'package:camperboss/core/theme/app_theme.dart';
import 'package:camperboss/features/home/presentation/home_screen.dart';
import 'package:camperboss/shared/widgets/metric_tile.dart';

class FakeHomeCockpitService extends HomeCockpitService {
  @override
  Future<HomeCockpitSnapshot> load() async {
    return const HomeCockpitSnapshot(
      vehicle: null,
      checklistTotal: 0,
      checklistCompleted: 0,
      documentCount: 0,
      expiredDocuments: 0,
      documentsDueSoon: 0,
      maintenanceCount: 0,
      overdueMaintenance: 0,
      maintenanceDueSoon: 0,
      activeTrip: null,
      readinessScore: null,
      readinessCoverage: 0,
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

class ControlledHomeCockpitService extends HomeCockpitService {
  final requests = <Completer<HomeCockpitSnapshot>>[];

  @override
  Future<HomeCockpitSnapshot> load() {
    final request = Completer<HomeCockpitSnapshot>();
    requests.add(request);
    return request.future;
  }
}

HomeCockpitSnapshot configuredSnapshot(
  int completed, {
  int documentAlerts = 0,
  int maintenanceAlerts = 0,
}) =>
    HomeCockpitSnapshot(
      vehicle: null,
      checklistTotal: 3,
      checklistCompleted: completed,
      documentCount: 1,
      expiredDocuments: documentAlerts,
      documentsDueSoon: 0,
      maintenanceCount: 1,
      overdueMaintenance: maintenanceAlerts,
      maintenanceDueSoon: 0,
      activeTrip: null,
      readinessScore: 80,
      readinessCoverage: 100,
      actions: const [],
    );

Future<void> pumpControlledHome(
  WidgetTester tester,
  ControlledHomeCockpitService service, {
  ThemeData? theme,
}) async {
  await tester.pumpWidget(
    EasyLocalization(
      supportedLocales: const [Locale('en')],
      path: 'assets/translations',
      fallbackLocale: const Locale('en'),
      startLocale: const Locale('en'),
      saveLocale: false,
      child: Builder(
        builder: (context) => MaterialApp(
          theme: theme,
          locale: context.locale,
          supportedLocales: context.supportedLocales,
          localizationsDelegates: context.localizationDelegates,
          home: HomeScreen(
            weatherService: const FakeWeatherService(),
            cockpitService: service,
          ),
        ),
      ),
    ),
  );
  // A deliberately pending local read has an animating status indicator,
  // so pumpAndSettle cannot be used until the request is resolved.
  for (var i = 0; i < 20 && service.requests.isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.pump();
  expect(service.requests, hasLength(1));
}

double contrastRatio(Color a, Color b) {
  final first = a.computeLuminance();
  final second = b.computeLuminance();
  final lighter = first > second ? first : second;
  final darker = first > second ? second : first;
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await EasyLocalization.ensureInitialized();
  });

  testWidgets('CamperBoss opens the home dashboard', (tester) async {
    await tester.pumpWidget(
      EasyLocalization(
        supportedLocales: const [Locale('en')],
        path: 'assets/translations',
        fallbackLocale: const Locale('en'),
        startLocale: const Locale('en'),
        child: Builder(
          builder: (context) {
            return MaterialApp(
              locale: context.locale,
              supportedLocales: context.supportedLocales,
              localizationsDelegates: context.localizationDelegates,
              home: HomeScreen(
                weatherService: const FakeWeatherService(),
                cockpitService: FakeHomeCockpitService(),
              ),
            );
          },
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('Camper cockpit'), findsOneWidget);
    expect(find.text('Guided setup'), findsWidgets);
    expect(find.text('Boss Readiness'), findsNothing);
    expect(find.text('Fresh water'), findsNothing);
  });

  testWidgets('Cold local read gives useful content, times out and retries',
      (tester) async {
    final service = ControlledHomeCockpitService();
    await pumpControlledHome(tester, service);

    expect(find.text('Reading your saved camper data…'), findsOneWidget);
    expect(find.text('Offline guides'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Boss Readiness'), findsNothing);
    expect(find.text('Retry'), findsNothing);

    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(find.text('Cockpit data unavailable.'), findsOneWidget);
    expect(find.text('Offline guides'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);

    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(service.requests, hasLength(2));
    expect(find.text('Reading your saved camper data…'), findsOneWidget);
    service.requests[1].complete(configuredSnapshot(1));
    await tester.pumpAndSettle();
    expect(find.text('Boss Readiness'), findsOneWidget);
    expect(find.text('2 open'), findsOneWidget);

    // Timeout ends only the UI wait. A late old read cannot replace the
    // newly successful data, even when the underlying repository completes.
    service.requests[0].complete(configuredSnapshot(3));
    await tester.pumpAndSettle();
    expect(find.text('2 open'), findsOneWidget);
    expect(find.text('Cockpit data unavailable.'), findsNothing);
  });

  testWidgets('Refresh preserves observations but no stale readiness claim',
      (tester) async {
    final service = ControlledHomeCockpitService();
    await pumpControlledHome(tester, service);
    service.requests[0].complete(configuredSnapshot(1));
    await tester.pumpAndSettle();

    MetricTile metric(String label) =>
        tester.widget<MetricTile>(find.widgetWithText(MetricTile, label));

    expect(metric('Documents').value, '0 alerts');
    expect(metric('Maintenance').value, '0 alerts');

    final refresh = tester.widget<RefreshIndicator>(
      find.byType(RefreshIndicator),
    );
    final pending = refresh.onRefresh();
    await tester.pump();
    expect(find.text('Updating your saved camper data…'), findsOneWidget);
    expect(
      find.text(
        'Showing the last successful read. Readiness and urgent actions require a successful refresh.',
      ),
      findsOneWidget,
    );
    expect(find.text('2 open'), findsOneWidget);
    expect(find.text('Boss Readiness'), findsNothing);
    expect(find.text('Needs attention'), findsNothing);
    for (final label in ['Documents', 'Maintenance']) {
      expect(metric(label).value, '--');
      expect(metric(label).detail, 'Alerts unknown');
    }
    expect(find.text('0 alerts'), findsNothing);

    service.requests[1].completeError(StateError('local read failed'));
    await pending;
    await tester.pumpAndSettle();
    expect(find.text('Cockpit data unavailable.'), findsOneWidget);
    expect(find.text('2 open'), findsOneWidget);
    expect(find.text('Boss Readiness'), findsNothing);
    for (final label in ['Documents', 'Maintenance']) {
      expect(metric(label).value, '--');
      expect(metric(label).detail, 'Alerts unknown');
    }
    expect(find.text('0 alerts'), findsNothing);

    await tester.tap(find.text('Retry'));
    await tester.pump();
    service.requests[2].complete(
      configuredSnapshot(2, documentAlerts: 1, maintenanceAlerts: 1),
    );
    await tester.pumpAndSettle();
    expect(find.text('Boss Readiness'), findsOneWidget);
    expect(find.text('1 open'), findsOneWidget);
    expect(find.text('2 open'), findsNothing);
    expect(metric('Documents').value, '1 alerts');
    expect(metric('Maintenance').value, '1 alerts');
    expect(find.text('Alerts unknown'), findsNothing);
  });

  testWidgets('Newer overlapped refresh wins even before the deadline',
      (tester) async {
    final service = ControlledHomeCockpitService();
    await pumpControlledHome(tester, service);
    final refresh = tester.widget<RefreshIndicator>(
      find.byType(RefreshIndicator),
    );
    final newer = refresh.onRefresh();
    await tester.pump();
    expect(service.requests, hasLength(2));
    service.requests[1].complete(configuredSnapshot(1));
    await newer;
    await tester.pumpAndSettle();
    expect(find.text('2 open'), findsOneWidget);

    service.requests[0].complete(configuredSnapshot(3));
    await tester.pumpAndSettle();
    expect(find.text('2 open'), findsOneWidget);
  });

  testWidgets('Loading/error status text uses dark theme surface contrast',
      (tester) async {
    final service = ControlledHomeCockpitService();
    await pumpControlledHome(tester, service, theme: AppTheme.dark());
    void checkReadable(String value) {
      final status = find.text(value);
      expect(status, findsOneWidget);
      final foreground = tester.widget<Text>(status).style?.color;
      final scheme = Theme.of(tester.element(status)).colorScheme;
      expect(foreground, scheme.onSurface);
      expect(
        contrastRatio(foreground!, scheme.surface),
        greaterThanOrEqualTo(4.5),
      );
    }

    checkReadable('Reading your saved camper data…');
    service.requests[0].completeError(StateError('offline unavailable'));
    await tester.pumpAndSettle();
    checkReadable('Cockpit data unavailable.');
    expect(find.text('Offline guides'), findsOneWidget);
  });
}
