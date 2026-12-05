import 'package:cloud_firestore/cloud_firestore.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:gps_cielo/core/config/feature_flags.dart';
import 'package:gps_cielo/core/models/household_model.dart';
import 'package:gps_cielo/core/models/user_model.dart';
import 'package:gps_cielo/core/data/user_repository.dart';
import 'package:gps_cielo/core/services/household_store.dart';
import 'package:gps_cielo/features/neighborhood/domain/services/neighborhood_service.dart';
import 'package:gps_cielo/features/neighborhood/presentation/controllers/neighborhood_controller.dart';
import 'package:gps_cielo/core/services/location_service.dart';
import 'package:gps_cielo/features/prayer_list/domain/services/prayer_list_service.dart';

import 'support/fake_household_repository.dart';

class FakeUserRepository implements UserRepository {
  final locations =
      <({String uid, String address, double latitude, double longitude})>[];

  @override
  Future<void> updateLocation({
    required String uid,
    required String address,
    required double latitude,
    required double longitude,
    int? radiusHomes,
  }) async {
    locations.add((
      uid: uid,
      address: address,
      latitude: latitude,
      longitude: longitude,
    ));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

UserModel user({
  String id = 'alice',
  double? latitude = 23.7465,
  double? longitude = 90.376,
  String address = 'Dhanmondi, Dhaka',
  int radiusHomes = 10,
  double rangeKm = 5,
}) => UserModel(
  id: id,
  fullName: 'Test',
  email: '$id@example.com',
  address: address,
  latitude: latitude,
  longitude: longitude,
  radiusHomes: radiusHomes,
  searchRadiusKm: rangeKm,
);

const uttara = ResolvedLocation(
  address: 'Uttara, Dhaka',
  latitude: 23.8759,
  longitude: 90.3795,
  source: LocationSource.search,
);

void main() {
  // These tests cover the old `households` path (km range) unless a test
  // turns cell households on; the app default is on.
  setUp(() => FeatureFlags.useCellHouseholds = false);
  tearDown(
    () => FeatureFlags.useCellHouseholds = FeatureFlags.cellHouseholdsDefault,
  );

  late FakeHouseholdRepository repository;
  late HouseholdStore store;

  setUp(() {
    Get.testMode = true;
    repository = FakeHouseholdRepository();
    store = HouseholdStore(repository, FakeNotificationRepository());
  });

  test('loads households around the saved home location', () async {
    await store.bindUser(user());
    expect(repository.fetches.single.latitude, 23.7465);
    expect(repository.fetches.single.radiusKm, 5);
    expect(store.center.value?.label, 'Dhanmondi, Dhaka');
  });

  test('owner names from address checks become the household titles', () async {
    repository.available = 3;
    await store.bindUser(user());
    final first = store.households.first;
    expect(first.displayName, 'Unknown Resident');

    store.setOwnerName(first.id, 'MARIA LOPEZ');
    expect(store.households.first.displayName, 'MARIA LOPEZ');
    expect(store.households.first.showsOwnerName, isTrue);

    // Cached checks are loaded when the account is bound.
    final other = HouseholdStore(repository, FakeNotificationRepository());
    repository.ownerNames['bob'] = {first.id: 'JOHN SMITH'};
    await other.bindUser(user(id: 'bob'));
    await Future<void>.delayed(Duration.zero);
    expect(other.households.first.displayName, 'JOHN SMITH');
  });

  test('no location means no query', () async {
    await store.bindUser(user(latitude: null, longitude: null));
    expect(repository.fetches, isEmpty);
    expect(store.center.value, isNull);
  });

  test('status writes go to the signed-in user only', () async {
    await store.bindUser(user());
    store.households.add(
      HouseholdModel(
        id: 'demo_bd_001',
        number: 1,
        residentName: 'Demo Household 001',
        address: 'Demo',
      ),
    );
    await store.togglePray('demo_bd_001');
    expect(repository.savedStatuses.single.uid, 'alice');
  });

  group('search range (km) and number of households', () {
    test(
      'searches within the Settings range and shows the default count',
      () async {
        repository.available = 40;
        await store.bindUser(user(radiusHomes: 5, rangeKm: 5));
        expect(repository.fetches.last.radiusKm, 5);
        expect(store.rangeMeters.value, 5000);
        // The nearest are read first (up to 10 = the largest Home count);
        // the rest of the range only when asked for.
        expect(store.foundInRange.value, greaterThanOrEqualTo(10));
        expect(store.foundInRange.value, lessThan(40));
        expect(store.areaComplete.value, isFalse);
        expect(store.households.length, 5);
        expect(store.households.first.id, 'demo_0');
        await store.loadMoreArea(1000);
        expect(store.areaComplete.value, isTrue);
        expect(store.areaHouseholds.length, 40);
        expect(store.foundInRange.value, 40);
        expect(repository.lastIndex!.documentsRead, 40);
        expect(store.activeRadius.value, 5);
        expect(store.defaultHomes.value, 5);
        expect(store.isRadiusFiltered.value, isFalse);
      },
    );

    test('a small range shows only what is inside it', () async {
      repository.available = 40;
      await store.bindUser(user(radiusHomes: 10, rangeKm: 0.5));
      // Homes are 100 m apart: only 5 are within 500 m.
      expect(store.foundInRange.value, 5);
      expect(store.households.length, 5);
    });

    test(
      'the Home count changes the list, never the range or the query',
      () async {
        repository.available = 40;
        await store.bindUser(user(radiusHomes: 10, rangeKm: 5));
        final fetches = repository.fetches.length;

        await store.filterRadius(5);
        expect(store.households.length, 5);
        expect(store.households.first.id, 'demo_0');
        expect(store.households.last.id, 'demo_4');
        expect(store.isRadiusFiltered.value, isTrue);

        await store.filterRadius(10);
        expect(store.households.length, 10);
        expect(store.households.last.id, 'demo_9');

        expect(store.rangeMeters.value, 5000);
        expect(repository.fetches.length, fetches);
      },
    );

    test('Default (or picking the default) clears the filter', () async {
      repository.available = 40;
      await store.bindUser(user(radiusHomes: 10));
      await store.filterRadius(5);
      await store.filterRadius(null);
      expect(store.households.length, 10);
      expect(store.isRadiusFiltered.value, isFalse);

      await store.filterRadius(5);
      await store.filterRadius(10);
      expect(store.isRadiusFiltered.value, isFalse);
    });

    test(
      'a new range from Settings reloads and keeps the Home count',
      () async {
        repository.available = 40;
        await store.bindUser(user(radiusHomes: 5, rangeKm: 5));
        await store.filterRadius(10);

        await store.bindUser(user(radiusHomes: 5, rangeKm: 0.5));

        expect(repository.fetches.last.radiusKm, 0.5);
        expect(store.rangeMeters.value, 500);
        expect(store.households.length, 5); // only 5 within 500 m
        expect(store.activeRadius.value, 10);
      },
    );

    test(
      'a new default count from Settings replaces the Home filter',
      () async {
        repository.available = 40;
        await store.bindUser(user(radiusHomes: 5));
        await store.filterRadius(10);
        final fetches = repository.fetches.length;

        await store.bindUser(user(radiusHomes: 10));

        expect(store.households.length, 10);
        expect(store.activeRadius.value, 10);
        expect(store.defaultHomes.value, 10);
        expect(store.isRadiusFiltered.value, isFalse);
        expect(repository.fetches.length, fetches); // no new query needed
      },
    );

    test('signing in as someone else clears the filter', () async {
      repository.available = 40;
      await store.bindUser(user(radiusHomes: 10));
      await store.filterRadius(5);
      await store.bindUser(user(id: 'bob', radiusHomes: 10));
      expect(store.households.length, 10);
      expect(store.isRadiusFiltered.value, isFalse);
    });
  });

  group('prayer list neighborhood and status changes', () {
    Future<void> flush() => Future<void>.delayed(Duration.zero);

    test('my neighborhood stays at home during a Home filter', () async {
      repository.available = 40;
      await store.bindUser(user(radiusHomes: 10));
      final home = store.homeHouseholds.map((h) => h.id).toList();
      expect(home.length, 10);

      await store.filterRadius(5);
      expect(store.households.length, 5);
      expect(store.homeHouseholds.map((h) => h.id), home);
      expect(store.homeHouseholds.first.latitude, closeTo(23.7474, 0.0001));
    });

    test('the Settings count sets the size of my neighborhood', () async {
      repository.available = 40;
      await store.bindUser(user(radiusHomes: 5));
      expect(store.homeHouseholds.length, 5);
      await store.bindUser(user(radiusHomes: 10));
      expect(store.homeHouseholds.length, 10);
    });

    test('praying updates every list at once', () async {
      repository.available = 5;
      await store.bindUser(user());
      await store.togglePray('demo_0');
      expect(store.homeHouseholds.first.isPrayed, isTrue);
      expect(store.households.first.isPrayed, isTrue);
      expect(store.trackedHouseholds.single.id, 'demo_0');
      expect(store.prayedCount.value, 1);

      await store.togglePray('demo_0');
      expect(store.homeHouseholds.first.isPrayed, isFalse);
      expect(store.trackedHouseholds, isEmpty);
      expect(store.prayedCount.value, 0);
    });

    test(
      'a household outside the search area is still tracked and editable',
      () async {
        repository.available = 3;
        await store.bindUser(user());
        repository.emitStatuses('alice', {
          'far_away': {
            'isPrayed': false,
            'hasFollowUp': true,
            'followUpDate': '10/01/2026',
            'residentName': 'Far Away',
            'address': 'Sylhet',
            'updatedAt': Timestamp.now(),
          },
        });
        await flush();
        expect(store.trackedHouseholds.single.residentName, 'Far Away');

        await store.toggleVisited('far_away');
        expect(repository.savedStatuses.last.householdId, 'far_away');
        expect(store.findById('far_away')?.isVisited, isTrue);
      },
    );

    test(
      'a new cycle makes everyone pray-able again; lifetime counts stay',
      () async {
        repository.available = 2;
        await store.bindUser(user());
        final lastWeek = Timestamp.fromDate(
          DateTime.now().subtract(const Duration(days: 7)),
        );
        repository.emitStatuses('alice', {
          'demo_0': {'isPrayed': true, 'prayedAt': lastWeek},
          'demo_1': {'isPrayed': true, 'prayedAt': lastWeek},
        });
        await flush();
        expect(store.homeHouseholds.every((h) => h.isPrayed), isTrue);

        await store.bindUser(
          user().copyWith(prayerCycleStartedAt: DateTime.now()),
        );
        expect(store.homeHouseholds.any((h) => h.isPrayed), isFalse);
        expect(store.prayedCount.value, 2);

        // Praying again in the new cycle counts.
        await store.togglePray('demo_0');
        expect(store.homeHouseholds.first.isPrayed, isTrue);
      },
    );

    test('a failed save restores the previous status', () async {
      repository.available = 2;
      await store.bindUser(user());
      repository.failWith = Exception('offline');
      try {
        await store.togglePray('demo_0');
      } catch (_) {
        // The error snackbar needs an app; the status must still be restored.
      }
      expect(store.homeHouseholds.first.isPrayed, isFalse);
      expect(store.trackedHouseholds, isEmpty);
    });
  });

  group('near home', () {
    test('a household found elsewhere is not near home', () async {
      repository.available = 3;
      await store.bindUser(user());
      expect(store.isNearHome('demo_0'), isTrue);
      expect(store.isNearHome('far_away'), isFalse);
    });
  });

  group('Neighborhood tab', () {
    tearDown(Get.reset);

    test('shows the same homes as Home, with prayed counts', () async {
      repository.available = 40;
      await store.bindUser(user(radiusHomes: 10, rangeKm: 5));
      final controller = Get.put(
        NeighborhoodController(NeighborhoodService(store)),
      );
      expect(
        controller.households.map((h) => h.id),
        store.households.map((h) => h.id),
      );
      expect(controller.households.length, 10);
      expect(controller.prayedCount, 0);
      expect(controller.toPrayCount, 10);
    });

    test(
      'the neighborhood is always the saved home (no searching elsewhere)',
      () async {
        repository.available = 40;
        await store.bindUser(user());
        final controller = Get.put(
          NeighborhoodController(NeighborhoodService(store)),
        );
        expect(controller.centerLabel.value, 'Dhanmondi, Dhaka');
        expect(controller.centerLatitude.value, 23.7465);
        expect(controller.households.length, 10);
      },
    );
  });

  group('bounded status reads', () {
    test(
      'reads statuses only for loaded households; totals from counts',
      () async {
        repository.available = 40;
        // 500 statuses on the server, most for households far away.
        repository.serverStatuses['alice'] = {
          for (var i = 0; i < 500; i++)
            'h_$i': {'isPrayed': i.isEven, 'isVisited': i % 5 == 0},
          'demo_0': {'isPrayed': true},
        };
        await store.bindUser(user(radiusHomes: 10, rangeKm: 5));
        await pumpEventQueue();

        final loaded = store.areaHouseholds.map((h) => h.id).toSet();
        expect(repository.statusReads.toSet(), loaded);
        expect(repository.statusReads.length, loaded.length); // once each
        expect(
          repository.statusReads.any((id) => id.startsWith('h_')),
          isFalse,
        );
        expect(store.households.first.isPrayed, isTrue);

        // Lifetime totals cover all 501 without downloading them.
        expect(store.statusCounts['all'], 501);
        expect(store.prayedCount.value, 251);
        expect(store.visitedCount.value, 100);
      },
    );
  });

  // The day-by-day story of how new neighbors arrive, through the real store
  // (distance order, saving prayers, rounds). Prayers are saved "today";
  // later days are looked at by passing a later `now` to the plan.
  group('new neighbors, day by day', () {
    final today = DateTime.now();
    DateTime day(int n) => today.add(Duration(days: n - 1));

    PrayerPlan planOn(int dayNumber, {int goal = 2}) =>
        PrayerListService.buildPlan(
          store.homeHouseholds,
          goal,
          now: day(dayNumber),
        );

    List<String> ids(PrayerPlan plan) => [for (final h in plan.today) h.id];

    Future<void> prayFor(Iterable<String> householdIds) async {
      for (final id in householdIds) {
        await store.togglePray(id);
      }
    }

    // Prayers are saved "today" (real time); a later day in the story
    // starts a new prayer day on the server: nothing counted yet.
    void newPrayerDay() => store.prayersToday.value = 0;

    test('nearest first, the next ones each day, then a new round', () async {
      repository.available = 40;
      await store.bindUser(user(radiusHomes: 10));
      // My neighborhood: the 10 nearest homes, nearest first.
      expect(store.homeHouseholds.map((h) => h.id), [
        for (var i = 0; i < 10; i++) 'demo_$i',
      ]);

      // Day 1: the 2 nearest (the default goal, the daily limit).
      final day1 = planOn(1);
      expect(ids(day1), ['demo_0', 'demo_1']);
      expect('${day1.countedToday}/${day1.todayGoal}', '0/2');
      await prayFor(ids(day1));
      expect('${planOn(1).countedToday}/${planOn(1).todayGoal}', '2/2');
      expect(planOn(1).isTodayDone, isTrue);
      // Done for today: no new neighbors appear until midnight.
      expect(ids(planOn(1)), ['demo_0', 'demo_1']);
      // At goal 1, the second prayer is an extra, counted apart.
      final goalOne = planOn(1, goal: 1);
      expect(
        (goalOne.countedToday, goalOne.todayGoal, goalOne.extraToday),
        (1, 1, 1),
      );

      // A third prayer the same day is refused (daily prayer limit).
      await prayFor(['demo_2']);
      expect(store.findById('demo_2')?.isPrayed, isFalse);
      expect(repository.savedStatuses, hasLength(2));
      expect(planOn(1).extraToday, 0);

      // Days 2–4: the next 2 each day; earlier ones do not come back.
      for (var d = 2; d <= 4; d++) {
        newPrayerDay();
        final plan = planOn(d);
        expect(ids(plan), ['demo_${2 * d - 2}', 'demo_${2 * d - 1}']);
        expect('${plan.countedToday}/${plan.todayGoal}', '0/2');
        await prayFor(ids(plan));
      }

      // Day 5 (or any later day, if days were skipped): the last 2.
      newPrayerDay();
      final day5 = planOn(5);
      expect(ids(day5), ['demo_8', 'demo_9']);
      expect(ids(planOn(9)), ['demo_8', 'demo_9']);
      await prayFor(ids(day5));

      // The round is complete. On the day it was finished nothing restarts
      // (prayers were saved "today" in this test, so that is day 1).
      expect(planOn(1).isCycleComplete, isTrue);
      expect(planOn(1).needsNewRound, isFalse);
      // From the next day on, a new round is due.
      expect(planOn(6).needsNewRound, isTrue);
      // The new round starts (what the Prayer List does on its own).
      await store.bindUser(
        user(radiusHomes: 10).copyWith(prayerCycleStartedAt: DateTime.now()),
      );
      final round2 = planOn(6);
      expect(round2.cyclePrayed, 0);
      expect(ids(round2), ['demo_0', 'demo_1']);
      // Lifetime totals keep the first round.
      expect(store.prayedCount.value, 10);
    });

    test('a bigger neighborhood adds the next homes to the round', () async {
      repository.available = 40;
      await store.bindUser(user(radiusHomes: 5));
      for (var i = 0; i < 5; i++) {
        newPrayerDay();
        await prayFor(['demo_$i']);
      }
      expect(planOn(2).isCycleComplete, isTrue);

      await store.bindUser(user(radiusHomes: 10));
      final plan = planOn(2);
      expect(plan.isCycleComplete, isFalse);
      expect((plan.cyclePrayed, plan.cycleTotal), (5, 10));
      expect(ids(plan), ['demo_5', 'demo_6']);
    });

    test('a smaller neighborhood drops the farthest homes', () async {
      repository.available = 40;
      await store.bindUser(user(radiusHomes: 10));
      await store.bindUser(user(radiusHomes: 5));
      expect(store.homeHouseholds.map((h) => h.id), [
        for (var i = 0; i < 5; i++) 'demo_$i',
      ]);
    });
  });

  test('a failing notification never undoes a saved prayer', () async {
    // The fake notification repository throws on every call; the 10th
    // prayer reaches a milestone and tries to notify.
    repository.available = 20;
    await store.bindUser(user(radiusHomes: 10));
    for (var i = 0; i < 10; i++) {
      // One prayer per prayer day (the daily limit is tested elsewhere).
      store.prayersToday.value = 0;
      await store.togglePray('demo_$i');
    }
    expect(store.homeHouseholds.every((h) => h.isPrayed), isTrue);
    expect(store.prayedCount.value, 10);
    expect(repository.savedStatuses.length, 10);
  });
}
