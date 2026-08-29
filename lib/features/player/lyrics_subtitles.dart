/// The quiet second and third lines under a lyric — a romanization and an
/// English translation — each opt-in and each answering a different
/// question.
///
/// A pronunciation is a pure function of the text: deterministic, offline,
/// instant, and available the moment somebody turns it on. A translation
/// leaves the device, so it is fetched lazily and only while
/// [showTranslation] is actually true — see `TranslationService.translateOnce`
/// for why that call is safe to make from a widget with no debounce of its
/// own.
library;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/localization/search_text.dart';
import '../../core/localization/translation_service.dart';
import '../../design/design.dart';

/// Below one lyric line: a romanization when [showPronunciation] asks for one
/// and the text has one, and a translation when [showTranslation] is on and
/// one comes back.
class LyricsSubtitles extends StatefulWidget {
  const LyricsSubtitles({
    required this.text,
    required this.showPronunciation,
    required this.showTranslation,
    required this.pronunciationColor,
    required this.translationColor,
    super.key,
  });

  final String text;
  final bool showPronunciation;
  final bool showTranslation;
  final Color pronunciationColor;
  final Color translationColor;

  @override
  State<LyricsSubtitles> createState() => _LyricsSubtitlesState();
}

class _LyricsSubtitlesState extends State<LyricsSubtitles> {
  Future<String?>? _translationFuture;

  @override
  void initState() {
    super.initState();
    if (widget.showTranslation) _requestTranslation();
  }

  @override
  void didUpdateWidget(LyricsSubtitles old) {
    super.didUpdateWidget(old);
    // A row recycled onto a different line, or the switch turning on after
    // this was already built, both need a fresh request — but a rebuild that
    // changes neither must not re-ask for the same text over and over.
    final textChanged = old.text != widget.text;
    final translationTurnedOn = !old.showTranslation && widget.showTranslation;
    if (textChanged || translationTurnedOn) {
      if (widget.showTranslation) {
        _requestTranslation();
      } else {
        _translationFuture = null;
      }
    }
  }

  void _requestTranslation() {
    _translationFuture = context.read<TranslationService>().translateOnce(widget.text);
  }

  @override
  Widget build(BuildContext context) {
    final candidates = widget.showPronunciation
        ? transliterations(widget.text)
        : const <String>[];
    final pronunciation = candidates.isEmpty ? null : candidates.first;

    if (pronunciation == null && !widget.showTranslation) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (pronunciation != null)
          Text(
            pronunciation,
            style: AppType.caption.copyWith(
              color: widget.pronunciationColor,
              fontStyle: FontStyle.italic,
            ),
          ),
        if (widget.showTranslation)
          FutureBuilder<String?>(
            future: _translationFuture,
            builder: (context, snap) {
              final translated = snap.data;
              if (translated == null || translated.isEmpty) {
                return const SizedBox.shrink();
              }
              return Text(
                translated,
                style: AppType.caption.copyWith(color: widget.translationColor),
              );
            },
          ),
      ],
    );
  }
}
