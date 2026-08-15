import 'package:flutter/widgets.dart';

import '../theme/music_theme.dart';
import '../tokens/app_space.dart';
import '../tokens/app_type.dart';

/// How a piece of status should read.
enum StatusTone {
  /// Ordinary information carrying no judgement.
  neutral,

  /// Finished, held locally, safe.
  positive,

  /// Happening right now.
  active,

  /// Degraded but working.
  caution,

  /// Failed.
  negative,
}

/// A small status mark: a dot and a word.
///
/// Not a pill. A filled capsule around every piece of state turns a library
/// into a bag of badges, and the design already has a quieter way to say this —
/// uppercase type at caption size, with a dot doing the colour work.
///
/// Colour is never the only signal (§50): the word is always present, and the
/// dot is a shape as well as a hue.
class StatusLabel extends StatelessWidget {
  const StatusLabel(
    this.label, {
    this.tone = StatusTone.neutral,
    this.showDot = true,
    super.key,
  });

  final String label;
  final StatusTone tone;

  /// The dot can be dropped where the surrounding context already makes the
  /// state obvious — inside a row that is visibly downloading, for instance.
  final bool showDot;

  Color _color(BuildContext context) {
    final music = context.music;
    return switch (tone) {
      StatusTone.neutral => music.textSecondary,
      StatusTone.positive => music.onDevice,
      StatusTone.active => music.syncing,
      StatusTone.caution => music.caution,
      StatusTone.negative => music.negative,
    };
  }

  @override
  Widget build(BuildContext context) {
    final color = _color(context);

    return Semantics(
      label: label,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDot) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color,
              ),
            ),
            const SizedBox(width: AppSpace.xs),
          ],
          Flexible(
            child: Text(
              label.toUpperCase(),
              style: AppType.utility.copyWith(color: color),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

/// Where a track currently lives, in the product's own words.
///
/// The vocabulary is fixed here rather than composed at each call site, because
/// the whole point of §45 is that the same state is described with the same two
/// words everywhere in the app. Nothing in the interface says `cached`,
/// `remote` or `LAN`.
abstract final class Availability {
  /// Held on this device; plays with everything else switched off.
  ///
  /// The single label for that figure, everywhere it is counted — Home,
  /// Library, Explore and Settings each had their own wording for it ("On
  /// device", "On this phone", "On Sean's iPhone"), which made one number look
  /// like four different measurements.
  static const onDevice = 'On device';

  /// Playing over the network, from a library that is answering.
  ///
  /// Replaces the old `onPc`, which was the wrong shape once a phone could
  /// reach more than one library and none of them was necessarily a PC — the
  /// music might be on a home server, or on somebody else's machine. Where the
  /// library's name is known the interface says the name; this is what it says
  /// when it is describing the *state* rather than the place.
  static const streaming = 'Streaming';

  /// Coming across now.
  static const syncing = 'Syncing';

  /// Known to the library, not yet held.
  static const available = 'Available';

  /// The library holding it can't be reached.
  static const offline = 'Offline';

  /// The transfer failed.
  static const failed = 'Failed';

  const Availability._();
}
