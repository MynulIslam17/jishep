import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:gps_cielo/shared/widgets/household/household_row.dart';
import 'package:gps_cielo/core/constants/app_colors.dart';
import 'package:gps_cielo/core/models/household_model.dart';
import 'package:gps_cielo/core/utils/search_range.dart';
import 'package:latlong2/latlong.dart';

const double _minCircleMeters = 120;

/// Radius of the search circle: just large enough to include every household
/// (with a small margin), and never smaller than [_minCircleMeters].
double searchCircleRadiusMeters(
  double centerLatitude,
  double centerLongitude,
  Iterable<HouseholdModel> households,
) {
  final farthest = SearchRange.farthestMeters(centerLatitude, centerLongitude, [
    for (final h in households) (latitude: h.latitude, longitude: h.longitude),
  ]);
  return math.max(_minCircleMeters, (farthest ?? 0) + 25);
}

/// Screen positions for one pin per household, none hidden: pins closer
/// than [minPixels] (homes in one building, or a few meters apart at this
/// zoom) fan out in a small circle around their middle. Every household
/// keeps exactly one pin at every zoom, so the pins always add up to the
/// homes found. [at] maps each household id to its screen position.
Map<String, Offset> spreadPins(Map<String, Offset> at, double minPixels) {
  final ids = at.keys.toList();
  // Groups of pins that touch, directly or through each other.
  final parent = {for (final id in ids) id: id};
  String root(String id) {
    while (parent[id] != id) {
      id = parent[id]!;
    }
    return id;
  }

  for (var i = 0; i < ids.length; i++) {
    for (var j = i + 1; j < ids.length; j++) {
      if ((at[ids[i]]! - at[ids[j]]!).distance < minPixels) {
        parent[root(ids[j])] = root(ids[i]);
      }
    }
  }
  final groups = <String, List<String>>{};
  for (final id in ids) {
    groups.putIfAbsent(root(id), () => []).add(id);
  }

  final out = <String, Offset>{};
  for (final group in groups.values) {
    if (group.length == 1) {
      out[group.single] = at[group.single]!;
      continue;
    }
    var middle = Offset.zero;
    for (final id in group) {
      middle += at[id]!;
    }
    middle /= group.length.toDouble();
    final n = group.length;
    // Far enough apart that neighbouring pins on the circle do not touch.
    final radius = math.max(
      minPixels * 0.75,
      minPixels / (2 * math.sin(math.pi / n)),
    );
    for (var k = 0; k < n; k++) {
      final angle = -math.pi / 2 + 2 * math.pi * k / n;
      out[group[k]] =
          middle + Offset(math.cos(angle), math.sin(angle)) * radius;
    }
  }
  return out;
}

/// The north, east, south and west edges of a circle.
List<LatLng> searchCircleBounds(LatLng center, double radiusMeters) {
  const distance = Distance();
  return [
    for (final bearing in const [0.0, 90.0, 180.0, 270.0])
      distance.offset(center, radiusMeters, bearing),
  ];
}

/// Lets a parent zoom a [HouseholdOsmMap] from its own buttons.
class HouseholdMapHandle {
  _HouseholdOsmMapState? _state;

  Future<void> zoomIn() async => _state?._zoomBy(1);

  Future<void> zoomOut() async => _state?._zoomBy(-1);

  /// Re-frames the whole search circle.
  void recenter() => _state?._frameAll();
}

/// OpenStreetMap showing the search center (home or a searched place), a
/// circle around the nearby households, and one pin per household (gold once
/// prayed for).
///
/// Rendered in Flutter with `flutter_map` (raster OSM tiles), so it needs no
/// native map view or API key and works the same on devices and emulators.
///
/// Only build this when the center is known.
class HouseholdOsmMap extends StatefulWidget {
  const HouseholdOsmMap({
    required this.centerLatitude,
    required this.centerLongitude,
    required this.households,
    this.handle,
    this.interactive = true,
    this.initZoom = 17,
    this.markerSize = 40,
    this.onHouseholdTap,
    this.onReadyChanged,
    this.areaMeters,
    super.key,
  });

  final double centerLatitude;
  final double centerLongitude;
  final List<HouseholdModel> households;
  final HouseholdMapHandle? handle;

  /// When false the map ignores pan/zoom gestures (for previews inside scroll
  /// views); the +/- buttons still work through [handle].
  final bool interactive;
  final double initZoom;

  /// Pin size; smaller pins suit small previews.
  final double markerSize;
  final ValueChanged<HouseholdModel>? onHouseholdTap;
  final ValueChanged<bool>? onReadyChanged;

