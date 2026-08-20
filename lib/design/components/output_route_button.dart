import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../theme/music_theme.dart';

/// The system audio output switcher (speaker / AirPods / Bluetooth), drawn by
/// iOS itself rather than by this app.
///
/// A native `AVRoutePickerView` behind a platform view, because Flutter has no
/// way to open Apple's own output sheet — and no business trying to redraw
/// it. Nothing renders anywhere else: Android and Windows already show the
/// active output through the system volume UI, so there is nothing for this
/// widget to do there.
class OutputRouteButton extends StatelessWidget {
  const OutputRouteButton({this.size = 22, super.key});

  final double size;

  @override
  Widget build(BuildContext context) {
    if (!Platform.isIOS) return const SizedBox.shrink();

    return SizedBox(
      width: size,
      height: size,
      child: UiKitView(
        viewType: 'dev.seanmusic.music_sync/output_route_picker',
        creationParams: _hex(context.music.textPrimary),
        creationParamsCodec: const StandardMessageCodec(),
      ),
    );
  }

  /// `#RRGGBB`. This is a utility glyph among other icon-glyph controls, not
  /// "the live thing" — the accent colour is rationed for state that is
  /// actually happening, which a route picker is not.
  static String _hex(Color color) {
    final value = color.toARGB32() & 0xFFFFFF;
    return '#${value.toRadixString(16).padLeft(6, '0')}';
  }
}
