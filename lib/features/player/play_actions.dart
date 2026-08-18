/// Starting playback, and what should happen on screen when it starts.
///
/// Pressing play is a request to *listen to something*, and on a phone the
/// answer to that is the player — every music app on the platform raises it, so
/// an app that quietly starts audio behind the list you were reading feels
/// broken even though nothing went wrong. Swiping the player down leaves the
/// song running in the bar above the tabs, which is where it stays until it is
/// wanted again.
///
/// The desktop is the opposite case and deliberately so: its transport strip is
/// always visible at the foot of the window, so it has already answered the
/// question and taking the whole window to repeat it would be a nuisance.
library;

import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/models/track.dart';
import '../../core/services/app_role.dart';
import '../../core/services/player_controller.dart';

/// Plays [tracks] and, on a phone, brings up the player.
///
/// Everything that means "listen to this now" goes through here. Queueing
/// actions — play next, add to queue — deliberately do not: they are about a
/// later song, and hijacking the screen for one would be wrong.
/// [startAt] begins the named song part-way through, for the callers that are
/// resuming rather than starting. It is passed straight down to
/// [PlayerController.playAll], which is the one place that decides whether a
/// requested position still applies once the queue has been filtered and
/// rolled — so a screen asking to resume never has to reason about shuffle.
Future<void> playAndShow(
  BuildContext context,
  List<Track> tracks, {
  int? startIndex,
  String? queueTitle,
  bool? shuffle,
  Duration? startAt,
}) async {
  final player = context.read<PlayerController>();
  final isPhone = context.read<AppRole>().isMobile;

  await player.playAll(
    tracks,
    startIndex: startIndex,
    queueTitle: queueTitle,
    shuffle: shuffle,
    startAt: startAt,
  );

  if (!context.mounted || !isPhone) return;

  // Nothing started — everything asked for is still on the computer, and the
  // player controller has already put that in words. Opening an empty player
  // over the top would bury the one message worth reading.
  if (player.current == null) return;

  await AppNavigator.openNowPlaying(context);
}

/// The single-track form, for a row in a list.
Future<void> playTrackAndShow(
  BuildContext context,
  Track track, {
  String? queueTitle,
}) =>
    playAndShow(context, [track], queueTitle: queueTitle);
