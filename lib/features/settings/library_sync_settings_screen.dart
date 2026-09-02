import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/models/music_library.dart';
import '../../core/services/library_store.dart';
import '../../core/services/sync_activity.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
// For [showAppMessage] — hiding its own `EmptyState`/`SectionHeader`, which
// are older duplicates of the ones `design/design.dart` already provides.
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import 'settings_kit.dart';

/// How much music this phone can reach, and how it stays in step with the
/// libraries that hold the rest of it.
class LibrarySyncSettingsScreen extends StatelessWidget {
  const LibrarySyncSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final library = context.watch<LibraryStore>();

    return Scaffold(
      backgroundColor: context.music.canvas,
      body: AppPage(
        title: 'Library & Sync',
        leading: AppIconButton(
          icon: AppIcons.back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        slivers: [
          SettingsList.sliver(
            children: [
              _LibrarySection(mobile: mobile, library: library),
              const _SyncSection(),
              const _LockScreenSection(),
            ],
          ),
        ],
      ),
    );
  }
}

/// The section that states §11 in numbers. It used to open with a switch called
/// "Show hidden tracks" over a count of songs "on other devices", which framed
/// a perfectly ordinary situation — some of your libraries are asleep — as
/// something the app was withholding. What it says now is a fact about reach:
/// this is what is on the phone, this is what can be played this second and
/// across how many libraries, and this is what is waiting somewhere else.
///
/// The reach figure is counted rather than inferred from the download state,
/// because streaming is the whole point of a paired library: a song on a
/// computer that is awake plays now and is not on this phone, and any count
/// that only knew about downloads would call it missing.
class _LibrarySection extends StatelessWidget {
  const _LibrarySection({required this.mobile, required this.library});

  final MobileController mobile;
  final LibraryStore library;

  @override
  Widget build(BuildContext context) {
    final onPhone = library.downloadedCount;
    final available = mobile.availableTrackCount;

    // This phone always counts as one, and it is the one that cannot go away —
    // which is a product question with a single answer, so it is answered on
    // the controller rather than re-added here. Four screens each doing this
    // arithmetic privately is how "1 library" on one tab came to sit beside
    // "across 2 libraries" on the next.
    final reach = mobile.reachableLibraryCount;

    // The two reasons a song is not in the lists, counted apart — because the
    // way back from each is different and this section offers only one of them.
    //
    // `away` used to be `trackCount - available`, which was wrong the moment a
    // library could be hidden: `availableTrackCount` excludes hidden libraries
    // too, so hiding a *connected* library with five hundred songs moved five
    // hundred songs into the row below and parked them directly above a switch
    // that cannot bring back a single one of them. Reading the store's own
    // counter instead keeps this row meaning what the switch under it does.
    final away = library.hiddenCount;
    final tidiedAway = library.hiddenLibraryTrackCount;
    final showing = mobile.showHiddenTracks;

    return SettingsSection(
      title: 'Your music',
      rows: [
        // The shared word for this figure, not a fifth wording of it. Home,
        // Library, Explore and this row were each counting the same songs and
        // labelling them differently, which read as four measurements rather
        // than one number.
        SettingsRow(
          label: Availability.onDevice,
          value: pluralize(onPhone, 'song'),
        ),
        SettingsRow(
          label: 'Available now',
          value: pluralize(available, 'song'),
          subtitle: reach == 1
              ? 'This phone only — no other library is connected.'
              : 'Across ${pluralize(reach, 'library', 'libraries')}.',
        ),
        if (away > 0)
          SettingsRow(
            label: 'In libraries that are away',
            value: pluralize(away, 'song'),
          ),
        SettingsSwitchRow(
          title: 'List music from libraries that are away',
          subtitle:
              'Shows songs whose library is not connected. They sit '
              'greyed out until it is back, and say which one to reconnect to.',
          value: showing,
          onChanged: mobile.setShowHiddenTracks,
        ),
        // Said separately, and deliberately below the switch rather than above
        // it: these songs are out of the lists because somebody put a whole
        // library away, and the way back is to show that library again — not
        // anything on this screen. Folding them into the row above would offer
        // a switch that does nothing for them.
        if (tidiedAway > 0)
          SettingsRow(
            label: 'In hidden libraries',
            value: pluralize(tidiedAway, 'song'),
            subtitle: 'Show the library in Explore to list these again.',
          ),
      ],
      // The second sentence is not a hedge. Liked music is never dropped from a
      // listing, whatever this switch says, so "off" cannot honestly promise
      // that everything on screen plays — and a promise the library breaks four
      // rows later is worse than the caveat.
      footer: SettingsNote(
        showing
            ? 'Your whole collection is listed, whether or not it can be '
                  'played this second.'
            : 'Off, the list is what plays now: what is on this phone, and what '
                  'is in a connected library, which streams. Anything you have '
                  'liked stays listed either way.',
      ),
    );
  }
}

