import 'dart:math' as math;

import 'package:gps_cielo/core/config/feature_flags.dart';
import 'package:gps_cielo/core/utils/prayer_day.dart';
import 'package:latlong2/latlong.dart';

/// Search preferences (Settings > Prayer preferences):
///  * the **number of households** in "my neighborhood", nearest first
///    (`users/{uid}.radiusHomes`, also the default for the Home filter);
///  * the search **range** — households are searched within this distance
///    of the search center (`users/{uid}.searchRadiusKm`). Only with the
///    `households` collection: with `FeatureFlags.useCellHouseholds` the
///    neighborhood is simply the nearest homes and no range is shown
///    ([userChoosesRange]).
abstract final class SearchRange {
  /// A neighborhood is at most [maxNeighbors] homes, all within
  /// [maxNeighborMeters] of the saved home (client requirement; the server
  /// enforces the same limits in `discoverOwners`). Fewer homes are shown
  /// as they are, never padded.
  static const int maxNeighbors = 10;
  static const double maxNeighborMeters = 150;

  /// Household counts offered (Settings default and Home filter).
  static const List<int> options = [5, maxNeighbors];

  /// The neighborhood size given to new accounts, and used when a stored
  /// count is missing. Saved counts above the maximum (older versions
  /// offered up to 50) snap to it.
  static const int defaultHomes = maxNeighbors;

  /// Whether the user picks a search range in km. False with cell
  /// households: the neighborhood is "the nearest N homes", and the range
  /// is neither offered in Settings nor shown in labels.
  static bool get userChoosesRange => !FeatureFlags.useCellHouseholds;

  /// "Nearest 50 homes", or "10 homes within 5 km" when the user picks a
  /// range (Profile summary and the save confirmation).
  static String neighborhoodSummary(int homes, double rangeKm) =>
      userChoosesRange
      ? '$homes homes within ${formatKm(rangeKm)}'
      : 'Nearest $homes homes within ${formatDistance(maxNeighborMeters)}';

  /// Daily prayer goals offered (Settings > Prayer preferences): never
  /// above the server's daily prayer limit.
  static const List<int> goalOptions = [1, PrayerDay.dailyLimit];

  /// The goal for new accounts and for saved goals above the limit.
  static const int defaultGoal = PrayerDay.dailyLimit;

  /// Snaps a stored daily goal (older versions offered 3–15) to 1..limit.
  static int normalizeGoal(int? goal) {
    if (goal == null || goal <= 0) return defaultGoal;
    return goal.clamp(1, PrayerDay.dailyLimit);
  }

  /// A daily goal can never be more than the homes in the neighborhood
  /// (you cannot pray for 15 different neighbors a day among 10). Returns
  /// [goal], or the largest goal option that fits in [homes].
  static int clampGoal(int goal, int homes) {
    if (goal <= homes) return goal;
    final fitting = goalOptions.where((g) => g <= homes);
    return fitting.isEmpty ? goalOptions.first : fitting.last;
  }

  /// The largest number of households the Home filter can show.
  static int get maxHomes => options.last;

  /// Search ranges offered, in kilometres.
  static const List<double> distanceOptionsKm = [0.5, 1, 2, 5, 10, 20];
  static const double defaultKm = 5;

  /// "Homes in my neighborhood" choices for the [available] homes around
  /// the saved home (at most [maxNeighbors]). The saved setting is 5 or
  /// [maxNeighbors]; [maxNeighbors] means "all available homes", so it
  /// follows the neighborhood when it grows or shrinks.
  ///  * 0 (not known yet): 5 or 10.
  ///  * 1–5 homes: no choice, every home is used.
  ///  * 6–9 homes: 5 or all of them.
  ///  * 10 homes: 5 or 10.
  static List<int> homeChoices(int available) =>
      available <= 0 || available > options.first ? options : const [];

  /// Chip text for [option] with [available] homes: "5" / "All" (6–9).
  static String homeChoiceLabel(int option, int available) =>
      option >= maxNeighbors && available > 0 && available < maxNeighbors
      ? 'All'
      : '$option';

  /// Chip caption for [option]: "homes", or "7 homes" under "All".
  static String homeChoiceCaption(int option, int available) =>
      option >= maxNeighbors && available > 0 && available < maxNeighbors
      ? '$available homes'
      : 'homes';

