/// What Genius's crowd wrote about one lyric line.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/diagnostics/log.dart';
import '../../core/diagnostics/log_event.dart';
import '../../core/lyrics/genius_models.dart';
import '../../core/utils/external_url.dart';
import '../../core/widgets/common.dart' show SheetGrabber;
import '../../design/design.dart';

/// Shows every [GeniusAnnotation] attached to the line that was tapped.
///
/// Almost always one; a line can carry more than one when Genius does, and
/// dropping the rest would be throwing away real community content for no
/// reason — so all of them land in the one sheet, in the order they were
/// given.
Future<void> showAnnotationSheet(
  BuildContext context,
  List<GeniusAnnotation> annotations,
) {
  if (annotations.isEmpty) return Future<void>.value();

  // Usually opens from inside Now Playing/lyrics, already `immersive` — see
  // `ChromeBridge`'s own doc comment for why a nested `popover` on top of
  // that is harmless. `ChromeRouteObserver` classifies the `PopupRoute` this
  // presents without being told.
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: context.music.surface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: AppRadii.topLarge),
    builder: (sheetContext) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.78,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SheetGrabber(),
              const Padding(
                padding: EdgeInsets.fromLTRB(
                  AppSpace.md,
                  AppSpace.xs,
                  AppSpace.md,
                  AppSpace.sm,
                ),
                child: UtilityLabel('Annotation'),
              ),
              for (var i = 0; i < annotations.length; i++) ...[
                if (i > 0)
                  Divider(
                    height: AppSpace.md,
                    color: sheetContext.music.divider,
                  ),
                AnnotationEntry(annotation: annotations[i]),
              ],
              const SizedBox(height: AppSpace.md),
            ],
          ),
        ),
      ),
    ),
  );
}

/// One note: the text, who wrote it and how the community voted, and a way
/// through to the full page when Genius gave one.
///
/// Public — [showAnnotationSheet] and [AnnotationRail] both render Genius's
/// notes in exactly this shape, and duplicating the markup for a persistent
/// rail rather than reusing it would be two places for the same content to
/// drift apart.
class AnnotationEntry extends StatelessWidget {
  const AnnotationEntry({required this.annotation, super.key});

