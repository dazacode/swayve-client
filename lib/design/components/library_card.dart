import 'package:flutter/widgets.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../tokens/app_space.dart';
import '../tokens/app_type.dart';
import 'poster.dart';
import 'utility_label.dart';

/// The Library Card: a designed, brand-correct image somebody can save and
/// send anywhere, with a QR at the centre of it that Swayve resolves into an
/// invite.
///
/// Built entirely from the poster register — [PosterField] for the field,
/// [BleedHeadline] for the name, [UtilityLabel] for the small print — because
/// that register already is what this brief is asking for: bold typography,
/// strong geometry, one dominant idea per page, no glass, no gradient, no
/// borrowed chrome. A generic white QR-code utility screen was never going to
/// come from a different set of parts; it was going to come from not reaching
/// for this one.
///
/// Deliberately not the widget any screen puts straight on a phone or a
/// window: it is sized to its own fixed canvas
/// ([LibraryShareCard.width]/[LibraryShareCard.height]) so the exported image
/// looks the same regardless of what device happened to render it, the same
/// reasoning [HeroArtwork] gives a poster's one big image a floor and a
/// ceiling rather than letting it fill whatever space it is handed.
class LibraryShareCard extends StatelessWidget {
  const LibraryShareCard({
    required this.libraryName,
    required this.trackCount,
    required this.albumCount,
    required this.qrData,
    required this.seed,
    super.key,
  });

  /// "Sean's Library.", as the owner named it.
  final String libraryName;

  final int trackCount;
  final int albumCount;

  /// The invite payload, already encoded — this widget draws a QR, it does
  /// not know what an invite is.
  final String qrData;

  /// Distinguishes one library's field colour from another's, the same way
  /// an album's poster field is seeded from something that identifies the
  /// release. Pass the library's own id.
  final String seed;

  static const double width = 480;
  static const double height = 600;

  /// The white module round the QR needs to stay white on either ground — a
  /// scanner reads dark modules against a light field and a quiet zone, and
  /// this is a machine-readable object rather than a piece of the interface.
  /// Exactly the same reasoning `_PairingSection`'s QR already codifies for
  /// the live pairing code; kept here as its own constant because a card
  /// this size wants a visibly larger code than that one does.
  static const double _qrSize = 232;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: height,
      child: PosterField(
        seed: seed,
        bounded: true,
        borderRadius: AppRadii.allLarge,
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // The wordmark: Geist Black at -1.1 tracking, which is the
              // whole of this product's wordmark — inventing a second
              // treatment for it here would be a second identity rather than
              // a variant of one.
              //
              // Set on [AppType.section] itself rather than on section with a
              // 22 written over it. The size was the one part of this that was
              // not coming from the scale, and a wordmark two points off the
              // nearest step is not a decision anybody made — it is a number
              // that was measured once. The desktop rail still writes its own
              // 22 for the same six letters and should come to this the next
              // time that file is open.
              Text(
                'SWAYVE',
                style: AppType.section.copyWith(
                  fontWeight: FontWeight.w900,
                  letterSpacing: -1.1,
                ),
              ),
              const Spacer(),
              BleedHeadline(libraryName, maxLines: 2),
              const SizedBox(height: AppSpace.sm),
              UtilityLabel(
                '${_count(trackCount, 'track')} · '
                '${_count(albumCount, 'album')}',
              ),
              const Spacer(),
              Center(
                child: Container(
                  padding: const EdgeInsets.all(AppSpace.md),
                  decoration: const BoxDecoration(
                    // White on either ground, deliberately — see the class
                    // doc. Not a token: a QR module has to be literally
                    // white, not "whatever `surface` resolves to today".
                    color: Color(0xFFFFFFFF),
                    borderRadius: AppRadii.allSmall,
                  ),
                  child: QrImageView(
                    data: qrData,
                    size: _qrSize,
                    backgroundColor: const Color(0xFFFFFFFF),
                    padding: EdgeInsets.zero,
                    errorCorrectionLevel: QrErrorCorrectLevel.M,
                  ),
                ),
              ),
              const SizedBox(height: AppSpace.md),
              Center(child: UtilityLabel('Scan to listen')),
            ],
          ),
        ),
      ),
    );
  }

  static String _count(int n, String noun) =>
      '$n ${n == 1 ? noun : '${noun}s'}';
}
