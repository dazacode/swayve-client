import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../app/theme/tokens.dart';

/// Reads a web page without leaving the app. Android only.
///
/// Almost everything this app links to is something to *read* rather than
/// somewhere to go: an artist's biography on Wikipedia, the CC BY-SA licence
/// that biography is used under, a photographer's terms. Handing those to
/// Chrome puts the app in the background and leaves finding the way back as
/// the reader's problem, which is the wrong shape for what is really one more
/// page of a detail screen.
///
/// It is deliberately not a browser. There is no address bar to type in and
/// nothing but the page that was asked for, plus the one door out: anything
/// that isn't an ordinary web page — a download, a link to another app — is
/// handed to the system, which is better at all of it.
class InAppBrowser extends StatefulWidget {
  const InAppBrowser({required this.url, this.title, super.key});

  final Uri url;

  /// What this page is, when the caller knows. The host is used otherwise,
  /// because a title read off the page can't be shown until it has loaded.
  final String? title;

  @override
  State<InAppBrowser> createState() => _InAppBrowserState();
}

class _InAppBrowserState extends State<InAppBrowser> {
  late final WebViewController _controller;

  double _progress = 0;
  String? _pageTitle;

  @override
  void initState() {
    super.initState();

    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      // Without this the page flashes white before its own background paints,
      // which against this app's near-black canvas is the whole screen.
      ..setBackgroundColor(AppColors.canvas)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (value) {
            if (mounted) setState(() => _progress = value / 100);
          },
          onPageFinished: (_) async {
            final title = await _controller.getTitle();
            if (mounted) setState(() => _pageTitle = title);
          },
          onNavigationRequest: (request) {
            final target = Uri.tryParse(request.url);
            if (target == null) return NavigationDecision.prevent;

            // A mailto:, an intent:, a link into another app — none of that is
            // this widget's business, and refusing silently would look broken.
            if (target.scheme != 'http' && target.scheme != 'https') {
              unawaitedLaunch(target);
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
        ),
      )
      ..loadRequest(widget.url);
  }

  @override
  Widget build(BuildContext context) {
    final heading = widget.title ?? _pageTitle ?? widget.url.host;

    return Scaffold(
      backgroundColor: AppColors.canvas,
      appBar: AppBar(
        backgroundColor: AppColors.chrome,
        surfaceTintColor: Colors.transparent,
        foregroundColor: AppColors.textPrimary,
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              heading,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.titleSm,
            ),
            Text(
              widget.url.host,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.caption.copyWith(color: AppColors.textTertiary),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Open in browser',
            icon: const Icon(Icons.open_in_new_rounded, size: 20),
            onPressed: () => unawaitedLaunch(widget.url),
          ),
        ],
        bottom: _progress >= 1
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(2),
                child: LinearProgressIndicator(
                  value: _progress == 0 ? null : _progress,
                  minHeight: 2,
                  backgroundColor: AppColors.border,
                  valueColor: AlwaysStoppedAnimation(AppColors.accent),
                ),
              ),
      ),
      body: SafeArea(
        // The page brings its own scrolling, so the app's overscroll behaviour
        // has nothing to apply to — but the WebView still has to sit inside the
        // insets now that the app draws behind the system bars.
        child: WebViewWidget(controller: _controller),
      ),
    );
  }
}

/// Hands a URL to the system and forgets about it.
void unawaitedLaunch(Uri url) {
  launchUrl(url, mode: LaunchMode.externalApplication).catchError((Object error) {
    debugPrint('Could not hand $url to the system: $error');
    return false;
  });
}