/// Whether this phone is following a library automatically, and the way in to
/// the screen that manages which ones.
///
/// "Download" is the word for one song, one album or one playlist being made
/// to exist on this device (§12); "sync" is reserved for the background job
/// that keeps a whole library in step. Storage & Downloads is the former;
/// this section, and the screen it opens, are the latter.
class _SyncSection extends StatelessWidget {
  const _SyncSection();

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();

    return SettingsSection(
      title: 'Sync',
      rows: [
        SettingsSwitchRow(
          title: 'Sync automatically',
          subtitle: 'Check for new music each time the app opens.',
          value: mobile.autoSync,
          onChanged: mobile.setAutoSync,
        ),
        if (mobile.isPaired) ...[
          SettingsRow(
            label: mobile.devices.length > 1 ? 'Libraries' : 'Library',
            value: mobile.devices.length > 1
                ? '${mobile.connectedCount} of ${mobile.devices.length} '
                      'connected'
                : mobile.server!.name,
          ),
          if (mobile.lastSyncAt != null)
            SettingsRow(
              label: 'Last sync',
              value: formatRelativeTime(mobile.lastSyncAt!),
            ),
        ],
      ],
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!mobile.isPaired) ...[
            const SettingsNote(
              'No library connected. Everything already downloaded still '
              'plays; a library is only needed to find new music.',
            ),
            const SizedBox(height: AppSpace.md),
          ],
          SettingsActions([
            SettingsAction(
              label: mobile.isPaired ? 'Your libraries' : LibraryWords.connect,
              onPressed: () => AppNavigator.openSync(context),
            ),
            // Moved from the old settings root's "Remove" section, where it sat
            // beside a button about downloads even though disconnecting is a
            // pairing action, not a storage one — this is where the rest of
            // that reasoning lives now.
            if (mobile.isPaired)
              SettingsAction(
                label: 'Disconnect a library',
                tone: SettingsActionTone.quiet,
                onPressed: () => _confirmUnpair(context, mobile),
              ),
          ]),
        ],
      ),
    );
  }

  Future<void> _confirmUnpair(
    BuildContext context,
    MobileController mobile,
  ) async {
    // Named, because there can be more than one and this only ever disconnects
    // the one the sync controls are pointed at. A button that said "computer"
    // over a phone paired with a laptop and a desktop would be asking somebody
    // to guess which of the two they were about to lose.
    final name = mobile.server?.name;

    final confirmed = await showAdaptiveConfirm(
      context,
      title: name == null ? 'Disconnect this library?' : 'Disconnect $name?',
      message:
          'Your downloaded music stays on this phone and keeps playing. '
          'Anything kept only there stops being playable until you connect it '
          'again.',
      confirmLabel: 'Disconnect',
      isDestructive: true,
    );
    if (confirmed) await mobile.unpair();
  }
}

/// Whether a sync will show itself on the Lock Screen, and why not when it
/// won't.
///
/// Every way this feature fails is silent: the sync runs perfectly and the Lock
/// Screen simply stays empty. That is indistinguishable from a bug unless the
/// app says which of the three things happened — and one of them is a switch in
/// Settings that takes two taps to put right, so leaving somebody to guess
/// would be a poor trade for a section this small.
class _LockScreenSection extends StatefulWidget {
  const _LockScreenSection();

  @override
  State<_LockScreenSection> createState() => _LockScreenSectionState();
}

