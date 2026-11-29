import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart';
import 'package:gps_cielo/core/constants/app_colors.dart';
import 'package:gps_cielo/core/constants/app_strings.dart';
import 'package:gps_cielo/core/constants/app_typography.dart';
import 'package:gps_cielo/core/services/location_service.dart';
import 'package:gps_cielo/core/utils/prayer_day.dart';
import 'package:gps_cielo/core/utils/system_ui_config.dart';
import 'package:gps_cielo/features/auth/presentation/controllers/location_setup_controller.dart';
import 'package:gps_cielo/shared/widgets/buttons/app_primary_button.dart';
import 'package:gps_cielo/shared/widgets/inputs/address_autocomplete.dart';
import 'package:gps_cielo/shared/widgets/inputs/option_chips.dart';
import 'package:gps_cielo/shared/widgets/inputs/selected_location_note.dart';

/// First-run setup: home address (checked for neighbors), then the daily
/// goal.
/// See [LocationSetupController] for the steps.
class LocationSetupScreen extends GetView<LocationSetupController> {
  const LocationSetupScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiConfig.lightOverlay,
      child: Scaffold(
        backgroundColor: AppColors.background,
        body: GestureDetector(
          // Tap outside the field closes the keyboard and suggestions.
          onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
          behavior: HitTestBehavior.translucent,
          child: SafeArea(
            child: Obx(() {
              final step = controller.step.value;
              return Column(
                children: [
                  _TopBar(step: step),
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      child: KeyedSubtree(
                        key: ValueKey('setup-step-$step'),
                        child: step == 0
                            ? const _AddressStep()
                            : const _GoalStep(),
                      ),
                    ),
                  ),
                ],
              );
            }),
          ),
        ),
      ),
    );
  }
}

/// Back arrow, "Step N of 2" and the progress dots.
class _TopBar extends GetView<LocationSetupController> {
  const _TopBar({required this.step});

  final int step;

