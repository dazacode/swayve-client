/// A name in a script somebody may not read, offered for translation without
/// being replaced by one.
///
/// The rule this product settled on is that the original title is canonical and
/// is never rewritten — a library that quietly turns ㄅㄆㄇ唱歌學注音 into *Learn
/// Zhuyin Through Song* has destroyed the only name the record actually has,
/// and no preference flipped afterwards gets it back. But that rule, taken
/// alone, leaves somebody who cannot read the script with a shelf of titles
/// they cannot tell apart.
///
/// So the translation is offered rather than applied. A name in a script this
/// device can see is not Latin gets a soft marker highlight and a small glyph;
/// tapping swaps it for the translation, tapping again puts it back. The
/// original is one tap away *always*, which is the whole difference between
/// this and a setting that rewrites a library.
///
/// ## Why the affordance is drawn from the script, not from the data
///
/// The highlight appears because the *text* is non-Latin, not because a
/// translation happens to be in hand. The alternative — only marking strings a
/// translation already exists for — makes the feature appear and disappear as a
/// background pass moves through the library, so the same title is tappable on
/// one screen and not on another. Tapping something with nothing cached simply
/// goes and asks.
///
/// ## What happens when translation is switched off
///
/// It ships off, because it sends names to somebody else's service. The
/// highlight still appears, and the first tap asks — once, plainly, with the
/// same words the setting uses — whether to turn it on. That is the one place
/// in the app where the feature explains itself at the moment somebody wants
/// it, rather than in a settings screen they would have to already know to
/// visit. Declining leaves it off and nothing is sent.
library;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../design/design.dart';
import '../widgets/adaptive.dart';
import 'search_text.dart';
import 'translation_service.dart';

/// [text], with a way to read it in English when it is not already.
class TranslatableText extends StatefulWidget {
  const TranslatableText(
    this.text, {
    required this.style,
    this.translation,
    this.maxLines,
    this.overflow,
    this.textAlign,
    super.key,
  });

  /// The name as the record carries it. Never modified, never replaced in
  /// storage, and always what the widget returns to.
  final String text;

  /// A translation already known — published by the source, or filled in by a
  /// background pass. When this is present a tap costs nothing and reaches no
  /// network.
  final String? translation;

  final TextStyle style;
  final int? maxLines;
  final TextOverflow? overflow;
  final TextAlign? textAlign;

  @override
  State<TranslatableText> createState() => _TranslatableTextState();
}

class _TranslatableTextState extends State<TranslatableText> {
  bool _showing = false;
  bool _asking = false;

  /// Fetched by tapping, as opposed to handed in. Held here rather than read
  /// back off the service every build so that the swap is instant on the second
  /// tap and does not depend on a cache lookup succeeding twice.
  String? _fetched;

  String? get _answer => widget.translation ?? _fetched;

  @override
  void didUpdateWidget(TranslatableText old) {
    super.didUpdateWidget(old);
    // A row recycled onto a different song must not keep showing the previous
    // one's translation. This widget is used inside lists, where that is not a
    // hypothetical.
    if (old.text != widget.text) {
      _showing = false;
      _fetched = null;
      _asking = false;
    }
  }