class _LockScreenSectionState extends State<_LockScreenSection> {
  final _activity = SyncActivity();
  LiveActivityReport? _report;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    final report = await _activity.support();
    if (mounted) setState(() => _report = report);
  }

  Future<void> _showSample(BuildContext context) async {
    final shown = await _activity.showSample();
    if (!context.mounted) return;
    showAppMessage(
      context,
      shown
          ? 'Showing a sample for 30 seconds. Lock the phone, or swipe up, and '
                'look at the Lock Screen or the Dynamic Island.'
          : 'iPhone would not show it. The reason is above.',
      isError: !shown,
    );
    // Whether it appeared is the most direct answer this screen has, so the
    // state above is re-read rather than left saying something the attempt has
    // just contradicted.
    await _check();
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    // Nothing is claimed until the platform has answered, and platforms where
    // the idea does not exist say nothing at all rather than explaining an
    // absence nobody noticed.
    if (report == null ||
        report.support == LiveActivitySupport.notThisPlatform) {
      return const SizedBox.shrink();
    }
    final support = report.support;

    final (tone, word) = switch (support) {
      LiveActivitySupport.ready => (StatusTone.positive, 'On'),
      LiveActivitySupport.turnedOff => (StatusTone.caution, 'Turned off'),
      LiveActivitySupport.renamedApart => (
        StatusTone.caution,
        'Installed apart',
      ),
      LiveActivitySupport.missingExtension => (
        StatusTone.neutral,
        'Not installed',
      ),
      LiveActivitySupport.systemTooOld => (
        StatusTone.neutral,
        'Not on this iPhone',
      ),
      LiveActivitySupport.notThisPlatform => (StatusTone.neutral, ''),
    };

    return SettingsSection(
      title: 'Lock Screen progress',
      rows: [
        SettingsRow(
          label: Platform.isAndroid
              ? 'In the notification shade and on the Lock Screen'
              : 'On the Lock Screen and in the Dynamic Island',
          trailing: StatusLabel(word, tone: tone),
        ),
      ],
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsNote(switch (support) {
            // The two platforms are not describing the same behaviour here,
            // and saying so is the point. iOS suspends a backgrounded app
            // within seconds, so the sync stops and the section admits it;
            // Android runs a foreground service and the count really does
            // keep climbing. A shared sentence would have to be false for
            // one of them.
            LiveActivitySupport.ready =>
              Platform.isAndroid
                  ? 'The next sync will show its progress without the app '
                        'being open, and will keep downloading while it does.'
                  : 'The next sync will show its progress without the app '
                        'being open. Downloads still stop when iPhone suspends '
                        'the app, and the card says so when they do.',
            LiveActivitySupport.turnedOff =>
              Platform.isAndroid
                  ? 'Notifications are switched off for this app, so there is '
                        'nowhere to show it. Syncing itself is unaffected.'
                  : 'Live Activities are switched off for this app. Settings → '
                        'Swayve → Live Activities turns them back on.',
            LiveActivitySupport.missingExtension =>
              'This copy of the app was installed without the part that '
                  'draws it. Sideloading tools offer to strip app '
                  'extensions — with a free Apple ID each one uses up an App '
                  'ID, so the option exists for a reason and is easy to '
                  'leave on. Reinstall with extensions kept to get it back.',
            LiveActivitySupport.renamedApart =>
              'The part that draws it was installed under a name that no '
                  'longer sits beneath this app, so iPhone will not run it — '
                  'which is what an empty black card in the Dynamic Island '
                  'means. Sideloading tools give an app a unique name when '
                  'signing with a free Apple ID; this one renamed the app '
                  'without renaming its extension to match. Delete the app, '
                  'clear the tool\'s cache, and install again without '
                  'changing the bundle identifier.',
            LiveActivitySupport.systemTooOld =>
              'Live Activities need iOS 16.2 or newer. Everything else in '
                  'the app works exactly as it does elsewhere.',
            LiveActivitySupport.notThisPlatform => '',
          }),
          if (support.isReady) ...[
            const SizedBox(height: AppSpace.xs),
            SettingsNote(
              Platform.isAndroid
                  ? 'It sits quietly in the shade rather than buzzing: the '
                        'channel is set to silent, so a sync that takes an hour '
                        'never interrupts anything.'
                  : 'On iPhone 14 Pro and later this appears in the Dynamic '
                        'Island as well. Every other iPhone shows it on the Lock '
                        'Screen and in Notification Centre, and never at the top '
                        'of the screen while you are using something else.',
              quiet: true,
            ),
          ],
          if (support == LiveActivitySupport.turnedOff || support.isReady) ...[
            const SizedBox(height: AppSpace.md),
            SettingsActions([
              if (support == LiveActivitySupport.turnedOff)
                SettingsAction(
                  label: 'Open Settings',
                  onPressed: () async {
                    await SyncActivity().openSettings();
                    // Coming back is the moment the answer may have changed,
                    // and a section still saying "turned off" after someone
                    // has just turned it on would be the last thing they read.
                    await _check();
                  },
                ),
              if (support.isReady)
                SettingsAction(
                  label: 'Show a test card',
                  onPressed: () => _showSample(context),
                ),
            ]),
          ],
          // The evidence, when there is a disagreement to see. Two identifiers
          // side by side settle in one glance an argument that otherwise takes
          // a rebuild and a reinstall to have — and a bundle identifier is
          // exactly the kind of thing §46 keeps out of the default view.
          if (report.appId.isNotEmpty || report.extensionId.isNotEmpty)
            SettingsAdvanced(
              rows: [
                if (report.appId.isNotEmpty)
                  SettingsRow(label: 'App', value: report.appId, mono: true),
                if (report.extensionId.isNotEmpty)
                  SettingsRow(
                    label: 'Extension',
                    value: report.extensionId,
                    mono: true,
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
