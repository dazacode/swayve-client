/// The handful of places where Apple and Material genuinely disagree.
///
/// Everything here keeps the app's own palette and type — this is not a
/// Cupertino reskin. It swaps the *interaction*: where a menu comes from, what
/// a spinner looks like, how a confirmation is phrased on screen.
library;

import 'dart:io' show Platform;

import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/platform.dart';
import '../../design/design.dart';
import '../utils/haptics.dart';
import '../utils/touch.dart';
import 'app_input.dart';
// The design system publishes a `SectionHeader` of its own and it is the one
// the product draws; this file wants nothing from `common.dart` but the grabber
// at the top of a sheet, so the name is hidden rather than left ambiguous.
import 'common.dart' hide SectionHeader;

/// One choice in an adaptive menu.
class AdaptiveAction {
  const AdaptiveAction({
    required this.label,
    required this.onPressed,
    this.icon,
    this.subtitle,
    this.isDestructive = false,
  });

  final String label;
  final VoidCallback onPressed;
  final IconData? icon;
  final String? subtitle;
  final bool isDestructive;
}

/// Shows a menu of [actions]: an action sheet on iOS, a bottom sheet elsewhere,
/// a panel in the middle of the window on a Mac.
///
/// iOS action sheets rise from the bottom with a separate, full-width Cancel —
/// the shape a thumb expects. Material's bottom sheet is a panel of rows and is
/// dismissed by tapping away. Presenting the Material one on iOS is one of the
/// clearest tells that an app was built somewhere else.
Future<void> showAdaptiveMenu(
  BuildContext context, {
  required List<AdaptiveAction> actions,
  String? title,
  String? message,
}) {
  if (actions.isEmpty) return Future<void>.value();
  // Nothing here declares itself to `ChromeBridge` any more. Every branch
  // below presents a `PopupRoute` — `showCupertinoModalPopup`,
  // `showCupertinoDialog` and `showModalBottomSheet` each produce one — and
  // `ChromeRouteObserver` classifies every one of those as a popover on
  // sight. See `app/shell/chrome_policy.dart` for why that replaced the
  // hand-wiring that used to live here.

  // A Mac is an Apple platform and keeps every Apple *look* in this file. What
  // it does not keep is this one, because an action sheet is not a look: it is
  // a strip glued to the bottom edge of the screen, which is where a thumb
  // already is on a phone and is the corner furthest from the pointer on a
  // display two feet wide. macOS answers "here are your choices" with a menu
  // at the pointer, and where there is nothing to anchor to, with a panel in
  // the middle of the window.
  //
  // It is the second of those here, and the reason is worth recording rather
  // than apologising for. This function takes a [BuildContext] and nothing
  // else; its call sites hand it whatever context was in scope — a row's, a
  // screen's, a `State`'s — so there is no pointer position available to open
  // a menu at, and deriving one from the enclosing render box would put the
  // menu beside a whole screen about as often as beside the control that was
  // clicked. A centred alert is the honest answer to a menu raised with no
  // anchor; a call site that wants a true context menu has to grow a position
  // of its own first, and none of them has one to give.
  //
  // Asked as [AppPlatform.isMacDevice] rather than by turning
  // [AppPlatform.isCupertino] off: everything else the Apple branch decides —
  // the destructive red, the Cupertino typography, the dialog's own material —
  // is still right on a Mac, and `MUSICSYNC_UI=cupertino` on a Windows desk
  // must go on previewing the iPhone sheet rather than this.
  if (AppPlatform.isMacDevice) {
    return showCupertinoDialog<void>(
      context: context,
      // A menu is dismissed by clicking away from it. That is true of the
      // action sheet this stands in for, true of the Material sheet below, and
      // true of every `NSMenu` on the system — the thing that must be answered
      // rather than abandoned is a confirmation, and this is not one.
      barrierDismissible: true,
      builder: (dialogContext) => CupertinoAlertDialog(
        title: title == null ? null : Text(title),
        content: message == null
            ? null
            : Padding(
                padding: const EdgeInsets.only(top: AppSpace.xs),
                child: Text(message),
              ),
        actions: [
          for (final action in actions)
            CupertinoDialogAction(
              isDestructiveAction: action.isDestructive,
              onPressed: () {
                Navigator.of(dialogContext).pop();
                action.onPressed();
              },
              // `action.icon` is dropped, exactly as the action sheet drops
              // it: Apple puts no glyph on an alert's buttons, and half a
              // menu's rows carry one.
              //
              // `action.subtitle` is not dropped, unlike the action sheet,
              // and the difference is room rather than inconsistency. The
              // subtitle is the artist under a song, the address under a
              // computer, the sentence saying why a track will not play — a
              // phone-width sheet has no line to spare for it and a dialog in
              // the middle of a desktop window does.
              child: action.subtitle == null
                  ? Text(action.label)
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(action.label),
                        const SizedBox(height: AppSpace.xxs),
                        Text(
                          action.subtitle!,
                          style: AppType.caption.copyWith(
                            color: dialogContext.music.textDisabled,
                          ),
                        ),
                      ],
                    ),
            ),
          // Cancel, and deliberately not `isDefaultAction`. The action sheet
          // marks it so because on a phone it is the wide button under the
          // separator that a thumb falls onto; in a dialog the default action
          // is the one Return fires, and Return firing "cancel" would break
          // the house rule that Return activates the *primary* action. A menu
          // has no primary action to nominate, so it nominates none, and
          // Escape and the barrier are what dismiss this.
          CupertinoDialogAction(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }

  if (AppPlatform.isCupertino) {
    return showCupertinoModalPopup<void>(
      context: context,
      builder: (sheetContext) => CupertinoActionSheet(
        title: title == null ? null : Text(title),
        message: message == null ? null : Text(message),
        actions: [
          for (final action in actions)
            CupertinoActionSheetAction(
              isDestructiveAction: action.isDestructive,
              onPressed: () {
                Navigator.of(sheetContext).pop();
                action.onPressed();
              },
              child: Text(action.label),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          isDefaultAction: true,
          onPressed: () => Navigator.of(sheetContext).pop(),
          child: const Text('Cancel'),
        ),
      ),
    );
  }

  return showModalBottomSheet<void>(
    context: context,
    // Read from the calling context rather than the builder's: `backgroundColor`
    // is a property of the route, settled once when the sheet is shown, so there
    // is nowhere later to read it from. A sheet is short-lived enough that
    // missing a ground change made while it is open is not worth restructuring
    // this into a `StatefulBuilder` to catch.
    backgroundColor: context.music.surface,
    shape: const RoundedRectangleBorder(borderRadius: AppRadii.topLarge),
    // A sheet that measures itself against its contents, and scrolls once there
    // are more of them than fit.
    //
    // The default is neither. `showModalBottomSheet` caps an uncontrolled sheet
    // at nine sixteenths of the screen and does nothing about a child that
    // exceeds it, so a menu long enough to matter — the track menu with a
    // subtitle on every row, the source chooser on a song that is in five
    // places — laid a yellow-and-black overflow stripe across its own last
    // action. `isScrollControlled` lifts the cap, `useSafeArea` puts the status
    // bar back as the ceiling, and the scroll view below is what carries
    // anything past that. A short menu is unaffected by all three: the column
    // still shrink-wraps, so two actions still make a two-action sheet.
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SheetGrabber(),
            if (title != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpace.md,
                  AppSpace.sm,
                  AppSpace.md,
                  AppSpace.xxs,
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    title,
                    style: AppType.title.copyWith(
                      color: sheetContext.music.textPrimary,
                    ),
                  ),
                ),
              ),
            // Drawn here as well as on iOS, which it was not until now. Every
            // caller was already passing one — the artist under a song, the
            // address under a computer, the sentence explaining why a track
            // cannot be played — and on this half of the platforms all of it was
            // being handed over and thrown away. A sheet whose message is the
            // answer to the question that opened it is the one place that is
            // least affordable.
            if (message != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpace.md,
                  AppSpace.none,
                  AppSpace.md,
                  AppSpace.xs,
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    message,
                    style: AppType.caption.copyWith(
                      color: sheetContext.music.textSecondary,
                    ),
                  ),
                ),
              ),
            for (final action in actions)
              ListTile(
                leading: action.icon == null
                    ? null
                    : Icon(
                        action.icon,
                        color: action.isDestructive
                            ? sheetContext.music.negative
                            : null,
                      ),
                title: Text(
                  action.label,
                  style: action.isDestructive
                      ? AppType.body.copyWith(
                          color: sheetContext.music.negative,
                        )
                      : AppType.body.copyWith(
                          color: sheetContext.music.textPrimary,
                        ),
                ),
                subtitle: action.subtitle == null
                    ? null
                    : Text(
                        action.subtitle!,
                        style: AppType.caption.copyWith(
                          color: sheetContext.music.textDisabled,
                        ),
                      ),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  action.onPressed();
                },
              ),
            const SizedBox(height: AppSpace.sm),
          ],
        ),
      ),
    ),
  );
}

