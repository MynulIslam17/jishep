import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:gps_cielo/core/config/feature_flags.dart';
import 'package:gps_cielo/core/data/spot_check.dart';
import 'package:gps_cielo/core/services/address_suggestion_service.dart';
import 'package:gps_cielo/core/services/location_selection.dart';
import 'package:gps_cielo/core/services/location_service.dart';
import 'package:gps_cielo/core/utils/firebase_error_mapper.dart';
import 'package:gps_cielo/core/utils/search_range.dart';
import 'package:gps_cielo/core/utils/show_snackbar.dart';
import 'package:gps_cielo/features/auth/domain/services/auth_service.dart';
import 'package:gps_cielo/features/auth/presentation/controllers/auth_controller.dart';
import 'package:gps_cielo/routes/app_routes.dart';

/// First-run setup (after email verification), 2 steps:
///  0. Your home address: a full US house address (or the device GPS).
///     "Continue" checks it for eligible neighbors (houses with a recorded
///     owner within 150 m, `checkNeighborhood`). A city, ZIP, street,
///     non-US place or a spot without neighbors never gets past this step.
///  1. How many neighbors a day? "Start praying" saves the address and
///     opens the app. Nothing is saved before this point.
class LocationSetupController extends GetxController {
  LocationSetupController(
    this._authService,
    this._globalAuthController,
    this._locationService, {
    SpotCheckService? spotCheck,
    this.pendingRetryDelay = const Duration(seconds: 3),
  }) : _spotCheck = spotCheck ?? SpotCheckService();

  final AuthService _authService;
  final AuthController _globalAuthController;
  final LocationService _locationService;
  final SpotCheckService _spotCheck;

  /// Wait between reads while another request looks the same area up.
  final Duration pendingRetryDelay;

  static const int stepCount = 2;

  /// Daily prayer goals offered (same as Profile › Prayer preferences).
  /// Never above the server's daily prayer limit (PrayerDay.dailyLimit).
  static const List<int> dailyGoals = SearchRange.goalOptions;

  /// Snackbar texts (client wording for "no neighbors").
  static const String noNeighborsMessage =
      'No nearby neighbors found within 150 meters. Please select another '
      'home address.';
  static const String unconfirmedMessage =
      "We couldn't confirm neighbors at this address. Please try another "
      'nearby home address.';
  static const String notDetailedMessage =
      'Please choose your full home address with the house number and '
      'street. A city, ZIP code or street name is not enough.';
  static const String outsideUsMessage =
      'GPS Para El Cielo is available in the United States only. Please '
      'choose a US home address.';

  final addressController = TextEditingController();

  final dailyGoal = SearchRange.defaultGoal.obs;
  final isLocating = false.obs;
  final isSubmitting = false.obs;

  /// Why the GPS lookup failed (shown inline with a fix), or null.
  final locationError = Rxn<LocationException>();

  /// The picked location while it still matches the field.
  final selectedLocation = Rxn<ResolvedLocation>();

  /// The wizard step on screen (0–1).
  final step = 0.obs;

  /// The signed-in account (email, or phone for phone-only accounts).
  final accountLabel = ''.obs;

  /// Result of the neighbor check of [selectedLocation].
  final spotStatus = SpotStatus.idle.obs;

  /// Eligible houses found at the checked address (at most 10).
  final spotHomes = 0.obs;

  /// Why the last check could not finish (shown with Retry).
  final spotRetryMessage = ''.obs;

  final LocationSelection _selection = LocationSelection();

  /// The location the last successful check was for.
  ResolvedLocation? _checked;

  bool get hasLocation => selectedLocation.value != null;

  bool get isChecking =>
      spotStatus.value == SpotStatus.resolving ||
      spotStatus.value == SpotStatus.checking;

  /// Same bounds as the server (`functions/src/owners.js` `inUs`).
  static bool inUs(double lat, double lon) =>
      lat >= 17.8 && lat <= 71.6 && lon >= -179.9 && lon <= -64.5;

  /// The current address passed the neighbor check (or, in a build with
  /// owner lookups switched off, no check exists).
  bool get spotVerified {
    final l = selectedLocation.value;
    if (l == null) return false;
    if (!FeatureFlags.melissaOwners) return true;
    return spotStatus.value == SpotStatus.ok && identical(_checked, l);
  }

