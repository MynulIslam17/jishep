import 'package:flutter_test/flutter_test.dart';
import 'package:gps_cielo/core/data/area_search.dart';
import 'package:gps_cielo/core/data/geo_record.dart';
import 'package:gps_cielo/core/utils/geohash.dart';
import 'package:gps_cielo/core/utils/search_range.dart';

// Spring Valley, CA.
const _lat = 32.7448;
const _lng = -116.9989;

/// Degrees of latitude per meter (haversine radius 6371008.8 m).
const _degPerMeter = 1 / 111195.08;

GeoRecord _home(String id, double metersNorth) => GeoRecord(
  id: id,
  latitude: _lat + metersNorth * _degPerMeter,
  longitude: _lng,
  geohash: '',
  address: '$id TEST ST',
);

/// A source that lists whatever it is given (any order, duplicates).
class _Source implements AreaSearch {
  _Source(this.records, {this.isComplete = true});

  @override
  final List<GeoRecord> records;

  @override
  final bool isComplete;

  @override
  bool get isUnavailable => false;

  @override
  double? get extentMeters => null;

  final ensured = <int>[];

  @override
  Future<void> ensure(int count) async => ensured.add(count);

  @override
  bool? contains(String id) => records.any((r) => r.id == id);
}

NeighborhoodLimitArea _limit(List<GeoRecord> homes, {bool complete = true}) =>
    NeighborhoodLimitArea(
      inner: _Source(homes, isComplete: complete),
      latitude: _lat,
      longitude: _lng,
      maxHomes: SearchRange.maxNeighbors,
      maxMeters: SearchRange.maxNeighborMeters,
    );

double _meters(GeoRecord r) =>
    haversineMeters(_lat, _lng, r.latitude, r.longitude);

void main() {
  test('the fixture places homes where it says', () {
    expect(_meters(_home('a', 140)), closeTo(140, 0.5));
    expect(_meters(_home('b', 160)), closeTo(160, 0.5));
  });

  test('25 homes 10 m apart: exactly the 10 nearest, nearest first', () {
    final homes = [for (var i = 1; i <= 25; i++) _home('h$i', i * 10.0)];
    // The source order does not matter: shown nearest first.
    final area = _limit(homes.reversed.toList());
    expect(area.records.map((r) => r.id), [
      for (var i = 1; i <= 10; i++) 'h$i',
    ]);
    expect(area.isComplete, isTrue);
    expect(area.contains('h10'), isTrue);
    expect(area.contains('h11'), isFalse);
    expect(area.extentMeters, closeTo(100, 0.5));
  });

  test('a home at 140 m is kept, one at 160 m is dropped', () {
    final area = _limit([_home('near', 140), _home('far', 160)]);
    expect(area.records.map((r) => r.id), ['near']);
    expect(area.records.every((r) => _meters(r) <= 150), isTrue);
  });

  test('only 4 within 150 m: those 4, never padded to 10', () {
    final area = _limit([
      for (var i = 1; i <= 4; i++) _home('in$i', i * 30.0),
      for (var i = 1; i <= 20; i++) _home('out$i', 150 + i * 20.0),
    ]);
    expect(area.records.map((r) => r.id), ['in1', 'in2', 'in3', 'in4']);
    expect(area.isComplete, isTrue);
  });

  test('the same id twice (overlapping sources) is shown once', () {
    final area = _limit([
      _home('dup', 20),
      _home('other', 30),
      _home('dup', 20),
      _home('dup', 40),
    ]);
    expect(area.records.map((r) => r.id), ['dup', 'other']);
  });

  test('never asks the source for more than 10', () async {
    final source = _Source(const []);
    final area = NeighborhoodLimitArea(
      inner: source,
      latitude: _lat,
      longitude: _lng,
    );
    await area.ensure(50);
    await area.ensure(5);
    expect(source.ensured, [10, 5]);
  });
}