/// A yes/no question. `CupertinoAlertDialog` on iOS, Material's elsewhere.
Future<bool> showAdaptiveConfirm(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'OK',
  String cancelLabel = 'Cancel',
  bool isDestructive = false,
}) async {
  if (AppPlatform.isCupertino) {
    final result = await showCupertinoDialog<bool>(
      context: context,
      builder: (dialogContext) => CupertinoAlertDialog(
        title: Text(title),
        content: Padding(
          padding: const EdgeInsets.only(top: AppSpace.xs),
          child: Text(message),
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(cancelLabel),
          ),
          CupertinoDialogAction(
            isDestructiveAction: isDestructive,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  if (AppPlatform.isFluent) {
    final result = await fluent.showDialog<bool>(
      context: context,
      builder: (dialogContext) => fluent.ContentDialog(
        title: Text(
          title,
          style: AppType.title.copyWith(color: dialogContext.music.textPrimary),
        ),
        content: Text(
          message,
          style: AppType.metadata.copyWith(
            color: dialogContext.music.textSecondary,
          ),
        ),
        actions: [
          fluent.Button(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(cancelLabel),
          ),
          // WinUI puts the committing action last and fills it. A destructive
          // one is left unfilled, so the safe choice is the one the eye lands
          // on — the same reasoning as Apple's red text, in Fluent's grammar.
          if (isDestructive)
            fluent.Button(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(
                confirmLabel,
                style: TextStyle(color: dialogContext.music.negative),
              ),
            )
          else
            fluent.FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(confirmLabel),
            ),
        ],
      ),
    );
    return result ?? false;
  }

  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(cancelLabel),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(
            confirmLabel,
            style: isDestructive
                ? TextStyle(color: dialogContext.music.negative)
                : null,
          ),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// A question with a line to answer it on. Returns what was typed, or null if
/// it was dismissed.
///
/// The same three shells [showAdaptiveConfirm] uses, around one [AppTextField]
/// — the field is the app's own in all three, because a dialog that swaps its
/// text input for the platform's is a dialog whose field does not match any
/// other field in the app.
///
/// An empty answer reads as a cancel. Every caller of this so far is asking
/// for something specific enough that "nothing" is not one of the possible
/// answers, and handing back the empty string would only mean each of them
/// checking for it.
Future<String?> showAdaptivePrompt(
  BuildContext context, {
  required String title,
  required String message,
  String? hint,
  String initialValue = '',
  String confirmLabel = 'OK',
  String cancelLabel = 'Cancel',
}) async {
  if (AppPlatform.isCupertino) {
    return await showCupertinoDialog<String>(
      context: context,
      builder: (dialogContext) => _PromptOwner(
        initialValue: initialValue,
        builder: (controller, submit) => CupertinoAlertDialog(
          title: Text(title),
          content: Padding(
            padding: const EdgeInsets.only(top: AppSpace.xs),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(message),
                const SizedBox(height: AppSpace.sm),
                // `AppTextField` is `material_ui`'s `TextField` underneath,
                // unconditionally — unlike `AppSearchField` it does not
                // branch per shell. `CupertinoAlertDialog` provides no
                // `Material` ancestor, so without this the field throws
                // `debugCheckHasMaterial` the instant it builds.
                // `MaterialType.transparency` satisfies that contract without
                // painting anything — the Cupertino dialog still draws its
                // own surface.
                Material(
                  type: MaterialType.transparency,
                  child: AppTextField(
                    controller: controller,
                    hint: hint,
                    autofocus: true,
                    keyboardType: TextInputType.url,
                    onSubmitted: (_) => submit(dialogContext),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(cancelLabel),
            ),
            CupertinoDialogAction(
              onPressed: () => submit(dialogContext),
              child: Text(confirmLabel),
            ),
          ],
        ),
      ),
    );
  }

  if (AppPlatform.isFluent) {
    return await fluent.showDialog<String>(
      context: context,
      builder: (dialogContext) => _PromptOwner(
        initialValue: initialValue,
        builder: (controller, submit) => fluent.ContentDialog(
          title: Text(
            title,
            style: AppType.title.copyWith(
              color: dialogContext.music.textPrimary,
            ),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                message,
                style: AppType.metadata.copyWith(
                  color: dialogContext.music.textSecondary,
                ),
              ),
              const SizedBox(height: AppSpace.sm),
              // Same reason as the Cupertino branch above: `AppTextField` is
              // always a `material_ui.TextField`, and `fluent.ContentDialog`
              // provides no `Material` ancestor for it to find.
              Material(
                type: MaterialType.transparency,
                child: AppTextField(
                  controller: controller,
                  hint: hint,
                  autofocus: true,
                  keyboardType: TextInputType.url,
                  onSubmitted: (_) => submit(dialogContext),
                ),
              ),
            ],
          ),
          actions: [
            fluent.Button(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(cancelLabel),
            ),
            fluent.FilledButton(
              onPressed: () => submit(dialogContext),
              child: Text(confirmLabel),
            ),
          ],
        ),
      ),
    );
  }

  return await showDialog<String>(
    context: context,
    builder: (dialogContext) => _PromptOwner(
      initialValue: initialValue,
      builder: (controller, submit) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(message),
            const SizedBox(height: AppSpace.sm),
            AppTextField(
              controller: controller,
              hint: hint,
              autofocus: true,
              keyboardType: TextInputType.url,
              onSubmitted: (_) => submit(dialogContext),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(cancelLabel),
          ),
          TextButton(
            onPressed: () => submit(dialogContext),
            child: Text(confirmLabel),
          ),
        ],
      ),
    ),
  );
}

/// Owns the [TextEditingController] a prompt dialog types into.
///
/// The controller used to be created and disposed by [showAdaptivePrompt]
/// itself, on a `WidgetsBinding.addPostFrameCallback` timer meant to land
/// just after `Navigator.pop` resolves the dialog's future — which happens
/// before the dialog's exit transition has actually finished animating out.
/// One deferred frame usually outran that transition, but not always: a
/// still-animating route that gets rebuilt (any provider it watches calling
/// `notifyListeners()`) reattaches a listener to a controller the timer had
/// already disposed, throwing `A TextEditingController was used after being
/// disposed`.
///
/// Owning the controller in a [State] instead sidesteps the guesswork
/// entirely: `dispose()` only ever runs when the framework actually removes
/// this element from the tree, which for a dialog route is after its exit
/// transition completes — never earlier.
class _PromptOwner extends StatefulWidget {
  const _PromptOwner({required this.initialValue, required this.builder});

  final String initialValue;
  final Widget Function(
    TextEditingController controller,
    void Function(BuildContext dialogContext) submit,
  )
  builder;

  @override
  State<_PromptOwner> createState() => _PromptOwnerState();
}

class _PromptOwnerState extends State<_PromptOwner> {
  late final _controller = TextEditingController(text: widget.initialValue);

  void _submit(BuildContext dialogContext) {
    final value = _controller.text.trim();
    Navigator.of(dialogContext).pop(value.isEmpty ? null : value);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_controller, _submit);
}

/// Keeps a native platform view from covering whatever is presented over it.
///
/// ## What goes wrong without this
///
/// A `UiKitView` is not drawn by Flutter. The iOS embedder lifts the real
/// `UIView` out of the layer tree, inserts it into `FlutterView`'s own UIKit
/// hierarchy, and then reconstructs Flutter's paint order around it by
/// allocating overlay layers for the Flutter content that should appear on
/// top. That reconstruction is best-effort, and the things it does not
/// reproduce are exactly the things an iOS modal is made of: a
/// `CupertinoActionSheet` is a [CupertinoPopupSurface], which is a
/// `BackdropFilter` sampling — blurring and saturating — whatever is behind
/// it, and the pixels of a platform view are not in the surface there is to
/// sample. The result on a device is a native control drawn *over* an action
/// sheet that was pushed above it, hiding the sheet's own rows.
///
/// Raising the sheet is not a fix available to anyone. It is already the last
/// route on the root navigator, built after everything beneath it, and no
/// amount of Flutter-side ordering reaches a view that is not in the Flutter
/// surface at all. The only thing that answers reliably is for the platform
/// view not to be mounted while something is over it — which is what this
/// does, and why it is a structural fix rather than a z-index one.
///
/// [child] is swapped for an empty box of the same [height] — and [width],
/// where the caller has one to state — for exactly as long as another route is
/// present above the one this sits in. Nothing on the page moves: the control
/// is simply absent while it could not have been seen anyway, and it is back
/// the moment the covering route begins to leave.
///
/// A pass-through everywhere but iOS. This is a workaround for an engine
/// limitation rather than a design decision — the same distinction
/// [AppPlatform.isWindowsDevice] exists to draw — and a platform with no
/// `UiKitView` in its tree has nothing here to work around. It is also why
/// the check is `Platform.isIOS` rather than [AppPlatform.isCupertino]: the
/// `MUSICSYNC_UI=cupertino` override is for looking at Apple *styling* from a
/// desktop, and reserving a hole for a native view that only exists on a real
/// iPhone would make the desktop preview less like the thing it is previewing,
/// not more.
class Frontmost extends StatelessWidget {
  const Frontmost({
    required this.child,
    required this.height,
    this.width,
    super.key,
  });

  final Widget child;

  /// What to hold open while [child] is unmounted.
  ///
  /// Stated by the caller rather than measured, because measuring is exactly
  /// what is not possible: the box exists to occupy the room a widget that is
  /// no longer in the tree would have taken, and a child that is not there
  /// measures as nothing.
  final double height;

  /// Null where [child] takes its width from whatever it is placed in.
  final double? width;

  /// Whether another route is presented over the one [context] sits in.
  ///
  /// Exposed because it is the load-bearing half of this widget and the only
  /// half a test can reach. `UiKitView` composites natively, so nothing under
  /// `flutter test` can reproduce the paint-order failure this class exists
  /// for — the widget tree's own ordering is always correct there. What *is*
  /// answerable, and is where the subtlety actually lives, is whether pushing
  /// a route above us arrives here as a rebuild at all.
  ///
  /// It does, and via a deliberately narrow door: [ModalRoute.isCurrentOf]
  /// depends on the `isCurrent` aspect of the enclosing route's inherited
  /// model, so this rebuilds when something is pushed over the route or
  /// removed from it and at no other time. `ModalRoute.of(context)!.isCurrent`
  /// would answer the same question and additionally rebuild for every
  /// unrelated change to the route's own state.
  ///
  /// Null — no enclosing route at all, which is a widget pumped bare in a test
  /// — reads as uncovered. There is nothing above something that is not in a
  /// navigator.
  static bool isCovered(BuildContext context) =>
      !(ModalRoute.isCurrentOf(context) ?? true);

  @override
  Widget build(BuildContext context) {
    if (!Platform.isIOS) return child;
    if (!isCovered(context)) return child;
    return SizedBox(width: width, height: height);
  }
}

/// The platform's own busy indicator: Apple's spokes, or Material's arc.
class AdaptiveSpinner extends StatelessWidget {
  const AdaptiveSpinner({this.size = 20, this.color, super.key});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    if (AppPlatform.isCupertino) {
      return SizedBox(
        width: size,
        height: size,
        child: CupertinoActivityIndicator(
          radius: size / 2,
          color: color ?? context.music.textSecondary,
        ),
      );
    }
    if (AppPlatform.isFluent) {
      return SizedBox(
        width: size,
        height: size,
        child: fluent.ProgressRing(
          strokeWidth: size <= 20 ? 2.5 : 3,
          activeColor: color ?? Theme.of(context).colorScheme.primary,
        ),
      );
    }
    return SizedBox(
      width: size,
      height: size,
      child: CircularProgressIndicator(
        strokeWidth: size <= 20 ? 2 : 2.5,
        valueColor: AlwaysStoppedAnimation(
          color ?? Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}

/// A switch that is Apple's capsule on iOS and Material's track elsewhere.
class AdaptiveSwitch extends StatelessWidget {
  const AdaptiveSwitch({
    required this.value,
    required this.onChanged,
    super.key,
  });

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    void handle(bool next) {
      Haptics.toggle();
      onChanged(next);
    }

    if (AppPlatform.isCupertino) {
      return CupertinoSwitch(
        value: value,
        activeTrackColor: Theme.of(context).colorScheme.primary,
        onChanged: handle,
      );
    }
    if (AppPlatform.isFluent) {
      return fluent.ToggleSwitch(checked: value, onChanged: handle);
    }
    return Switch(
      value: value,
      activeThumbColor: Theme.of(context).colorScheme.primary,
      onChanged: handle,
    );
  }
}

/// A settings row with a trailing switch, laid out the same on both platforms
/// so the surrounding cards don't shift.
class AdaptiveSwitchRow extends StatelessWidget {
  const AdaptiveSwitchRow({
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    super.key,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: AppType.title.copyWith(color: context.music.textPrimary),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: AppSpace.xxs),
                Text(
                  subtitle!,
                  style: AppType.caption.copyWith(
                    color: context.music.textDisabled,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: AppSpace.md),
        AdaptiveSwitch(value: value, onChanged: onChanged),
      ],
    );
  }
}

/// A small, exclusive choice — the platform's own segmented control.
///
/// This is the [AdaptiveSwitch] argument applied to a picker. Apple's sliding
/// segments and Material's `SegmentedButton` are the same idea and are *not*
/// the same object: Apple's has a thumb that travels and is dragged as well as
/// tapped, Material's is a row of outlined buttons that fill. Drawing one on
/// the other's OS is the same tell as putting a Material bottom sheet on iOS —
/// the shape is close enough that nobody names it, and it still reads borrowed.
///
/// What is shared, per this file's opening argument, is everything visual: the
/// labels are [AppType.control] and the selected/unselected inks and surfaces
/// come out of [MusicTheme], so the control is Apple's or Material's in
/// *behaviour* while still being this product's own object. Neither platform's
/// default fill is used, because both of them reach for the framework's
/// `colorScheme.secondaryContainer` and this app spends its one colour on
/// playback (§8) — a filter or a section picker is neither live nor a thing.
///
/// Every segment is at least [AppTouch.minTarget] tall. The frameworks' own
/// defaults are shorter than that on both platforms once the label is set at
/// 14px, and a segmented control is exactly the kind of small stationary
/// target a thumb misses.
///
/// ## The desktop is not expected to call this
///
/// It renders on Fluent — silently doing nothing on a platform would be worse
/// than a plain answer — but WinUI has no sliding segmented control, and the
/// shipping Windows build reaches for the poster masthead or a pill row
/// instead. So the Fluent branch draws the pill row the desktop already has in
/// Search, rather than inventing a third look or exporting Material's onto
/// Windows. Nothing on Windows uses this widget today, and that is the
/// intended state: this pass must not move a pixel of the desktop.
class AdaptiveSegmentedControl extends StatelessWidget {
  const AdaptiveSegmentedControl({
    required this.labels,
    required this.index,
    required this.onChanged,
    super.key,
  });

  /// The choices, in order.
  ///
  /// Two to five, and the ceiling is about the words rather than the count. A
  /// segmented control divides one row equally, so what decides whether it
  /// works is whether the *longest* label survives a fifth of a phone's width —
  /// about sixty points once the gutters are off. Five one-word kinds (`All ·
  /// Songs · Albums · Artists · Videos`, which is the search scope bar) fit
  /// with room to spare; five sort orders do not, because "Relevance" alone is
  /// most of that sixty and ellipsises. The answer past that is a menu or a
  /// list, and the search filter sheet's Sort row is what one looks like.
  ///
  /// Stated as a range as well because two is the floor for a different reason:
  /// a single segment is a control that cannot be operated.
  final List<String> labels;

  /// Which one is selected, as an index into [labels].
  final int index;

  /// Called with the new index. Never called with the current one.
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    assert(labels.isNotEmpty, 'A segmented control needs something to pick.');
    final music = context.music;

    void handle(int? next) {
      // A tap on the segment that is already selected is a no-op, and it must
      // not buzz: a haptic that fires when nothing changed teaches a thumb to
      // stop trusting the haptic.
      if (next == null || next == index) return;
      Haptics.toggle();
      onChanged(next);
    }

    if (AppPlatform.isCupertino) {
      return SizedBox(
        width: double.infinity,
        child: CupertinoSlidingSegmentedControl<int>(
          groupValue: index,
          // The track is the app's plain surface and the thumb the raised one,
          // which is the same "one step away from the ground" move the search
          // filters make. It reads correctly on both grounds without this
          // widget knowing which one is up: `surfaceRaised` moves lighter on
          // the dark canvas and darker on the light one.
          backgroundColor: music.surface,
          thumbColor: music.surfaceRaised,
          padding: const EdgeInsets.all(AppSpace.xxs),
          onValueChanged: handle,
          children: {
            for (var i = 0; i < labels.length; i++)
              i: _SegmentLabel(
                label: labels[i],
                selected: i == index,
                // The track's own padding is already carrying part of the
                // target, so the label box only owes the rest of it.
                height: AppTouch.minTarget - AppSpace.xxs * 2,
              ),
          },
        ),
      );
    }

    if (AppPlatform.isFluent) {
      return Row(
        children: [
          for (var i = 0; i < labels.length; i++) ...[
            if (i > 0) const SizedBox(width: AppSpace.xs),
            Expanded(
              child: _SegmentPill(
                label: labels[i],
                selected: i == index,
                onTap: () => handle(i),
              ),
            ),
          ],
        ],
      );
    }

    return SegmentedButton<int>(
      segments: [
        for (var i = 0; i < labels.length; i++)
          ButtonSegment<int>(
            value: i,
            label: Text(
              labels[i],
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      selected: {index},
      // Material's tick mark in front of the selected label costs a third of
      // the segment's width and says what the fill already says.
      showSelectedIcon: false,
      onSelectionChanged: (selection) => handle(selection.first),
      style: ButtonStyle(
        textStyle: const WidgetStatePropertyAll(AppType.control),
        minimumSize: WidgetStatePropertyAll(Size(0, AppTouch.minTarget)),
        side: WidgetStatePropertyAll(BorderSide(color: music.divider)),
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? music.surfaceRaised
              : const Color(0x00000000),
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? music.textPrimary
              : music.textSecondary,
        ),
      ),
    );
  }
}

/// One segment's text, in a box tall enough to be hit.
class _SegmentLabel extends StatelessWidget {
  const _SegmentLabel({
    required this.label,
    required this.selected,
    required this.height,
  });

  final String label;
  final bool selected;
  final double height;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    return SizedBox(
      height: height,
      child: Center(
        child: Text(
          label,
          style: AppType.control.copyWith(
            color: selected ? music.textPrimary : music.textSecondary,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }
}

/// The Fluent stand-in: the same pill the desktop's search filters are.
class _SegmentPill extends StatelessWidget {
  const _SegmentPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: Container(
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm),
            decoration: BoxDecoration(
              color: selected ? music.surfaceRaised : const Color(0x00000000),
              borderRadius: AppRadii.allPill,
              border: Border.all(
                color: selected ? music.dividerStrong : music.divider,
              ),
            ),
            child: _SegmentLabel(
              label: label,
              selected: selected,
              height: AppTouch.minTarget,
            ),
          ),
        ),
      ),
    );
  }
}

/// Icons that differ enough between the platforms to be worth swapping.
///
/// The rest of the app keeps Material's *rounded* set, which sits close enough
/// to SF Symbols to pass; a half-converted mix of two icon families would look
/// worse than either one. These are the ones where the idiom, not just the
/// drawing, is different.
abstract final class AppIcons {
  /// iOS never uses a left-pointing arrow to go back — it is always a chevron.
  static IconData get back =>
      AppPlatform.isCupertino ? CupertinoIcons.back : Icons.arrow_back_rounded;

  static IconData get forward => AppPlatform.isCupertino
      ? CupertinoIcons.forward
      : Icons.chevron_right_rounded;

  static IconData get more => AppPlatform.isCupertino
      ? CupertinoIcons.ellipsis
      : Icons.more_horiz_rounded;

  static IconData get share =>
      AppPlatform.isCupertino ? CupertinoIcons.share : Icons.share_rounded;

  const AppIcons._();
}
