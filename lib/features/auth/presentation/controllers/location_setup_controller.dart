import 'dart:async';

import 'package:flutter/material.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:get/get.dart';
import 'package:gps_cielo/core/models/user_model.dart';
import 'package:gps_cielo/core/data/household_repository.dart';
import 'package:gps_cielo/core/models/household_model.dart';
import 'package:gps_cielo/core/services/address_suggestion_service.dart';
import 'package:gps_cielo/core/config/feature_flags.dart';
import 'package:gps_cielo/core/constants/app_strings.dart';
import 'package:gps_cielo/core/data/area_search.dart';
import 'package:gps_cielo/core/data/spot_check.dart';
import 'package:gps_cielo/core/services/location_selection.dart';
import 'package:gps_cielo/core/services/location_service.dart';
import 'package:gps_cielo/core/utils/firebase_error_mapper.dart';
import 'package:gps_cielo/core/utils/search_range.dart';
import 'package:gps_cielo/core/utils/show_snackbar.dart';
import 'package:gps_cielo/features/auth/domain/services/auth_service.dart';
import 'package:gps_cielo/features/auth/presentation/controllers/auth_controller.dart';
import 'package:gps_cielo/routes/app_routes.dart';

/// First-run setup, a 4-step wizard (Figma 1.1–1.5):
///  0. Where do you want to pray? (a US house address or GPS; a city, ZIP
///     or street must then be placed on a home in step 1)
///  1. Is this the right spot? (drag the map under a fixed pin to adjust;
///     "Yes, pray here" checks for eligible neighbors before going on)
///  2. How many neighbors a day? (and the km range, only when
///     [SearchRange.userChoosesRange])
///  3. Meet your N neighbors: a preview of "my neighborhood", the nearest
///     [neighborhoodHomes] households the Prayer List is built from — or
///     "This area isn't available yet", where setup can still be finished.
class LocationSetupController extends GetxController {
  LocationSetupController(
    this._authService,
    this._globalAuthController,
    this._locationService,
    this._households, {
    this.previewDebounce = const Duration(milliseconds: 350),
    SpotCheckService? spotCheck,
    this.pendingRetryDelay = const Duration(seconds: 3),
  }) : _spotCheck = spotCheck ?? SpotCheckService();

  final SpotCheckService _spotCheck;

  /// Wait between reads while another request looks the same area up.
  final Duration pendingRetryDelay;

  /// A moved pin must sit on a home: the nearest eligible house may be at
  /// most this far (about 40 m plus room for GPS and geocoding error).
  static const int pinOnHomeMeters = 60;

  /// Snackbar text when no eligible neighbor exists (client wording).
  static const String noNeighborsMessage =
      'No nearby neighbors found within 150 meters. Please select another '
      'home address or adjust your pin.';

  final AuthService _authService;
  final AuthController _globalAuthController;
  final LocationService _locationService;
  final HouseholdRepository _households;
  final Duration previewDebounce;

  /// Daily prayer goals offered (same as Profile › Prayer preferences).
  /// Never above the server's daily prayer limit (PrayerDay.dailyLimit).
  static const List<int> dailyGoals = SearchRange.goalOptions;

  /// Suggested prayer focuses for the chosen area (setup step 3). The user
  /// may also type their own, or choose none.
  static const List<String> intentionOptions = [
    'Salvation',
    'Peace and safety',
    'Healing',
    'Families and children',
    'Provision',
  ];

  /// The chosen or typed prayer focus; null = none.
  final prayerIntention = RxnString();

  final addressController = TextEditingController();

  final rangeKm = SearchRange.defaultKm.obs;
  final dailyGoal = SearchRange.defaultGoal.obs;
  final isLocating = false.obs;
  final isSubmitting = false.obs;

  /// Why the GPS lookup failed (shown inline with a fix), or null.
  final locationError = Rxn<LocationException>();

  /// The picked location while it still matches the field.
  final selectedLocation = Rxn<ResolvedLocation>();

  /// "My neighborhood" around [selectedLocation]: the nearest
  /// [neighborhoodHomes] households (within [rangeKm] when the user picks a
  /// range), nearest first.
  final previewHouseholds = <HouseholdModel>[].obs;
  final isLoadingPreview = false.obs;
  final previewError = false.obs;

