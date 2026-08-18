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
///
/// The other half of this file is the answer when the music does *not* start.
/// A press that produces neither sound nor a sentence is the worst outcome the
/// product has: it is indistinguishable from a broken app, and the second press
/// that follows it is somebody checking whether the first one registered.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/diagnostics/log.dart';
import '../../core/diagnostics/log_event.dart';
import '../../core/models/track.dart';
import '../../core/services/app_role.dart';
import '../../core/services/player_controller.dart';
import '../../core/widgets/common.dart' show showAppMessage;

/// Whether a press of play is currently being carried out.
///
/// Exists so that the two things watching for a playback failure do not both
/// speak. A press reports its own outcome — it has a [BuildContext] in hand and
/// knows a person is waiting on this exact tap — and the standing listener in
/// the mini player covers everything else: a source that expires mid-album, an
/// engine that gives up while somebody is three screens away browsing. Without
/// the flag a failed press would produce two snack bars saying the same thing,
/// one after the other.
bool get playRequestInFlight => _inFlight > 0;
int _inFlight = 0;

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

  // A caller with nothing in its hands. Rare, and never nothing: it is an
  // album whose rows were all filtered away, a playlist somebody emptied, a
  // search that matched a heading and no songs. The controller treats it as a
  // no-op — correctly, because nobody asked it for anything — so this is the
  // only level that can tell the person their press was heard.
  if (tracks.isEmpty) {
    Log.warn(LogSubsystem.playback, 'Play pressed with nothing to play');
    showAppMessage(context, 'There is nothing here to play.', isError: true);
    return;
  }

  _inFlight++;
  try {
    // Started, not awaited.
    //
    // [PlayerController.playAll] publishes the queue, chooses the song and
    // notifies its listeners before its first `await` — see the note in that
    // method, which exists to keep it that way. So by the line below the mini
    // player is already on screen with the right song in it, and everything
    // still to come is work the player screen does not need in order to open:
    // a network round trip for a plugin address, then `setAudioSources`, which
    // on a cold engine also builds the AVPlayer and activates the audio
    // session.
    //
    // Awaiting all of that first is what produced the defect this shape fixes:
    // one tap, and two separate responses to it half a second apart — a card
    // sliding in at the bottom, a beat of nothing, then the full player
    // shoving up over the top of it. Opening on the same frame as the card
    // makes the player the thing that arrived, and the card the thing it was
    // already standing in front of.
    final pending = player.playAll(
      tracks,
      startIndex: startIndex,
      queueTitle: queueTitle,
      shuffle: shuffle,
      startAt: startAt,
    );

    // Nothing started: everything asked for is on a computer that is not
    // around. The controller has put that in words — but the only thing in the
    // app that reads those words is the player screen, and this is precisely
    // the branch where the player screen does not open. Said out loud here
    // instead, which is what turns "the app ignored me" into a sentence
    // somebody can act on.
    final refusal = player.lastError;
    if (refusal != null) {
      if (context.mounted) showAppMessage(context, refusal, isError: true);
      await pending;
      return;
    }

    if (isPhone && player.current != null && context.mounted) {
      // Unawaited on purpose: this future completes when the sheet is
      // *dismissed*, which is minutes away, and the load below has to keep
      // running behind it.
      unawaited(AppNavigator.openNowPlaying(context));
    }

    await pending;

    // A failure that only showed up once the engine had the source in hand.
    // The player screen carries this one itself when it is open, so this is
    // for the desktop and for a phone that stayed on the list.
    final failure = player.lastError;
    if (failure != null &&
        context.mounted &&
        !AppNavigator.isNowPlayingOpen) {
      showAppMessage(context, failure, isError: true);
    }
  } finally {
    _inFlight--;
  }
}

/// The single-track form, for a row in a list.
Future<void> playTrackAndShow(
  BuildContext context,
  Track track, {
  String? queueTitle,
}) =>
    playAndShow(context, [track], queueTitle: queueTitle);
