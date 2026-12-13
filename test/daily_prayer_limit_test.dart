import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:gps_cielo/core/config/feature_flags.dart';
import 'package:gps_cielo/core/constants/firestore_paths.dart';
import 'package:gps_cielo/core/data/household_repository.dart';
import 'package:gps_cielo/core/models/household_model.dart';
import 'package:gps_cielo/core/models/user_model.dart';
import 'package:gps_cielo/core/services/household_store.dart';
import 'package:gps_cielo/core/utils/prayer_day.dart';

import 'support/fake_household_repository.dart';

void main() {
  group('PrayerDay', () {
    test('the prayer day is the calendar day in UTC-6', () {
      expect(PrayerDay.dailyLimit, 2);
      expect(PrayerDay.key(DateTime.utc(2026, 11, 28, 5, 59)), '2026-11-27');
      expect(PrayerDay.key(DateTime.utc(2026, 11, 28, 6)), '2026-11-28');
      expect(PrayerDay.key(DateTime.utc(2026, 1, 1, 3)), '2025-12-31');
      // The phone's time zone never matters: the same instant, same day.
      final instant = DateTime.utc(2026, 11, 28, 5, 59);
      expect(PrayerDay.key(instant.toLocal()), '2026-11-27');
    });

    test('prayed "today" compares prayer days, not phone dates', () {
      final home = HouseholdModel(
        id: 'h1',
        number: 1,
        address: '1 TEST ST',
        isPrayed: true,
        prayedAt: DateTime.utc(2026, 11, 28, 5), // 23:00 on the 27th, UTC-6
      );
      expect(home.prayedOn(DateTime.utc(2026, 11, 28, 5, 59)), isTrue);
      expect(home.prayedOn(DateTime.utc(2026, 11, 28, 6)), isFalse);
      expect(home.prayedOn(DateTime.utc(2026, 11, 27, 6)), isTrue);
    });
  });

  group('HouseholdRepository.saveStatus (daily prayer limit)', () {
    const uid = 'alice';
    // 12:00 on 2026-11-28 in the prayer day's time zone.
    final now = DateTime.utc(2026, 11, 28, 18);
    final day = PrayerDay.key(now);
    late FakeFirebaseFirestore db;
    late HouseholdRepository repo;

    HouseholdModel home(String id, {bool prayed = false, String? notes}) =>
        HouseholdModel(
          id: id,
          number: 1,
          address: '1 TEST ST',
          isPrayed: prayed,
          notes: notes ?? '',
        );

    Future<void> pray(String id) => repo.saveStatus(
      uid: uid,
      household: home(id, prayed: true),
      wasPrayed: false,
      roundId: 'r0',
      now: now,
    );

    Future<void> unpray(String id) => repo.saveStatus(
      uid: uid,
      household: home(id),
      wasPrayed: true,
      roundId: 'r0',
      now: now,
    );

    Future<List<String>> countedIds() async {
      final snap = await db.doc(FirestorePaths.userPrayerDay(uid, day)).get();
      return [for (final id in (snap.data()?['ids'] as List?) ?? []) '$id'];
    }

    Future<int> logged() async =>
        (await db.collection(FirestorePaths.userPrayerLog(uid)).get()).size;

    setUp(() {
      db = FakeFirebaseFirestore();
      repo = HouseholdRepository(firestore: db);
    });

    test('two prayers are saved and counted in prayer_days/{day}', () async {
      expect(day, '2026-11-28');
      await pray('h1');
      await pray('h2');
      expect(await countedIds(), ['r0_h1', 'r0_h2']);
      expect(await repo.countPrayersToday(uid, now: now), 2);
      expect(await logged(), 2);
      final status = await db
          .doc('${FirestorePaths.userHouseholdStatus(uid)}/h2')
          .get();
      expect(status.get('isPrayed'), isTrue);
      expect(status.get('prayerDay'), day);
      expect(status.get('prayerRoundId'), 'r0');
    });

    test('a third prayer throws and writes nothing', () async {
      await pray('h1');
      await pray('h2');
      await expectLater(pray('h3'), throwsA(isA<DailyPrayerLimitException>()));
      final status = await db
          .doc('${FirestorePaths.userHouseholdStatus(uid)}/h3')
          .get();
      expect(status.exists, isFalse);
      expect(await countedIds(), ['r0_h1', 'r0_h2']);
      expect(await logged(), 2);
    });

    test('a new prayer day allows new prayers again', () async {
      await pray('h1');
      await pray('h2');
      await repo.saveStatus(
        uid: uid,
        household: home('h3', prayed: true),
        wasPrayed: false,
        roundId: 'r0',
        now: now.add(const Duration(days: 1)),
      );
      expect(await repo.countPrayersToday(uid, now: now), 2);
      expect(
        await repo.countPrayersToday(
          uid,
          now: now.add(const Duration(days: 1)),
        ),
        1,
      );
    });

    test('un-praying a prayer made today frees its place', () async {
      await pray('h1');
      await pray('h2');
      await unpray('h1');
      expect(await countedIds(), ['r0_h2']);
      expect(await logged(), 1);
      await pray('h3');
      expect(await countedIds(), ['r0_h2', 'r0_h3']);
      expect(await repo.countPrayersToday(uid, now: now), 2);
    });

    test('a non-prayer edit (notes) never touches prayer_days', () async {
      await repo.saveStatus(
        uid: uid,
        household: home('h1', notes: 'Met on Sunday'),
        wasPrayed: false,
        now: now,
      );
      expect(
        (await db.collection('users/$uid/${FirestorePaths.prayerDays}').get())
            .size,
        0,
      );

      await pray('h2');
      // Notes on a home already prayed for: still one counted prayer.
      await repo.saveStatus(
        uid: uid,
        household: home('h2', prayed: true, notes: 'Pray for health'),
        wasPrayed: true,
        roundId: 'r0',
        now: now,
      );
      expect(await countedIds(), ['r0_h2']);
      expect(await logged(), 1);
      final status = await db
          .doc('${FirestorePaths.userHouseholdStatus(uid)}/h1')
          .get();
      expect(status.get('notes'), 'Met on Sunday');
    });
  });

  group('HouseholdStore (daily prayer limit)', () {
    late FakeHouseholdRepository repository;
    late HouseholdStore store;
    Future<void> settle() => Future<void>.delayed(Duration.zero);

    UserModel user() => UserModel(
      id: 'alice',
      fullName: 'Test',
      email: 'alice@example.com',
      address: 'Dhanmondi, Dhaka',
      latitude: 23.7465,
      longitude: 90.376,
      radiusHomes: 10,
      searchRadiusKm: 5,
    );

    setUp(() {
      Get.testMode = true;
      FeatureFlags.useCellHouseholds = false;
      repository = FakeHouseholdRepository()..available = 5;
      store = HouseholdStore(repository, FakeNotificationRepository());
    });
    tearDown(
      () => FeatureFlags.useCellHouseholds = FeatureFlags.cellHouseholdsDefault,
    );

    test('at the limit, praying for a new home saves nothing', () async {
      repository.prayersToday = 2; // counted on the server today
      await store.bindUser(user());
      await settle();
      expect(store.prayersToday.value, 2);
      expect(store.prayersLeftToday, 0);

      await store.togglePray('demo_0');
      expect(repository.savedStatuses, isEmpty);
      expect(store.findById('demo_0')?.isPrayed, isFalse);
      expect(store.prayedCount.value, 0);
    });

    test('two prayers count; a third is refused up front', () async {
      await store.bindUser(user());
      await settle();
      await store.togglePray('demo_0');
      await store.togglePray('demo_1');
      expect(store.prayersToday.value, 2);
      await store.togglePray('demo_2');
      expect(repository.savedStatuses, hasLength(2));
      expect(store.findById('demo_2')?.isPrayed, isFalse);

      // Un-praying today's prayer gives its place back.
      await store.togglePray('demo_0');
      expect(store.prayersToday.value, 1);
      await store.togglePray('demo_2');
      expect(store.findById('demo_2')?.isPrayed, isTrue);
    });

    test(
      'goal changed in Settings (2 -> 1 -> 2): the daily limit follows it',
      () async {
        await store.bindUser(user());
        await settle();
        expect(store.dailyGoal.value, 2);
        // Profile › Prayer preferences: 1 a day (the profile stream rebinds).
        await store.bindUser(user().copyWith(dailyPrayerTarget: 1));
        await settle();
        expect(store.dailyGoal.value, 1);
        expect(store.prayersLeftToday, 1);
        expect(await store.togglePray('demo_0'), isTrue);
        expect(store.prayersLeftToday, 0);
        // Refused: reported to the caller (the sheet's button goes back).
        expect(await store.togglePray('demo_1'), isFalse);
        expect(repository.savedStatuses, hasLength(1));
        expect(store.findById('demo_1')?.isPrayed, isFalse);
        expect(
          PrayerDay.goalReachedMessage(1),
          contains('Your daily goal is 1 prayer'),
        );
        // Back to 2 a day: the second prayer is allowed again today.
        await store.bindUser(user().copyWith(dailyPrayerTarget: 2));
        await settle();
        expect(store.prayersLeftToday, 1);
        await store.togglePray('demo_1');
        expect(store.findById('demo_1')?.isPrayed, isTrue);
        expect(store.prayersLeftToday, 0);
      },
    );

    test('the server refusing the prayer takes it back', () async {
      await store.bindUser(user());
      await settle();
      repository.limitReached = true; // another phone used today's prayers
      expect(await store.togglePray('demo_0'), isFalse);
      expect(store.findById('demo_0')?.isPrayed, isFalse);
      expect(store.prayedCount.value, 0);
      expect(store.prayersLeftToday, 0);
    });
  });
}