  /// No household data exists around [selectedLocation] yet (cells). Setup
  /// can still be finished.
  final previewUnavailable = false.obs;

  /// Homes in the neighborhood: the saved `radiusHomes` (new accounts are
  /// created with [SearchRange.defaultHomes]).
  int neighborhoodHomes = SearchRange.defaultHomes;

  /// The wizard step on screen (0–3).
  final step = 0.obs;
  static const int stepCount = 4;

  /// True while a typed address (no suggestion picked) is looked up.
  final isResolving = false.obs;

  /// The signed-in account (email, or phone for phone-only accounts).
  final accountLabel = ''.obs;

  final LocationSelection _selection = LocationSelection();
  Timer? _previewTimer;
  int _previewGeneration = 0;
  final List<Worker> _workers = [];

  bool get hasLocation => selectedLocation.value != null;

  /// A city, ZIP or street was picked: its point is the middle of the area
  /// (often downtown, with no homes). The pin must be placed on a home
  /// before saving.
  bool get needsExactSpot => selectedLocation.value?.exact == false;

  /// Result of the neighbor check on the pin step.
  final spotStatus = SpotStatus.idle.obs;

  /// Eligible houses found at the checked spot.
  final spotHomes = 0.obs;

  /// Why the last check could not finish (shown with Retry).
  final spotRetryMessage = ''.obs;

  /// The point the last successful check was for.
  ({double latitude, double longitude})? _checkedPoint;

  /// The user dragged the pin (not a house address or GPS position): the
  /// pin itself must then be on a home.
  bool _pinMoved = false;

  /// Owner lookups cover US homes only; elsewhere setup works as before.
  bool get spotCheckRequired {
    final l = selectedLocation.value;
    return FeatureFlags.melissaOwners &&
        l != null &&
        inUs(l.latitude, l.longitude);
  }

  /// The current pin passed the neighbor check (or none is needed).
  bool get spotVerified {
    if (!spotCheckRequired) return true;
    final l = selectedLocation.value!;
    final p = _checkedPoint;
    return spotStatus.value == SpotStatus.ok &&
        p != null &&
        p.latitude == l.latitude &&
        p.longitude == l.longitude;
  }

  void _resetSpot({required bool pinMoved}) {
    _pinMoved = pinMoved;
    _checkedPoint = null;
    spotStatus.value = SpotStatus.idle;
    spotHomes.value = 0;
    spotRetryMessage.value = '';
  }

  /// "Yes, pray here": checks the pin for eligible neighbors within 150 m
  /// before going on. Nothing is saved here; the location is saved only on
  /// the last step and only after a successful check.
  Future<void> confirmPin() async {
    if (needsExactSpot || spotStatus.value == SpotStatus.checking) return;
    final l = selectedLocation.value;
    if (l == null) return;
    if (spotVerified) {
      step.value = 2;
      return;
    }
    spotStatus.value = SpotStatus.checking;
    spotRetryMessage.value = '';
    try {
      var r = await _spotCheck.check(
        latitude: l.latitude,
        longitude: l.longitude,
      );
      // Someone else is looking this area up: read their result shortly.
      for (var i = 0; r.status == 'pending' && i < 5; i++) {
        await Future<void>.delayed(pendingRetryDelay);
        r = await _spotCheck.check(latitude: l.latitude, longitude: l.longitude);
      }
      // The pin moved while checking: that answer is for another spot.
      if (selectedLocation.value != l) return;
      _applySpot(r, l);
    } on FirebaseFunctionsException catch (e) {
      if (selectedLocation.value != l) return;
      if (e.message == 'location_already_set') {
        spotStatus.value = SpotStatus.retry;
        spotRetryMessage.value =
            'Your prayer area is already set. It can only be chosen at signup.';
        return;
      }
      _retry();
    } catch (_) {
      if (selectedLocation.value != l) return;
      _retry();
    }
  }

