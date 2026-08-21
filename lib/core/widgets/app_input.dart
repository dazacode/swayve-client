import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoIcons, cupertinoTextSelectionControls;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../app/theme/platform.dart';
import '../../app/theme/tokens.dart';
import '../../design/theme/music_theme.dart';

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
    this.obscureText = false,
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

  /// Masks what is typed — a pasted cookie or API key, never the account
  /// name or the pairing code this field otherwise doubles for.
  final bool obscureText;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label != null) ...[
          Text(label!,
              style: AppText.caption
                  .copyWith(color: context.music.textDisabled)),
          const SizedBox(height: AppSpacing.sm),
        ],
        Container(
          decoration: BoxDecoration(
            // `surfaceRaised` is the well a field is cut into. On the dark
            // ground that is a step lighter than the surface; on the light one
            // it is a step darker, which is the same idea and not the same
            // direction — see GroundPalette.surfaceRaised.
            color: music.surfaceRaised,
            borderRadius: AppRadius.allMd,
            border: Border.all(
              color: errorText != null ? music.negative : music.divider,
            ),
          ),
          child: Row(
            children: [
              if (prefixIcon != null)
                Padding(
                  padding: const EdgeInsets.only(left: AppSpacing.md),
                  child: Icon(prefixIcon, size: 18, color: music.textDisabled),
                ),
              Expanded(
                child: TextField(
                  controller: controller,
                  onChanged: onChanged,
                  onSubmitted: onSubmitted,
                  keyboardType: keyboardType,
                  inputFormatters: inputFormatters,
                  autofocus: autofocus,
                  obscureText: obscureText,
                  style: AppText.body
                      .copyWith(color: context.music.textPrimary),
                  cursorColor: Theme.of(context).colorScheme.primary,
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
                    hintStyle: AppText.body.copyWith(color: music.textDisabled),
                    // Every state named, not only `border` — the same reason
                    // [AppSearchField] does. `InputDecorationTheme` supplies
                    // `enabledBorder` and `focusedBorder`, which beat `border`
                    // whenever the field is in one of those states, so a field
                    // that asked for none still drew the theme's outline and
                    // its fill inside the well this container already drew.
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    errorBorder: InputBorder.none,
                    focusedErrorBorder: InputBorder.none,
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
          Text(errorText!, style: AppText.caption.copyWith(color: music.negative)),
        ],
      ],
    );
  }
}

