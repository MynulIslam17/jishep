import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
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
  const crs = Epsg3857();
  const pin = 22 * 0.7 * 1.05; // the Home card's pin spacing
  Map<String, Offset> spreadAt(double zoom) => spreadPins({
    for (var i = 0; i < _points.length; i++)
      'h$i': crs.latLngToOffset(LatLng(_points[i].$1, _points[i].$2), zoom),
  }, pin);

  test('exactly one pin per home at every zoom (10 homes = 10 pins)', () {
    for (final zoom in [13.0, 15.0, 16.0, 17.0, 18.0, 19.0]) {
      final spread = spreadAt(zoom);
      expect(spread.length, 10, reason: 'zoom $zoom');
      expect(spread.keys.toSet(), {for (var i = 0; i < 10; i++) 'h$i'});
    }
  });

  test('no pin hides another, even the two condos at one point', () {
    for (final zoom in [15.0, 17.0, 19.0]) {
      final spread = spreadAt(zoom).values.toList();
      for (var i = 0; i < spread.length; i++) {
        for (var j = i + 1; j < spread.length; j++) {
          expect(
            (spread[i] - spread[j]).distance,
            greaterThan(pin * 0.7),
            reason: 'zoom $zoom: pins $i and $j',
          );
        }
      }
    }
  });

  test('a pin with room around it stays exactly on its home', () {
    final zoom = 19.0;
    final spread = spreadAt(zoom);
    final turk = crs.latLngToOffset(LatLng(_points[9].$1, _points[9].$2), zoom);
    expect(spread['h9'], turk);
  });
}
