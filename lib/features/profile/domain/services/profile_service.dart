import 'dart:convert';

import 'package:get/get.dart';
import 'package:gps_cielo/core/data/user_repository.dart';
import 'package:gps_cielo/core/models/user_model.dart';
import 'package:gps_cielo/core/models/household_model.dart';
import 'package:gps_cielo/core/services/household_store.dart';
import 'package:gps_cielo/core/utils/firebase_error_mapper.dart';
import 'package:gps_cielo/features/auth/data/repositories/auth_repository.dart';

class ProfileService {
  final UserRepository _userRepository;
  final AuthRepository _authRepository;
  final HouseholdStore _store;

  ProfileService(this._userRepository, this._authRepository, this._store);

  RxInt get homesPrayed => _store.prayedCount;

  /// "My neighborhood" around the saved home (what Home and the Prayer List
  /// show), for the real number of homes in Settings.
  RxList<HouseholdModel> get neighborhood => _store.homeHouseholds;

  RxInt get visitsMade => _store.visitedCount;

  /// Lifetime prayers over every round (prayer history).
  RxInt get prayersOffered => _store.prayersOffered;

  // No updateAddress: the primary location is set once at signup and
  // corrected only by support (blueprint §2.1, functions/src/location.js).

  /// Saves the daily target, the default number of households and the
  /// search range in km.
  Future<void> updatePrayerPreferences(
    String uid, {
    required int dailyTarget,
    required int radiusHomes,
    required double searchRadiusKm,
  }) {
    return _userRepository.updateFields(uid, {
      'dailyPrayerTarget': dailyTarget,
      'radiusHomes': radiusHomes,
      'searchRadiusKm': searchRadiusKm,
    });
  }

  /// Saves name and church. The email is the sign-in identity and is not
  /// editable from the profile.
  Future<void> updateProfileInfo({
    required UserModel user,
    required String fullName,
    required String churchAffiliation,
  }) async {
    await _userRepository.updateFields(user.id, {
      'fullName': fullName,
      'churchAffiliation': churchAffiliation,
    });
    await _authRepository.updateDisplayName(fullName);
  }

  /// Largest encoded photo accepted (Firestore documents are capped at 1 MiB).
  static const int maxAvatarBytes = 200 * 1024;

  /// Stores [jpegBytes] on the profile and returns the base64 string.
  Future<String> saveAvatar(String uid, List<int> jpegBytes) async {
    final encoded = base64Encode(jpegBytes);
    if (encoded.length > maxAvatarBytes) {
      throw const AppException(
        'That photo is too large. Please choose another.',
      );
    }
    await _userRepository.saveAvatar(uid, encoded);
    return encoded;
  }

  /// Saves a Contact Support ticket; returns its id.
  Future<String> sendSupportMessage(UserModel user, String message) {
    return _userRepository.sendSupportTicket(
      uid: user.id,
      email: user.email,
      name: user.fullName,
      phone: user.phone,
      message: message,
      platform: GetPlatform.isIOS
          ? 'ios'
          : (GetPlatform.isAndroid ? 'android' : null),
    );
  }

  /// Delivery states of a ticket's email, as the server records them.
  Stream<String> watchSupportDelivery(String ticketId) =>
      _userRepository.watchSupportDelivery(ticketId);
}
