import 'package:flutter/material.dart';

import '../../app/theme/tokens.dart';

/// A rounded surface. The base building block for every panel in the app.
class AppCard extends StatelessWidget {
  const AppCard({
    required this.child,
    this.padding = const EdgeInsets.all(AppSpacing.lg),
    this.color = AppColors.surface,
    this.radius = AppRadius.allLg,
    this.bordered = true,
    this.shadow = AppShadows.none,
    this.onTap,
    super.key,
  });

  final Widget child;
  final EdgeInsets padding;
  final Color color;
  final BorderRadius radius;
  final bool bordered;
  final List<BoxShadow> shadow;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final surface = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color,
        borderRadius: radius,
        border: bordered ? Border.all(color: AppColors.border) : null,
        boxShadow: shadow,
      ),
      child: child,
    );

    if (onTap == null) return surface;
    return _Pressable(onTap: onTap!, radius: radius, child: surface);
  }
}

class _Pressable extends StatefulWidget {
  const _Pressable({
    required this.child,
    required this.onTap,
    required this.radius,
  });

  final Widget child;
  final VoidCallback onTap;
  final BorderRadius radius;

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed ? 0.985 : 1,
          duration: AppMotion.fast,
          curve: AppMotion.curve,
          child: widget.child,
        ),
      ),
    );
  }
}

/// Wraps a child so it lifts slightly on pointer hover. Desktop-only affordance
/// that degrades to a plain child on touch platforms.
class HoverLift extends StatefulWidget {
  const HoverLift({required this.builder, this.offset = 3, super.key});

  final Widget Function(BuildContext context, bool hovered) builder;
  final double offset;

  @override
  State<HoverLift> createState() => _HoverLiftState();
}

class _HoverLiftState extends State<HoverLift> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedSlide(
        offset: Offset(0, _hovered ? -widget.offset / 100 : 0),
        duration: AppMotion.normal,
        curve: AppMotion.curve,
        child: widget.builder(context, _hovered),
      ),
    );
  }
}

/// Subtle top-to-bottom wash used behind hero headers.
class AppGradientHeader extends StatelessWidget {
  const AppGradientHeader({
    required this.child,
    required this.seedColor,
    this.height = 320,
    super.key,
  });

  final Widget child;
  final Color seedColor;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            seedColor.withValues(alpha: 0.45),
            AppColors.canvas.withValues(alpha: 0.0),
          ],
        ),
      ),
      child: child,
    );
  }
}