  /// The search range in meters. When set, the circle is exactly this range
  /// (whatever number of homes is pinned inside it). Ignored when the user
  /// does not choose a range ([SearchRange.userChoosesRange] false): then no
  /// circle is drawn and the map fits the home and its households.
  final double? areaMeters;

  /// [areaMeters], only when the user chooses a search range.
  double? get _area => SearchRange.userChoosesRange ? areaMeters : null;

  @override
  State<HouseholdOsmMap> createState() => _HouseholdOsmMapState();
}

class _HouseholdOsmMapState extends State<HouseholdOsmMap> {
  static const double _minZoom = 3;
  static const double _maxZoom = 19;

  /// OpenStreetMap's tile policy requires identifying the app.
  static const String _userAgentPackage = 'org.gaccchurch.gpsceilo';

  final MapController _controller = MapController();
  bool _isReady = false;

  /// Last laid-out size; the view is re-framed when it changes (e.g. a tab
  /// or page transition first lays the map out at a different size).
  Size? _lastSize;

  LatLng get _center => LatLng(widget.centerLatitude, widget.centerLongitude);

  double get _pinSize => widget.markerSize * 0.7;

  @override
  void initState() {
    super.initState();
    widget.handle?._state = this;
  }

  @override
  void didUpdateWidget(covariant HouseholdOsmMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.handle != widget.handle) {
      if (oldWidget.handle?._state == this) oldWidget.handle?._state = null;
      widget.handle?._state = this;
    }