  final GeniusAnnotation annotation;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    // A cache entry saved before [AnnotationBlock] existed, or a hand-built
    // annotation in a test, carries no blocks at all — falling back to the
    // flat text as a single block is what keeps either of those rendering
    // exactly as they always did, rather than showing nothing.
    final blocks = annotation.blocks.isNotEmpty
        ? annotation.blocks
        : [AnnotationTextBlock(annotation.bodyPlain)];

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.md,
        vertical: AppSpace.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final block in blocks)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpace.sm),
              child: switch (block) {
                AnnotationTextBlock(:final text) => Text(
                  text,
                  style: AppType.body.copyWith(color: music.textPrimary),
                ),
                AnnotationImageBlock(:final url) => _AnnotationImage(url: url),
              },
            ),
          Row(
            children: [
              if (annotation.authorName != null)
                Expanded(
                  child: Text(
                    'Annotated by ${annotation.authorName}',
                    style: AppType.metadata.copyWith(
                      color: music.textSecondary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                )
              else
                const Spacer(),
              Text(
                '${annotation.votesTotal} votes',
                style: AppType.metadata.copyWith(color: music.textSecondary),
              ),
            ],
          ),
          if (annotation.url case final Uri url) ...[
            const SizedBox(height: AppSpace.sm),
            GestureDetector(
              onTap: () => unawaited(openExternalUrl(url, context: context)),
              behavior: HitTestBehavior.opaque,
              child: Text(
                'Read on Genius',
                style: AppType.control.copyWith(color: music.textPrimary),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// One picture embedded in an annotation — a mural, a screenshot, whatever
/// Genius's crowd attached.
///
/// Shown at its own aspect ratio, filling the width it's given — Genius
/// never hands back an image's dimensions ahead of loading it, so the box
/// this sits in is a fixed placeholder shape only until the first frame
/// decodes, then settles to whatever the picture actually is. Tapping it
/// opens a full-screen, pinch-to-zoom preview; a load that fails falls back
/// to a plain link rather than a blank box.
class _AnnotationImage extends StatelessWidget {
  const _AnnotationImage({required this.url});

  final Uri url;

  /// The shape of the loading placeholder, before the real picture's own
  /// ratio is known. Landscape, because most of what gets pasted into an
  /// annotation — a screenshot, a photo, a meme — is wider than it is tall;
  /// picking anything is a guess, and this is the least wrong one.
  static const _placeholderAspectRatio = 16 / 9;

  @override
  Widget build(BuildContext context) {
    // Reused by every provider so the app's in-memory image cache is asked
    // about the exact same key whether this annotation is showing in the
    // rail, the sheet, or the full-screen preview below — a second widget
    // asking for the same URL costs nothing once the first has decoded it.
    final image = NetworkImage(url.toString());

    return GestureDetector(
      onTap: () => _openPreview(context, image),
      child: ClipRRect(
        borderRadius: AppRadii.allMedium,
        child: Image(
          image: image,
          width: double.infinity,
          fit: BoxFit.fitWidth,
          // A broken or since-removed image is not a reason to show an error
          // glyph in the middle of somebody's lyrics annotation, but silence
          // in the UI shouldn't mean silence everywhere — logged here so a
          // real, recurring failure (a host that blocks this request, a dead
          // link) is something that shows up in diagnostics rather than
          // looking indistinguishable from "there was never an image".
          errorBuilder: (context, error, stackTrace) {
            Log.warn(
              LogSubsystem.network,
              'Annotation image failed to load',
              error: error,
            );
            return AspectRatio(
              aspectRatio: _placeholderAspectRatio,
              child: _AnnotationImageFallback(url: url),
            );
          },
          loadingBuilder: (context, child, progress) {
            if (progress == null) return child;
            return AspectRatio(
              aspectRatio: _placeholderAspectRatio,
              child: ColoredBox(
                color: context.music.surfaceRaised,
                child: const Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _openPreview(BuildContext context, ImageProvider image) {
    unawaited(
      showDialog<void>(
        context: context,
        barrierColor: Colors.black,
        builder: (dialogContext) => Dialog.fullscreen(
          backgroundColor: Colors.black,
          child: Stack(
            children: [
              Positioned.fill(
                // Tapping the backdrop closes the preview; panning or
                // pinching the picture itself does not, since
                // [InteractiveViewer] claims that gesture first.
                child: GestureDetector(
                  onTap: () => Navigator.of(dialogContext).pop(),
                  child: InteractiveViewer(
                    minScale: 1,
                    maxScale: 5,
                    child: Center(child: Image(image: image)),
                  ),
                ),
              ),
              Positioned(
                top: 0,
                right: 0,
                child: SafeArea(
                  child: IconButton(
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(dialogContext).pop(),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Stands in for a picture that couldn't be loaded in-app.
///
/// Genius still knows this annotation had one, so the honest answer to a
/// failed load is a way to see it another way — a browser, off this app's
/// own network path — not a blank box that reads the same as "no picture was
/// ever here".
class _AnnotationImageFallback extends StatelessWidget {
  const _AnnotationImageFallback({required this.url});

  final Uri url;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    return ColoredBox(
      color: music.surfaceRaised,
      child: Center(
        child: GestureDetector(
          onTap: () => unawaited(openExternalUrl(url, context: context)),
          behavior: HitTestBehavior.opaque,
          child: Text(
            'View image',
            style: AppType.control.copyWith(
              color: music.textSecondary,
              decoration: TextDecoration.underline,
            ),
          ),
        ),
      ),
    );
  }
}
