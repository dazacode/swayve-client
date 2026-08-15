import 'package:material_ui/material_ui.dart';

import '../../app/theme/platform.dart';

/// A tooltip that is safe to use on Windows.
///
/// Flutter's `Tooltip` corrupts the Windows accessibility tree until the
/// process crashes — https://github.com/flutter/flutter/issues/182444, still
/// open. The bug is in the hover popup specifically, so on a real Windows
/// machine this drops the popup and hands the message to the semantics node
/// instead: Narrator still announces it, and the process survives.
///
/// Everywhere else it is an ordinary tooltip.
///
/// This exists as a component rather than as a helper function in one file
/// because the trap is invisible at the call site. Anything in the product that
/// wants hover text should reach for this and never for `Tooltip` directly —
/// which is also why the design system's own controls take a `tooltip:` string
/// and wrap it here themselves.
class HoverTip extends StatelessWidget {
  const HoverTip({required this.message, required this.child, super.key});

  final String message;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // Note this reads `isWindowsDevice`, not `isFluent`. Faking the Windows
    // *styling* from another OS with `--dart-define=MUSICSYNC_UI=fluent` should
    // not also fake a Windows-only engine crash.
    if (AppPlatform.isWindowsDevice) {
      return Semantics(tooltip: message, child: child);
    }
    return Tooltip(message: message, child: child);
  }
}
