import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens [url] in the system browser.
///
/// Returns false rather than throwing when there is nowhere to open it — a
/// device with no browser, or a platform that refuses. Callers show the
/// address instead, because failing to hand someone a link they need is worse
/// than making them type it.
Future<bool> openExternalUrl(Uri url) async {
  // Anything but http(s) would be this app asking the OS to run something
  // else, which it never has a reason to do.
  if (url.scheme != 'https' && url.scheme != 'http') return false;

  try {
    return await launchUrl(url, mode: LaunchMode.externalApplication);
  } catch (error) {
    debugPrint('Could not open $url: $error');
    return false;
  }
}
