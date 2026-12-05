import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:gps_cielo/features/legal/legal_info.dart';
import 'package:gps_cielo/core/data/user_repository.dart';
import 'package:gps_cielo/core/models/user_model.dart';
import 'package:gps_cielo/core/utils/firebase_error_mapper.dart';
import 'package:gps_cielo/core/utils/show_snackbar.dart';
import 'package:gps_cielo/core/utils/validators.dart';
import 'package:gps_cielo/features/auth/data/repositories/auth_repository.dart';
import 'package:gps_cielo/features/auth/domain/services/auth_service.dart';
import 'package:gps_cielo/features/auth/presentation/controllers/auth_controller.dart';
import 'package:gps_cielo/routes/app_routes.dart';
import 'package:gps_cielo/features/profile/domain/services/profile_service.dart';
import 'package:image_picker/image_picker.dart';
import 'package:gps_cielo/core/utils/search_range.dart';

class ProfileController extends GetxController {
  final ProfileService _service;
  final AuthController _authController;

  ProfileController(this._service, this._authController);

  final user = Rxn<UserModel>();
  final isLoading = false.obs;
  final isUploadingAvatar = false.obs;

  /// Phone being added in Edit Profile (E.164) and its SMS send state.
  final pendingPhone = ''.obs;
  final phoneController = TextEditingController();
  final isSendingPhoneCode = false.obs;
  final selectedPrayerTarget = 5.obs;

  /// Lifetime prayers over every round, for "My impact".
  final prayersOffered = 0.obs;

  /// Homes that exist around the saved home (at most 10; 0 while not
  /// known): the "Homes in my neighborhood" choices follow it.
  final availableHomes = 0.obs;

  /// The daily goal really used (never more than the homes there are).
  int get dailyGoal => SearchRange.effectiveGoal(
    user.value?.dailyPrayerTarget,
    neighborhoodHomes,
  );

  /// Homes really in the neighborhood with the saved setting.
  int get neighborhoodHomes =>
      SearchRange.effectiveHomes(user.value?.radiusHomes, availableHomes.value);

  final List<Worker> _workers = [];

  @override
  void onInit() {
    super.onInit();
    loadProfile();
    _workers.addAll([
      ever(_authController.currentUser, (_) => loadProfile()),
      ever(_service.homesPrayed, (_) => loadProfile()),
      ever(_service.visitsMade, (_) => loadProfile()),
      ever(_service.prayersOffered, (_) => loadProfile()),
      ever(_service.availableHomes, (int n) => availableHomes.value = n),
    ]);
    availableHomes.value = _service.availableHomes.value;
  }

  /// Combines the live Firestore profile with the household stats.
  void loadProfile() {
    final current = _authController.currentUser.value;
    if (current == null) {
      user.value = null;
      return;
    }
    prayersOffered.value = _service.prayersOffered.value;
    user.value = current.copyWith(
      homesPrayed: _service.homesPrayed.value,
      visitsMade: _service.visitsMade.value,
    );
    selectedPrayerTarget.value = current.dailyPrayerTarget;
  }

  Future<void> updatePrayerPreferences(
    int target,
    int radiusHomes,
    double rangeKm,
  ) async {
    final current = _authController.currentUser.value;
    if (current == null) return;
    if (target == current.dailyPrayerTarget &&
        radiusHomes == current.radiusHomes &&
        rangeKm == current.searchRadiusKm) {
      return;
    }

    selectedPrayerTarget.value = target;
    isLoading.value = true;
    try {
      _authController.updateUser(
        current.copyWith(
          dailyPrayerTarget: target,
          radiusHomes: radiusHomes,
          searchRadiusKm: rangeKm,
        ),
      );
      await _service.updatePrayerPreferences(
        current.id,
        dailyTarget: target,
        radiusHomes: radiusHomes,
        searchRadiusKm: rangeKm,
      );
      SnackbarService.showSuccess(
        'Preferences Saved',
        '$target households/day · '
            '${SearchRange.neighborhoodSummary(radiusHomes, rangeKm)}.',
      );
    } catch (error) {
      _authController.updateUser(current);
      SnackbarService.showError(
        'Preferences Not Saved',
        FirebaseErrorMapper.message(error),
      );
    } finally {
      isLoading.value = false;
    }
  }

  Future<bool> updateProfileInfo({
    required String fullName,
    required String churchAffiliation,
  }) async {
    final current = _authController.currentUser.value;
    if (current == null) return false;

    final validationError = AppValidator.name(fullName);
    if (validationError != null) {
      SnackbarService.showError('Validation Error', validationError);
      return false;
    }

    isLoading.value = true;
    try {
      await _service.updateProfileInfo(
        user: current,
        fullName: fullName.trim(),
        churchAffiliation: churchAffiliation.trim(),
      );
      _authController.updateUser(
        current.copyWith(
          fullName: fullName.trim(),
          churchAffiliation: churchAffiliation.trim(),
        ),
      );

      SnackbarService.showSuccess(
        'Profile Updated',
        'Changes saved successfully.',
      );
      return true;
    } catch (error) {
      SnackbarService.showError(
        'Profile Not Saved',
        FirebaseErrorMapper.message(error),
      );
      return false;
    } finally {
      isLoading.value = false;
    }
  }

  Future<void> pickAndUploadAvatar() async {
    final current = _authController.currentUser.value;
    if (current == null || isUploadingAvatar.value) return;

    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      maxWidth: 256,
      maxHeight: 256,
      imageQuality: 70,
    );
    if (picked == null) return;