    final centerMoved =
        oldWidget.centerLatitude != widget.centerLatitude ||
        oldWidget.centerLongitude != widget.centerLongitude;
    final householdsAppeared =
        oldWidget.households.isEmpty && widget.households.isNotEmpty;
    final householdsChanged = !_sameIds(oldWidget.households);
    final areaChanged = oldWidget._area != widget._area;
    // A Home filter only hides pins inside the same area: keep the view.
    final filteredOnly =
        householdsChanged &&
        !centerMoved &&
        !areaChanged &&
        widget._area != null &&
        oldWidget.households.isNotEmpty &&
        widget.households.isNotEmpty;
    if (centerMoved ||
        householdsAppeared ||
        areaChanged ||
        (householdsChanged && !filteredOnly)) {
      // Re-frame after this frame's layers are built.
      _frameAfterLayout();
    }
  }

  bool _sameIds(List<HouseholdModel> previous) {
    final current = widget.households;
    if (previous.length != current.length) return false;
    for (var i = 0; i < current.length; i++) {
      if (previous[i].id != current[i].id) return false;
    }
    return true;
  }

  void _onMapReady() {
    if (!mounted) return;
    _isReady = true;
    // Fit once the first layout has settled.
    _frameAfterLayout();
    widget.onReadyChanged?.call(true);
  }

  void _zoomBy(double delta) {
    if (!_isReady || !mounted) return;
    final camera = _controller.camera;
    _controller.move(
      camera.center,
      (camera.zoom + delta).clamp(_minZoom, _maxZoom),
    );
  }

  /// Re-frames after the current layout, making sure a frame is scheduled.
  void _frameAfterLayout() {
    SchedulerBinding.instance
      ..addPostFrameCallback((_) => _frameAll())
      ..ensureVisualUpdate();
  }

  /// Zooms so the whole search circle (and so every household pin inside
  /// it) is visible; without a chosen range, the circle just around the
  /// farthest household (not drawn), i.e. the map fits the homes. This is the default view; the user's own zoom is not
  /// remembered and is replaced whenever the center or the homes change.
  void _frameAll() {
    if (!_isReady || !mounted) return;
    _controller.fitCamera(
      CameraFit.coordinates(
        coordinates: searchCircleBounds(_center, _circleRadiusMeters()),
        padding: const EdgeInsets.all(12),
        maxZoom: widget.initZoom,
      ),
    );
  }

  Iterable<HouseholdModel> get _locatedHouseholds =>
      widget.households.where((h) => h.latitude != 0 || h.longitude != 0);

  double _circleRadiusMeters() {
    final area = widget._area;
    if (area != null && area > 0) return area;
    return searchCircleRadiusMeters(
      widget.centerLatitude,
      widget.centerLongitude,
      _locatedHouseholds,
    );
  }

  @override
  void dispose() {
    if (widget.handle?._state == this) widget.handle?._state = null;
    _controller.dispose();
    super.dispose();
  }

  /// Each home's number in the list next to the map (its position in
  /// [HouseholdOsmMap.households], 1-based): the same numbers as the rows.
  Map<String, String> get _numbers => {
    for (var i = 0; i < widget.households.length; i++)
      widget.households[i].id: '${i + 1}',
  };

  Marker _householdMarker(
    HouseholdModel household, {
    LatLng? at,
    String? label,
  }) {
    final size = _pinSize;
    final pin = HouseMarker(
      size: size,
      color: household.isPrayed ? prayedGreen : AppColors.primaryNavy,
      // The home's number in the list (1-10), so map and list match.
      label: label,
    );
    final onTap = widget.onHouseholdTap;
    return Marker(
      key: ValueKey('household-pin-${household.id}'),
      point: at ?? LatLng(household.latitude, household.longitude),
      width: size,
      height: size,
      // The house sits on the home's point.
      alignment: Alignment.center,
      child: onTap == null
          ? pin
          : GestureDetector(onTap: () => onTap(household), child: pin),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        if (size != _lastSize) {
          final hadSize = _lastSize != null;
          _lastSize = size;
          if (hadSize) {
            _frameAfterLayout();
          }
        }
        return _buildMap();
      },
    );
  }

  Widget _buildMap() {
    final homeSize = _pinSize + 6;
    return FlutterMap(
      mapController: _controller,
      options: MapOptions(
        initialCenter: _center,
        initialZoom: widget.initZoom,
        minZoom: _minZoom,
        maxZoom: _maxZoom,
        backgroundColor: const Color(0xFFE2EBF5),
        onMapReady: _onMapReady,
        interactionOptions: InteractionOptions(
          flags: widget.interactive
              ? InteractiveFlag.all & ~InteractiveFlag.rotate
              : InteractiveFlag.none,
        ),
      ),
      children: [
        TileLayer(
          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
          userAgentPackageName: _userAgentPackage,
          maxNativeZoom: 19,
        ),
        if (SearchRange.userChoosesRange)
          CircleLayer(
            circles: [
              CircleMarker(
                point: _center,
                radius: _circleRadiusMeters(),
                useRadiusInMeter: true,
                color: AppColors.primaryNavy.withValues(alpha: 0.08),
                borderColor: AppColors.primaryNavy.withValues(alpha: 0.4),
                borderStrokeWidth: 2,
              ),
            ],
          ),
        // One numbered pin per home at every zoom (overlapping pins fan
        // out), so the map always matches the homes found.
        Builder(
          builder: (context) {
            final camera = MapCamera.of(context);
            final homes = _locatedHouseholds.toList();
            final numbers = _numbers;
            final spread = spreadPins({
              for (final h in homes)
                h.id: camera.projectAtZoom(LatLng(h.latitude, h.longitude)),
            }, _pinSize * 1.05);
            return MarkerLayer(
              markers: [
                for (final h in homes)
                  _householdMarker(
                    h,
                    at: camera.unprojectAtZoom(spread[h.id]!),
                    label: numbers[h.id],
                  ),
              ],
            );
          },
        ),
        MarkerLayer(
          markers: [
            Marker(
              key: const ValueKey('center-pin'),
              point: _center,
              width: homeSize,
              height: homeSize,
              child: Icon(
                Icons.home_rounded,
                size: homeSize,
                color: AppColors.danger,
              ),
            ),
          ],
        ),
        // Required OSM credit; one compact line that never overflows.
        Align(
          alignment: Alignment.bottomLeft,
          child: Container(
            margin: const EdgeInsets.all(4),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.85),
              borderRadius: BorderRadius.circular(4),
            ),
            child: const Text(
              '© OpenStreetMap contributors',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10, color: Color(0xFF334155)),
            ),
          ),
        ),
      ],
    );
  }
}

/// A household on the map: a small rounded square with a white house
/// (navy to pray, green when prayed). The user's own home is the larger red
/// house.
class HouseMarker extends StatelessWidget {
  const HouseMarker({
    required this.size,
    required this.color,
    this.label,
    super.key,
  });

  final double size;
  final Color color;

  /// Shown instead of the house icon (the home's list number).
  final String? label;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(size * 0.28),
        border: Border.all(color: Colors.white, width: 1.5),
        boxShadow: const [
          BoxShadow(
            color: Color(0x33000000),
            blurRadius: 3,
            offset: Offset(0, 1),
          ),
        ],
      ),
      alignment: Alignment.center,
      child: label == null
          ? Icon(Icons.home_rounded, size: size * 0.66, color: Colors.white)
          : Text(
              label!,
              maxLines: 1,
              style: TextStyle(
                color: Colors.white,
                fontSize: size * (label!.length > 1 ? 0.5 : 0.6),
                fontWeight: FontWeight.w800,
                height: 1,
              ),
            ),
    );
  }
}