  @override
  void onInit() {
    super.onInit();
    final user = _globalAuthController.currentUser.value;
    if (user != null) {
      accountLabel.value = user.email.isNotEmpty
          ? user.email
          : (user.phone ?? '');
      dailyGoal.value = dailyGoals.contains(user.dailyPrayerTarget)
          ? user.dailyPrayerTarget
          : SearchRange.defaultGoal;
      addressController.text = user.address;
    }
    addressController.addListener(() {
      if (!_selection.appliesTo(addressController.text)) {
        _selection.clear();
        _setLocation(null);
      }
    });
  }

  void _setLocation(ResolvedLocation? location) {
    _checked = null;
    spotStatus.value = SpotStatus.idle;
    spotHomes.value = 0;
    spotRetryMessage.value = '';
    selectedLocation.value = location;
  }

  void selectSuggestion(AddressSuggestion suggestion) {
    final location = suggestion.toResolvedLocation();
    _selection.pick(location);
    locationError.value = null;
    _setLocation(location);
  }

  /// Fills the field from the device GPS. Nothing is saved until the user
  /// finishes setup.
  Future<void> useCurrentLocation() async {
    if (isLocating.value) return;
    isLocating.value = true;
    locationError.value = null;
    try {
      final location = await _locationService.currentLocation();
      _selection.pick(location);
      addressController.text = location.address;
      _setLocation(location);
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

  /// Step 0 → 1: the address must be a full US house address with eligible
  /// neighbors. Otherwise the user stays here with the reason.
  Future<void> continueFromAddress() async {
    if (isChecking) return;
    var l = selectedLocation.value;
    if (l == null) {
      final text = addressController.text.trim();
      if (text.isEmpty) {
        SnackbarService.showError(
          'Home address',
          'Search for your home address or use your current location.',
        );
        return;
      }
      spotStatus.value = SpotStatus.resolving;
      try {
        final resolved = await _locationService.resolveAddress(text);
        _selection.pick(resolved);
        _setLocation(resolved);
        l = resolved;
      } catch (error) {
        spotStatus.value = SpotStatus.idle;
        SnackbarService.showError(
          'Address not found',
          FirebaseErrorMapper.message(error),
        );
        return;
      }
    }
    if (!inUs(l.latitude, l.longitude)) {
      spotStatus.value = SpotStatus.invalid;
      SnackbarService.showError('US addresses only', outsideUsMessage);
      return;
    }
    if (!l.exact) {
      spotStatus.value = SpotStatus.invalid;
      SnackbarService.showError('Full home address needed', notDetailedMessage);
      return;
    }
    if (spotVerified) {
      step.value = 1;
      return;
    }
    await _check(l);
  }

  Future<void> _check(ResolvedLocation l) async {
    spotStatus.value = SpotStatus.checking;
    spotRetryMessage.value = '';
    try {
      var r = await _spotCheck.check(
        latitude: l.latitude,
        longitude: l.longitude,
        address: l.hasAddress ? l.address : null,
      );
      // Someone else is looking this area up: read their result shortly.
      for (var i = 0; r.status == 'pending' && i < 5; i++) {
        await Future<void>.delayed(pendingRetryDelay);
        r = await _spotCheck.check(
          latitude: l.latitude,
          longitude: l.longitude,
          address: l.hasAddress ? l.address : null,
        );
      }
      // The address changed while checking: that answer is for another one.
      if (!identical(selectedLocation.value, l)) return;
      _apply(r, l);
    } on FirebaseFunctionsException catch (e) {
      if (!identical(selectedLocation.value, l)) return;
      _retry(
        e.message == 'location_already_set'
            ? 'Your prayer area is already set. It can only be chosen at '
                  'signup.'
            : null,
      );
    } catch (_) {
      if (!identical(selectedLocation.value, l)) return;
      _retry();
    }
  }

  void _apply(SpotCheckResult r, ResolvedLocation l) {
    switch (r.status) {
      case 'homes':
        spotHomes.value = r.homes;
        // 1 neighbor: 1 a day (the same rule as Settings).
        dailyGoal.value = SearchRange.effectiveGoal(dailyGoal.value, r.homes);
        _checked = _onServerPoint(r, l);
        spotStatus.value = SpotStatus.ok;
        step.value = 1;
      case 'no_homes':
        spotStatus.value = SpotStatus.noHomes;
        SnackbarService.showError('No nearby neighbors', noNeighborsMessage);
      case 'unconfirmed':
        // Searched to its limits without a home: blocked, but never
        // called "no homes".
        spotStatus.value = SpotStatus.unconfirmed;
        SnackbarService.showError(
          'Neighbors not confirmed',
          unconfirmedMessage,
        );
      case 'limited' when r.reason == 'user_daily_limit':
        spotStatus.value = SpotStatus.limit;
        Get.dialog<void>(
          AlertDialog(
            key: const ValueKey('spot-limit-dialog'),
            title: const Text('Daily limit reached'),
            content: const Text(
              "You've checked 5 new addresses today. Try again tomorrow.",
            ),
            actions: [TextButton(onPressed: Get.back, child: const Text('OK'))],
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

  /// The same address checked before (maybe by another user) keeps its
  /// first point, so the saved home matches the stored neighborhood. The
  /// address text stays as the user picked it.
  ResolvedLocation _onServerPoint(SpotCheckResult r, ResolvedLocation l) {
    final lat = r.latitude;
    final lon = r.longitude;
    if (lat == null || lon == null) return l;
    if (lat == l.latitude && lon == l.longitude) return l;
    final moved = ResolvedLocation(
      latitude: lat,
      longitude: lon,
      address: l.address,
      source: l.source,
      exact: l.exact,
    );
    _selection.pick(moved);
    selectedLocation.value = moved;
    return moved;
  }

  void _retry([String? message]) {
    spotStatus.value = SpotStatus.retry;
    spotRetryMessage.value =
        message ??
        "We couldn't check this address for neighbors right now. Please "
            'try again.';
  }

  /// A goal above the neighbors found (2 a day with 1 neighbor) is off.
  bool goalAvailable(int goal) =>
      spotHomes.value <= 0 || goal <= spotHomes.value;

  void setDailyGoal(int goal) {
    if (!dailyGoals.contains(goal) || !goalAvailable(goal)) return;
    dailyGoal.value = goal;
  }

  void back() {
    if (step.value > 0) step.value--;
  }

  Future<void> signOut() => _globalAuthController.signOut();

  /// "Start praying": saves the checked address and opens the app. Never
  /// saves an address without eligible neighbors.
  Future<void> confirmLocation() async {
    if (isSubmitting.value) return;
    final location = selectedLocation.value;
    if (location == null || !spotVerified) {
      step.value = 0;
      SnackbarService.showError(
        'Home address',
        'Choose your home address and tap Continue to check it.',
      );
      return;
    }

    isSubmitting.value = true;
    try {
      final label = location.hasAddress
          ? location.address
          : location.coordinatesLabel;
      await _authService.updateLocation(
        address: label,
        latitude: location.latitude,
        longitude: location.longitude,
        searchRadiusKm: SearchRange.defaultKm,
        // "All available homes" (up to 10); changeable in Settings.
        radiusHomes: SearchRange.defaultHomes,
        dailyPrayerTarget: dailyGoal.value,
      );

      final currentUser = _globalAuthController.currentUser.value;
      if (currentUser != null) {
        _globalAuthController.updateUser(
          currentUser.copyWith(
            address: label,
            latitude: location.latitude,
            longitude: location.longitude,
            searchRadiusKm: SearchRange.defaultKm,
            radiusHomes: SearchRange.defaultHomes,
            dailyPrayerTarget: dailyGoal.value,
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
    addressController.dispose();
    super.onClose();
  }
}

/// The address check on step 0.
enum SpotStatus {
  idle,

  /// Looking up a typed address (no suggestion picked).
  resolving,

  /// Asking the server for neighbors.
  checking,

  /// Eligible neighbors found: setup may go on.
  ok,

  /// Not a full US house address.
  invalid,

  /// No eligible house within 150 m.
  noHomes,

  /// Searched to its limits (20 lookups) without finding a home.
  unconfirmed,

  /// Network, server or Melissa problem: retry (never "no homes").
  retry,

  /// 5 new addresses checked today.
  limit,
}
