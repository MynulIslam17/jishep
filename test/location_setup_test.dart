import 'package:gps_cielo/core/data/gap_fill.dart';
import 'package:gps_cielo/core/data/area_search.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:gps_cielo/core/config/feature_flags.dart';
import 'package:gps_cielo/core/data/cell_source.dart';
import 'package:gps_cielo/core/data/geo_search.dart';
import 'package:gps_cielo/core/data/household_repository.dart';
import 'package:gps_cielo/core/models/user_model.dart';
import 'package:gps_cielo/core/services/address_suggestion_service.dart';
import 'package:gps_cielo/core/data/spot_check.dart';
import 'package:gps_cielo/core/utils/show_snackbar.dart';
import 'package:gps_cielo/core/services/location_service.dart';
import 'package:gps_cielo/core/utils/search_range.dart';
import 'package:gps_cielo/features/auth/domain/services/auth_service.dart';
import 'package:gps_cielo/features/auth/presentation/controllers/auth_controller.dart';
import 'package:gps_cielo/features/auth/presentation/controllers/location_setup_controller.dart';
import 'package:gps_cielo/features/auth/presentation/pages/location_setup_screen.dart';

import 'support/fake_cell_reader.dart';
import 'support/synthetic_households.dart';

class _Households implements HouseholdRepository {
  /// [count] households going north from any searched point, [spacing]
  /// degrees (~100 m by default) apart.
  _Households(this.count, {this.spacing = 0.000899});

  final int count;
  final double spacing;
  final calls = <double>[];
  bool fail = false;

  @override
  GeoSearch geoSearch({
    required double latitude,
    required double longitude,
    required double radiusKm,
  }) {
    calls.add(radiusKm);
    final index = IndexedHouseholds([
      for (var i = 0; i < count; i++)
        (id: 'demo_$i', lat: latitude + spacing * (i + 1), lng: longitude),
    ]);
    return GeoSearch(
      query: (prefix, {required limit, startAfter}) async {
        if (fail) throw Exception('offline');
        return index.query(prefix, limit: limit, startAfter: startAfter);
      },
      latitude: latitude,
      longitude: longitude,
      maxMeters: radiusKm * 1000,
    );
  }

  /// Overture cells (an empty server = no data anywhere).
  final cells = FakeCellReader();

  @override
  CellArea cellArea({required double latitude, required double longitude}) =>
      FirestoreCellSource(
        reader: cells,
        misses: MemoryCellMissCache(),
      ).area(latitude: latitude, longitude: longitude);

  @override
  GapFillService gapFillService = GapFillService(call: (_) async => {});

  /// Every nearestArea request (preview = location setup).
  final nearestAreaCalls =
      <({double latitude, double longitude, bool preview})>[];

