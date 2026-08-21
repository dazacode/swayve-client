/// The visible surface `SessionCaptureController` presents while it waits
/// for a sign-in to finish.
///
/// Deliberately not a second use of [InAppBrowser]. That one is plain,
/// read-only browsing with no notion of "done" and no extraction happening
/// behind it; this one is being watched for a specific completion and reacts
/// the moment it is seen, which is a different lifecycle end to end — see
/// `session_capture_controller.dart` for what actually drives it.
///
/// This widget itself stays deliberately thin: the [WebViewController] it
/// draws already has its navigation delegate and extraction logic wired up
/// by the controller before this is ever built, so all this does is show the
/// page and offer the one way out `docs/permissions.md` promises every
/// webview presentation carries — a visible, obvious way to back out without
/// finishing.
library;

import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../app/theme/tokens.dart';
import '../../design/theme/music_theme.dart';

class SessionCaptureView extends StatelessWidget {
  const SessionCaptureView({required this.controller, super.key});

  final WebViewController controller;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    return Scaffold(
      backgroundColor: music.canvas,
      appBar: AppBar(
        backgroundColor: music.surface,
        surfaceTintColor: Colors.transparent,
        foregroundColor: music.textPrimary,
        title: Text(
          'Sign in',
          style: AppText.titleSm.copyWith(color: music.textPrimary),
        ),
        leading: IconButton(
          tooltip: 'Cancel sign-in',
          icon: const Icon(Icons.close_rounded),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
      body: SafeArea(child: WebViewWidget(controller: controller)),
    );
  }
}