  @override
  Widget build(BuildContext context) {
    const total = LocationSetupController.stepCount;
    return Padding(
      padding: EdgeInsets.fromLTRB(4.w, 6.h, 16.w, 4.h),
      child: Row(
        children: [
          SizedBox(
            width: 44.r,
            height: 44.r,
            child: step == 0
                ? null
                : IconButton(
                    key: const ValueKey('setup-back'),
                    tooltip: 'Back',
                    onPressed: controller.back,
                    icon: Icon(
                      Icons.arrow_back_rounded,
                      color: AppColors.textPrimary,
                      size: 22.r,
                    ),
                  ),
          ),
          Expanded(
            child: Text(
              'Step ${step + 1} of $total',
              key: const ValueKey('setup-step-label'),
              textAlign: TextAlign.center,
              style: AppTypography.label(
                color: AppColors.textSecondary,
                fontSize: 12.5.sp,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Row(
            children: [
              for (var i = 0; i < total; i++)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  margin: EdgeInsets.only(left: 4.w),
                  width: i == step ? 18.w : 7.w,
                  height: 7.h,
                  decoration: BoxDecoration(
                    color: i <= step ? AppColors.primaryNavy : AppColors.border,
                    borderRadius: BorderRadius.circular(4.r),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A step: big title, a line under it, scrolling content and a bottom
/// area with the buttons (hidden while the keyboard is open).
class _StepLayout extends StatelessWidget {
  const _StepLayout({
    required this.title,
    required this.subtitle,
    required this.body,
    required this.actions,
  });

  final String title;
  final String subtitle;
  final List<Widget> body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    final header = [
      Text(
        title,
        style: AppTypography.heading(
          color: AppColors.textPrimary,
          fontSize: 24.sp,
          fontWeight: FontWeight.w800,
        ),
      ),
      SizedBox(height: 6.h),
      Text(
        subtitle,
        style: AppTypography.body(
          color: AppColors.textSecondary,
          fontSize: 14.sp,
          height: 1.4,
        ),
      ),
      SizedBox(height: 20.h),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.fromLTRB(20.w, 12.h, 20.w, 16.h),
            children: [...header, ...body],
          ),
        ),
        if (!keyboardOpen)
          Container(
            padding: EdgeInsets.fromLTRB(20.w, 10.h, 20.w, 12.h),
            decoration: const BoxDecoration(
              color: AppColors.surface,
              border: Border(top: BorderSide(color: AppColors.border)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: actions,
            ),
          ),
      ],
    );
  }
}

/// 1.1 Your home address: a full US house address, checked for neighbors.
class _AddressStep extends GetView<LocationSetupController> {
  const _AddressStep();

  @override
  Widget build(BuildContext context) {
    return _StepLayout(
      title: "What's your home address?",
      subtitle:
          'Enter your full US home address with the house number. We check '
          'that there are neighbors to pray for within 150 m. Only you see '
          'it.',
      body: [
        AddressAutocomplete(
          key: const ValueKey('setup-address'),
          controller: controller.addressController,
          onSelected: controller.selectSuggestion,
          fieldBuilder: (context, fieldController, focusNode) =>
              _AddressField(controller: fieldController, focusNode: focusNode),
        ),
        Obx(
          () =>
              SelectedLocationNote(location: controller.selectedLocation.value),
        ),
        Obx(() {
          final l = controller.selectedLocation.value;
          final status = controller.spotStatus.value;
          if (status == SpotStatus.retry) {
            return _CheckNote(
              key: const ValueKey('spot-retry-note'),
              icon: Icons.wifi_off_rounded,
              text: controller.spotRetryMessage.value,
              action: TextButton(
                key: const ValueKey('spot-retry'),
                onPressed: controller.continueFromAddress,
                child: const Text('Retry'),
              ),
            );
          }
          if (status == SpotStatus.noHomes) {
            return const _CheckNote(
              key: ValueKey('spot-no-homes-note'),
              icon: Icons.home_work_outlined,
              text: LocationSetupController.noNeighborsMessage,
            );
          }
          if (status == SpotStatus.unconfirmed) {
            return const _CheckNote(
              key: ValueKey('spot-unconfirmed-note'),
              icon: Icons.home_work_outlined,
              text: LocationSetupController.unconfirmedMessage,
            );
          }
          if (l != null &&
              !LocationSetupController.inUs(l.latitude, l.longitude)) {
            return const _CheckNote(
              key: ValueKey('outside-us-note'),
              icon: Icons.public_off_rounded,
              text: LocationSetupController.outsideUsMessage,
            );
          }
          if (l != null && !l.exact) {
            return const _CheckNote(
              key: ValueKey('exact-spot-note'),
              icon: Icons.home_outlined,
              text: LocationSetupController.notDetailedMessage,
            );
          }
          return const SizedBox.shrink();
        }),
        SizedBox(height: 12.h),
        Obx(
          () => OutlinedButton.icon(
            key: const ValueKey('use-current-location'),
            onPressed: controller.isLocating.value || controller.isChecking
                ? null
                : controller.useCurrentLocation,
            icon: controller.isLocating.value
                ? SizedBox(
                    width: 16.r,
                    height: 16.r,
                    child: const CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(Icons.my_location_rounded, size: 18.r),
            label: Text(
              controller.isLocating.value
                  ? 'Finding your location…'
                  : "I'm at home: use my current location",
            ),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.primaryNavy,
              minimumSize: Size.fromHeight(46.h),
              side: const BorderSide(color: AppColors.border),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12.r),
              ),
              textStyle: AppTypography.label(
                fontSize: 13.5.sp,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
        Obx(() {
          final error = controller.locationError.value;
          if (error == null) return const SizedBox.shrink();
          return _LocationErrorNote(
            error: error,
            onFix: controller.openLocationSettings,
            onRetry: controller.useCurrentLocation,
          );
        }),
      ],
      actions: [
        Obx(() {
          final checking = controller.isChecking;
          return AppPrimaryButton(
            key: const ValueKey('setup-continue'),
            label: controller.spotStatus.value == SpotStatus.checking
                ? 'Checking for neighbors…'
                : 'Continue',
            isLoading: checking,
            onPressed: controller.continueFromAddress,
          );
        }),
        Center(
          child: TextButton(
            key: const ValueKey('setup-sign-out'),
            onPressed: controller.signOut,
            child: Obx(() {
              final email = controller.accountLabel.value;
              return Text(
                email.isEmpty
                    ? 'Not you? Sign out'
                    : 'Signed in as $email · Sign out',
                textAlign: TextAlign.center,
                style: AppTypography.label(
                  color: AppColors.textSecondary,
                  fontSize: 12.sp,
                  fontWeight: FontWeight.w600,
                ),
              );
            }),
          ),
        ),
      ],
    );
  }
}

/// 1.2 How many neighbors a day? Then "Start praying" saves and opens the app.
class _GoalStep extends GetView<LocationSetupController> {
  const _GoalStep();

  @override
  Widget build(BuildContext context) {
    return _StepLayout(
      title: 'How many neighbors a day?',
      subtitle:
          'Pray for up to ${PrayerDay.dailyLimit} neighbors each day. When '
          'you have prayed for all of them, a new round starts.',
      body: [
        Obx(() {
          final n = controller.spotHomes.value;
          if (n <= 0) return const SizedBox.shrink();
          return Padding(
            padding: EdgeInsets.only(bottom: 16.h),
            child: _CheckNote(
              key: const ValueKey('spot-found-note'),
              icon: Icons.check_circle_rounded,
              iconColor: AppColors.success,
              text:
                  'We found $n ${n == 1 ? 'neighbor' : 'neighbors'} within '
                  '150 m of your home.',
            ),
          );
        }),
        Obx(
          () => OptionChips(
            options: LocationSetupController.dailyGoals,
            selected: controller.dailyGoal.value,
            caption: 'a day',
            keyPrefix: 'goal',
            onSelected: controller.setDailyGoal,
          ),
        ),
        SizedBox(height: 14.h),
        Obx(() {
          final text = roundLengthText(
            controller.spotHomes.value,
            controller.dailyGoal.value,
          );
          return text == null
              ? const SizedBox.shrink()
              : GoalNote(key: const ValueKey('cycle-days'), text: text);
        }),
        SizedBox(height: 16.h),
        Text(
          'You can change your daily goal later in Profile.',
          style: AppTypography.body(
            color: AppColors.textMuted,
            fontSize: 12.sp,
          ),
        ),
      ],
      actions: [
        const _FixedLocationNote(),
        Obx(
          () => AppPrimaryButton(
            key: const ValueKey('confirm-home'),
            label: 'Start praying',
            isLoading: controller.isSubmitting.value,
            onPressed: controller.confirmLocation,
          ),
        ),
      ],
    );
  }
}

class _AddressField extends StatelessWidget {
  const _AddressField({required this.controller, required this.focusNode});

  final TextEditingController controller;
  final FocusNode focusNode;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([controller, focusNode]),
      builder: (context, _) {
        final focused = focusNode.hasFocus;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          decoration: BoxDecoration(
            color: AppColors.inputSurface,
            borderRadius: BorderRadius.circular(12.r),
            border: Border.all(
              color: focused ? AppColors.primaryNavy : AppColors.border,
              width: focused ? 1.4 : 1,
            ),
          ),
          padding: EdgeInsets.only(left: 12.w),
          child: Row(
            children: [
              Icon(
                Icons.search_rounded,
                color: AppColors.textSecondary,
                size: 20.r,
              ),
              SizedBox(width: 8.w),
              Expanded(
                child: TextField(
                  controller: controller,
                  focusNode: focusNode,
                  textInputAction: TextInputAction.search,
                  textCapitalization: TextCapitalization.words,
                  style: AppTypography.label(
                    color: AppColors.textPrimary,
                    fontSize: 14.sp,
                    fontWeight: FontWeight.w600,
                  ),
                  decoration: InputDecoration(
                    hintText: 'e.g. 123 Main St, Paterson, NJ 07505',
                    hintStyle: AppTypography.body(
                      color: AppColors.textSecondary,
                      fontSize: 13.5.sp,
                    ),
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(vertical: 14.h),
                  ),
                ),
              ),
              if (controller.text.isNotEmpty)
                IconButton(
                  key: const ValueKey('clear-address'),
                  tooltip: 'Clear',
                  onPressed: () {
                    controller.clear();
                    focusNode.requestFocus();
                  },
                  icon: Icon(
                    Icons.close_rounded,
                    size: 18.r,
                    color: AppColors.textSecondary,
                  ),
                )
              else
                SizedBox(width: 12.w),
            ],
          ),
        );
      },
    );
  }
}

class _LocationErrorNote extends StatelessWidget {
  const _LocationErrorNote({
    required this.error,
    required this.onFix,
    required this.onRetry,
  });

  final LocationException error;
  final VoidCallback onFix;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final needsSettings =
        error.reason == LocationFailure.servicesDisabled ||
        error.reason == LocationFailure.permissionDeniedForever;
    return Container(
      key: const ValueKey('location-error'),
      margin: EdgeInsets.only(top: 10.h),
      padding: EdgeInsets.all(12.r),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12.r),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.location_off_outlined,
            size: 18.r,
            color: AppColors.danger,
          ),
          SizedBox(width: 8.w),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  error.message,
                  style: AppTypography.body(
                    color: AppColors.textPrimary,
                    fontSize: 12.5.sp,
                    height: 1.35,
                  ),
                ),
                SizedBox(height: 4.h),
                Text(
                  'You can also type your address above.',
                  style: AppTypography.body(
                    color: AppColors.textSecondary,
                    fontSize: 12.sp,
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: needsSettings ? onFix : onRetry,
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      foregroundColor: AppColors.primaryNavy,
                    ),
                    child: Text(needsSettings ? 'Open settings' : 'Try again'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Shown above the final confirmation: the primary location is chosen once
/// (blueprint §2.1); later corrections go through support.
class _FixedLocationNote extends StatelessWidget {
  const _FixedLocationNote();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: 10.h),
      child: Row(
        key: const ValueKey('fixed-location-note'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.info_outline_rounded,
            size: 16.r,
            color: AppColors.textSecondary,
          ),
          SizedBox(width: 6.w),
          Expanded(
            child: Text(
              AppStrings.primaryLocationSetupNote,
              style: AppTypography.body(
                color: AppColors.textSecondary,
                fontSize: 12.sp,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One line about the address check (with an optional action).
class _CheckNote extends StatelessWidget {
  const _CheckNote({
    required this.icon,
    required this.text,
    this.iconColor = const Color(0xFF9A6B00),
    this.action,
    super.key,
  });

  final IconData icon;
  final String text;
  final Color iconColor;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: EdgeInsets.only(top: 10.h),
      padding: EdgeInsets.all(10.r),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12.r),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18.r, color: iconColor),
          SizedBox(width: 8.w),
          Expanded(
            child: Text(
              text,
              style: AppTypography.body(
                color: AppColors.textPrimary,
                fontSize: 12.5.sp,
              ),
            ),
          ),
          ?action,
        ],
      ),
    );
  }
}