  /// Homes really in the neighborhood (and in a round) for a saved
  /// [setting] when [available] homes exist (0 = not known yet).
  static int effectiveHomes(int? setting, int available) {
    final wanted = normalize(setting);
    if (available <= 0) return wanted;
    return math.min(wanted, math.min(available, maxNeighbors));
  }

  /// The daily goal actually used: the saved goal (1..limit), never more
  /// than the homes there are (1 home -> 1 a day).
  static int effectiveGoal(int? goal, int homes) {
    final g = normalizeGoal(goal);
    return homes > 0 && g > homes ? homes : g;
  }

  /// Snaps any stored count (missing, old or out of range) to an option.
  static int normalize(int? homes) {
    if (homes == null || homes <= 0) return defaultHomes;
    return options.reduce(
      (best, option) =>
          (option - homes).abs() < (best - homes).abs() ? option : best,
    );
  }

  /// Snaps any stored range to an offered distance.
  static double normalizeKm(num? km) {
    if (km == null || km <= 0) return defaultKm;
    return distanceOptionsKm.reduce(
      (best, option) => (option - km).abs() < (best - km).abs() ? option : best,
    );
  }

  /// Distance in meters from the center to the farthest of [points], or
  /// null when there are none. Points at (0, 0) have no location.
  static double? farthestMeters(
    double centerLatitude,
    double centerLongitude,
    Iterable<({double latitude, double longitude})> points,
  ) {
    const distance = Distance();
    final center = LatLng(centerLatitude, centerLongitude);
    double? farthest;
    for (final p in points) {
      if (p.latitude == 0 && p.longitude == 0) continue;
      final meters = distance.as(
        LengthUnit.Meter,
        center,
        LatLng(p.latitude, p.longitude),
      );
      farthest = math.max(farthest ?? 0, meters);
    }
    return farthest;
  }

  /// "500 m", "1 km", "1.5 km", "14 km" — rounded up.
  static String formatDistance(double meters) {
    if (meters < 1000) {
      final rounded = math.max(50, (meters / 50).ceil() * 50);
      return rounded >= 1000 ? '1 km' : '$rounded m';
    }
    final km = meters / 1000;
    if (km < 10) {
      final tenths = (km * 10).ceil() / 10;
      return tenths == tenths.roundToDouble()
          ? '${tenths.toInt()} km'
          : '${tenths.toStringAsFixed(1)} km';
    }
    return '${km.ceil()} km';
  }

  static String formatKm(double km) => formatDistance(km * 1000);

  /// Meters between two points, or null when either has no location (0, 0).
  static double? distanceMeters(
    double fromLatitude,
    double fromLongitude,
    double toLatitude,
    double toLongitude,
  ) {
    if ((fromLatitude == 0 && fromLongitude == 0) ||
        (toLatitude == 0 && toLongitude == 0)) {
      return null;
    }
    return const Distance().as(
      LengthUnit.Meter,
      LatLng(fromLatitude, fromLongitude),
      LatLng(toLatitude, toLongitude),
    );
  }

  /// How far a home is: "30 m", "450 m", "1.2 km", "14 km".
  static String formatHomeDistance(double meters) {
    final rounded = math.max(10, (meters / 10).round() * 10);
    if (rounded < 1000) return '$rounded m';
    final km = meters / 1000;
    return km < 10 ? '${km.toStringAsFixed(1)} km' : '${km.round()} km';
  }

  /// "Nearest 10 homes within 5 km", "3 homes within 5 km" when fewer
  /// exist, "No homes within 5 km". Without a range (unknown yet, or not
  /// chosen by the user — see [userChoosesRange]): "Nearest 10 homes", or
  /// "3 homes nearby" when fewer exist.
  static String label({
    required int shown,
    required int requested,
    double? rangeKm,
  }) {
    if (!userChoosesRange) rangeKm = null;
    if (rangeKm == null) {
      final within = 'within ${formatDistance(maxNeighborMeters)}';
      if (shown > 0 && shown < requested) {
        return '$shown ${shown == 1 ? 'home' : 'homes'} $within';
      }
      return 'Nearest $requested homes $within';
    }
    final within = 'within ${formatKm(rangeKm)}';
    if (shown == 0) return 'No homes $within';
    if (shown < requested) {
      return '$shown ${shown == 1 ? 'home' : 'homes'} $within';
    }
    return 'Nearest $shown homes $within';
  }
}