  void _applySpot(SpotCheckResult r, ResolvedLocation l) {
    switch (r.status) {
      case 'homes':
        final nearest = r.nearestHomeMeters;
        if (_pinMoved && (nearest == null || nearest > pinOnHomeMeters)) {
          spotStatus.value = SpotStatus.notOnHome;
          SnackbarService.showError(
            'Place the pin on a home',
            'The pin is not on a home. Move it onto your house'
                '${nearest == null ? '' : ' (the nearest home is about $nearest m away)'}.',
          );
          return;
        }
        spotHomes.value = r.homes;
        _checkedPoint = (latitude: l.latitude, longitude: l.longitude);
        spotStatus.value = SpotStatus.ok;
        step.value = 2;
      case 'no_homes':
        spotStatus.value = SpotStatus.noHomes;
        SnackbarService.showError('No nearby neighbors', noNeighborsMessage);
      case 'limited' when r.reason == 'user_daily_limit':
        spotStatus.value = SpotStatus.limit;
        Get.dialog<void>(
          AlertDialog(
            key: const ValueKey('spot-limit-dialog'),
            title: const Text('Daily limit reached'),
            content: const Text(
              "You've checked 5 new places today. Try again tomorrow, or "
              'choose a place that was already checked.',
            ),
            actions: [
              TextButton(onPressed: Get.back, child: const Text('OK')),
            ],
          ),
        );
      case 'limited':
        _retry(
          r.reason == 'unverified'
              ? 'Verify your email, then try again.'
              : null,
        );
      default:
        _retry();
    }
  }

  void _retry([String? message]) {
    spotStatus.value = SpotStatus.retry;
    spotRetryMessage.value =
        message ??
        "We couldn't check this spot for neighbors right now. Please try "
            'again.';
  }

  /// No stored homes at this spot, but owner lookups (Melissa) cover the
  /// whole US: the homes are looked up once the address is saved (the
  /// preview never spends credits).
  bool get lookupAfterSetup {
    final l = selectedLocation.value;
    return FeatureFlags.melissaOwners &&
        l != null &&
        inUs(l.latitude, l.longitude);
  }

  /// Same bounds as the server (`functions/src/owners.js` `inUs`).
  static bool inUs(double lat, double lon) =>
      lat >= 17.8 && lat <= 71.6 && lon >= -179.9 && lon <= -64.5;

  /// e.g. "Your nearest 50 neighbors", "12 neighbors nearby"; with a range
  /// "Nearest 50 neighbors within 2 km", "40 neighbors within 2 km".
  String get previewSummary {
    if (previewError.value) return 'Could not load neighbors';
    if (previewUnavailable.value && !isLoadingPreview.value) {
      return lookupAfterSetup
          ? AppStrings.neighborsOnTheWay
          : AppStrings.areaUnavailable;
    }
    final n = previewHouseholds.length;
    final noun = n == 1 ? 'neighbor' : 'neighbors';
    final full = n >= neighborhoodHomes;
    if (!SearchRange.userChoosesRange) {
      if (isLoadingPreview.value) return 'Finding your nearest neighbors…';
      if (n == 0) return 'No households near this address yet';
      return full ? 'Your nearest $n $noun' : '$n $noun nearby';
    }
    final range = SearchRange.formatKm(rangeKm.value);
    if (isLoadingPreview.value) return 'Finding neighbors within $range…';
    if (n == 0) return 'No households within $range yet';
    return full ? 'Nearest $n $noun within $range' : '$n $noun within $range';
  }

  /// Meters from the picked home to [household], or null.
  double? distanceTo(HouseholdModel household) {
    final home = selectedLocation.value;
    if (home == null) return null;
    return SearchRange.distanceMeters(
      home.latitude,
      home.longitude,
      household.latitude,
      household.longitude,
    );
  }

  /// Days to pray once for every household in the neighborhood at the
  /// daily goal (one round).
  int? get cycleDays {
    final n = previewHouseholds.length;
    if (n == 0 || dailyGoal.value <= 0) return null;
    return (n / dailyGoal.value).ceil();
  }

