import 'package:material_ui/material_ui.dart';

import '../theme/music_theme.dart';
import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';
import '../tokens/app_type.dart';
import 'pressable.dart';

/// The place technical detail is allowed to live.
///
/// §46 is a rule about *default visibility*, not about deletion. An IP address,
/// a port, a protocol version, a bundle identifier and a full filesystem path
/// are all genuinely useful when something has gone wrong, and all actively
/// harmful sitting on a screen someone opened to check whether their music had
/// copied across. This is the seam between those two audiences.
///
/// Collapsed by default, labelled plainly, and one tap from open. Anything put
/// behind it must still be reachable — if a value is worth hiding it is worth
/// keeping.
class AdvancedDisclosure extends StatefulWidget {
  const AdvancedDisclosure({
    required this.children,
    this.label = 'Advanced',
    this.initiallyOpen = false,
    super.key,
  });

  final List<Widget> children;
  final String label;

  /// Opens on first build. Used when the section is the only way forward — the
  /// manual pairing fields with nothing pre-filled, for instance.
  final bool initiallyOpen;

  @override
  State<AdvancedDisclosure> createState() => AdvancedDisclosureState();
}

class AdvancedDisclosureState extends State<AdvancedDisclosure> {
  late bool _open = widget.initiallyOpen;

  /// Lets a caller force the section open — a validation failure that can only
  /// be fixed by a field inside it should not leave the user hunting for the
  /// field.
  void open() {
    if (!_open) setState(() => _open = true);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          label: widget.label,
          excludeSemantics: true,
          // A row of eleven-point uppercase type is the smallest thing in the
          // product anybody is asked to press, so it is also the one that most
          // needs to answer — see [Pressable]. The toggle clicks rather than
          // taps: opening a drawer is a state somebody set, not a place they
          // went.
          child: Pressable(
            onTap: () => setState(() => _open = !_open),
            haptic: PressHaptic.toggle,
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpace.xxs,
              vertical: AppSpace.xs,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedRotation(
                  turns: _open ? 0.25 : 0,
                  duration: AppMotion.of(context, AppMotion.fast),
                  curve: AppMotion.curve,
                  child: Icon(
                    Icons.chevron_right_rounded,
                    size: 16,
                    color: context.music.textDisabled,
                  ),
                ),
                const SizedBox(width: AppSpace.xxs),
                Text(
                  widget.label.toUpperCase(),
                  style: AppType.utility.copyWith(
                    color: context.music.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
        // AnimatedSize rather than a cross-fade: the section pushes what is
        // under it down, and seeing that happen is what makes it read as the
        // same page rather than as a dialog that appeared.
        AnimatedSize(
          duration: AppMotion.of(context, AppMotion.fast),
          curve: AppMotion.curve,
          alignment: Alignment.topLeft,
          child: _open
              ? Padding(
                  padding: const EdgeInsets.only(
                    left: AppSpace.md,
                    top: AppSpace.xs,
                    bottom: AppSpace.xs,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: widget.children,
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

/// One `label: value` line of technical detail.
///
/// The value is set in the mono voice and is selectable, because the entire
/// reason someone opened an Advanced section is to read a number off it — and
/// usually to type it somewhere else or paste it into a bug report.
class DetailRow extends StatelessWidget {
  const DetailRow({
    required this.label,
    required this.value,
    this.trailing,
    super.key,
  });

  final String label;
  final String value;
  final Widget? trailing;

  /// The width of the label column, so that a run of these lines up into a
  /// table rather than reading as a stack of sentences.
  ///
  /// Two of the largest spacing step rather than the 132 that used to be
  /// written here. The exact figure does not matter — what matters is that
  /// every one of these rows agrees on it and that it is expressible in the
  /// scale, so that a widened column is a change to one token multiple rather
  /// than to a number somebody measured off a screenshot once.
  static const double _labelColumn = AppSpace.xxxl * 2;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: _labelColumn,
            child: Text(
              label,
              style: AppType.metadata.copyWith(
                color: context.music.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: AppType.monoSmall.copyWith(
                color: context.music.textSecondary,
              ),
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: AppSpace.xs),
            trailing!,
          ],
        ],
      ),
    );
  }
}
