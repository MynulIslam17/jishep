// Signup location setup (2 steps): a full US home address that has
// eligible neighbors (checked by `checkNeighborhood`), then the daily goal.
// Nothing is saved, and the app is never opened, without both.
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:gps_cielo/core/data/spot_check.dart';
import 'package:gps_cielo/core/models/user_model.dart';
import 'package:gps_cielo/core/services/address_suggestion_service.dart';
import 'package:gps_cielo/core/services/location_service.dart';
import 'package:gps_cielo/core/utils/show_snackbar.dart';
import 'package:gps_cielo/features/auth/domain/services/auth_service.dart';
import 'package:gps_cielo/features/auth/presentation/controllers/auth_controller.dart';
import 'package:gps_cielo/features/auth/presentation/controllers/location_setup_controller.dart';
import 'package:gps_cielo/features/auth/presentation/pages/location_setup_screen.dart';

class _Location implements LocationService {
  ResolvedLocation? gps;
  LocationException? gpsError;

  /// What a typed address (no suggestion picked) resolves to.
  ResolvedLocation Function(String text) resolve = (text) =>
      ResolvedLocation(address: text, latitude: 32.7448, longitude: -116.9989);

  @override
  Future<ResolvedLocation> currentLocation() async {
    if (gpsError != null) throw gpsError!;
    return gps!;
  }

