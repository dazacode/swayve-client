/// The music video, given the whole screen.
///
/// ## Why this is a different composition rather than a bigger box
///
/// The poster is built around the record as an object: a disc that runs off the
/// right edge, an oversized title under it, everything else set small against
/// one gutter. That composition is *about* the artwork, and it is the right one
/// for listening.
///
/// Watching is a different act. The thing somebody asked for is moving, it is
/// the only thing on screen worth looking at, and every mark drawn beside it is
/// competing with it. So the video is not dropped into the record's slot with
/// the page left standing around it — the page gets out of the way: a black
/// ground, the picture at its own shape and as large as the screen allows, and
/// nothing else until somebody asks for it.
///
/// ## The chrome hides itself
///
/// Controls fade out while playing and come back on a tap. That is the one
/// interaction convention every video player on every platform already shares,
/// and it is what makes the difference between a video on a page and a video
/// somebody is watching. They stay put while paused, because a paused player
/// with hidden controls is a still image with no way out of it.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/models/track.dart';
import '../../core/utils/external_url.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/adaptive.dart';
import '../../design/design.dart';
import 'video_view.dart';

/// The full-screen video, with this app's own transport over it.
class WatchStage extends StatefulWidget {
  const WatchStage({
    required this.controller,
    required this.track,
    required this.onBackToRecord,
    required this.onClose,
    required this.onNext,
    required this.onPrevious,
    this.resolving = false,
    this.error,
    super.key,
  });

  /// The embed being watched, and the only way to drive it.
  final PluginVideoController controller;

  /// What is playing, for the title over the picture.
  final Track track;

  /// Leaves video mode for the poster, without stopping the queue.
  final VoidCallback onBackToRecord;

  /// Leaves the player entirely.
  final VoidCallback onClose;

  final VoidCallback onNext;
  final VoidCallback onPrevious;

  /// Whether a video is being resolved right now — on entry, or across a skip.
  final bool resolving;

  /// Why there is no video, when one was asked for and did not arrive.
  final String? error;

  @override
  State<WatchStage> createState() => _WatchStageState();
}

class _WatchStageState extends State<WatchStage> {
  /// How long the controls stay up after the last touch.
  static const _linger = Duration(seconds: 3);

  bool _chrome = true;
  Timer? _fade;