  @override
  void onInit() {
    super.onInit();
    final user = _globalAuthController.currentUser.value;
    if (user != null) {
      accountLabel.value = user.email.isNotEmpty
          ? user.email
          : (user.phone ?? '');
      rangeKm.value = SearchRange.normalizeKm(user.searchRadiusKm);
      neighborhoodHomes = user.radiusHomes;
      dailyGoal.value = dailyGoals.contains(user.dailyPrayerTarget)
          ? user.dailyPrayerTarget
          : SearchRange.defaultGoal;
      prayerIntention.value = user.prayerIntention;
      // Coming back to setup: start from what is already saved.
      final lat = user.latitude;
      final lng = user.longitude;
      if (lat != null && lng != null && user.address.trim().isNotEmpty) {
        final saved = ResolvedLocation(
          address: user.address,
          latitude: lat,
          longitude: lng,
          source: LocationSource.search,
        );
        addressController.text = saved.address;
        _selection.pick(saved);
        selectedLocation.value = saved;
      } else {
        addressController.text = user.address;
      }
    }

    addressController.addListener(() {
      if (!_selection.appliesTo(addressController.text)) {
        _selection.clear();
        selectedLocation.value = null;
      }
    });
    _workers.addAll([
      ever(selectedLocation, (_) => _schedulePreview()),
      ever(rangeKm, (_) => _schedulePreview()),
    ]);
    _schedulePreview();
  }

  void setRange(double km) => rangeKm.value = km;

  /// Step 0 → 1. A typed address without a pick is looked up first.
  Future<void> continueFromAddress() async {
    if (isResolving.value) return;
    if (!hasLocation) {
      final text = addressController.text.trim();
      if (text.isEmpty) {
        SnackbarService.showError(
          'Home address',
          'Search for your address or use your current location.',
        );
        return;
      }
      isResolving.value = true;
      try {
        final location = await _locationService.resolveAddress(text);
        _selection.pick(location);
        _resetSpot(pinMoved: false);
        selectedLocation.value = location;
      } catch (error) {
        SnackbarService.showError(
          'Address not found',
          FirebaseErrorMapper.message(error),
        );
        return;
      } finally {
        isResolving.value = false;
      }
    }
    step.value = 1;
  }

  void goToStep(int value) => step.value = value.clamp(0, stepCount - 1);

  void back() {
    if (step.value > 0) step.value--;
  }

  /// The map was dragged under the pin: home is now at [latitude],
  /// [longitude]; the address label stays. Reloads the preview.
  void adjustPin(double latitude, double longitude) {
    final current = selectedLocation.value;
    if (current == null) return;
    if (SearchRange.distanceMeters(
          current.latitude,
          current.longitude,
          latitude,
          longitude,
        )! <
        1) {
      return;
    }
    // The user put the pin on the spot: it is exact from now on, and must
    // itself be on a home (checked by confirmPin).
    _resetSpot(pinMoved: true);
    final moved = ResolvedLocation(
      address: current.address,
      latitude: latitude,
      longitude: longitude,
      source: current.source,
    );
    _selection.pick(moved);
    selectedLocation.value = moved;
  }

  void setDailyGoal(int goal) => dailyGoal.value = goal;

  /// Chooses (or, when [value] is already chosen, clears) the prayer focus.
  void toggleIntention(String value) {
    final clean = UserModel.cleanIntention(value);
    prayerIntention.value = prayerIntention.value == clean ? null : clean;
  }

  /// A focus the user typed; empty clears it.
  void setCustomIntention(String value) =>
      prayerIntention.value = UserModel.cleanIntention(value);

  /// Fills the field from the device GPS. Nothing is saved until the user
  /// confirms.
  Future<void> useCurrentLocation() async {
    if (isLocating.value) return;
    isLocating.value = true;
    locationError.value = null;
    try {
      final location = await _locationService.currentLocation();
      _selection.pick(location);
      _resetSpot(pinMoved: false);
      addressController.text = location.address;
      selectedLocation.value = location;
    } on LocationException catch (error) {
      locationError.value = error;
    } catch (error) {
      SnackbarService.showError(
        'Location Unavailable',
        FirebaseErrorMapper.message(error),
      );
    } finally {
      isLocating.value = false;
    }
  }

  /// Opens the system screen that fixes [locationError].
  Future<void> openLocationSettings() async {
    final error = locationError.value;
    if (error == null) return;
    await _locationService.openSettingsFor(error.reason);
  }

  void selectSuggestion(AddressSuggestion suggestion) {
    final location = suggestion.toResolvedLocation();
    _selection.pick(location);
    _resetSpot(pinMoved: false);
    locationError.value = null;
    selectedLocation.value = location;
  }

  void retryPreview() => _schedulePreview(immediate: true);