  @override
  AreaSearch nearestArea({
    required double latitude,
    required double longitude,
    bool preview = false,
  }) {
    nearestAreaCalls.add((
      latitude: latitude,
      longitude: longitude,
      preview: preview,
    ));
    final cells = cellArea(latitude: latitude, longitude: longitude);
    final AreaSearch source = preview || !FeatureFlags.melissaGapFill
        ? cells
        : GapFilledArea(
            inner: cells,
            service: gapFillService,
            latitude: latitude,
            longitude: longitude,
          );
    // The neighborhood limits, as HouseholdRepository.nearestArea applies.
    return NeighborhoodLimitArea(
      inner: source,
      latitude: latitude,
      longitude: longitude,
      maxHomes: SearchRange.maxNeighbors,
      maxMeters: SearchRange.maxNeighborMeters,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Location implements LocationService {
  ResolvedLocation? gps;
  LocationException? gpsError;

  @override
  Future<ResolvedLocation> currentLocation() async {
    if (gpsError != null) throw gpsError!;
    return gps!;
  }

  @override
  Future<ResolvedLocation> resolveAddress(String address) async =>
      ResolvedLocation(address: address, latitude: 1, longitude: 2);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Service implements AuthService {
  Map<String, Object>? saved;

  @override
  Future<void> updateLocation({
    required String address,
    required double latitude,
    required double longitude,
    required double searchRadiusKm,
    required int dailyPrayerTarget,
    String? prayerIntention,
  }) async {
    saved = {
      'address': address,
      'latitude': latitude,
      'longitude': longitude,
      'searchRadiusKm': searchRadiusKm,
      'dailyPrayerTarget': dailyPrayerTarget,
      'prayerIntention': ?prayerIntention,
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Auth extends GetxController implements AuthController {
  _Auth(UserModel user) {
    currentUser.value = user;
  }

  @override
  final currentUser = Rxn<UserModel>();

  @override
  void updateUser(UserModel user) => currentUser.value = user;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const demra = AddressSuggestion(
  title: 'Demra',
  subtitle: 'Dhaka, Bangladesh',
  latitude: 23.721,
  longitude: 90.483,
);

void main() {
  // These tests cover the old `households` path (km range) unless a test
  // turns cell households on; the app default is on.
  setUp(() => FeatureFlags.useCellHouseholds = false);
  tearDown(
    () => FeatureFlags.useCellHouseholds = FeatureFlags.cellHouseholdsDefault,
  );

  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => Get.testMode = true);
  tearDown(Get.reset);

  late _Households households;
  late _Location location;
  late _Service service;
  late _Auth auth;

  // The signup neighbor check ("Yes, pray here"); each test sets answers.
  late List<Object> spotAnswers;
  late List<({double latitude, double longitude})> spotCalls;
  SpotCheckService fakeSpot() => SpotCheckService(
    call: (data) async {
      spotCalls.add((
        latitude: data['latitude']! as double,
        longitude: data['longitude']! as double,
      ));
      final next = spotAnswers.isEmpty
          ? <Object?, Object?>{'status': 'incomplete'}
          : spotAnswers.removeAt(0);
      if (next is Exception) throw next;
      return next as Map<Object?, Object?>;
    },
  );

  Future<LocationSetupController> make({UserModel? user}) async {
    spotAnswers = [];
    spotCalls = [];
    households = _Households(40);
    location = _Location();
    service = _Service();
    auth = _Auth(
      user ?? UserModel(id: 'u1', fullName: 'N', email: 'n@example.com'),
    );
    final c = LocationSetupController(
      service,
      auth,
      location,
      households,
      previewDebounce: Duration.zero,
      spotCheck: fakeSpot(),
      pendingRetryDelay: Duration.zero,
    )..onInit();
    return c;
  }

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 5));

  group('LocationSetupController', () {
    test('picking an address loads the households in range', () async {
      final c = await make();
      expect(c.hasLocation, isFalse);
      c.selectSuggestion(demra);
      await settle();
      // 40 within the 5 km default; the neighborhood is the nearest 10.
      expect(c.previewHouseholds.length, 10);
      expect(c.previewSummary, 'Nearest 10 neighbors within 5 km');
      expect(c.cycleDays, 5); // 10 / 2 a day
    });

    test(
      'trying spots never asks for property owners (no Melissa credits)',
      () async {
        await make();
        FeatureFlags.useCellHouseholds = true;
        final dense = _Households(1000, spacing: 0.0000899);
        final d = LocationSetupController(
          service,
          auth,
          location,
          dense,
          previewDebounce: Duration.zero,
        )..onInit();
        d.selectSuggestion(demra);
        await settle();
        d.setRange(1);
        await settle();
        expect(dense.nearestAreaCalls, isNotEmpty);
        expect(dense.nearestAreaCalls.every((c) => c.preview), isTrue);
      },
    );

    test('changing the range refreshes the preview', () async {
      final c = await make();
      c.selectSuggestion(demra);
      await settle();
      c.setRange(0.5);
      await settle();
      expect(households.calls.last, 0.5);
      expect(c.previewHouseholds.length, 5); // homes ~100 m apart
      expect(c.previewSummary, '5 neighbors within 500 m');
      expect(c.cycleDays, 3); // 5 at 2 a day
      c.setDailyGoal(1);
      expect(c.cycleDays, 5);
    });

    test('a dense range reads only the neighborhood (nearest 10)', () async {
      final c = await make();
      // 1000 households ~10 m apart: all within 5 km.
      final dense = _Households(1000, spacing: 0.0000899);
      final d = LocationSetupController(
        service,
        auth,
        location,
        dense,
        previewDebounce: Duration.zero,
      )..onInit();
      d.selectSuggestion(demra);
      await settle();
      expect(d.previewHouseholds.length, 10); // new accounts: 10 homes
      expect(d.previewHouseholds.first.id, 'demo_0'); // nearest first
      expect(d.previewHouseholds.last.id, 'demo_9');
      expect(d.previewSummary, 'Nearest 10 neighbors within 5 km');
      expect(d.cycleDays, 5); // one round: 10 homes at 2 a day
      c.onClose();
      d.onClose();
    });

    test('a saved neighborhood size is what the preview counts', () async {
      final c = await make(
        user: UserModel(
          id: 'u1',
          fullName: 'N',
          email: 'n@example.com',
          radiusHomes: 5,
        ),
      );
      c.selectSuggestion(demra);
      await settle();
      expect(c.previewHouseholds.length, 5);
      expect(c.previewSummary, 'Nearest 5 neighbors within 5 km');
      expect(c.cycleDays, 3); // 5 at 2 a day
      c.onClose();
    });

    test('editing the address clears the pick and the map', () async {
      final c = await make();
      c.addressController.text = demra.fullAddress;
      c.selectSuggestion(demra);
      await settle();
      c.addressController.text = 'Demra, Dh';
      await settle();
      expect(c.hasLocation, isFalse);
      expect(c.previewHouseholds, isEmpty);
    });

    test('a failed preview shows retry, and retry recovers', () async {
      final c = await make();
      households.fail = true;
      c.selectSuggestion(demra);
      await settle();
      expect(c.previewError.value, isTrue);
      households.fail = false;
      c.retryPreview();
      await settle();
      expect(c.previewError.value, isFalse);
      expect(c.previewHouseholds, isNotEmpty);
    });

    test('GPS errors are kept for the inline fix', () async {
      final c = await make();
      location.gpsError = const LocationException(
        LocationFailure.permissionDeniedForever,
        'Location permission is off.',
      );
      await c.useCurrentLocation();
      expect(
        c.locationError.value?.reason,
        LocationFailure.permissionDeniedForever,
      );
      expect(c.isLocating.value, isFalse);

      location
        ..gpsError = null
        ..gps = const ResolvedLocation(
          address: 'Demra, Dhaka',
          latitude: 23.72,
          longitude: 90.48,
          source: LocationSource.gps,
        );
      await c.useCurrentLocation();
      expect(c.locationError.value, isNull);
      expect(c.hasLocation, isTrue);
      expect(c.addressController.text, 'Demra, Dhaka');
    });

    test('saves home, range and daily goal together', () async {
      final c = await make();
      c.addressController.text = demra.fullAddress;
      c.selectSuggestion(demra);
      c.setRange(2);
      c.setDailyGoal(1);
      await c.confirmLocation();
      expect(service.saved, {
        'address': 'Demra, Dhaka, Bangladesh',
        'latitude': 23.721,
        'longitude': 90.483,
        'searchRadiusKm': 2.0,
        'dailyPrayerTarget': 1,
      });
      expect(auth.currentUser.value?.searchRadiusKm, 2);
      expect(auth.currentUser.value?.dailyPrayerTarget, 1);
    });

    test(
      'a prayer focus is saved only when chosen; tapping again clears it',
      () async {
        final c = await make();
        c.addressController.text = demra.fullAddress;
        c.selectSuggestion(demra);
        c.toggleIntention('Healing');
        expect(c.prayerIntention.value, 'Healing');
        c.toggleIntention('Healing');
        expect(c.prayerIntention.value, isNull);
        c.setCustomIntention('  Our street and its schools  ');
        await c.confirmLocation();
        expect(service.saved?['prayerIntention'], 'Our street and its schools');
        expect(
          auth.currentUser.value?.prayerIntention,
          'Our street and its schools',
        );
        expect(UserModel.cleanIntention('x' * 200)!.length, 120);
        expect(UserModel.cleanIntention('   '), isNull);
      },
    );

    test('a typed address without a pick is looked up on save', () async {
      final c = await make();
      c.addressController.text = 'Road 5, Demra';
      await c.confirmLocation();
      expect(service.saved?['address'], 'Road 5, Demra');
      expect(service.saved?['latitude'], 1);
    });

    test('nothing is saved without an address', () async {
      final c = await make();
      await c.confirmLocation();
      expect(service.saved, isNull);
    });

    test('Continue looks up a typed address, then shows the pin', () async {
      final c = await make();
      expect(c.step.value, 0);
      await c.continueFromAddress();
      expect(c.step.value, 0, reason: 'nothing typed or picked');
      c.addressController.text = 'Road 5, Demra';
      await c.continueFromAddress();
      expect(c.step.value, 1);
      expect(c.selectedLocation.value?.latitude, 1);
      c.back();
      expect(c.step.value, 0);
    });

    test('dragging the pin moves home, keeps the address, reloads', () async {
      final c = await make();
      c.addressController.text = demra.fullAddress;
      c.selectSuggestion(demra);
      await settle();
      final reads = households.calls.length;
      c.adjustPin(23.7215, 90.4835);
      await settle();
      expect(c.selectedLocation.value?.latitude, 23.7215);
      expect(c.addressController.text, demra.fullAddress);
      expect(c.hasLocation, isTrue);
      expect(households.calls.length, greaterThan(reads));
      await c.confirmLocation();
      expect(service.saved?['latitude'], 23.7215);
      expect(service.saved?['longitude'], 90.4835);
      expect(service.saved?['address'], 'Demra, Dhaka, Bangladesh');
    });

    test('a saved home is shown again with its preferences', () async {
      final c = await make(
        user: UserModel(
          id: 'u1',
          fullName: 'N',
          email: 'n@example.com',
          address: 'Demra, Dhaka',
          latitude: 23.721,
          longitude: 90.483,
          searchRadiusKm: 0.5,
          dailyPrayerTarget: 1,
        ),
      );
      await settle();
      expect(c.hasLocation, isTrue);
      expect(c.rangeKm.value, 0.5);
      expect(c.dailyGoal.value, 1);
      expect(c.previewHouseholds.length, 5); // ~100 m apart, within 500 m
    });
  });

  group('LocationSetupScreen', () {
    Future<void> pump(WidgetTester tester, LocationSetupController c) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.7;
      addTearDown(tester.view.reset);
      Get.put<LocationSetupController>(c);
      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(400, 800),
          builder: (_, _) => const GetMaterialApp(home: LocationSetupScreen()),
        ),
      );
      await tester.pump();
    }

    Future<void> frames(WidgetTester tester) async {
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('step 1: where is your home, with GPS and Continue', (
      tester,
    ) async {
      final c = await tester.runAsync(make);
      await pump(tester, c!);
      expect(find.text('Step 1 of 4'), findsOneWidget);
      expect(find.text('Where do you want to pray?'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('use-current-location')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('setup-back')), findsNothing);
      expect(find.byKey(const ValueKey('setup-sign-out')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('steps 2–4: pin, goal, then meet your neighbors', (
      tester,
    ) async {
      final c = await tester.runAsync(make);
      c!.selectSuggestion(demra);
      await tester.runAsync(settle);
      await pump(tester, c);

      await tester.tap(find.byKey(const ValueKey('setup-continue')));
      await frames(tester);
      expect(find.text('Step 2 of 4'), findsOneWidget);
      expect(find.text('Is this the right spot?'), findsOneWidget);
      expect(find.byKey(const ValueKey('pin-map')), findsOneWidget);
      expect(find.byKey(const ValueKey('center-pin')), findsOneWidget);
      expect(find.text('Demra, Dhaka, Bangladesh'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('confirm-pin')));
      await frames(tester);
      expect(find.text('How many neighbors a day?'), findsOneWidget);
      // Only goals up to the daily prayer limit are offered.
      expect(find.byKey(const ValueKey('goal-2')), findsOneWidget);
      expect(find.byKey(const ValueKey('goal-5')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('goal-1')));
      await tester.pump();
      expect(c.dailyGoal.value, 1);
      expect(
        find.text(
          "You'll pray for all 10 neighbors in about 10 days. Then a new "
          'round starts.',
        ),
        findsOneWidget,
      );
      // The old households path still offers a km range here.
      expect(find.byKey(const ValueKey('range-5.0')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('setup-continue')));
      await frames(tester);
      expect(find.text('Step 4 of 4'), findsOneWidget);
      expect(find.text('Meet your 10 neighbors'), findsOneWidget);
      expect(find.byKey(const ValueKey('setup-map')), findsOneWidget);
      expect(
        find.text('Nearest 10 homes · 1 a day, full round in about 10 days'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('preview-home-demo_0')), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-home-demo_5')), findsNothing);
      await tester.scrollUntilVisible(find.text('and 5 more'), 200);
      expect(find.byKey(const ValueKey('preview-home-demo_4')), findsOneWidget);
      expect(find.text('Start praying'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('setup-back')));
      await frames(tester);
      expect(find.text('Step 3 of 4'), findsOneWidget);
    });

    testWidgets('a city pick must be placed on a home before saving', (
      tester,
    ) async {
      const city = AddressSuggestion(
        title: 'San Francisco',
        subtitle: 'CA, United States',
        latitude: 37.7793,
        longitude: -122.4193,
        exact: false,
      );
      final c = await tester.runAsync(make);
      c!.selectSuggestion(city);
      await tester.runAsync(settle);
      await pump(tester, c);
      expect(c.needsExactSpot, isTrue);
      expect(find.byKey(const ValueKey('exact-spot-note')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('setup-continue')));
      await frames(tester);
      expect(find.byKey(const ValueKey('pin-exact-spot-note')), findsOneWidget);
      expect(find.text('Move the pin to your home'), findsOneWidget);
      // The button is disabled: tapping it stays on the pin step.
      await tester.tap(find.byKey(const ValueKey('confirm-pin')));
      await frames(tester);
      expect(find.text('Is this the right spot?'), findsOneWidget);
      // Saving directly is refused too, and nothing is stored.
      await tester.runAsync(c.confirmLocation);
      expect(service.saved, isNull);

      // The user drags the map onto a home: now it can be confirmed.
      spotAnswers.add({'status': 'homes', 'homes': 10, 'nearestHomeMeters': 12});
      c.adjustPin(37.7601, -122.4477);
      await frames(tester);
      expect(c.needsExactSpot, isFalse);
      expect(find.byKey(const ValueKey('pin-exact-spot-note')), findsNothing);
      expect(find.text('Yes, pray here'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('confirm-pin')));
      await frames(tester);
      expect(find.text('How many neighbors a day?'), findsOneWidget);
    });

    testWidgets('a house-number address needs no extra step', (tester) async {
      final c = await tester.runAsync(make);
      c!.selectSuggestion(demra);
      await tester.runAsync(settle);
      await pump(tester, c);
      expect(c.needsExactSpot, isFalse);
      expect(find.byKey(const ValueKey('exact-spot-note')), findsNothing);
      await frames(tester);
    });

    group('neighbor check before saving (US spots)', () {
      const house = AddressSuggestion(
        title: '3510 Helix St',
        subtitle: 'Spring Valley, CA',
        latitude: 32.7448,
        longitude: -116.9989,
      );
      Future<LocationSetupController> onPin(WidgetTester tester) async {
        final c = await tester.runAsync(make);
        c!.selectSuggestion(house);
        c.goToStep(1);
        await tester.runAsync(settle);
        await pump(tester, c);
        return c;
      }

      Future<void> tapYes(WidgetTester tester, LocationSetupController c) async {
        await tester.tap(find.byKey(const ValueKey('confirm-pin')));
        await tester.runAsync(settle);
        await frames(tester);
      }

      testWidgets('neighbors found -> next step; the check is not repeated', (
        tester,
      ) async {
        final c = await onPin(tester);
        spotAnswers.add({'status': 'homes', 'homes': 7, 'nearestHomeMeters': 90});
        await tapYes(tester, c);
        expect(c.spotStatus.value, SpotStatus.ok);
        expect(c.spotHomes.value, 7);
        expect(c.step.value, 2);
        expect(spotCalls.single.latitude, house.latitude);
        // Back and "Yes" again: already verified, no second call.
        c.goToStep(1);
        await frames(tester);
        await tapYes(tester, c);
        expect(spotCalls, hasLength(1));
        expect(c.step.value, 2);
      });

      testWidgets('no neighbors -> snackbar, stays on the pin step, nothing saved', (
        tester,
      ) async {
        final c = await onPin(tester);
        SnackbarService.lastMessage = null;
        spotAnswers.add({'status': 'no_homes', 'homes': 0});
        await tapYes(tester, c);
        expect(c.spotStatus.value, SpotStatus.noHomes);
        expect(
          SnackbarService.lastMessage,
          'No nearby neighbors found within 150 meters. Please select another '
          'home address or adjust your pin.',
        );
        expect(find.text('Is this the right spot?'), findsOneWidget);
        expect(c.step.value, 1);
        await tester.runAsync(c.confirmLocation);
        expect(service.saved, isNull);
      });

      testWidgets('a moved pin must be on a home (nearest house > 60 m -> refused)', (
        tester,
      ) async {
        final c = await onPin(tester);
        c.adjustPin(32.7460, -116.9989);
        spotAnswers.add({'status': 'homes', 'homes': 4, 'nearestHomeMeters': 140});
        await tapYes(tester, c);
        expect(c.spotStatus.value, SpotStatus.notOnHome);
        expect(c.step.value, 1);
        expect(SnackbarService.lastMessage, contains('not on a home'));
        // Moved onto a house (35 m: inside the GPS/geocoding margin).
        c.adjustPin(32.7449, -116.9989);
        spotAnswers.add({'status': 'homes', 'homes': 9, 'nearestHomeMeters': 35});
        await tapYes(tester, c);
        expect(c.spotStatus.value, SpotStatus.ok);
        expect(c.step.value, 2);
      });

      testWidgets('a house address that was not moved needs homes, not the 60 m rule', (
        tester,
      ) async {
        final c = await onPin(tester);
        spotAnswers.add({'status': 'homes', 'homes': 3, 'nearestHomeMeters': 120});
        await tapYes(tester, c);
        expect(c.spotStatus.value, SpotStatus.ok);
      });

      testWidgets('server or network error -> Retry, never "no homes", not saved', (
        tester,
      ) async {
        final c = await onPin(tester);
        spotAnswers.add(Exception('offline'));
        await tapYes(tester, c);
        expect(c.spotStatus.value, SpotStatus.retry);
        expect(find.byKey(const ValueKey('spot-retry-note')), findsOneWidget);
        expect(c.step.value, 1);
        await tester.runAsync(c.confirmLocation);
        expect(service.saved, isNull);
        // An incomplete lookup is a retry too.
        spotAnswers.add({'status': 'incomplete', 'homes': 0});
        await tester.tap(find.byKey(const ValueKey('spot-retry')));
        await tester.runAsync(settle);
        await frames(tester);
        expect(c.spotStatus.value, SpotStatus.retry);
        // Retry works once the server answers.
        spotAnswers.add({'status': 'homes', 'homes': 10, 'nearestHomeMeters': 10});
        await tester.tap(find.byKey(const ValueKey('spot-retry')));
        await tester.runAsync(settle);
        await frames(tester);
        expect(c.spotStatus.value, SpotStatus.ok);
        expect(c.step.value, 2);
      });

      testWidgets('another request is looking it up -> waits and reads its answer', (
        tester,
      ) async {
        final c = await onPin(tester);
        spotAnswers
          ..add({'status': 'pending'})
          ..add({'status': 'homes', 'homes': 10, 'nearestHomeMeters': 10});
        await tapYes(tester, c);
        expect(spotCalls, hasLength(2));
        expect(c.spotStatus.value, SpotStatus.ok);
      });

      testWidgets('5 new places today -> daily limit dialog, stays', (
        tester,
      ) async {
        final c = await onPin(tester);
        spotAnswers.add({'status': 'limited', 'homes': 0, 'reason': 'user_daily_limit'});
        await tapYes(tester, c);
        expect(c.spotStatus.value, SpotStatus.limit);
        expect(find.byKey(const ValueKey('spot-limit-dialog')), findsOneWidget);
        expect(find.text('Daily limit reached'), findsOneWidget);
        expect(c.step.value, 1);
        await tester.tap(find.text('OK'));
        await frames(tester);
      });

      test('moving the pin after a check requires a new check before saving', () async {
        final c = await make();
        c.selectSuggestion(house);
        c.goToStep(1);
        spotAnswers.add({'status': 'homes', 'homes': 10, 'nearestHomeMeters': 10});
        await c.confirmPin();
        expect(c.spotVerified, isTrue);
        expect(c.step.value, 2);
        c.adjustPin(32.7600, -116.9989);
        expect(c.spotVerified, isFalse);
        await c.confirmLocation();
        expect(service.saved, isNull);
        expect(c.step.value, 1);
      });
    });

    testWidgets('Change address goes back to step 1', (tester) async {
      final c = await tester.runAsync(make);
      c!.selectSuggestion(demra);
      c.goToStep(1);
      await pump(tester, c);
      await tester.tap(find.byKey(const ValueKey('change-address')));
      await frames(tester);
      expect(find.text('Where do you want to pray?'), findsOneWidget);
    });

    group('nearest-N neighborhood (the default)', () {
      setUp(() => FeatureFlags.useCellHouseholds = true);

      const springValley = AddressSuggestion(
        title: '3510 Helix St',
        subtitle: 'Spring Valley, CA',
        latitude: 32.7448,
        longitude: -116.9989,
      );

      testWidgets('no km anywhere; the preview lists the nearest homes', (
        tester,
      ) async {
        final c = await tester.runAsync(make);
        // 12 homes ~33 m apart: only the 4 within 150 m are neighbors.
        households.cells.seed([
          for (var i = 0; i < 12; i++)
            (
              id: 'h$i',
              lat: springValley.latitude + 0.0003 * (i + 1),
              lng: springValley.longitude,
            ),
        ]);
        c!.selectSuggestion(springValley);
        await tester.runAsync(settle);
        c.goToStep(2);
        await pump(tester, c);
        expect(find.byKey(const ValueKey('range-5.0')), findsNothing);
        expect(find.text('Neighborhood range'), findsNothing);
        expect(
          find.text(
            'You can change the number of homes and your goal later in '
            'Profile.',
          ),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('setup-continue')));
        await frames(tester);
        expect(find.textContaining(' km'), findsNothing);
        expect(find.text('Meet your 4 neighbors'), findsOneWidget);
        expect(
          find.text('Only 4 homes · 2 a day, full round in about 2 days'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('preview-home-h0')), findsOneWidget);
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('preview-home-h3')),
          200,
        );
        expect(find.byKey(const ValueKey('preview-home-h3')), findsOneWidget);
        // Beyond 150 m: never shown, never padded.
        expect(find.byKey(const ValueKey('preview-home-h4')), findsNothing);
        expect(find.textContaining('more'), findsNothing);
        expect(households.calls, isEmpty, reason: 'no `households` reads');
      });

      test('US addresses outside the loaded states: looked up after setup', () {
        expect(LocationSetupController.inUs(33.03, -96.70), isTrue); // Plano
        expect(LocationSetupController.inUs(40.92, -74.17), isTrue); // NJ
        expect(LocationSetupController.inUs(23.71, 90.45), isFalse); // Demra
      });

      testWidgets('outside the loaded area: "not available yet", and setup '
          'can still be finished', (tester) async {
        final c = await tester.runAsync(make);
        await tester.runAsync(() async {
          c!.selectSuggestion(demra);
          await settle(); // the preview starts after the change event
          for (var i = 0; i < 100 && c.isLoadingPreview.value; i++) {
            await settle();
          }
        });
        c!.goToStep(3);
        await pump(tester, c);
        await frames(tester);
        expect(c.previewUnavailable.value, isTrue);
        expect(find.text("This area isn't available yet"), findsOneWidget);
        expect(
          find.byKey(const ValueKey('preview-unavailable')),
          findsOneWidget,
        );
        expect(
          find.text('Available now: New Jersey, California'),
          findsOneWidget,
        );
        expect(find.text('Finish setup'), findsOneWidget);
        expect(find.byKey(const ValueKey('change-address')), findsOneWidget);
        expect(households.calls, isEmpty, reason: 'no Bangladesh demo data');

        await tester.runAsync(c.confirmLocation);
        expect(service.saved, isNotNull, reason: 'setup saved the home');
      });
    });
  });
}