  /// Where the finger is while a drag is in progress, so the scrubber follows
  /// it instead of the player. Null when nobody is dragging.
  Duration? _dragging;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onPlayback);
    _restartFade();
  }

  @override
  void dispose() {
    _fade?.cancel();
    widget.controller.removeListener(_onPlayback);
    super.dispose();
  }

  void _onPlayback() {
    if (!mounted) return;
    // Controls come back the moment it stops, and stay. A paused player with
    // hidden controls is a still image with no way out of it.
    if (!widget.controller.playback.playing && !_chrome) {
      setState(() => _chrome = true);
      _fade?.cancel();
      return;
    }
    setState(() {});
  }

  void _restartFade() {
    _fade?.cancel();
    if (!_chrome) return;
    _fade = Timer(_linger, () {
      // Never while paused, and never while a finger is on the scrubber.
      if (!mounted ||
          !widget.controller.playback.playing ||
          _dragging != null) {
        return;
      }
      setState(() => _chrome = false);
    });
  }

  void _toggleChrome() {
    setState(() => _chrome = !_chrome);
    _restartFade();
  }

  void _touched() => _restartFade();

  @override
  Widget build(BuildContext context) {
    final playback = widget.controller.playback;
    final failure = widget.error ?? playback.error;

    return Scaffold(
      // Black rather than the canvas or a poster field. A video has its own
      // light in it, and any ground with a hue reads as a colour cast across
      // the picture — which is why every cinema, every television and every
      // other video player in the world does this.
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // The picture, centred and at its own shape. 16:9 is the shape
          // essentially every music video is; letterboxing it into a square to
          // match the record would be showing less of the thing somebody just
          // asked to see.
          //
          // Taken down entirely once the page has failed, rather than left
          // underneath the message. A refused embed does not go blank — it
          // draws the service's own apology, at the service's own size, with
          // the service's own button on it — so leaving it up put two error
          // messages on one screen, one of them in a band of grey across the
          // middle of the other, offering an escape this app had already
          // blocked in its navigation delegate. Only one of the two is this
          // app's to show, and it is not that one.
          if (failure == null)
            Center(
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: PluginVideoView(controller: widget.controller),
              ),
            ),

          // The whole picture is the tap target, under everything else.
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _toggleChrome,
            ),
          ),

          if (failure != null)
            Center(
              child: VideoUnavailable(
                message: failure,
                // The way out that the blocked button inside the frame was
                // offering, offered properly. A video the owner allows only on
                // YouTube is not a bug to report, it is a video that is one tap
                // away somewhere else — and this app has no business pretending
                // otherwise once it has been told exactly that.
                onOpen: () => unawaited(
                  openExternalUrl(
                    widget.controller.embed.uri,
                    context: context,
                  ),
                ),
                onBack: widget.onBackToRecord,
              ),
            )
          // Waiting only where there is something that will say when it has
          // stopped. `ready` is the adapter page's own word for "the player
          // exists and will take calls", and a page with no adapter on it never
          // says it — so gating the spinner on that alone left a permanent one
          // spinning over a video that was already playing, for every embed
          // this app cannot drive.
          else if (widget.resolving ||
              (widget.controller.canDrive && !playback.ready))
            const Center(child: AdaptiveSpinner(size: 28, color: Colors.white)),

          // Everything drawn over the picture, together, so one fade covers the
          // lot. Ignoring pointers when hidden matters: invisible controls that
          // still take taps would make the tap-to-show gesture work everywhere
          // except over the buttons.
          IgnorePointer(
            ignoring: !_chrome,
            child: AnimatedOpacity(
              opacity: _chrome ? 1 : 0,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              child: _Chrome(
                controller: widget.controller,
                track: widget.track,
                dragging: _dragging,
                onBackToRecord: widget.onBackToRecord,
                onClose: widget.onClose,
                onNext: widget.onNext,
                onPrevious: widget.onPrevious,
                onTouched: _touched,
                onDragStart: (at) => setState(() => _dragging = at),
                onDragUpdate: (at) => setState(() => _dragging = at),
                onDragEnd: (at) {
                  widget.controller.seek(at);
                  setState(() => _dragging = null);
                  _restartFade();
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Everything drawn over the picture.
class _Chrome extends StatelessWidget {
  const _Chrome({
    required this.controller,
    required this.track,
    required this.dragging,
    required this.onBackToRecord,
    required this.onClose,
    required this.onNext,
    required this.onPrevious,
    required this.onTouched,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
  });

  final PluginVideoController controller;
  final Track track;
  final Duration? dragging;
  final VoidCallback onBackToRecord;
  final VoidCallback onClose;
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final VoidCallback onTouched;
  final ValueChanged<Duration> onDragStart;
  final ValueChanged<Duration> onDragUpdate;
  final ValueChanged<Duration> onDragEnd;

  @override
  Widget build(BuildContext context) {
    final playback = controller.playback;

    return Stack(
      fit: StackFit.expand,
      children: [
        // Two scrims rather than one flat wash over the whole picture. A wash
        // dims the video everywhere including the middle, where there is
        // nothing drawn and nothing to make legible; a gradient at each end
        // pays for the text exactly where the text is.
        const Positioned(top: 0, left: 0, right: 0, child: _Scrim.top()),
        const Positioned(bottom: 0, left: 0, right: 0, child: _Scrim.bottom()),
        SafeArea(
          child: Column(
            children: [
              _TopBar(
                track: track,
                onBackToRecord: onBackToRecord,
                onClose: onClose,
              ),
              const Spacer(),
              _Transport(
                controller: controller,
                playback: playback,
                dragging: dragging,
                onTouched: onTouched,
                onNext: onNext,
                onPrevious: onPrevious,
                onDragStart: onDragStart,
                onDragUpdate: onDragUpdate,
                onDragEnd: onDragEnd,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A gradient that makes type legible over a moving picture.
class _Scrim extends StatelessWidget {
  const _Scrim.top() : _fromTop = true;
  const _Scrim.bottom() : _fromTop = false;

  final bool _fromTop;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Container(
      height: 180,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: _fromTop ? Alignment.topCenter : Alignment.bottomCenter,
          end: _fromTop ? Alignment.bottomCenter : Alignment.topCenter,
          colors: <Color>[
            Colors.black.withValues(alpha: 0.72),
            Colors.black.withValues(alpha: 0),
          ],
        ),
      ),
    ),
  );
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.track,
    required this.onBackToRecord,
    required this.onClose,
  });

  final Track track;
  final VoidCallback onBackToRecord;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.sm,
        vertical: AppSpace.xs,
      ),
      child: Row(
        children: [
          _GlassButton(
            icon: Icons.keyboard_arrow_down_rounded,
            semanticLabel: 'Close the player',
            onPressed: onClose,
          ),
          const SizedBox(width: AppSpace.xs),
          // The song, said quietly. A video usually has the title burned into
          // it somewhere, so this is a reminder of what is playing rather than
          // a headline — and the picture is what the eye should be on.
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppType.title.copyWith(color: Colors.white),
                ),
                Text(
                  track.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppType.metadata.copyWith(
                    color: Colors.white.withValues(alpha: 0.72),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpace.xs),
          // The way back to the record, which is the other half of the toggle
          // that got here. Named as a destination rather than as "stop
          // watching": one is where you are going, the other is only what you
          // are leaving.
          _GlassButton(
            icon: Icons.album_rounded,
            semanticLabel: 'Back to the record',
            onPressed: onBackToRecord,
          ),
        ],
      ),
    );
  }
}

/// The transport, over the picture.
///
/// Drawn only for what the embed actually declared. A scrubber over a page that
/// reports no position would be a line that never moves, and a seek bar on a
/// page that cannot seek is a control that swallows a drag and does nothing —
/// the SDK is explicit that an undeclared control must be disabled rather than
/// attempted.
class _Transport extends StatelessWidget {
  const _Transport({
    required this.controller,
    required this.playback,
    required this.dragging,
    required this.onTouched,
    required this.onNext,
    required this.onPrevious,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
  });

  final PluginVideoController controller;
  final EmbedPlayback playback;
  final Duration? dragging;
  final VoidCallback onTouched;
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final ValueChanged<Duration> onDragStart;
  final ValueChanged<Duration> onDragUpdate;
  final ValueChanged<Duration> onDragEnd;

  @override
  Widget build(BuildContext context) {
    final duration = playback.duration;
    final at = dragging ?? playback.position;

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.lg,
        0,
        AppSpace.lg,
        AppSpace.lg,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (controller.reportsPosition && duration != null) ...[
            _Scrubber(
              at: at,
              of: duration,
              enabled: controller.canSeek,
              onDragStart: onDragStart,
              onDragUpdate: onDragUpdate,
              onDragEnd: onDragEnd,
            ),
            const SizedBox(height: AppSpace.xxs),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _Time(at),
                // Counted down rather than up, which is the one number a
                // watcher actually wants: how much is left.
                _Time(duration - at, leading: '-'),
              ],
            ),
            const SizedBox(height: AppSpace.sm),
          ],
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _GlassButton(
                icon: Icons.skip_previous_rounded,
                semanticLabel: 'Previous',
                onPressed: () {
                  onTouched();
                  onPrevious();
                },
              ),
              // Skipping stays either way, and that is not an inconsistency:
              // previous and next move *this app's queue*, which is this app's
              // to move whatever is drawing the picture.
              if (controller.canDrive) ...[
                const SizedBox(width: AppSpace.lg),
                _PlayPause(
                  playing: playback.playing,
                  // Disabled rather than hidden while the page is still coming
                  // up. A button that appears late moves the two beside it; one
                  // that is there and quiet does not.
                  onPressed: playback.ready
                      ? () {
                          Haptics.toggle();
                          onTouched();
                          if (playback.playing) {
                            controller.pause();
                          } else {
                            controller.play();
                          }
                        }
                      : null,
                ),
              ],
              const SizedBox(width: AppSpace.lg),
              _GlassButton(
                icon: Icons.skip_next_rounded,
                semanticLabel: 'Next',
                onPressed: () {
                  onTouched();
                  onNext();
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The seek line.
///
/// Its own widget rather than a `Slider`, for the same reason the poster's is:
/// a Material slider brings a thumb, a ripple, a value indicator and a theme,
/// and none of those belong over a picture.
class _Scrubber extends StatelessWidget {
  const _Scrubber({
    required this.at,
    required this.of,
    required this.enabled,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
  });

  final Duration at;
  final Duration of;
  final bool enabled;
  final ValueChanged<Duration> onDragStart;
  final ValueChanged<Duration> onDragUpdate;
  final ValueChanged<Duration> onDragEnd;

  static const _track = 3.0;

  /// The height the gesture answers to, as opposed to the height drawn.
  ///
  /// A three-pixel line is the right mark and an impossible target. This is the
  /// same trick every row in the app uses for its own hit areas — see
  /// `touch.dart`.
  static const _reach = 28.0;

  Duration _at(double dx, double width) {
    final fraction = (dx / width).clamp(0.0, 1.0);
    return Duration(milliseconds: (of.inMilliseconds * fraction).round());
  }

  @override
  Widget build(BuildContext context) {
    final progress = of.inMilliseconds == 0
        ? 0.0
        : (at.inMilliseconds / of.inMilliseconds).clamp(0.0, 1.0);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: enabled
              ? (d) => onDragStart(_at(d.localPosition.dx, width))
              : null,
          onHorizontalDragUpdate: enabled
              ? (d) => onDragUpdate(_at(d.localPosition.dx, width))
              : null,
          onHorizontalDragEnd: enabled
              ? (_) => onDragEnd(_at(progress * width, width))
              : null,
          onTapDown: enabled
              ? (d) => onDragEnd(_at(d.localPosition.dx, width))
              : null,
          child: SizedBox(
            height: _reach,
            child: Center(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(_track),
                child: SizedBox(
                  height: _track,
                  child: Stack(
                    children: [
                      Container(color: Colors.white.withValues(alpha: 0.28)),
                      FractionallySizedBox(
                        widthFactor: progress,
                        child: Container(color: Colors.white),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Time extends StatelessWidget {
  const _Time(this.value, {this.leading = ''});

  final Duration value;
  final String leading;

  @override
  Widget build(BuildContext context) => Text(
    '$leading${formatDuration(value)}',
    style: AppType.caption.copyWith(
      color: Colors.white.withValues(alpha: 0.72),
      // Figures that do not shuffle as the seconds tick. The one place in
      // the app where a proportional digit would be visible as movement.
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    ),
  );
}

/// The one filled circle on the screen, as everywhere else in the app.
class _PlayPause extends StatelessWidget {
  const _PlayPause({required this.playing, required this.onPressed});

  final bool playing;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: playing ? 'Pause' : 'Play',
      child: GestureDetector(
        onTap: onPressed,
        child: Opacity(
          opacity: onPressed == null ? 0.4 : 1,
          child: Container(
            width: 64,
            height: 64,
            decoration: const BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
            ),
            child: Icon(
              playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              color: Colors.black,
              size: 34,
            ),
          ),
        ),
      ),
    );
  }
}

/// A control that reads over a picture whatever the picture is doing.
///
/// The disc behind it is what makes this possible: white ink alone disappears
/// against a bright frame, and a drop shadow under an icon reads as a smudge.
class _GlassButton extends StatelessWidget {
  const _GlassButton({
    required this.icon,
    required this.semanticLabel,
    required this.onPressed,
  });

  final IconData icon;
  final String semanticLabel;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticLabel,
      child: GestureDetector(
        onTap: onPressed,
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.35),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: Colors.white, size: 22),
        ),
      ),
    );
  }
}