  void _schedulePreview({bool immediate = false}) {
    _previewTimer?.cancel();
    final location = selectedLocation.value;
    final generation = ++_previewGeneration;
    previewUnavailable.value = false;
    if (location == null) {
      previewHouseholds.clear();
      isLoadingPreview.value = false;
      previewError.value = false;
      return;
    }
    isLoadingPreview.value = true;
    previewError.value = false;
    _previewTimer = Timer(
      immediate ? Duration.zero : previewDebounce,
      () => _loadPreview(location, rangeKm.value, generation),
    );
  }

  Future<void> _loadPreview(
    ResolvedLocation location,
    double km,
    int generation,
  ) async {
    try {
      // Nearest first, reading only as far as the neighborhood needs.
      final AreaSearch search = FeatureFlags.useCellHouseholds
          ? _households.nearestArea(
              latitude: location.latitude,
              longitude: location.longitude,
              // Never Melissa while choosing a spot (no credits).
              preview: true,
            )
          : GeoSearchArea(
              _households.geoSearch(
                latitude: location.latitude,
                longitude: location.longitude,
                radiusKm: km,
              ),
            );
      await search.ensure(neighborhoodHomes);
      if (generation != _previewGeneration) return;
      previewUnavailable.value = search.isUnavailable;
      final records = search.records.take(neighborhoodHomes).toList();
      previewHouseholds.assignAll([
        for (var i = 0; i < records.length; i++)
          HouseholdModel.fromRecord(record: records[i], number: i + 1),
      ]);
    } catch (_) {
      if (generation != _previewGeneration) return;
      previewHouseholds.clear();
      previewError.value = true;
    } finally {
      if (generation == _previewGeneration) isLoadingPreview.value = false;
    }
  }

  Future<void> signOut() => _globalAuthController.signOut();

  Future<void> confirmLocation() async {
    if (isSubmitting.value) return;

    final address = addressController.text.trim();
    if (address.isEmpty && selectedLocation.value == null) {
      SnackbarService.showError(
        'Prayer area',
        'Search for your street address, or use your current location.',
      );
      return;
    }
    if (needsExactSpot) {
      step.value = 1;
      SnackbarService.showError(
        'Place the pin on a home',
        'Drag the map so the pin sits on your home or street.',
      );
      return;
    }
    // Never save a spot that was not checked for neighbors.
    if (!spotVerified) {
      step.value = 1;
      SnackbarService.showError(
        'Check this spot first',
        'Tap "Yes, pray here" to check this spot for neighbors.',
      );
      return;
    }

    isSubmitting.value = true;
    try {
      final location =
          _selection.locationFor(address) ??
          await _locationService.resolveAddress(address);
      final label = location.hasAddress
          ? location.address
          : location.coordinatesLabel;

      await _authService.updateLocation(
        address: label,
        latitude: location.latitude,
        longitude: location.longitude,
        searchRadiusKm: rangeKm.value,
        dailyPrayerTarget: dailyGoal.value,
        prayerIntention: prayerIntention.value,
      );

      final currentUser = _globalAuthController.currentUser.value;
      if (currentUser != null) {
        _globalAuthController.updateUser(
          currentUser.copyWith(
            address: label,
            latitude: location.latitude,
            longitude: location.longitude,
            searchRadiusKm: rangeKm.value,
            dailyPrayerTarget: dailyGoal.value,
            prayerIntention: prayerIntention.value,
          ),
        );
      }

      Get.offAllNamed(AppRoutes.mainNav);
    } catch (error) {
      SnackbarService.showError(
        'Could not save your prayer area',
        FirebaseErrorMapper.message(error),
      );
    } finally {
      isSubmitting.value = false;
    }
  }

  @override
  void onClose() {
    _previewTimer?.cancel();
    for (final w in _workers) {
      w.dispose();
    }
    addressController.dispose();
    super.onClose();
  }
}

/// The neighbor check on the pin step.
enum SpotStatus {
  idle,
  checking,

  /// Eligible neighbors found: setup may go on.
  ok,

  /// No eligible house within 150 m.
  noHomes,

  /// Homes exist, but the moved pin is not on one.
  notOnHome,

  /// Network, server or Melissa problem: retry (never "no homes").
  retry,

  /// 5 new places checked today.
  limit,
}
