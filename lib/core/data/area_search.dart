import 'package:gps_cielo/core/data/geo_record.dart';
import 'package:gps_cielo/core/data/geo_search.dart';
import 'package:gps_cielo/core/utils/geohash.dart';

/// Households around a point, nearest first, as [HouseholdStore] uses them.
/// Implemented by [GeoSearchArea] (the `households` collection) and
/// `CellArea` (Overture cells).
abstract class AreaSearch {
  /// Households known to be in the area so far, nearest first.
  List<GeoRecord> get records;

  /// True once nothing more will be found.
  bool get isComplete;

  /// True when no data exists for this area at all (not "0 households").
  bool get isUnavailable => false;

  /// Distance to show as the area's extent, or null to use the Settings
  /// range.
  double? get extentMeters => null;

  /// Reads until at least [count] households are known or the area is
  /// complete.
  Future<void> ensure(int count);

  /// Whether household [id] is in the area: true/false when known, null
  /// when not read far enough to tell.
  bool? contains(String id);
}

/// The progressive `households` search, as an [AreaSearch].
class GeoSearchArea implements AreaSearch {
  GeoSearchArea(this.search);

  final GeoSearch search;
  final Map<String, GeoRecord> _records = {};

  @override
  List<GeoRecord> get records => [
    for (final hit in search.confirmed)
      _records.putIfAbsent(hit.doc.id, () => GeoRecord.fromSnapshot(hit.doc)),
  ];

  @override
  bool get isComplete => search.isComplete;

  @override
  bool get isUnavailable => false;

  @override
  double? get extentMeters => null;

  @override
  Future<void> ensure(int count) => search.ensure(count);

  @override
  bool? contains(String id) {
    final meters = search.distanceOf(id);
    if (meters != null) return meters <= search.maxMeters;
    return search.isComplete ? false : null;
  }
}

/// The neighborhood limits on any source (Overture cells, gap-filled or
/// Melissa owner records): at most [maxHomes] homes, all within [maxMeters]
/// of the center, nearest first. Never expanded, never padded: where fewer
/// homes exist within the radius, only those are shown. The server applies
/// the same limits to the Melissa records (`discoverOwners`).
class NeighborhoodLimitArea implements AreaSearch {
  NeighborhoodLimitArea({
    required this.inner,
    required this.latitude,
    required this.longitude,
    this.maxHomes = 10,
    this.maxMeters = 150,
  });

  final AreaSearch inner;
  final double latitude;
  final double longitude;
  final int maxHomes;
  final double maxMeters;

  List<GeoRecord>? _cacheInner;
  List<GeoRecord> _cache = const [];

  double _meters(GeoRecord r) =>
      haversineMeters(latitude, longitude, r.latitude, r.longitude);

  @override
  List<GeoRecord> get records {
    final all = inner.records;
    if (!identical(all, _cacheInner)) {
      _cacheInner = all;
      final seen = <String>{};
      final kept = <({GeoRecord r, double m})>[];
      for (final r in all) {
        // Same id twice (overlapping sources): shown once.
        if (!seen.add(r.id)) continue;
        final m = _meters(r);
        if (m <= maxMeters) kept.add((r: r, m: m));
      }
      kept.sort((a, b) => a.m.compareTo(b.m));
      _cache = [for (final k in kept.take(maxHomes)) k.r];
    }
    return _cache;
  }

  /// Complete once the source is, or once [maxHomes] homes are known (the
  /// source lists nearest first, so nothing nearer can still come).
  @override
  bool get isComplete => inner.isComplete || records.length >= maxHomes;

  @override
  bool get isUnavailable => inner.isUnavailable;

  @override
  double? get extentMeters {
    final list = records;
    if (list.isEmpty) return null;
    return list.map(_meters).reduce((a, b) => a > b ? a : b);
  }

  /// The source never needs to read more than [maxHomes].
  @override
  Future<void> ensure(int count) =>
      inner.ensure(count < maxHomes ? count : maxHomes);

  @override
  bool? contains(String id) {
    if (records.any((r) => r.id == id)) return true;
    return isComplete ? false : null;
  }
}
