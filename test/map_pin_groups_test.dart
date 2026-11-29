import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_cielo/core/models/household_model.dart';
import 'package:gps_cielo/shared/widgets/map/household_osm_map.dart';
import 'package:latlong2/latlong.dart';

// The 10 neighbors of 2130 Fulton St (production, 2026-11-29): two condos
// share one point, the others are 5-30 m apart.
const _points = [
  (37.779438, -122.44751),
  (37.77951, -122.447536),
  (37.779448, -122.44793),
  (37.779517, -122.447804),
  (37.779578, -122.44755),
  (37.77945, -122.448078),
  (37.779645, -122.447564),
  (37.779645, -122.447564),
  (37.779445, -122.448166),
  (37.778344, -122.447392),
];

void main() {
  final homes = [
    for (var i = 0; i < _points.length; i++)
      HouseholdModel(
        id: 'h$i',
        number: i + 1,
        address: '$i TEST ST',
        latitude: _points[i].$1,
        longitude: _points[i].$2,
      ),
  ];
  const crs = Epsg3857();
  List<List<HouseholdModel>> groupsAt(double zoom) => groupOverlappingPins(
    homes,
    (h) => crs.latLngToOffset(LatLng(h.latitude, h.longitude), zoom),
    15.4, // the Home card's pin (22 * 0.7) * 0.8
  );

  test('pins always add up to the 10 homes found, at every zoom', () {
    for (final zoom in [14.0, 16.0, 17.0, 18.0, 19.0]) {
      final groups = groupsAt(zoom);
      expect(
        groups.fold<int>(0, (n, g) => n + g.length),
        10,
        reason: 'zoom $zoom',
      );
      final ids = {for (final g in groups) ...g.map((h) => h.id)};
      expect(ids, hasLength(10), reason: 'zoom $zoom: each home once');
    }
  });

  test('overlapping homes become one numbered pin; zooming in splits them', () {
    expect(groupsAt(16).length, lessThan(10));
    // The two condos at one point stay together even at the closest zoom.
    final close = groupsAt(19);
    expect(
      close.any((g) => g.map((h) => h.id).toSet().containsAll(['h6', 'h7'])),
      isTrue,
    );
    expect(close.length, greaterThan(groupsAt(16).length));
  });

  test('homes far apart are separate pins', () {
    final groups = groupsAt(19);
    final turk = groups.firstWhere((g) => g.any((h) => h.id == 'h9'));
    expect(turk.length, 1);
  });
}
