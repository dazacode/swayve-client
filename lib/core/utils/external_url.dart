import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../widgets/in_app_browser.dart';

/// Opens [url] — in the app on Android, in the system browser elsewhere.
///
/// Returns false rather than throwing when there is nowhere to open it — a
/// device with no browser, or a platform that refuses. Callers show the
/// address instead, because failing to hand someone a link they need is worse
/// than making them type it.
///
/// Pass [context] for anything that is a page to be *read*. Android then keeps
/// it inside the app, which is where a biography and the licence it carries
/// belong; the reader gets back with the same gesture they use everywhere else
/// instead of task-switching. Without a context — or on iOS, which has its own
/// conventions for this, and Windows, which is a desktop — it leaves as before.
Future<bool> openExternalUrl(Uri url, {BuildContext? context}) async {
  // Anything but http(s) would be this app asking the OS to run something
  // else, which it never has a reason to do.
  if (url.scheme != 'https' && url.scheme != 'http') return false;

  if (Platform.isAndroid && context != null && context.mounted) {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => InAppBrowser(url: url)),
    );
    return true;
  }

  try {
    return await launchUrl(url, mode: LaunchMode.externalApplication);
  } catch (error) {
    debugPrint('Could not open $url: $error');
    return false;
  }
}

/// Opens this app's own page in the system Settings app.
///
/// The one exception to the rule above, and a narrow one: `app-settings:` goes
/// to a page belonging to this app rather than to anything else on the phone,
/// and it is the only way to reach switches iOS does not let an app change for
/// itself — Live Activities among them. Telling somebody to go and find that
/// page by hand, when the button could take them to it, is the kind of small
/// unhelpfulness that adds up.
Future<bool> openAppSettings() async {
  if (!Platform.isIOS) return false;
  try {
    return await launchUrl(
      Uri.parse('app-settings:'),
      mode: LaunchMode.externalApplication,
    );
  } catch (error) {
    debugPrint('Could not open Settings: $error');
    return false;
  }
}
