import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The system volume slider, drawn by iOS itself.
///
/// `MPVolumeView`'s slider half behind a platform view — the AirPlay-aware
/// system control, not a redrawn one against the app's own audio engine.
/// Its sibling half, the route button, is `MPVolumeView.showsRouteButton`,
/// deprecated since iOS 13 in favour of `AVRoutePickerView` — which
/// [OutputRouteButton] already wraps — so this view switches that half off
/// and shows only the slider, the one part of `MPVolumeView` with no
/// replacement.
///
/// Nothing renders anywhere else: Android and Windows have no single widget
/// for this, and their own hardware-button volume overlay is the platform's
/// native answer already.
class VolumeSlider extends StatelessWidget {
  const VolumeSlider({required this.color, this.height = 32, super.key});

  /// The slider's own tint. Passed in rather than read from a fixed ground
  /// slot: this sits on Now Playing's poster field, not on the ordinary
  /// canvas, so the caller is the one that knows which ink is legible where
  /// it is placed.
  final Color color;

  final double height;

  @override
  Widget build(BuildContext context) {
    if (!Platform.isIOS) return const SizedBox.shrink();

    return SizedBox(
      height: height,
      child: UiKitView(
        viewType: 'dev.seanmusic.music_sync/volume_slider',
        creationParams: _hex(color),
        creationParamsCodec: const StandardMessageCodec(),
      ),
    );
  }

  /// `#RRGGBB`, the same encoding `OutputRouteButton` sends its own tint in.
  static String _hex(Color color) {
    final value = color.toARGB32() & 0xFFFFFF;
    return '#${value.toRadixString(16).padLeft(6, '0')}';
  }
}
