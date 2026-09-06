import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/native/mac_window_chrome.dart';
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';
import '../theme/platform.dart';

/// The strip across the top of the desktop window.
///
/// It holds two things and deliberately no more: a way into search, centred,
/// and what this computer is currently doing, at the end.
///
/// The search control is a **button dressed as a field**, not an editor. There
/// is already a search screen with a real field on it, and a second live field
/// in the chrome would mean two controls with two ideas of the current query.
/// Pressing this one goes to that screen and puts the caret in its field, which
/// is what the chord printed on it has always promised. Every desktop
/// application with a prominent search box does the same thing for the same
/// reason.
class DesktopTopBar extends StatelessWidget {
  const DesktopTopBar({required this.onSearch, super.key});

  /// Selects the search destination and focuses its field.
  final VoidCallback onSearch;

  /// Tall enough to hold a 40pt control with room either side, and no taller —
  /// this is a margin with two things in it, not a toolbar.
  static const height = 60.0;

  @override
  Widget build(BuildContext context) {
    // How far the Mac's close/minimise/zoom cluster reaches into this bar.
    //
    // The bar is the top of the window on macOS, not a strip below a
    // titlebar — `DesktopShell` turns off the top safe-area inset so it can
    // be, the way Music.app's toolbar is — which means those three buttons
    // are drawn over this row's leading edge. Reserving their width is what
    // keeps anything from landing underneath them.
    //
    // Zero everywhere else, and zero in full screen on a Mac — not because the
    // buttons go away there, which they do not, but because nothing is drawn
    // over the app's top-left corner once the titlebar has gone. The
    // reservation disappears with it and the bar uses the full width. See
    // `MacWindowChrome`.
    return ValueListenableBuilder<double>(
      valueListenable: MacWindowChrome.trafficLightInset,
      builder: (context, trafficLights, _) =>
          _bar(context, trafficLights: trafficLights),
    );
  }

