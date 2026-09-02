import 'package:material_ui/material_ui.dart';

import '../../core/utils/formatting.dart';
import '../../design/design.dart';
import '../../desktop/intake/music_place.dart';

/// One place the sweep turned up, and the tick that decides its fate.
///
/// This row is the whole setup flow's load-bearing element: it is where a
/// person who could not tell you where their music is finds out, and where
/// they agree to something being done about it. So it answers three questions
/// at a glance, in the order they are actually asked — *what is this*, *how
/// much is in it*, and *whose music is it* — and the path, which is the
/// question only a computer asks, comes last and quietest.
class MusicPlaceRow extends StatelessWidget {
  const MusicPlaceRow({
    required this.place,
    required this.selected,
    required this.onChanged,
    super.key,
  });

  final MusicPlace place;
  final bool selected;

  /// Null when the row cannot be ticked, which is how a place already inside
  /// the sandbox is shown: present and accounted for, but not on offer.
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final enabled = onChanged != null;

    // The row states its own condition rather than relying on the tick being
    // absent, because "not offered" and "offered and not chosen" look
    // identical at a glance and mean opposite things.
    final note = place.alreadyInLibrary ? 'Already in your library' : null;

    return Semantics(
      checked: selected,
      enabled: enabled,
      label: place.shortName,
      value:
          '${pluralize(place.fileCount, 'song')}, '
          '${formatBytes(place.totalBytes)}${note == null ? '' : '. $note'}',
      excludeSemantics: true,
      child: InkWell(
        onTap: enabled ? () => onChanged!(!selected) : null,
        borderRadius: AppRadii.allMedium,
        hoverColor: music.hoverOverlay,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.sm,
            vertical: AppSpace.md,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Tick(selected: selected, enabled: enabled),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: _Details(place: place, note: note),
              ),
              const SizedBox(width: AppSpace.md),
              _Amount(place: place),
            ],
          ),
        ),
      ),
    );
  }
}

/// The tick itself.
///
/// A filled accent square rather than the platform checkbox. The platform one
/// would be correct almost everywhere in this app — §"native interactions"
/// says behaviour belongs to the platform — but this control is the single
/// thing a person is here to operate, at a size the system checkbox does not
/// offer, and the accent is exactly the right meaning: these are the places
/// that are about to become live.
class _Tick extends StatelessWidget {
  const _Tick({required this.selected, required this.enabled});

  final bool selected;
  final bool enabled;

  static const _size = 22.0;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return AnimatedContainer(
      duration: AppMotion.of(context, AppMotion.instant),
      width: _size,
      height: _size,
      decoration: BoxDecoration(
        color: selected ? music.accentField : Colors.transparent,
        borderRadius: AppRadii.allSmall,
        border: Border.all(
          color: selected
              ? music.accentField
              : enabled
              ? music.dividerStrong
              : music.divider,
          width: 1.5,
        ),
      ),
      child: selected
          ? Icon(Icons.check_rounded, size: 16, color: music.onAccentField)
          : null,
    );
  }
}

class _Details extends StatelessWidget {
  const _Details({required this.place, required this.note});

  final MusicPlace place;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          place.shortName,
          style: AppType.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        // A short path is its own title — `D:\Music` has nothing to trim — and
        // printing it again underneath is the same string twice, which reads
        // as a rendering fault rather than as detail.
        if (place.shortName != place.path) ...[
          const SizedBox(height: AppSpace.xxs),
          Text(
            place.path,
            style: AppType.monoSmall.copyWith(color: music.textDisabled),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        if (place.sampleNames.isNotEmpty) ...[
          const SizedBox(height: AppSpace.xs),
          Text(
            place.sampleNames.join(' · '),
            style: AppType.metadata.copyWith(color: music.textSecondary),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        if (note != null) ...[
          const SizedBox(height: AppSpace.xs),
          StatusLabel(note!, tone: StatusTone.positive),
        ],
      ],
    );
  }
}

/// How much is in there, which is what somebody actually weighs the row on.
class _Amount extends StatelessWidget {
  const _Amount({required this.place});

  final MusicPlace place;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text('${place.fileCount}', style: AppType.title),
        const SizedBox(height: AppSpace.xxs),
        Text(
          place.fileCount == 1 ? 'song' : 'songs',
          style: AppType.caption.copyWith(color: music.textSecondary),
        ),
        const SizedBox(height: AppSpace.xs),
        Text(
          formatBytes(place.totalBytes),
          style: AppType.caption.copyWith(color: music.textDisabled),
        ),
      ],
    );
  }
}