  @override
  Future<ResolvedLocation> resolveAddress(String address) async =>
      resolve(address);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Service implements AuthService {
  Map<String, Object>? saved;
  int? savedRadiusHomes;

  @override
  Future<void> updateLocation({
    required String address,
    required double latitude,
    required double longitude,
    required double searchRadiusKm,
    required int dailyPrayerTarget,
    int radiusHomes = 10,
    String? prayerIntention,
  }) async {
    saved = {
      'address': address,
      'latitude': latitude,
      'longitude': longitude,
      'dailyPrayerTarget': dailyPrayerTarget,
    };
    savedRadiusHomes = radiusHomes;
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

const house = AddressSuggestion(
  title: '3510 Helix St',
  subtitle: 'Spring Valley, CA 91977',
  latitude: 32.7448,
  longitude: -116.9989,
);
const city = AddressSuggestion(
  title: 'San Francisco',
  subtitle: 'CA, United States',
  latitude: 37.7793,
  longitude: -122.4193,
  exact: false,
);
const dhaka = AddressSuggestion(
  title: 'House 12, Road 5',
  subtitle: 'Demra, Dhaka, Bangladesh',
  latitude: 23.721,
  longitude: 90.483,
);

Map<Object?, Object?> homes(int n) => {
  'status': 'homes',
  'homes': n,
  'nearestHomeMeters': 12,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => Get.testMode = true);
  tearDown(Get.reset);

  late _Location location;
  late _Service service;
  late List<Object> answers;
  late List<({double latitude, double longitude})> calls;
  late List<Object?> sentAddresses;

  LocationSetupController make() {
    location = _Location();
    service = _Service();
    answers = [];
    calls = [];
    sentAddresses = [];
    return LocationSetupController(
      service,
      _Auth(UserModel(id: 'u1', fullName: 'N', email: 'n@example.com')),
      location,
      spotCheck: SpotCheckService(
        call: (data) async {
          calls.add((
            latitude: data['latitude']! as double,
            longitude: data['longitude']! as double,
          ));
          sentAddresses.add(data['address']);
          final next = answers.isEmpty
              ? <Object?, Object?>{'status': 'incomplete'}
              : answers.removeAt(0);
          if (next is Exception) throw next;
          return next as Map<Object?, Object?>;
        },
      ),
      pendingRetryDelay: Duration.zero,
    )..onInit();
  }

  group('address validation (step 1)', () {
    test('a full US house address with neighbors -> step 2', () async {
      final c = make();
      c.selectSuggestion(house);
      answers.add(homes(7));
      await c.continueFromAddress();
      expect(c.spotStatus.value, SpotStatus.ok);
      expect(c.spotHomes.value, 7);
      expect(c.step.value, 1);
      expect(calls.single, (
        latitude: house.latitude,
        longitude: house.longitude,
      ));
      expect(service.saved, isNull, reason: 'nothing saved before the goal');
    });

    test(
      'a city, ZIP or street -> refused, never checked (no credits)',
      () async {
        final c = make();
        SnackbarService.lastMessage = null;
        c.selectSuggestion(city);
        await c.continueFromAddress();
        expect(c.spotStatus.value, SpotStatus.invalid);
        expect(c.step.value, 0);
        expect(calls, isEmpty);
        expect(
          SnackbarService.lastMessage,
          LocationSetupController.notDetailedMessage,
        );
      },
    );

    test('outside the US -> refused, never checked', () async {
      final c = make();
      c.selectSuggestion(dhaka);
      await c.continueFromAddress();
      expect(c.spotStatus.value, SpotStatus.invalid);
      expect(c.step.value, 0);
      expect(calls, isEmpty);
      expect(
        SnackbarService.lastMessage,
        LocationSetupController.outsideUsMessage,
      );
    });

    test('a typed address that resolves only to a city -> refused', () async {
      final c = make();
      location.resolve = (text) => ResolvedLocation(
        address: text,
        latitude: 40.9168,
        longitude: -74.1718,
        exact: false,
      );
      c.addressController.text = 'Paterson, NJ';
      await c.continueFromAddress();
      expect(c.spotStatus.value, SpotStatus.invalid);
      expect(calls, isEmpty);
    });

    test(
      'no neighbors -> snackbar, stays on step 1, nothing saved, app not opened',
      () async {
        final c = make();
        c.selectSuggestion(house);
        answers.add({'status': 'no_homes', 'homes': 0});
        await c.continueFromAddress();
        expect(c.spotStatus.value, SpotStatus.noHomes);
        expect(c.step.value, 0);
        expect(
          SnackbarService.lastMessage,
          'No nearby neighbors found within 150 meters. Please select another '
          'home address.',
        );
        await c.confirmLocation();
        expect(service.saved, isNull);
        expect(c.step.value, 0);
      },
    );

    test(
      'searched to its limits without a home -> blocked with "couldn\'t confirm", nothing saved',
      () async {
        final c = make();
        c.selectSuggestion(house);
        answers.add({'status': 'unconfirmed', 'homes': 0});
        await c.continueFromAddress();
        expect(c.spotStatus.value, SpotStatus.unconfirmed);
        expect(c.step.value, 0);
        expect(
          SnackbarService.lastMessage,
          "We couldn't confirm neighbors at this address. Please try another "
          'nearby home address.',
        );
        await c.confirmLocation();
        expect(service.saved, isNull);
      },
    );

    test('1-9 neighbors (search used its lookups) -> may continue', () async {
      final c = make();
      c.selectSuggestion(house);
      answers.add(homes(3));
      await c.continueFromAddress();
      expect(c.step.value, 1);
      await c.confirmLocation();
      expect(service.saved, isNotNull);
    });

    test(
      'server or network error -> Retry (never "no homes"), then works',
      () async {
        final c = make();
        c.selectSuggestion(house);
        answers.add(Exception('offline'));
        await c.continueFromAddress();
        expect(c.spotStatus.value, SpotStatus.retry);
        expect(c.step.value, 0);
        answers.add({'status': 'incomplete', 'homes': 0});
        await c.continueFromAddress();
        expect(c.spotStatus.value, SpotStatus.retry);
        answers.add(homes(10));
        await c.continueFromAddress();
        expect(c.spotStatus.value, SpotStatus.ok);
        expect(c.step.value, 1);
      },
    );

    test(
      'another request is looking it up -> waits and reads its answer',
      () async {
        final c = make();
        c.selectSuggestion(house);
        answers
          ..add({'status': 'pending'})
          ..add(homes(10));
        await c.continueFromAddress();
        expect(calls, hasLength(2));
        expect(c.spotStatus.value, SpotStatus.ok);
      },
    );

    test('a checked address is not checked again (back, Continue)', () async {
      final c = make();
      c.selectSuggestion(house);
      answers.add(homes(10));
      await c.continueFromAddress();
      c.back();
      await c.continueFromAddress();
      expect(calls, hasLength(1));
      expect(c.step.value, 1);
    });

    test('changing the address after a check requires a new check', () async {
      final c = make();
      c.selectSuggestion(house);
      answers.add(homes(10));
      await c.continueFromAddress();
      expect(c.spotVerified, isTrue);
      c.selectSuggestion(
        const AddressSuggestion(
          title: '12 Oak Ave',
          subtitle: 'Spring Valley, CA',
          latitude: 32.75,
          longitude: -116.99,
        ),
      );
      expect(c.spotVerified, isFalse);
      await c.confirmLocation();
      expect(service.saved, isNull);
    });

    test('GPS at home counts as a home address and is checked', () async {
      final c = make();
      location.gps = const ResolvedLocation(
        address: '3510 Helix St, Spring Valley, CA',
        latitude: 32.7448,
        longitude: -116.9989,
        source: LocationSource.gps,
      );
      await c.useCurrentLocation();
      answers.add(homes(4));
      await c.continueFromAddress();
      expect(c.spotStatus.value, SpotStatus.ok);
    });
  });

  group('step 2: goal, then save', () {
    test('"Start praying" saves the checked address with the goal', () async {
      final c = make();
      c.selectSuggestion(house);
      answers.add(homes(10));
      await c.continueFromAddress();
      c.setDailyGoal(2);
      await c.confirmLocation();
      expect(service.saved, {
        'address': '3510 Helix St, Spring Valley, CA 91977',
        'latitude': house.latitude,
        'longitude': house.longitude,
        'dailyPrayerTarget': 2,
      });
    });
  });

  group('same address checked before (address_points)', () {
    test('the full address is sent with the check', () async {
      final c = make();
      c.selectSuggestion(house);
      answers.add(homes(10));
      await c.continueFromAddress();
      expect(sentAddresses.single, '3510 Helix St, Spring Valley, CA 91977');
    });

    test(
      "the server's first point for this address is saved (no second search)",
      () async {
        final c = make();
        c.selectSuggestion(house);
        // The address was geocoded elsewhere the first time: the server
        // checked (and stored) the neighborhood at that earlier point.
        answers.add({
          ...homes(10),
          'latitude': 32.7451,
          'longitude': -116.9952,
          'addressReused': true,
        });
        await c.continueFromAddress();
        expect(c.spotStatus.value, SpotStatus.ok);
        expect(c.spotVerified, isTrue);
        expect(c.selectedLocation.value!.latitude, 32.7451);
        await c.confirmLocation();
        expect(service.saved, {
          'address': '3510 Helix St, Spring Valley, CA 91977',
          'latitude': 32.7451,
          'longitude': -116.9952,
          'dailyPrayerTarget': c.dailyGoal.value,
        });
        // Back and Continue: still verified, not checked again.
        c.back();
        await c.continueFromAddress();
        expect(calls, hasLength(1));
      },
    );

    test('no homes at the server point -> blocked as before', () async {
      final c = make();
      c.selectSuggestion(house);
      answers.add({
        'status': 'no_homes',
        'homes': 0,
        'latitude': 32.7451,
        'longitude': -116.9952,
      });
      await c.continueFromAddress();
      expect(c.spotStatus.value, SpotStatus.noHomes);
      await c.confirmLocation();
      expect(service.saved, isNull);
    });
  });

  group('signup follows the same neighborhood rules as Settings', () {
    test('1 neighbor: 1 a day, "2 a day" is off', () async {
      final c = make();
      c.selectSuggestion(house);
      answers.add(homes(1));
      await c.continueFromAddress();
      expect(c.dailyGoal.value, 1);
      expect(c.goalAvailable(2), isFalse);
      c.setDailyGoal(2);
      expect(c.dailyGoal.value, 1, reason: '2 a day with 1 neighbor is off');
      await c.confirmLocation();
      expect(service.saved!['dailyPrayerTarget'], 1);
    });

    test('3 neighbors: both goals; "all homes" (10) is saved', () async {
      final c = make();
      c.selectSuggestion(house);
      answers.add(homes(3));
      await c.continueFromAddress();
      expect(c.goalAvailable(2), isTrue);
      c.setDailyGoal(2);
      await c.confirmLocation();
      expect(service.saved!['dailyPrayerTarget'], 2);
      expect(service.savedRadiusHomes, 10);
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

    testWidgets('step 1: US home address hint, GPS and Continue; 2 steps', (
      tester,
    ) async {
      await pump(tester, make());
      expect(find.text('Step 1 of 2'), findsOneWidget);
      expect(find.text("What's your home address?"), findsOneWidget);
      expect(find.text('e.g. 123 Main St, Paterson, NJ 07505'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('use-current-location')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('setup-continue')), findsOneWidget);
      expect(find.byKey(const ValueKey('setup-back')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a city pick shows why it is not enough', (tester) async {
      final c = make();
      c.selectSuggestion(city);
      await pump(tester, c);
      expect(find.byKey(const ValueKey('exact-spot-note')), findsOneWidget);
    });

    testWidgets('no neighbors: the reason stays on screen, still step 1', (
      tester,
    ) async {
      final c = make();
      c.selectSuggestion(house);
      await pump(tester, c);
      answers.add({'status': 'no_homes', 'homes': 0});
      await tester.tap(find.byKey(const ValueKey('setup-continue')));
      await frames(tester);
      expect(find.byKey(const ValueKey('spot-no-homes-note')), findsOneWidget);
      expect(find.text('Step 1 of 2'), findsOneWidget);
    });

    testWidgets('error: Retry button on screen', (tester) async {
      final c = make();
      c.selectSuggestion(house);
      await pump(tester, c);
      answers.add(Exception('offline'));
      await tester.tap(find.byKey(const ValueKey('setup-continue')));
      await frames(tester);
      expect(find.byKey(const ValueKey('spot-retry')), findsOneWidget);
      answers.add(homes(8));
      await tester.tap(find.byKey(const ValueKey('spot-retry')));
      await frames(tester);
      expect(find.text('Step 2 of 2'), findsOneWidget);
    });

    testWidgets('daily limit: dialog, stays on step 1', (tester) async {
      final c = make();
      c.selectSuggestion(house);
      await pump(tester, c);
      answers.add({
        'status': 'limited',
        'homes': 0,
        'reason': 'user_daily_limit',
      });
      await tester.tap(find.byKey(const ValueKey('setup-continue')));
      await frames(tester);
      expect(find.byKey(const ValueKey('spot-limit-dialog')), findsOneWidget);
      await tester.tap(find.text('OK'));
      await frames(tester);
      expect(find.text('Step 1 of 2'), findsOneWidget);
    });

    testWidgets('neighbors found: step 2 only asks how many a day', (
      tester,
    ) async {
      final c = make();
      c.selectSuggestion(house);
      await pump(tester, c);
      answers.add(homes(10));
      await tester.tap(find.byKey(const ValueKey('setup-continue')));
      await frames(tester);
      expect(find.text('Step 2 of 2'), findsOneWidget);
      expect(find.text('How many neighbors a day?'), findsOneWidget);
      expect(find.byKey(const ValueKey('spot-found-note')), findsOneWidget);
      expect(find.text('Within 150 m of your home'), findsOneWidget);
      expect(find.text('Round in ~10 days'), findsOneWidget); // 1 a day
      expect(find.text('Round in ~5 days'), findsOneWidget); // 2 a day
      expect(find.byKey(const ValueKey('goal-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('goal-2')), findsOneWidget);
      expect(find.byKey(const ValueKey('goal-5')), findsNothing);
      expect(find.byKey(const ValueKey('confirm-home')), findsOneWidget);
      // No map, preview list or "area not available" screens any more.
      expect(find.byKey(const ValueKey('pin-map')), findsNothing);
      expect(find.byKey(const ValueKey('preview-unavailable')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('goal-1')));
      await tester.pump();
      expect(c.dailyGoal.value, 1);
      await tester.tap(find.byKey(const ValueKey('setup-back')));
      await frames(tester);
      expect(find.text('Step 1 of 2'), findsOneWidget);
    });
  });
}
