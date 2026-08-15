import 'package:material_ui/material_ui.dart';

import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../design/design.dart';
import 'seek_hold.dart';

/// Where the two timestamps sit relative to the line.
enum SeekLabels {
  /// No timestamps at all.
  none,

  /// Under the line, pushed to either edge. The full-screen player.
  below,

  /// Either side of the line, on one row. The desktop strip, which has width
  /// to spare and no height to give away.
  inline,
}

/// The scrubber, wired straight to the player's position stream.
///
/// A thin line rather than a piece of hardware: the track is two pixels, the
/// handle is small, and there is no elevation under it. What is being shown is
/// how far through a song you are, and a chunky slider makes that read as a
/// setting rather than as progress.
///
/// The right-hand time is always the *remaining* time, negative. It answers the
/// question people actually ask a player — how long is left — where the total
/// duration makes them do the subtraction themselves.
///
/// Position arrives only through [PlayerController.positionStream], and the
/// [StreamBuilder] is kept as the innermost thing that rebuilds, so ten updates
/// a second cost one row of text and a line rather than a whole screen.
class SeekBar extends StatefulWidget {
  const SeekBar({
    required this.player,
    this.labels = SeekLabels.below,
    this.dense = false,
    super.key,
  });

  final PlayerController player;

  final SeekLabels labels;

  /// Slightly tighter geometry, for the desktop transport strip.
  final bool dense;

  @override
  State<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<SeekBar> {
  /// Non-null while a drag is in flight. The handle follows the finger instead
  /// of the stream for as long as it is set, so the bar never fights the
  /// gesture it is being given.
  double? _dragValue;

  /// And after the finger lifts, until the stream agrees. See [SeekHold]:
  /// dropping the drag value the instant the gesture ends paints one frame back
  /// where the song used to be, which is the flicker.
  final _held = SeekHold();

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Duration>(
      stream: widget.player.positionStream,
      builder: (context, snapshot) {
        // Read fresh on every tick: a track's real duration arrives from the
        // engine after the source loads, and the tagged value stands in
        // meanwhile.
        final duration = widget.player.duration;
        final position = snapshot.data ?? Duration.zero;
        final totalMs = duration.inMilliseconds.toDouble();
        final positionMs = position.inMilliseconds
            .clamp(0, duration.inMilliseconds)
            .toDouble();
        final value = _dragValue ?? _held.resolve(positionMs);
        // Both figures are read off the value actually on the bar, so the
        // elapsed time and the handle cannot disagree for a tick.
        final shown = Duration(milliseconds: value.round());
        final remaining = duration - shown;

        final line = AppSlider(
          min: 0,
          max: totalMs <= 0 ? 1 : totalMs,
          value: totalMs <= 0 ? 0 : value.clamp(0, totalMs),
          trackHeight: widget.dense ? 2 : 3,
          thumbRadius: widget.dense ? 4 : 5,
          semanticLabel: 'Seek',
          onChanged: totalMs <= 0
              ? null
              : (next) => setState(() => _dragValue = next),
          onChangeEnd: (next) {
            widget.player.seek(Duration(milliseconds: next.round()));
            setState(() {
              _held.hold(next);
              _dragValue = null;
            });
          },
        );

        final elapsed = formatDuration(shown);
        final left = remaining.isNegative
            ? formatDuration(duration)
            : '-${formatDuration(remaining)}';

        return switch (widget.labels) {
          SeekLabels.none => line,
          SeekLabels.inline => Row(
              children: [
                _Time(elapsed, align: TextAlign.right),
                const SizedBox(width: AppSpace.xxs),
                Expanded(child: line),
                const SizedBox(width: AppSpace.xxs),
                _Time(left),
              ],
            ),
          SeekLabels.below => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                line,
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: AppSpace.xs),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        elapsed,
                        style: AppType.monoSmall
                            .copyWith(color: context.music.textSecondary),
                      ),
                      Text(
                        left,
                        style: AppType.monoSmall
                            .copyWith(color: context.music.textSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
        };
      },
    );
  }
}

/// A fixed-width timestamp, so the line either side of it doesn't shift as the
/// digits change.
class _Time extends StatelessWidget {
  const _Time(this.text, {this.align = TextAlign.left});

  final String text;
  final TextAlign align;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 46,
      child: Text(
        text,
        style: AppType.monoSmall.copyWith(color: context.music.textSecondary),
        textAlign: align,
      ),
    );
  }
}
