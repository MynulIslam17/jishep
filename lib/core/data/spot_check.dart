import 'package:cloud_functions/cloud_functions.dart';

/// What the `checkNeighborhood` Cloud Function says about the spot a user
/// is choosing at signup (before it is saved). Counts only, no names.
class SpotCheckResult {
  const SpotCheckResult({
    required this.status,
    this.homes = 0,
    this.nearestHomeMeters,
    this.reason,
  });

  /// `homes`, `no_homes`, `unconfirmed` (searched to its limits without a
  /// home), `incomplete` (retry), `pending` (someone else is looking this
  /// area up) or `limited` (see [reason]).
  final String status;

  /// Eligible houses (recorded owner) within 150 m, at most 10.
  final int homes;

  /// Pin to the nearest eligible house, or null when there is none.
  final int? nearestHomeMeters;

  /// Why a check was refused (`user_daily_limit`, `unverified`, ...).
  final String? reason;

  factory SpotCheckResult.fromMap(Map<Object?, Object?> data) {
    final homes = data['homes'];
    final nearest = data['nearestHomeMeters'];
    return SpotCheckResult(
      status: data['status']?.toString() ?? 'incomplete',
      homes: homes is num ? homes.toInt() : 0,
      nearestHomeMeters: nearest is num ? nearest.round() : null,
      reason: data['reason']?.toString(),
    );
  }
}

/// Calls `checkNeighborhood` (same server rules as `discoverOwners`: cache
/// first, 150 m, at most 10 houses, 5 new areas a day per user; what it
/// finds is stored for the home screen).
class SpotCheckService {
  SpotCheckService({
    Future<Map<Object?, Object?>> Function(Map<String, Object?> data)? call,
  }) : _call = call ?? _callFunction;

  final Future<Map<Object?, Object?>> Function(Map<String, Object?> data) _call;

  static Future<Map<Object?, Object?>> _callFunction(
    Map<String, Object?> data,
  ) async {
    final result = await FirebaseFunctions.instanceFor(region: 'us-central1')
        .httpsCallable(
          'checkNeighborhood',
          options: HttpsCallableOptions(timeout: const Duration(seconds: 150)),
        )
        .call<Map<Object?, Object?>>(data);
    return result.data;
  }

  Future<SpotCheckResult> check({
    required double latitude,
    required double longitude,
  }) async => SpotCheckResult.fromMap(
    await _call({'latitude': latitude, 'longitude': longitude}),
  );
}
