/// The visible surface `DesktopPluginWebViewController` presents on Windows
/// and Linux while it waits for a plugin's sign-in to finish.
///
/// The desktop counterpart of `session_capture_view.dart`'s `SessionCaptureView`
/// — same "thin shell around a webview widget, with one obvious way out"
/// shape, built for `flutter_inappwebview`'s `InAppWebView` rather than
/// `webview_flutter`'s `WebViewWidget`. Kept as its own widget rather than
/// generalising `SessionCaptureView` to accept either widget type: the two
/// packages' widgets are not interchangeable (`InAppWebView` owns its own
/// controller lifecycle through `onWebViewCreated`, `WebViewController` is
/// built and handed in already-configured), so sharing this shell would only
/// buy a saved doc comment at the cost of a parameter neither caller needs.
///
/// Pushed as a full route through `ShellNavigation.current`, the same
/// mechanism `PluginWebViewController` uses on mobile — see that class's
/// `_requireShellNavigator` for why. On the desktop shell specifically, that
/// resolves to the selected destination's own content-region `Navigator`
/// (`app/router.dart`'s `ShellNavigation` doc comment), so this arrives as an
/// ordinary in-content page rather than a window of its own: consistent with
/// every other "go to a detail screen" push already made from inside the
/// desktop shell, and with no separate desktop dialog/modal convention in
/// this codebase for a surface this interactive (`adaptive.dart`'s
/// `showAdaptiveConfirm`/`showAdaptivePrompt` dialogs are sized for a
/// question and an answer, not an embedded browser).
library;

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/tokens.dart';
import '../../design/theme/music_theme.dart';

class PluginWebViewDesktopView extends StatelessWidget {
  const PluginWebViewDesktopView({required this.webView, super.key});

  final InAppWebView webView;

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
      body: SafeArea(child: webView),
    );
  }
}
