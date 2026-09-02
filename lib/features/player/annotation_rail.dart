/// The hover counterpart to [showAnnotationSheet]'s modal: the same Genius
/// notes, docked to the trailing edge of the screen instead of rising from
/// the bottom, for a wide desktop window where a sheet would cover the very
/// lyrics it is explaining.
library;

import 'package:material_ui/material_ui.dart';

import '../../core/lyrics/genius_models.dart';
import '../../design/design.dart';
import 'annotation_sheet.dart';

/// Every [GeniusAnnotation] for the line currently hovered, laid out as a
/// persistent column rather than [showAnnotationSheet]'s scrolling sheet —
/// same content, same header and dividers, different frame.
class AnnotationRail extends StatelessWidget {
  const AnnotationRail({
    required this.annotations,
    this.onEnter,
    this.onExit,
    super.key,
  });

  final List<GeniusAnnotation> annotations;

  /// Lets the caller keep the hover state open while the pointer has left the
  /// lyric line but landed on the rail itself — the gap between the two is
  /// real screen space a cursor has to cross.
  final VoidCallback? onEnter;
  final VoidCallback? onExit;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => onEnter?.call(),
      onExit: (_) => onExit?.call(),
      // Inset off every edge but the one against the lyrics column, so this
      // reads as a card set down on the poster field rather than a panel
      // bolted flush to the edge of the screen — the thing that made it look
      // like a web sidebar dropped onto an editorial page. The corner
      // rounding follows: all four now, where it used to be only the two
      // facing the lyrics, because a card floating in space has no edge left
      // that needs to read as flush.
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          0,
          AppSpace.md,
          AppSpace.md,
          AppSpace.md,
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: context.music.surface,
            borderRadius: AppRadii.allLarge,
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.35),
                blurRadius: 32,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: AppRadii.allLarge,
            child: SafeArea(
              left: false,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Padding(
                      padding: EdgeInsets.fromLTRB(
                        AppSpace.md,
                        AppSpace.sm,
                        AppSpace.md,
                        AppSpace.sm,
                      ),
                      child: UtilityLabel('Annotation'),
                    ),
                    for (var i = 0; i < annotations.length; i++) ...[
                      if (i > 0)
                        Divider(
                          height: AppSpace.md,
                          color: context.music.divider,
                        ),
                      AnnotationEntry(annotation: annotations[i]),
                    ],
                    const SizedBox(height: AppSpace.md),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