    isUploadingAvatar.value = true;
    try {
      final encoded = await _service.saveAvatar(
        current.id,
        await picked.readAsBytes(),
      );
      _authController.updateUser(current.copyWith(avatarBase64: encoded));
      SnackbarService.showSuccess(
        'Photo Updated',
        'Your profile photo has been saved.',
      );
    } catch (error) {
      SnackbarService.showError(
        'Upload Failed',
        FirebaseErrorMapper.message(error),
      );
    } finally {
      isUploadingAvatar.value = false;
    }
  }

  /// Shortest and longest Contact Support message (same as the server).
  static const int supportMinLength = 10;
  static const int supportMaxLength = 5000;

  /// Saves the message as a support ticket, then waits briefly for the
  /// server to report whether the email reached the office. "Sent" is
  /// said only when the server confirms the email was accepted; otherwise
  /// the ticket is saved and the server keeps retrying.
  Future<SupportResult> sendSupportMessage(String message) async {
    final current = _authController.currentUser.value;
    final text = message.trim();
    if (current == null) {
      return const SupportResult(
        SupportOutcome.failed,
        'Please sign in again to contact support.',
      );
    }
    if (text.length < supportMinLength) {
      return const SupportResult(
        SupportOutcome.invalid,
        'Please write at least $supportMinLength characters.',
      );
    }
    final String ticketId;
    try {
      ticketId = await _service.sendSupportMessage(
        current,
        text.length > supportMaxLength
            ? text.substring(0, supportMaxLength)
            : text,
      );
    } on SupportLimitException catch (e) {
      return SupportResult(SupportOutcome.limited, e.message);
    } catch (error) {
      return SupportResult(
        SupportOutcome.failed,
        'Your message was not sent. ${FirebaseErrorMapper.message(error)}',
      );
    }
    final ref = ticketId.substring(0, 6).toUpperCase();
    final status = await _deliveryStatus(ticketId);
    if (status == 'sent') {
      return SupportResult(
        SupportOutcome.sent,
        'Your message (ticket $ref) was emailed to ${LegalInfo.contactEmail}. '
        'The office will reply to your email.',
        ticket: ref,
      );
    }
    return SupportResult(
      SupportOutcome.saved,
      'Your message is saved (ticket $ref). It will be emailed to '
      '${LegalInfo.contactEmail} automatically; you do not need to send it '
      'again.',
      ticket: ref,
    );
  }

  /// The server's delivery state within [wait] (`pending` when unknown).
  Future<String> _deliveryStatus(
    String ticketId, {
    Duration wait = const Duration(seconds: 15),
  }) async {
    var last = 'pending';
    try {
      await for (final s
          in _service
              .watchSupportDelivery(ticketId)
              .timeout(wait, onTimeout: (sink) => sink.close())) {
        last = s;
        if (s == 'sent' || s == 'gave_up') break;
      }
    } catch (_) {
      // The ticket is saved; delivery is the server's job.
    }
    return last;
  }

  /// Sends an SMS code to [pendingPhone] and opens the code screen. Once
  /// verified, the number is linked to the account for phone sign-in.
  Future<void> verifyPendingPhone(String typedNumber) async {
    if (isSendingPhoneCode.value) return;
    final phone = pendingPhone.value.trim();
    final error = AppValidator.phone(typedNumber);
    if (error != null || phone.isEmpty) {
      SnackbarService.showError(
        'Phone Number',
        error ?? 'Please enter your phone number',
      );
      return;
    }

    isSendingPhoneCode.value = true;
    try {
      final result = await _authController.sendPhoneCode(phone);
      switch (result) {
        case SmsCodeSent(:final verificationId, :final resendToken):
          Get.toNamed(
            AppRoutes.otpVerification,
            arguments: {
              'phone': phone,
              'purpose': OtpPurpose.addPhone,
              'verificationId': verificationId,
              'resendToken': resendToken,
            },
          );
        case SmsAutoVerified(:final credential):
          await _authController.completePhoneVerification(
            purpose: OtpPurpose.addPhone,
            credential: credential,
            phone: phone,
          );
      }
    } catch (error) {
      SnackbarService.showError(
        'Code Not Sent',
        FirebaseErrorMapper.message(error),
      );
    } finally {
      isSendingPhoneCode.value = false;
    }
  }

  Future<void> signOut() => _authController.signOut();

  bool get accountUsesPassword => _authController.accountUsesPassword;

  String? get deletionConfirmationLabel =>
      _authController.deletionConfirmationLabel;

  /// Returns true when the account was deleted. Shows a message when the
  /// user cancelled the confirmation or the deletion failed.
  Future<bool> deleteAccount({String? password}) async {
    try {
      final deleted = await _authController.deleteAccount(password: password);
      if (!deleted) {
        final via = deletionConfirmationLabel;
        SnackbarService.showInfo(
          'Account Not Deleted',
          via == null
              ? 'Deletion was cancelled.'
              : 'Confirm with your $via account to delete it.',
        );
      }
      return deleted;
    } catch (error) {
      SnackbarService.showError(
        'Could Not Delete Account',
        FirebaseErrorMapper.message(error),
      );
      return false;
    }
  }

  /// Call after the delete dialog has closed.
  void finishAccountDeletion() => _authController.finishAccountDeletion();

  @override
  void onClose() {
    for (final worker in _workers) {
      worker.dispose();
    }
    phoneController.dispose();
    super.onClose();
  }
}

enum SupportOutcome { sent, saved, limited, invalid, failed }

/// What happened to a Contact Support message (shown in the sheet).
class SupportResult {
  const SupportResult(this.outcome, this.message, {this.ticket});

  final SupportOutcome outcome;
  final String message;
  final String? ticket;

  /// The ticket is stored (emailed now or by the server's retries).
  bool get saved =>
      outcome == SupportOutcome.sent || outcome == SupportOutcome.saved;
}