  Widget _bar(BuildContext context, {required double trafficLights}) {
    // The row already starts one `AppSpace.md` in, so only what the buttons
    // reach *past* that has to be reserved. Clamped at zero because on every
    // other platform, and in full screen, the subtraction is negative.
    final reserved = math.max(0.0, trafficLights - AppSpace.md);

    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
        child: Row(
          children: [
            // The search control is centred on the *window*, not on the content
            // region, so it stays put as the sidebar collapses and the now
            // playing panel opens and closes beside it.
            //
            // Centring on the window from inside a row means both ends have to
            // reserve the same width, and this end is the reservation: a second
            // copy of the device chip, laid out and not painted. Until it was
            // added the comment above was simply untrue — the control was
            // centred in what the chip left over, which put it the better part
            // of a chip's half-width left of the middle of the window, far
            // enough to see in a screenshot.
            //
            // A fixed spacer would need a number, and the chip has no fixed
            // width: "Adding music · 431 of 700" is most of 200pt wider than
            // "Not sharing", so any number chosen is wrong in most of the
            // states. A copy of the chip is the one spacer that is exactly
            // right in all of them, including while the label is changing under
            // a scan — it watches the same controller, which is the point
            // rather than the cost, and what it does with the answer is lay out
            // two boxes and a word. [Visibility] keeps that layout and drops
            // the paint, the hit testing and the semantics, so the copy is
            // neither seen nor heard twice.
            //
            // A [Stack] was the alternative and centres just as truly, but it
            // lets the chip slide over the search control as the window
            // narrows. That is the one failure this bar must not have: the
            // control is the only route into search that does not involve
            // knowing about Ctrl+K. In a row the two ends push the control
            // narrower instead of covering it, and it stays pressable all the
            // way down.
            //
            // The traffic-light reservation rides on this end and on the
            // other one *equally*, which is the only way to add it without
            // breaking the centring the paragraph above describes. Usually it
            // changes nothing — the chip is wider than the buttons reach — and
            // it is there for the states where it is not: "Not sharing" is a
            // narrow chip, and a narrow chip is exactly when the search
            // control would slide left far enough to meet the zoom button.
            ConstrainedBox(
              constraints: BoxConstraints(minWidth: reserved),
              child: const Visibility(
                visible: false,
                maintainState: true,
                maintainAnimation: true,
                maintainSize: true,
                child: _DeviceChip(),
              ),
            ),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: _SearchButton(onPressed: onSearch),
                ),
              ),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(minWidth: reserved),
              // Right-aligned inside the reservation, so the chip stays on the
              // window's edge when the reservation is the wider of the two and
              // does not drift inward from it.
              child: const Align(
                alignment: Alignment.centerRight,
                child: _DeviceChip(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchButton extends StatefulWidget {
  const _SearchButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  State<_SearchButton> createState() => _SearchButtonState();
}

class _SearchButtonState extends State<_SearchButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Semantics(
      button: true,
      label: 'Search songs, artists and albums',
      // The node carries the tap itself. Excluding the children is what stops
      // the placeholder text and the printed shortcut being read out as two
      // more things in the window, but it also drops the gesture detector's own
      // action, and the node left behind is flagged as a button, carries a
      // label and does nothing when it is pressed. That matters more here than
      // anywhere else in the chrome: this control is the only pointer route
      // into search, and the Ctrl+K beside it is a keyboard shortcut for the
      // same action rather than a second way in, so without this a screen
      // reader user could find search and never open it.
      onTap: widget.onPressed,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onPressed,
          behavior: HitTestBehavior.opaque,
          child: AnimatedContainer(
            duration: AppMotion.of(context, AppMotion.instant),
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm),
            decoration: BoxDecoration(
              color: music.surface,
              borderRadius: AppRadii.allMedium,
              border: Border.all(
                color: _hovered ? music.dividerStrong : music.divider,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.search_rounded,
                  size: 19,
                  color: _hovered ? music.textSecondary : music.textDisabled,
                ),
                const SizedBox(width: AppSpace.xs),
                Expanded(
                  child: Text(
                    'Search songs, artists, albums…',
                    style: AppType.body.copyWith(
                      fontSize: 14,
                      color: music.textDisabled,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const _Shortcut(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The keyboard shortcut, printed on the control it performs.
class _Shortcut extends StatelessWidget {
  const _Shortcut();

  @override
  Widget build(BuildContext context) {
    // The same chord on every desktop this app runs on, spelled the way that
    // platform spells it. `shellChord` in `desktop_shell.dart` binds it, and
    // asks this same question to decide the modifier — the two have to agree,
    // and for a while they did not: this line printed ⌘K on a Mac while the
    // binding was Ctrl+K.
    final label = AppPlatform.isCupertino ? '⌘K' : 'Ctrl K';
    final music = context.music;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs, vertical: 3),
      decoration: BoxDecoration(
        color: music.surfaceRaised,
        borderRadius: AppRadii.allSmall,
      ),
      child: Text(
        label,
        style: AppType.monoSmall.copyWith(color: music.textDisabled),
      ),
    );
  }
}

/// What the computer is doing, in the corner of the window.
///
/// This used to live at the foot of the sidebar. It moved up here when the
/// sidebar gained its album rail: status is chrome, the rail is content, and
/// the two were competing for the bottom of the same column. It is also the
/// honest occupant of the corner a streaming service fills with an account
/// menu — there are no accounts in this product, and the thing worth knowing
/// about at a glance is whether the phone can reach this machine.
class _DeviceChip extends StatelessWidget {
  const _DeviceChip();

  @override
  Widget build(BuildContext context) {
    // Records compare by value, so this rebuilds when the sharing or scanning
    // state changes and nothing around it does. Scan progress is already
    // throttled to ten updates a second by the controller, which is the rate
    // this line can express anyway.
    final (name, sharing, scanning, processed, total) = context
        .select<DesktopController, (String, bool, bool, int, int)>(
          (desktop) => (
            desktop.identity.name,
            desktop.isServerRunning,
            desktop.isScanning,
            desktop.scanProgress?.processed ?? 0,
            desktop.scanProgress?.total ?? 0,
          ),
        );

    final (label, tone) = switch ((sharing, scanning)) {
      (_, true) => (
        total > 0 ? 'Adding music · $processed of $total' : 'Adding music',
        StatusTone.active,
      ),
      (true, false) => ('Library up to date', StatusTone.positive),
      (false, false) => ('Not sharing', StatusTone.caution),
    };

    final message = '$label · shared as "$name"';
    final music = context.music;

    final chip = Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm),
      decoration: BoxDecoration(
        color: music.surface,
        borderRadius: AppRadii.allMedium,
        border: Border.all(color: music.divider),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _StatusDot(tone: tone),
          const SizedBox(width: AppSpace.xs),
          ConstrainedBox(
            // Enough for "Adding music · 431 of 700" and nothing like enough
            // for a long machine name, which is what the tooltip is for.
            constraints: const BoxConstraints(maxWidth: 190),
            child: Text(
              label,
              style: AppType.body.copyWith(
                fontSize: 13,
                color: music.textSecondary,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );

    // Material's `Tooltip` mounts an overlay entry with its own semantics node,
    // and that structural change is what corrupts the Windows accessibility
    // tree until the process crashes. Narrator still gets the words.
    if (AppPlatform.isWindowsDevice) {
      return Semantics(tooltip: message, label: message, child: chip);
    }
    return Tooltip(message: message, child: chip);
  }
}

/// The status, reduced to its dot.
///
/// Never colour alone: the word travels beside it, and again on the semantics
/// node and in the tooltip.
class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.tone});

  final StatusTone tone;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final color = switch (tone) {
      StatusTone.positive => music.onDevice,
      StatusTone.active => music.syncing,
      StatusTone.caution => music.caution,
      StatusTone.negative => music.negative,
      StatusTone.neutral => music.textSecondary,
    };

    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(shape: BoxShape.circle, color: color),
    );
  }
}
