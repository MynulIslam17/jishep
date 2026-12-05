import 'package:flutter_test/flutter_test.dart';
import 'package:gps_cielo/core/utils/search_range.dart';

/// One rule ties the tabs together: the neighborhood is the Settings number
/// of homes nearest home, and the daily goal always fits inside it.
void main() {
  group('the daily goal fits the neighborhood', () {
    test('a goal within the neighborhood is kept', () {
      expect(SearchRange.clampGoal(1, 5), 1);
      expect(SearchRange.clampGoal(2, 5), 2);
      expect(SearchRange.clampGoal(2, 10), 2);
      expect(SearchRange.clampGoal(2, 2), 2);
    });

    test('a goal above it drops to the largest that fits', () {
      // Old goals (up to 15) above a neighborhood: the largest offered
      // goal that fits (never above the daily prayer limit).
      expect(SearchRange.clampGoal(15, 10), 2);
      expect(SearchRange.clampGoal(15, 5), 2);
      expect(SearchRange.clampGoal(2, 1), 1);
      expect(SearchRange.clampGoal(5, 1), 1);
    });

    test('every neighborhood size leaves at least one goal to pick', () {
      for (final homes in SearchRange.options) {
        expect(
          SearchRange.goalOptions.where((g) => g <= homes),
          isNotEmpty,
          reason: '$homes homes',
        );
      }
    });
  });
}
