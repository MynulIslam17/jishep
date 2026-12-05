import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gps_cielo/core/utils/show_snackbar.dart';
import 'package:gps_cielo/features/profile/presentation/controllers/profile_controller.dart';
import 'package:gps_cielo/features/legal/legal_info.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:gps_cielo/core/constants/app_colors.dart';
import 'package:gps_cielo/core/constants/app_typography.dart';
import 'package:gps_cielo/shared/widgets/buttons/app_primary_button.dart';

class ProfileContactSupportBottomSheet extends StatefulWidget {
  /// Saves the message as a support ticket (see ProfileController).
  final Future<SupportResult> Function(String message) onSendMessage;

  const ProfileContactSupportBottomSheet({
    required this.onSendMessage,
    super.key,
  });

  static void show(
    BuildContext context, {
    required Future<SupportResult> Function(String message) onSendMessage,
  }) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) =>
          ProfileContactSupportBottomSheet(onSendMessage: onSendMessage),
    );
  }

  @override
  State<ProfileContactSupportBottomSheet> createState() =>
      _ProfileContactSupportBottomSheetState();
}

class _ProfileContactSupportBottomSheetState
    extends State<ProfileContactSupportBottomSheet> {
  final _message = TextEditingController();
  bool _sending = false;
  SupportResult? _result;
  String? _error;

  static const _min = ProfileController.supportMinLength;
  static const _max = ProfileController.supportMaxLength;

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_sending) return;
    final text = _message.text.trim();
    if (text.length < _min) {
      setState(() => _error = 'Please write at least $_min characters.');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _sending = true;
      _error = null;
    });
    final result = await widget.onSendMessage(text);
    if (!mounted) return;
    setState(() {
      _sending = false;
      if (result.saved) {
        _result = result;
      } else {
        _error = result.message;
      }
    });
  }

  Future<void> _copyEmail() async {
    await Clipboard.setData(const ClipboardData(text: LegalInfo.contactEmail));
    SnackbarService.showSuccess('Email copied', LegalInfo.contactEmail);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24.r)),
        ),
        padding: EdgeInsets.fromLTRB(20.w, 12.h, 20.w, 28.h),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildModalHandle(),
              SizedBox(height: 12.h),
              _buildModalHeader(context, title: 'Contact support'),
              SizedBox(height: 12.h),
              const Divider(color: AppColors.border, height: 1),
              SizedBox(height: 16.h),
              if (_result != null)
                _buildResult(_result!)
              else
                ..._buildForm(),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildForm() {
    return [
      Center(
        child: Container(
          width: 64.r,
          height: 64.r,
          decoration: const BoxDecoration(
            color: Color(0xFFE8EFF7),
            shape: BoxShape.circle,
          ),
          child: Icon(
            Icons.support_agent_rounded,
            size: 36.r,
            color: AppColors.primaryNavy,
          ),
        ),
      ),
      SizedBox(height: 12.h),
      Center(
        child: Text(
          'How can we help?',
          style: AppTypography.heading(
            color: AppColors.primaryNavy,
            fontSize: 18.sp,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
      SizedBox(height: 4.h),
      Center(
        child: Text(
          'Your message goes to the church office, who will reply to the '
          'email on your account.',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: const Color(0xFF64748B),
            fontSize: 12.5.sp,
            height: 1.35,
          ),
        ),
      ),
      SizedBox(height: 16.h),
      Container(
        padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 8.h),
        decoration: BoxDecoration(
          color: const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(12.r),
          border: Border.all(
            color: _error != null
                ? const Color(0xFFDC2626)
                : const Color(0xFFE2E8F0),
          ),
        ),
        child: TextField(
          key: const ValueKey('support-message'),
          controller: _message,
          enabled: !_sending,
          minLines: 4,
          maxLines: 8,
          maxLength: _max,
          textCapitalization: TextCapitalization.sentences,
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
          style: TextStyle(color: AppColors.textPrimary, fontSize: 13.5.sp),
          decoration: const InputDecoration(
            hintText: 'Describe your question or the problem you see...',
            hintStyle: TextStyle(color: Color(0xFF94A3B8)),
            border: InputBorder.none,
            isDense: true,
            contentPadding: EdgeInsets.zero,
          ),
        ),
      ),
      if (_error != null) ...[
        SizedBox(height: 6.h),
        Text(
          _error!,
          key: const ValueKey('support-error'),
          style: TextStyle(color: const Color(0xFFDC2626), fontSize: 12.sp),
        ),
      ],
      SizedBox(height: 16.h),
      AppPrimaryButton(
        label: _sending ? 'Sending…' : 'Send Message',
        onPressed: _sending ? null : _send,
      ),
      SizedBox(height: 14.h),
      InkWell(
        key: const ValueKey('support-copy-email'),
        borderRadius: BorderRadius.circular(12.r),
        onTap: _copyEmail,
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 6.h),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.mail_outline_rounded,
                size: 18.r,
                color: const Color(0xFF2E7D32),
              ),
              SizedBox(width: 8.w),
              Flexible(
                child: Text(
                  'Or email ${LegalInfo.contactEmail}',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 12.5.sp,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              SizedBox(width: 6.w),
              Icon(
                Icons.copy_rounded,
                size: 15.r,
                color: const Color(0xFF64748B),
              ),
            ],
          ),
        ),
      ),
    ];
  }

  Widget _buildResult(SupportResult result) {
    final sent = result.outcome == SupportOutcome.sent;
    return Column(
      key: ValueKey(sent ? 'support-sent' : 'support-saved'),
      children: [
        Icon(
          sent ? Icons.mark_email_read_rounded : Icons.schedule_send_rounded,
          size: 48.r,
          color: sent ? const Color(0xFF2E7D32) : AppColors.primaryNavy,
        ),
        SizedBox(height: 12.h),
        Text(
          sent ? 'Message sent' : 'Message received',
          style: AppTypography.heading(
            color: AppColors.primaryNavy,
            fontSize: 18.sp,
            fontWeight: FontWeight.w800,
          ),
        ),
        SizedBox(height: 6.h),
        Text(
          result.message,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: const Color(0xFF64748B),
            fontSize: 12.5.sp,
            height: 1.4,
          ),
        ),
        SizedBox(height: 20.h),
        AppPrimaryButton(
          label: 'Done',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }

  Widget _buildModalHandle() {
    return Center(
      child: Container(
        width: 40.w,
        height: 4.h,
        decoration: BoxDecoration(
          color: const Color(0xFFCBD5E1),
          borderRadius: BorderRadius.circular(2.r),
        ),
      ),
    );
  }

  Widget _buildModalHeader(BuildContext context, {required String title}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          title,
          style: AppTypography.heading(
            color: AppColors.primaryNavy,
            fontSize: 18.sp,
            fontWeight: FontWeight.w800,
          ),
        ),
        GestureDetector(
          onTap: () => Navigator.of(context).pop(),
          child: Container(
            width: 32.r,
            height: 32.r,
            decoration: const BoxDecoration(
              color: Color(0xFFF1F5F9),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.close_rounded,
              size: 18.r,
              color: const Color(0xFF64748B),
            ),
          ),
        ),
      ],
    );
  }
}
