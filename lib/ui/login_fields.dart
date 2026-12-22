import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import 'ios27/icons.dart';

/// 两个登录页共用控件，保持原有 ListView 的布局、焦点和滚动行为。
List<Widget> passwordLoginFields({
  required TextEditingController password,
  required String passwordHint,
  required bool obscure,
  required VoidCallback toggleVisibility,
  required bool busy,
  required VoidCallback onSubmit,
  required String? error,
  required String? status,
}) => [
  Text('密码', style: T.caption),
  const SizedBox(height: 6),
  TextField(
    controller: password,
    obscureText: obscure,
    autocorrect: false,
    enableSuggestions: false,
    enabled: !busy,
    onSubmitted: (_) => onSubmit(),
    decoration: loginInputDecoration(
      passwordHint,
      suffix: IconButton(
        icon: Icon(
          obscure
              ? IosIcons.visibility_off_outlined
              : IosIcons.visibility_outlined,
          size: 19,
          color: AppColors.inkSoft,
        ),
        onPressed: toggleVisibility,
      ),
    ),
    style: const TextStyle(fontSize: 15),
  ),
  if (error != null) ...[
    const SizedBox(height: 14),
    loginNotice(
      icon: IosIcons.error_outline_rounded,
      title: '登录没成功',
      body: error,
      warn: true,
    ),
  ],
  if (status != null) ...[
    const SizedBox(height: 14),
    Text(status, style: T.caption),
  ],
  const SizedBox(height: 22),
  SizedBox(
    height: 48,
    width: double.infinity,
    child: FilledButton(
      onPressed: busy ? null : onSubmit,
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.accent,
        shape: Ios27Radii.shape(Ios27Radii.pill),
      ),
      child: busy
          ? SizedBox(
              width: 19,
              height: 19,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                valueColor: AlwaysStoppedAnimation(AppColors.bg),
              ),
            )
          : Text(
              '登录',
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
    ),
  ),
];

InputDecoration loginInputDecoration(String hint, {Widget? suffix}) =>
    InputDecoration(
      hintText: hint,
      suffixIcon: suffix,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      filled: true,
      fillColor: AppColors.surface,
      border: OutlineInputBorder(
        borderRadius: Ios27Radii.radius(Ios27Radii.sm),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: Ios27Radii.radius(Ios27Radii.sm),
        borderSide: BorderSide(color: AppColors.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: Ios27Radii.radius(Ios27Radii.sm),
        borderSide: BorderSide(color: AppColors.accent, width: 1.4),
      ),
    );

Widget loginNotice({
  required IconData icon,
  required String title,
  required String body,
  bool warn = false,
}) => Container(
  padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
  decoration: BoxDecoration(
    color: AppColors.surface,
    borderRadius: Ios27Radii.radius(Ios27Radii.sm),
    border: Border.all(
      color: warn ? AppColors.danger.withValues(alpha: 0.35) : AppColors.line,
    ),
  ),
  child: Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(icon, size: 18, color: warn ? AppColors.danger : AppColors.accent),
      const SizedBox(width: 10),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: warn ? AppColors.danger : AppColors.ink,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              body,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.5,
                color: AppColors.inkSoft,
              ),
            ),
          ],
        ),
      ),
    ],
  ),
);
