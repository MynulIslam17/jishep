/// The daily prayer limit and the "prayer day" it counts in.
///
/// The server (firestore.rules, "Daily prayer limit") accepts at most
/// [dailyLimit] new prayers per user per prayer day. A prayer day is the
/// calendar day in US Central Standard Time (UTC-6, all year), taken from
/// the server's clock, so restarting the app, changing the phone's clock
/// or using a second phone never gives more prayers. The app computes the
/// same day so its counts and messages match what the server enforces.
abstract final class PrayerDay {
  /// New prayers allowed per user per prayer day (server-enforced).
  static const int dailyLimit = 2;

  /// Offset of the prayer day from UTC (Central Standard Time).
  static const Duration offset = Duration(hours: -6);

  /// "2026-11-28": the prayer day [at] falls in (now when omitted).
  static String key([DateTime? at]) {
    final t = (at ?? DateTime.now()).toUtc().add(offset);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)}';
  }

  /// Whether [a] and [b] fall in the same prayer day.
  static bool same(DateTime a, DateTime b) => key(a) == key(b);

  /// Shown when the limit is reached.
  static const String limitTitle = 'Daily prayer limit reached';

  /// Shown when the user's own daily goal (Settings › Prayer preferences,
  /// 1 or [dailyLimit]) is reached.
  static String goalReachedMessage(int goal) => goal >= dailyLimit
      ? limitMessage
      : 'Your daily goal is $goal ${goal == 1 ? 'prayer' : 'prayers'}. Come '
            'back tomorrow, or raise it in Profile › Prayer preferences.';

  static const String limitMessage =
      'You can pray for $dailyLimit homes each day. Come back tomorrow to '
      'pray for more of your neighbors.';
}

/// Thrown when saving a prayer would exceed [PrayerDay.dailyLimit].
class DailyPrayerLimitException implements Exception {
  const DailyPrayerLimitException();

  @override
  String toString() => PrayerDay.limitMessage;
}
