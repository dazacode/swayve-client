/// Liking something, from wherever it is on screen.
///
/// The heart on a row, a tile, a header or a result is always one of these two
/// widgets. They exist because the design system's [LikeButton] is deliberately
/// dumb — it is handed a state and a callback, like every other component in
/// that directory — and repeating the selector and the store call at a dozen
/// call sites is how a product ends up with a dozen hearts that behave slightly
/// differently.
///
/// Both are `select`-based rather than `watch`-based, and that is the whole
/// performance story of this feature. The library store notifies on every song
/// played; a heart that watched it would rebuild once per song, per visible
/// row. These rebuild when their own answer changes and at no other time.
library;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/models/collections.dart';
import '../../core/models/track.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/haptics.dart';
import '../../design/design.dart';

/// The heart for one song.
class TrackLikeButton extends StatelessWidget {
  const TrackLikeButton({
    required this.track,
    this.color,
    this.dimColor,
    this.iconSize = 18,
    this.target = 32,
    super.key,
  });

  final Track track;
  final Color? color;
  final Color? dimColor;
  final double iconSize;
  final double target;

  @override
  Widget build(BuildContext context) {
    // By hash, and through the store's index rather than over its liked list.
    // The same recording filed twice under different names is one like, and
    // both copies of it wear a filled heart.
    final liked = context.select<LibraryStore, bool>(
      (s) => s.isLikedHash(track.hash),
    );

    return LikeButton.track(
      liked: liked,
      semanticLabel: 'Like ${track.title}',
      color: color,
      dimColor: dimColor,
      iconSize: iconSize,
      target: target,
      onPressed: () {
        // Answered in the hand, and answered on screen, before anything is sent
        // anywhere. The store writes the like to this device first and tells
        // the computer afterwards, so there is nothing here to wait for.
        Haptics.toggle();
        context.read<LibraryStore>().toggleLiked(track.id);
      },
    );
  }
}

/// The heart for a record.
///
/// An album has no like of its own — the database, the wire and "Liked songs"
/// are all about recordings — so this likes the songs on it. See [LikeState]
/// for why a part-liked album fills in rather than clearing.
class AlbumLikeButton extends StatelessWidget {
  const AlbumLikeButton({
    required this.album,
    this.color,
    this.dimColor,
    this.iconSize = 18,
    this.target = 32,
    super.key,
  });

  final Album album;
  final Color? color;
  final Color? dimColor;
  final double iconSize;
  final double target;

  @override
  Widget build(BuildContext context) {
    final state = context.select<LibraryStore, LikeState>(
      (s) => s.albumLike(album),
    );

    return LikeButton(
      state: state,
      semanticLabel: 'Like the album ${album.displayName}',
      color: color,
      dimColor: dimColor,
      iconSize: iconSize,
      target: target,
      onPressed: () {
        Haptics.toggle();
        context.read<LibraryStore>().toggleAlbumLiked(album);
      },
    );
  }
}