  Future<void> _tap() async {
    if (_asking) return;

    // Already reading the translation — put the original back. Instant, and
    // deliberately so: going back to the real name is not an operation that
    // should ever wait for anything.
    if (_showing) {
      setState(() => _showing = false);
      return;
    }

    if (_answer != null) {
      setState(() => _showing = true);
      return;
    }

    final service = context.read<TranslationService>();

    if (!service.enabled) {
      final agreed = await showAdaptiveConfirm(
        context,
        title: 'Translate titles?',
        // The same facts the setting states, in the same order. Somebody
        // agreeing here has been told exactly what somebody agreeing in
        // Settings was told — a shorter, friendlier version at the point of
        // use would be the app being vaguer precisely where it matters most.
        message: 'Song and artist names are sent to ${service.sourceName}, a '
            'translation service run by someone else, so they can be '
            'translated. Your audio is not sent, and nothing about what you '
            'have played is sent. The original titles are kept, and you can '
            'turn this off again at any time.',
        confirmLabel: 'Turn on',
        cancelLabel: 'Not now',
      );
      if (!agreed || !mounted) return;
      await service.setEnabled(true);
      if (!mounted) return;
    }

    setState(() => _asking = true);
    final answer = await service.translateOnce(widget.text);
    if (!mounted) return;
    setState(() {
      _asking = false;
      _fetched = answer;
      // Nothing came back. The highlight stays — the text is still in a script
      // worth offering — but there is no swap to make, and a message saying so
      // would be an error notice sitting under an album cover.
      _showing = answer != null;
    });
  }

  @override
  Widget build(BuildContext context) {
    // The cheap path, and the one almost every string in almost every library
    // takes. A Latin-script name gets no highlight, no gesture, no listener and
    // no rebuild — this has to be free to be usable on a list row.
    if (isLatinScript(widget.text)) {
      return Text(
        widget.text,
        style: widget.style,
        maxLines: widget.maxLines,
        overflow: widget.overflow,
        textAlign: widget.textAlign,
      );
    }

    final music = context.music;
    final shown = _showing ? _answer! : widget.text;

    // On a poster field the mark is drawn in the field's own ink, not in the
    // accent — the accent is itself a colour taken from some record, and
    // dropping one record's colour onto another record's field is two hues
    // arguing. `_FieldPlay` on Home settled this for the play control and the
    // same argument applies to a highlight sitting on an album's headline.
    // Off a field there is no such conflict and the accent is right.
    final poster = PosterSurface.maybeOf(context);
    final mark = poster?.ink ?? music.accent;

    // The mark is stronger while a translation is on screen, which is what says
    // "this is not the name on the record" without a label having to say it.
    final tint = mark.withValues(alpha: _showing ? 0.22 : 0.11);
    // Sized off the type rather than fixed, so the glyph beside a 40pt album
    // title and the one beside a 13pt row are both in proportion to the words
    // they belong to.
    final glyph = ((widget.style.fontSize ?? 16) * 0.62).clamp(11.0, 22.0);

    return Semantics(
      button: true,
      label: _showing
          ? '$shown, translated. Tap to show the original.'
          : '${widget.text}. Tap to translate.',
      onTap: _tap,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: _tap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppMotion.fast),
          curve: AppMotion.curve,
          padding: EdgeInsets.symmetric(
            horizontal: glyph * 0.32,
            vertical: glyph * 0.14,
          ),
          decoration: BoxDecoration(
            color: tint,
            borderRadius: AppRadii.allSmall,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Flexible(
                child: AnimatedSwitcher(
                  duration: AppMotion.of(context, AppMotion.fast),
                  switchInCurve: AppMotion.curve,
                  // Cross-fade with a small rise, so the two names read as one
                  // thing turning over rather than as two labels swapping
                  // places. The key is the text itself: an identical string
                  // must not animate, which happens when a translation comes
                  // back the same as the original.
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0, 0.16),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  ),
                  child: Text(
                    shown,
                    key: ValueKey(shown),
                    style: widget.style,
                    maxLines: widget.maxLines,
                    overflow: widget.overflow,
                    textAlign: widget.textAlign,
                  ),
                ),
              ),
              SizedBox(width: glyph * 0.34),
              Padding(
                // Nudged off the baseline so the glyph sits with the text
                // rather than on the line below it, which is what a bare
                // bottom-aligned icon does beside a tall script.
                padding: EdgeInsets.only(bottom: glyph * 0.16),
                child: _asking
                    ? AdaptiveSpinner(size: glyph * 0.9)
                    : Icon(
                        Icons.translate_rounded,
                        size: glyph,
                        color: mark,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