/// The search field, drawn the way the platform draws search fields.
///
/// One control, three shells. The query, the controller, the debounce and
/// everything a screen does with what is typed are shared and live outside
/// this file — what changes per platform is the shape somebody's thumb has
/// been trained on for years:
///
/// * **iOS** gets the search control from Settings and the App Store: a 36pt
///   rounded rectangle in a quiet fill, a magnifier and a filled clear glyph
///   inside it, and no border at all. A rectangle with a stroke around it is a
///   form field on iOS, and a form field is not what a search bar is.
/// * **Android** gets Material's proportions: 56dp tall, fully rounded, a
///   tonal container rather than an outline, 24dp icons with real 48dp targets
///   and a ripple, and the state layer over the container when it is focused —
///   which is the whole of how M3 expresses that on a search bar.
/// * **Windows** keeps the boxier WinUI shape it already had, with the accent
///   underline a focused `TextBox` draws there.
///
/// ## The box inside a box
///
/// Every border is named on the inner field rather than only `border`, and
/// that is load-bearing rather than belt-and-braces. `InputDecorationTheme`
/// supplies `enabledBorder` and `focusedBorder`, and those beat `border` for
/// their own states — so a field that said `border: InputBorder.none` still
/// drew the theme's outline, and drew it *inside* whatever the control had
/// drawn around it. That is the double outline, and the fill under it: the
/// theme's `filled: true` painted a second surface on top of the control's
/// own. Both are turned off here, so the container is the control and the
/// field inside it is only text.
class AppSearchField extends StatefulWidget {
  const AppSearchField({
    required this.controller,
    required this.onChanged,
    this.onSubmitted,
    this.hint = 'Songs, albums, artists',
    this.autofocus = false,
    this.focusNode,
    super.key,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  /// Fired when the keyboard's search key is pressed — the moment a query is
  /// deliberate rather than half-typed.
  final ValueChanged<String>? onSubmitted;
  final String hint;
  final bool autofocus;

  /// Supplied when something outside the field has to be able to put the caret
  /// in it — the desktop shell's top search button, which is a way *into* this
  /// field rather than a second one.
  final FocusNode? focusNode;

  @override
  State<AppSearchField> createState() => _AppSearchFieldState();
}

class _AppSearchFieldState extends State<AppSearchField> {
  /// Made here only when the caller did not supply one.
  ///
  /// The focused look needs a node to listen to, and a control that always
  /// minted its own would quietly ignore the one it was handed — which is the
  /// desktop's search button, whose whole job is to move focus into this
  /// field.
  FocusNode? _own;
  FocusNode get _node => widget.focusNode ?? (_own ??= FocusNode());

  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _node.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(AppSearchField old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      old.focusNode?.removeListener(_onFocusChanged);
      _own?.removeListener(_onFocusChanged);
      _node.addListener(_onFocusChanged);
      _onFocusChanged();
    }
  }

  void _onFocusChanged() {
    if (!mounted || _focused == _node.hasFocus) return;
    setState(() => _focused = _node.hasFocus);
  }

  @override
  void dispose() {
    widget.focusNode?.removeListener(_onFocusChanged);
    _own?.dispose();
    super.dispose();
  }

  void _clear() {
    widget.controller.clear();
    widget.onChanged('');
  }

  @override
  Widget build(BuildContext context) {
    if (AppPlatform.isCupertino) return _cupertino(context);
    if (AppPlatform.isFluent) return _fluent(context);
    return _material(context);
  }

  // ------------------------------------------------------------------ shared

  /// The text itself. Nothing here draws a shape — the shape is the shell's.
  Widget _text(
    BuildContext context, {
    required TextStyle style,
    required Color hintColor,
  }) {
    return TextField(
      controller: widget.controller,
      focusNode: _node,
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmitted,
      autofocus: widget.autofocus,
      style: style,
      textInputAction: TextInputAction.search,
      textAlignVertical: TextAlignVertical.center,
      cursorColor: Theme.of(context).colorScheme.primary,
      cursorRadius: AppPlatform.isCupertino ? const Radius.circular(2) : null,
      selectionControls:
          AppPlatform.isCupertino ? cupertinoTextSelectionControls : null,
      decoration: InputDecoration(
        hintText: widget.hint,
        hintStyle: style.copyWith(color: hintColor),
        // See the class comment: naming every state is what stops the theme's
        // own outline and fill from being drawn a second time inside this
        // control.
        filled: false,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        disabledBorder: InputBorder.none,
        errorBorder: InputBorder.none,
        focusedErrorBorder: InputBorder.none,
        isDense: true,
        isCollapsed: true,
        contentPadding: EdgeInsets.zero,
      ),
    );
  }

  /// The trailing control, drawn only when there is something to clear.
  ///
  /// Listening to the controller rather than rebuilding this widget means a
  /// keystroke repaints the button and nothing else.
  Widget _whenNotEmpty(Widget Function(BuildContext) builder) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: widget.controller,
      builder: (context, value, _) =>
          value.text.isEmpty ? const SizedBox.shrink() : builder(context),
    );
  }

  // --------------------------------------------------------------- cupertino

  Widget _cupertino(BuildContext context) {
    final music = context.music;
    // iOS body size, which is what a search field is set in there — the app's
    // 15pt body would read as a form on a phone that sets everything else at
    // 17.
    final style = AppText.body.copyWith(
      fontSize: 17,
      letterSpacing: -0.4,
      color: music.textPrimary,
    );

    return AnimatedContainer(
      // Long enough to be a transition, short enough that the caret is already
      // blinking when it finishes.
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
      height: 36,
      decoration: BoxDecoration(
        // The focused state is a step of light on the fill rather than a
        // stroke appearing. iOS does not outline a search field when the
        // keyboard comes up, and drawing one is the clearest tell that a field
        // was styled somewhere else.
        color: _focused
            ? Color.alphaBlend(music.hoverOverlay, music.surfaceRaised)
            : music.surfaceRaised,
        borderRadius: const BorderRadius.all(Radius.circular(10)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      child: Row(
        children: [
          Icon(CupertinoIcons.search, size: 17, color: music.textSecondary),
          const SizedBox(width: AppSpacing.xs + 2),
          Expanded(
            child: _text(
              context,
              style: style,
              hintColor: music.textSecondary,
            ),
          ),
          _whenNotEmpty(
            (context) => Semantics(
              button: true,
              label: 'Clear search',
              child: GestureDetector(
                onTap: _clear,
                behavior: HitTestBehavior.opaque,
                // The glyph is 17pt and the target around it is not: a clear
                // button that has to be aimed at is the reason people delete a
                // query one character at a time.
                child: SizedBox(
                  width: 32,
                  height: 36,
                  child: Icon(
                    CupertinoIcons.xmark_circle_fill,
                    size: 17,
                    color: music.textDisabled,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- material

  Widget _material(BuildContext context) {
    final music = context.music;
    // Material's body-large, which is what the M3 search bar is specified in.
    final style = AppText.body.copyWith(
      fontSize: 16,
      color: music.textPrimary,
    );

    return Material(
      color: music.surfaceRaised,
      // Fully rounded, which is the M3 search bar's own shape rather than a
      // rounding trend: it is what tells a search bar apart from the outlined
      // rectangles every other field on the screen is.
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        // Tapping anywhere on the bar puts the caret in it, with the ripple
        // Android expects from a tapped surface. Without this the only live
        // target is the text itself and the padding around it is dead.
        onTap: _node.requestFocus,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          curve: Curves.easeOut,
          height: 56,
          // The M3 state layer, and the whole of how a search bar shows focus
          // there — no outline, no elevation change, no shadow.
          color: _focused ? music.hoverOverlay : Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
          child: Row(
            children: [
              SizedBox(
                width: 48,
                child: Icon(
                  Icons.search,
                  size: 24,
                  color: music.textSecondary,
                ),
              ),
              Expanded(
                child: _text(
                  context,
                  style: style,
                  hintColor: music.textSecondary,
                ),
              ),
              _whenNotEmpty(
                (context) => IconButton(
                  onPressed: _clear,
                  tooltip: 'Clear search',
                  iconSize: 24,
                  color: music.textSecondary,
                  icon: const Icon(Icons.close),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
            ],
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ fluent

  Widget _fluent(BuildContext context) {
    final music = context.music;
    final accent = Theme.of(context).colorScheme.primary;
    final style = AppText.body.copyWith(color: music.textPrimary);

    // Clipped rather than left to overflow: the accent stripe below is a
    // plain rectangle, and without this its square corners would poke out
    // past the container's own rounded ones.
    return ClipRRect(
      borderRadius: AppRadius.allXs,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        height: 44,
        decoration: BoxDecoration(
          color: music.surfaceRaised,
          // Boxier than either phone, deliberately: WinUI's own text
          // controls are, and a stadium in a Windows toolbar reads as a web
          // page.
          borderRadius: AppRadius.allXs,
          // Uniform on every side. The accent underline a focused `TextBox`
          // draws on Windows is a separate layer below, not a fourth side of
          // this border — a `Border` cannot pair a `borderRadius` with a side
          // whose colour differs from the rest (Flutter's own restriction,
          // thrown as an assertion out of `Border.paint`), and this box's
          // corners are rounded.
          border: Border.all(color: music.divider),
        ),
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              child: Row(
                children: [
                  Icon(
                    Icons.search_rounded,
                    size: 19,
                    color: music.textSecondary,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: _text(
                      context,
                      style: style,
                      hintColor: music.textDisabled,
                    ),
                  ),
                  _whenNotEmpty(
                    (context) => IconButton(
                      onPressed: _clear,
                      tooltip: 'Clear search',
                      iconSize: 18,
                      color: music.textSecondary,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ),
                ],
              ),
            ),
            // The accent underline itself. It thickens rather than appears,
            // so nothing in the row above moves: a `Positioned` sibling takes
            // no space away from it, and the height animates from the same 1
            // logical pixel the divider-coloured base border already draws
            // at this edge — this is a second line laid directly over that
            // one, not a jump from nothing.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                curve: Curves.easeOut,
                height: _focused ? 2 : 1,
                color: _focused ? accent : music.divider,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
