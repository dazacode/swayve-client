import 'package:flutter/cupertino.dart' show cupertinoTextSelectionControls;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme/platform.dart';
import '../../app/theme/tokens.dart';

/// Standard text field. Used for manual pairing entry and settings.
class AppTextField extends StatelessWidget {
  const AppTextField({
    this.controller,
    this.hint,
    this.label,
    this.onChanged,
    this.onSubmitted,
    this.keyboardType,
    this.inputFormatters,
    this.autofocus = false,
    this.errorText,
    this.prefixIcon,
    super.key,
  });

  final TextEditingController? controller;
  final String? hint;
  final String? label;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final TextInputType? keyboardType;
  final List<TextInputFormatter>? inputFormatters;
  final bool autofocus;
  final String? errorText;
  final IconData? prefixIcon;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label != null) ...[
          Text(label!, style: AppText.caption),
          const SizedBox(height: AppSpacing.sm),
        ],
        Container(
          decoration: BoxDecoration(
            color: AppColors.surfaceHigh,
            borderRadius: AppRadius.allMd,
            border: Border.all(
              color: errorText != null ? AppColors.danger : AppColors.border,
            ),
          ),
          child: Row(
            children: [
              if (prefixIcon != null)
                Padding(
                  padding: const EdgeInsets.only(left: AppSpacing.md),
                  child: Icon(prefixIcon, size: 18, color: AppColors.textTertiary),
                ),
              Expanded(
                child: TextField(
                  controller: controller,
                  onChanged: onChanged,
                  onSubmitted: onSubmitted,
                  keyboardType: keyboardType,
                  inputFormatters: inputFormatters,
                  autofocus: autofocus,
                  style: AppText.body,
                  cursorColor: AppColors.accent,
                  // iOS draws a rounded cursor and puts the magnifier and
                  // handles in different places; `cupertino` selection
                  // controls bring all of that with them.
                  cursorRadius: AppPlatform.isCupertino
                      ? const Radius.circular(2)
                      : null,
                  selectionControls: AppPlatform.isCupertino
                      ? cupertinoTextSelectionControls
                      : null,
                  decoration: InputDecoration(
                    hintText: hint,
                    hintStyle: AppText.body.copyWith(color: AppColors.textTertiary),
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                      vertical: AppSpacing.md,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (errorText != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(errorText!, style: AppText.caption.copyWith(color: AppColors.danger)),
        ],
      ],
    );
  }
}

/// Pill-shaped search field used by the search screen and library toolbars.
class AppSearchField extends StatelessWidget {
  const AppSearchField({
    required this.controller,
    required this.onChanged,
    this.onSubmitted,
    this.hint = 'Songs, albums, artists',
    this.autofocus = false,
    super.key,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  /// Fired when the keyboard's search key is pressed — the moment a query is
  /// deliberate rather than half-typed.
  final ValueChanged<String>? onSubmitted;
  final String hint;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: AppColors.surfaceHigh,
        // Matches the design system's `InputDecorationTheme`, which is 6pt. A
        // fully rounded search field is the 2021 default rather than a decision,
        // and it disagreed with every other input in the app.
        borderRadius: AppRadius.allXs,
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          const SizedBox(width: AppSpacing.lg),
          const Icon(Icons.search_rounded, size: 19, color: AppColors.textTertiary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: TextField(
              controller: controller,
              onChanged: onChanged,
              onSubmitted: onSubmitted,
              autofocus: autofocus,
              style: AppText.body,
              textInputAction: TextInputAction.search,
              cursorColor: AppColors.accent,
              cursorRadius:
                  AppPlatform.isCupertino ? const Radius.circular(2) : null,
              selectionControls: AppPlatform.isCupertino
                  ? cupertinoTextSelectionControls
                  : null,
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: AppText.body.copyWith(color: AppColors.textTertiary),
                border: InputBorder.none,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            builder: (context, value, _) {
              if (value.text.isEmpty) return const SizedBox(width: AppSpacing.lg);
              return GestureDetector(
                onTap: () {
                  controller.clear();
                  onChanged('');
                },
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: AppSpacing.md),
                  child: Icon(Icons.close_rounded,
                      size: 18, color: AppColors.textTertiary),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}
