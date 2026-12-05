import 'package:flutter_test/flutter_test.dart';
import 'package:gps_cielo/core/config/feature_flags.dart';
import 'package:gps_cielo/core/models/user_model.dart';
import 'package:gps_cielo/core/utils/search_range.dart';

void main() {
  // These tests cover the old `households` path (km range) unless a test
  // turns cell households on; the app default is on.
  setUp(() => FeatureFlags.useCellHouseholds = false);
  tearDown(
    () => FeatureFlags.useCellHouseholds = FeatureFlags.cellHouseholdsDefault,
  );

  test('household counts: 5 or 10 (the neighborhood maximum)', () {
    expect(SearchRange.options, [5, 10]);
    expect(SearchRange.maxNeighbors, 10);
    expect(SearchRange.maxNeighborMeters, 150);
    expect(SearchRange.maxHomes, 10);
    expect(SearchRange.defaultHomes, 10);
  });

  test('normalize snaps stored values to a slider option', () {
    expect(SearchRange.normalize(null), 10);
    expect(SearchRange.normalize(0), 10);
    expect(SearchRange.normalize(-3), 10);
    expect(SearchRange.normalize(1), 5);
    expect(SearchRange.normalize(5), 5);
    expect(SearchRange.normalize(7), 5);
    expect(SearchRange.normalize(8), 10);
    expect(SearchRange.normalize(12), 10);
    // Older versions offered up to 50: snapped to the maximum.
    expect(SearchRange.normalize(25), 10);
    expect(SearchRange.normalize(50), 10);
    expect(SearchRange.normalize(200), 10);
  });

  test('profiles keep a saved count within the limit; new profiles get 10', () {
    UserModel read(Object? radius) =>
        UserModel.fromJson({'id': 'alice', 'radiusHomes': ?radius});
    expect(read(5).radiusHomes, 5); // existing users keep theirs
    expect(read(10).radiusHomes, 10);
    // Old saved preferences above the limit snap to it.
    expect(read(15).radiusHomes, 10);
    expect(read(25).radiusHomes, 10);
    expect(read(50).radiusHomes, 10);
    expect(read(100).radiusHomes, 10);
    expect(read(null).radiusHomes, 10);
    final created = UserModel(id: 'new', fullName: 'N', email: 'n@x.com');
    expect(created.toFirestore()['radiusHomes'], 10);
  });

  test('daily goals: 1 or 2 (the daily prayer limit)', () {
    expect(SearchRange.goalOptions, [1, 2]);
    expect(SearchRange.defaultGoal, 2);
    expect(SearchRange.normalizeGoal(null), 2);
    expect(SearchRange.normalizeGoal(0), 2);
    expect(SearchRange.normalizeGoal(1), 1);
    expect(SearchRange.normalizeGoal(2), 2);
    expect(SearchRange.normalizeGoal(15), 2);
  });

  test('old saved preferences: 50 homes → 10, daily goal 15 → 2', () {
    final user = UserModel.fromJson({
      'id': 'old',
      'radiusHomes': 50,
      'dailyPrayerTarget': 15,
    });
    expect(user.radiusHomes, 10);
    expect(user.dailyPrayerTarget, 2);
    expect(user.toFirestore()['radiusHomes'], 10);
    expect(user.toFirestore()['dailyPrayerTarget'], 2);
    final fresh = UserModel.fromJson({'id': 'new'});
    expect(fresh.radiusHomes, 10);
    expect(fresh.dailyPrayerTarget, 2);
    expect(
      UserModel(id: 'n', fullName: 'N', email: 'n@x.com').dailyPrayerTarget,
      2,
    );
  });

  test('distances are rounded up so every home is inside', () {
    expect(SearchRange.formatDistance(10), '50 m');
    expect(SearchRange.formatDistance(301), '350 m');
    expect(SearchRange.formatDistance(980), '1 km');
    expect(SearchRange.formatDistance(1000), '1 km');
    expect(SearchRange.formatDistance(1201), '1.3 km');
    expect(SearchRange.formatDistance(8400), '8.4 km');
    expect(SearchRange.formatDistance(14100), '15 km');
  });

  test('farthestMeters ignores homes without a location', () {
    expect(SearchRange.farthestMeters(23.7465, 90.376, const []), isNull);
    expect(
      SearchRange.farthestMeters(23.7465, 90.376, const [
        (latitude: 0.0, longitude: 0.0),
      ]),
      isNull,
    );
    final meters = SearchRange.farthestMeters(23.7465, 90.376, const [
      (latitude: 23.7469, longitude: 90.3768),
      (latitude: 23.7555, longitude: 90.376), // ~1 km north
    ])!;
    expect(meters, closeTo(997, 10));
  });

  test('normalizeKm snaps stored ranges to an offered distance', () {
    expect(SearchRange.normalizeKm(null), 5);
    expect(SearchRange.normalizeKm(0), 5);
    expect(SearchRange.normalizeKm(0.4), 0.5);
    expect(SearchRange.normalizeKm(3), 2);
    expect(SearchRange.normalizeKm(4), 5);
    expect(SearchRange.normalizeKm(100), 20);
  });

  test('profiles without a range use the default', () {
    expect(UserModel.fromJson({'id': 'a'}).searchRadiusKm, 5);
    expect(
      UserModel.fromJson({'id': 'a', 'searchRadiusKm': 10}).searchRadiusKm,
      10,
    );
    expect(
      UserModel(
        id: 'a',
        fullName: '',
        email: '',
        searchRadiusKm: 2,
      ).toFirestore()['searchRadiusKm'],
      2,
    );
  });

  test('labels', () {
    expect(
      SearchRange.label(shown: 10, requested: 10, rangeKm: 5),
      'Nearest 10 homes within 5 km',
    );
    expect(
      SearchRange.label(shown: 3, requested: 10, rangeKm: 0.5),
      '3 homes within 500 m',
    );
    expect(
      SearchRange.label(shown: 1, requested: 10, rangeKm: 1),
      '1 home within 1 km',
    );
    expect(
      SearchRange.label(shown: 0, requested: 10, rangeKm: 2),
      'No homes within 2 km',
    );
    expect(
      SearchRange.label(shown: 0, requested: 10),
      'Nearest 10 homes within 150 m',
    );
    expect(SearchRange.label(shown: 4, requested: 10), '4 homes within 150 m');
    expect(SearchRange.formatDistance(150), '150 m');
    expect(SearchRange.neighborhoodSummary(10, 5), '10 homes within 5 km');
  });

  group('with cell households (no km range)', () {
    setUp(() => FeatureFlags.useCellHouseholds = true);
    tearDown(
      () => FeatureFlags.useCellHouseholds = FeatureFlags.cellHouseholdsDefault,
    );

    test('labels never mention a km range, only the 150 m limit', () {
      expect(SearchRange.userChoosesRange, isFalse);
      expect(
        SearchRange.label(shown: 10, requested: 10, rangeKm: 5),
        'Nearest 10 homes within 150 m',
      );
      expect(
        SearchRange.label(shown: 4, requested: 10, rangeKm: 5),
        '4 homes within 150 m',
      );
      expect(
        SearchRange.label(shown: 1, requested: 10, rangeKm: 5),
        '1 home within 150 m',
      );
      expect(
        SearchRange.neighborhoodSummary(10, 5),
        'Nearest 10 homes within 150 m',
      );
    });
  });

  group('neighborhood size and goal rules (shared by every screen)', () {
    test('choices: none for 1-5 homes, 5/all for 6-9, 5/10 for 10', () {
      for (final n in [1, 2, 5]) {
        expect(SearchRange.homeChoices(n), isEmpty, reason: '$n');
      }
      for (final n in [6, 7, 9, 10]) {
        expect(SearchRange.homeChoices(n), [5, 10], reason: '$n');
      }
      expect(SearchRange.homeChoices(0), [5, 10], reason: 'not known yet');
      expect(SearchRange.homeChoiceLabel(10, 7), 'All');
      expect(SearchRange.homeChoiceCaption(10, 7), '7 homes');
      expect(SearchRange.homeChoiceLabel(10, 10), '10');
      expect(SearchRange.homeChoiceLabel(5, 7), '5');
    });

    test('effective homes: "all" (10) follows the neighborhood, max 10', () {
      expect(SearchRange.effectiveHomes(10, 3), 3);
      expect(SearchRange.effectiveHomes(10, 7), 7);
      expect(SearchRange.effectiveHomes(10, 10), 10);
      expect(SearchRange.effectiveHomes(5, 3), 3);
      expect(SearchRange.effectiveHomes(5, 7), 5);
      expect(SearchRange.effectiveHomes(50, 12), 10, reason: 'older value');
      expect(SearchRange.effectiveHomes(10, 0), 10, reason: 'not known yet');
    });

    test('effective goal: 1 or 2, never more than the homes', () {
      expect(SearchRange.effectiveGoal(2, 1), 1);
      expect(SearchRange.effectiveGoal(2, 2), 2);
      expect(SearchRange.effectiveGoal(1, 10), 1);
      expect(SearchRange.effectiveGoal(5, 10), 2, reason: 'older value');
      expect(SearchRange.effectiveGoal(2, 0), 2, reason: 'not known yet');
    });
  });
}
