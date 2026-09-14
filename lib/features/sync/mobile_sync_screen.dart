import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoPageRoute;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/platform.dart';
import '../../core/app_info.dart';
import '../../core/models/device.dart';
import '../../core/models/music_library.dart';
import '../../core/models/sync_status.dart';
import '../../core/models/track.dart';
import '../../core/networking/protocol.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/external_url.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import '../../mobile/sync/sync_run.dart';
import '../explore/explore_screen.dart';
import '../explore/libraries_screen.dart';
import '../pairing/pair_and_sync.dart';
import 'sync_setup_sheet.dart';

/// The phone's sync details screen, reached from the status chip.
///
/// The screen is about music, not about a network. It leads with the computer's
/// name and one word for what is happening — Connected, Syncing, Offline — and
/// keeps versions, addresses and the exact text of any failure in the Advanced
/// drawer at the bottom, where somebody diagnosing a problem can still find
/// every one of them.
///
/// Stateful for one reason, and it is not the screen's own appearance: pairing
/// is driven from here and outlives the card that starts it. The moment a
/// computer is accepted this screen rebuilds without its "connect" panel, so a
/// flow anchored to that panel's context would find itself unmounted half way
/// through and quietly stop — after pairing had already succeeded. The state
/// object survives the rebuild, so the flow does too.
class MobileSyncScreen extends StatefulWidget {
  const MobileSyncScreen({super.key});

  @override
  State<MobileSyncScreen> createState() => _MobileSyncScreenState();
}

class _MobileSyncScreenState extends State<MobileSyncScreen> {
  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final library = context.watch<LibraryStore>();

    return Scaffold(
      backgroundColor: context.music.canvas,
      body: AppPage(
        title: 'Sync',
        leading: TransportButton(
          icon: AppIcons.back,
          semanticLabel: 'Back',
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        slivers: [
          if (mobile.isPaired)
            SliverPadding(
              // The shell's own clearance, not a fixed 48.
              //
              // This screen is pushed *inside* the tab navigator, so the mini
              // player and the tab bar are still on screen underneath it —
              // about 150 points of chrome that `MobileShell` publishes as
              // `MediaQuery.padding.bottom`. A hardcoded `AppSpace.xxl` left
              // the last hundred points of the Advanced drawer permanently
              // behind the player card, on the one screen somebody opens
              // *because* something is wrong. Every other in-shell scroller
              // in the app already reads it — see [listBottomPadding].
              padding: listBottomPadding(context),
              sliver: SliverList.list(
                children: [
                  _ComputerHeader(mobile: mobile),
                  const SizedBox(height: AppSpace.xl),
                  if (mobile.link == LinkState.incompatible)
                    _UpdateNeeded(mobile: mobile)
                  else if (mobile.syncStatus.isRunning)
                    _Running(status: mobile.syncStatus, mobile: mobile)
                  else
                    _WhatIsLeft(mobile: mobile),
                  const SizedBox(height: AppSpace.xl),
                  _OnThisPhone(mobile: mobile, library: library),
                  const SizedBox(height: AppSpace.xl),
                  _Devices(mobile: mobile, onAdd: _pair),
                  const SizedBox(height: AppSpace.xl),
                  _SyncSettings(mobile: mobile),
                  const SizedBox(height: AppSpace.xl),
                  _AdvancedSection(mobile: mobile),
                ],
              ),
            )
          else
            // [EmptyState] centres itself inside a `SingleChildScrollView`, so
            // it is given the viewport's own height rather than an unbounded
            // scroll body — otherwise it collapses to its intrinsic height and
            // stops centring.
            SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyState(
                headline: 'NO LIBRARY\nYET.',
                // Not "your computer": the machine holding the music may be a
                // friend's, and this sentence is read by somebody standing in
                // front of whichever one it is (§9).
                message:
                    'Open Swayve on the computer holding the music and '
                    'choose "Pair phone". Scan the code it shows with this '
                    'phone. Both need to be on the same Wi‑Fi.',
                // Named for the destination rather than for the
                // mechanism. "Scan QR code" is the fifth name this one flow
                // was offered under, and it is the only one that describes an
                // instrument instead of an outcome — see [LibraryWords].
                actionLabel: LibraryWords.connect,
                onAction: _pair,
              ),
            ),
        ],
      ),
    );
  }

  /// Pairs, then asks how this phone wants to sync, then follows the answer.
  ///
  /// The sheet comes after the pairing rather than being part of it, so a phone
  /// that has already answered once is not asked again — it simply starts
  /// syncing the way it was told to.
  ///
  /// Only one of the two answers leaves anything to do here. "Download
  /// everything" has already started and this screen is exactly where someone
  /// would want to watch it from. "Let me choose" starts nothing, and leaving
  /// someone on a screen whose every control is about syncing the whole library
  /// is the opposite of the choice they just made — so they go to Explore,
  /// which is where the music they have not downloaded yet is listed and where
  /// the controls that bring over one song or one album actually live.
  ///
  /// Library used to be that place and no longer is: it lists what this person
  /// has already saved — On device and Liked — so sending somebody there to
  /// pick out music they do not have yet would open an empty room.
  Future<void> _pair() async {
    final choice = await pairAndSync(context);
    if (choice != SyncSetupChoice.chooseManually || !mounted) return;
    await _openExplore(context);
  }
}

/// Sends someone to Explore, where the controls they just chose to use
/// actually are.
///
/// The Explore tab is shown rather than a copy of it being pushed on top of
/// this screen. Pushing one would leave the app holding two: the new one in
/// front, and the real one still sitting behind its own tab with its own scroll
/// position — so tapping Explore afterwards would appear to lose the place you
/// were just in.
///
/// The fallback matters for tests and for any host without a tab bar, where
/// pushing is the only thing that can be done. It pushes Explore rather than
/// the Library screen it used to: Library lists what has been saved already,
/// and the whole point of the choice that led here is to go and find the rest.
Future<void> _openExplore(BuildContext context) async {
  if (ShellNavigation.goToTab(ShellNavigation.exploreTab)) {
    // This screen sits pushed inside whichever tab opened it, and switching
    // tabs does not disturb that. Left alone, it would be waiting there the
    // next time that tab was tapped — a question already answered, asked again
    // by being still on screen.
    Navigator.of(context).maybePop();
    return;
  }

  // A tab is handed its background by the shell around it. Pushed, it is a
  // route with nothing behind it, so it brings its own.
  //
  // Built from the route's own context rather than captured here as a value,
  // because the canvas is now a theme lookup: a colour read once at push time
  // would freeze this page on whichever ground was up when the flow started,
  // and someone who changes theme while it is open would be left looking at
  // the other ground's canvas until they navigated away.
  Widget buildExplore(BuildContext routeContext) => Scaffold(
    backgroundColor: routeContext.music.canvas,
    body: const ExploreScreen(),
  );

  await Navigator.of(context).pushReplacement<void, void>(
    AppPlatform.isCupertino
        ? CupertinoPageRoute<void>(builder: buildExplore)
        : PageRouteBuilder<void>(
            transitionDuration: AppMotion.of(context, AppMotion.standard),
            reverseTransitionDuration: AppMotion.of(context, AppMotion.fast),
            pageBuilder: (routeContext, _, _) => buildExplore(routeContext),
            transitionsBuilder: (context, animation, _, child) {
              final curved = CurvedAnimation(
                parent: animation,
                curve: AppMotion.curve,
              );
              return FadeTransition(
                opacity: curved,
                child: SlideTransition(
                  position: Tween(
                    begin: const Offset(0.03, 0),
                    end: Offset.zero,
                  ).animate(curved),
                  child: child,
                ),
              );
            },
          ),
  );
}

/// The library, named, with one word for how things stand with it.
///
/// The shape §11 asks for: a name, a status word, and — when it is away — when
/// it was last around. "Offline" beside "Last connected 2 hours ago" is a
/// machine somebody switched off two hours ago, which is the whole story; the
/// same word on its own invites the reading that something is broken.
class _ComputerHeader extends StatelessWidget {
  const _ComputerHeader({required this.mobile});

  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;

    // Being out of date is not being offline: the computer answered. Saying
    // "offline" here would contradict the section below it.
    final (label, tone) = switch (mobile.link) {
      LinkState.connected => ('Connected', StatusTone.positive),
      LinkState.searching => ('Looking for it', StatusTone.neutral),
      LinkState.incompatible => ('Update needed', StatusTone.caution),
      LinkState.offline => (Availability.offline, StatusTone.neutral),
      LinkState.unpaired => (LibraryWords.notConnected, StatusTone.neutral),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Named for what it is doing rather than for what it is, once there can
        // be more than one of them. "Your library" over one of three would be
        // claiming the others are something else.
        UtilityLabel(
          mobile.devices.length > 1 ? 'Syncing with' : 'Your library',
        ),
        const SizedBox(height: AppSpace.xs),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Text(
                mobile.server!.name,
                style: AppType.displayFor(width),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: AppSpace.sm),
            TransportButton(
              icon: Icons.refresh_rounded,
              semanticLabel: 'Check again',
              onPressed: mobile.isBusy ? null : () => mobile.connect(),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.xs),
        Row(
          children: [
            StatusLabel(label, tone: tone),
            if (mobile.lastSyncAt != null) ...[
              const SizedBox(width: AppSpace.md),
              Flexible(
                child: Text(
                  'Last sync ${formatRelativeTime(mobile.lastSyncAt!)}',
                  style: AppType.caption.copyWith(
                    color: context.music.textDisabled,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ],
        ),
        if (mobile.link == LinkState.offline) ...[
          const SizedBox(height: AppSpace.xs),
          if (mobile.server!.lastSeen case final seen?)
            Text(
              'Last connected ${formatRelativeTime(seen).toLowerCase()}.',
              style: AppType.metadata.copyWith(
                color: context.music.textSecondary,
              ),
            ),
          Text(
            'Its music comes back the next time it is connected. Everything '
            'already on this phone plays as normal.',
            style: AppType.metadata.copyWith(
              color: context.music.textSecondary,
            ),
          ),
        ],
      ],
    );
  }
}

/// Shown when the two halves of the app can't work together.
///
/// It names which device is behind, because "update the app" is useless advice
/// when you own both and don't know which one is stale. The version numbers
/// themselves are in Advanced at the foot of the screen. Downloaded music is
/// unaffected, and this says so — a blocked sync is not a broken player.
class _UpdateNeeded extends StatelessWidget {
  const _UpdateNeeded({required this.mobile});

  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    final onThisPhone = mobile.updateNeeded == Compatibility.updateThisDevice;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const StatusLabel('Update needed', tone: StatusTone.caution),
        const SizedBox(height: AppSpace.xs),
        Text(
          // The library by name wherever one is known. "Your computer" is a
          // guess about ownership on a phone that can reach several libraries,
          // and it is the wrong guess for anything shared (§9).
          onThisPhone
              ? 'Update this phone'
              : 'Update ${mobile.server?.name ?? 'the other library'}',
          style: AppType.section,
        ),
        const SizedBox(height: AppSpace.xs),
        Text(
          mobile.error ??
              'These two copies of Swayve are too far apart to sync.',
          style: AppType.body.copyWith(color: context.music.textSecondary),
        ),
        const SizedBox(height: AppSpace.xs),
        Text(
          'Music already on this phone keeps playing normally.',
          style: AppType.caption.copyWith(color: context.music.textDisabled),
        ),
        const SizedBox(height: AppSpace.md),
        Row(
          children: [
            Expanded(
              child: FilledButton(
                onPressed: () => _openReleases(context),
                child: const Text('Get the latest version'),
              ),
            ),
            const SizedBox(width: AppSpace.sm),
            TextButton(
              onPressed: mobile.isBusy ? null : () => mobile.connect(),
              child: const Text('Retry'),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _openReleases(BuildContext context) async {
    final url = releasesPage();
    // Deliberately without a context, so this one still leaves the app even on
    // Android. The page exists to hand over a file, and the in-app WebView has
    // nowhere to put a download — the system browser does.
    final opened = await openExternalUrl(url);
    if (opened || !context.mounted) return;
    // No browser, or the platform refused. Rather than printing an address at
    // someone, it goes on the clipboard — the same recovery, without a URL on
    // a music screen. The address itself is under Advanced for anyone who
    // wants to read it.
    await Clipboard.setData(ClipboardData(text: url.toString()));
    if (!context.mounted) return;
    showAppMessage(
      context,
      'Link copied. Open it on a computer to download the update.',
    );
  }
}

/// The "8 of 12" panel, with the song currently coming across.
class _Running extends StatelessWidget {
  const _Running({required this.status, required this.mobile});

  final SyncStatus status;
  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    final checking = status.phase == SyncPhase.checking;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: StatusLabel(
                mobile.isStopping
                    ? 'Stopping'
                    : checking
                    ? 'Checking'
                    : Availability.syncing,
                tone: StatusTone.active,
              ),
            ),
            TextButton(
              // Disabled rather than removed once pressed: a button that still
              // invites a second press is a button that looks like it ignored
              // the first.
              onPressed: mobile.isStopping ? null : mobile.cancelSync,
              child: Text(mobile.isStopping ? 'Stopping…' : 'Stop'),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.xs),
        Text(
          mobile.isStopping
              ? 'Finishing the current song. What has arrived stays on this '
                    'phone.'
              : checking
              ? 'Looking for new music…'
              : '${status.completed} of ${pluralize(status.total, 'song')}',
          style: AppType.title,
        ),
        const SizedBox(height: AppSpace.md),
        ProgressLine(value: status.progress),
        if (status.currentTitle != null) ...[
          const SizedBox(height: AppSpace.md),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      status.currentTitle!,
                      style: AppType.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      status.currentArtist ?? '',
                      style: AppType.metadata.copyWith(
                        color: context.music.textSecondary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              // Deliberately not an EqualizerGlyph: those bars mean "this is
              // the song playing" everywhere else in the product, and a song
              // being fetched is not a song being heard.
              const StatusLabel(
                Availability.syncing,
                tone: StatusTone.active,
                showDot: false,
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// What is left to bring over, and the one button that does it.
class _WhatIsLeft extends StatelessWidget {
  const _WhatIsLeft({required this.mobile});

  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    final plan = mobile.plan;
    final pending = plan?.missing ?? const <Track>[];
    final status = mobile.syncStatus;
    final paused = mobile.pausedRun;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (paused != null)
          _PausedRun(run: paused)
        else if (pending.isEmpty) ...[
          const StatusLabel('Library up to date', tone: StatusTone.positive),
          const SizedBox(height: AppSpace.xs),
          Text(
            'Everything in ${mobile.server?.name ?? 'this library'} is on this '
            'phone. New music you add there appears here on its own.',
            style: AppType.body.copyWith(color: context.music.textSecondary),
          ),
        ] else ...[
          UtilityLabel('To sync', trailing: '${pending.length}'),
          const SizedBox(height: AppSpace.xs),
          Text(
            '${pluralize(pending.length, 'song')} to bring over',
            style: AppType.section,
          ),
          const SizedBox(height: AppSpace.xxs),
          Text(
            '${formatBytes(plan!.missingBytes)} of music.',
            style: AppType.metadata.copyWith(
              color: context.music.textSecondary,
            ),
          ),
          const SizedBox(height: AppSpace.md),
          _UpcomingPreview(tracks: pending.take(3).toList()),
        ],
        // A paused run states its own case above; repeating the engine's
        // "sync stopped" line underneath would say it twice.
        if (status.message != null && paused == null) ...[
          const SizedBox(height: AppSpace.md),
          if (status.phase == SyncPhase.failed)
            const StatusLabel("Sync didn't finish", tone: StatusTone.caution),
          if (status.phase == SyncPhase.failed)
            const SizedBox(height: AppSpace.xxs),
          Text(
            status.message!,
            style: AppType.metadata.copyWith(
              color: context.music.textSecondary,
            ),
          ),
        ],
        const SizedBox(height: AppSpace.lg),
        Row(
          children: [
            Expanded(
              child: FilledButton(
                onPressed: mobile.isBusy
                    ? null
                    : () => paused != null || pending.isNotEmpty
                          ? mobile.syncAll()
                          : mobile.refresh(),
                child: Text(switch (paused) {
                  final run? =>
                    'Continue — ${pluralize(run.remaining, 'song')} left',
                  _ => pending.isEmpty ? 'Check for new music' : 'Sync all',
                }),
              ),
            ),
            if (paused != null) ...[
              const SizedBox(width: AppSpace.sm),
              TextButton(
                onPressed: mobile.isBusy ? null : mobile.forgetPausedRun,
                child: const Text('Start over'),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

/// What is left of a sync that stopped part-way.
///
/// Worth stating in full because the fear it answers is specific: closing the
/// app during a long transfer *looks* like it threw the work away. Naming both
/// halves — what arrived and what is left — is what makes it obvious that
/// nothing has to be done twice.
class _PausedRun extends StatelessWidget {
  const _PausedRun({required this.run});

  final SyncRun run;

  @override
  Widget build(BuildContext context) {
    final done = run.completed;
    final total = run.total;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const StatusLabel('Paused', tone: StatusTone.caution),
        const SizedBox(height: AppSpace.xs),
        Text('$done of ${pluralize(total, 'song')}', style: AppType.section),
        const SizedBox(height: AppSpace.xxs),
        Text(
          'What arrived stayed. The rest picks up from where it stopped — '
          'nothing is downloaded twice.',
          style: AppType.metadata.copyWith(color: context.music.textSecondary),
        ),
        const SizedBox(height: AppSpace.md),
        ProgressLine(value: total == 0 ? null : done / total),
      ],
    );
  }
}

class _UpcomingPreview extends StatelessWidget {
  const _UpcomingPreview({required this.tracks});

  final List<Track> tracks;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (final track in tracks)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.xxs),
            child: Row(
              children: [
                MusicArtwork(
                  // A step down from a full row's artwork: this is a preview of
                  // what is coming, not a row somebody acts on.
                  size: AppSizes.rowArtwork - AppSpace.xs,
                  shape: ArtworkShape.album,
                  path: track.artworkPath,
                  label: track.album,
                ),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        track.title,
                        style: AppType.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        track.artist,
                        style: AppType.metadata.copyWith(
                          color: context.music.textSecondary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpace.sm),
                Text(
                  formatBytes(track.fileSize),
                  style: AppType.monoSmall.copyWith(
                    color: context.music.textSecondary,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// What this phone is holding.
class _OnThisPhone extends StatelessWidget {
  const _OnThisPhone({required this.mobile, required this.library});

  final MobileController mobile;
  final LibraryStore library;

  @override
  Widget build(BuildContext context) {
    final orphaned = mobile.plan?.orphaned ?? const <Track>[];
    final downloaded = library.downloadedCount;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'On this phone', expressive: false),
        const SizedBox(height: AppSpace.sm),
        Text(
          '${pluralize(downloaded, 'song')} downloaded',
          style: AppType.section,
        ),
        const SizedBox(height: AppSpace.xxs),
        Row(
          children: [
            if (downloaded > 0) ...[
              const StatusLabel('Ready offline', tone: StatusTone.positive),
              const SizedBox(width: AppSpace.md),
            ],
            UtilityLabel(
              'Space used',
              trailing: formatBytes(library.storageUsedBytes),
            ),
          ],
        ),
        if (mobile.storage.budget case final budget?) ...[
          const SizedBox(height: AppSpace.sm),
          ProgressLine(
            value: mobile.storage.fractionUsed,
            color: mobile.storage.isOverBudget ? context.music.negative : null,
          ),
          const SizedBox(height: AppSpace.xxs),
          Text(
            'Limit ${formatBytes(budget)}'
            '${mobile.storage.isOverBudget ? ' — over it' : ''}',
            style: AppType.caption.copyWith(color: context.music.textDisabled),
          ),
        ],
        const SizedBox(height: AppSpace.sm),
        _SettingRow(
          label: 'Download quality',
          value: mobile.downloadProfile.label,
          onTap: () => AppNavigator.openDownloads(context),
        ),
        if (orphaned.isNotEmpty) ...[
          const SizedBox(height: AppSpace.sm),
          Text(
            '${pluralize(orphaned.length, 'song')} on this phone '
            '${orphaned.length == 1 ? 'is' : 'are'} no longer in '
            '${mobile.server?.name ?? 'the library they came from'}.',
            style: AppType.metadata.copyWith(
              color: context.music.textSecondary,
            ),
          ),
          const SizedBox(height: AppSpace.xs),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              onPressed: () async {
                final freed = await mobile.freeUpOrphaned();
                if (context.mounted) {
                  showAppMessage(context, 'Freed ${formatBytes(freed)}.');
                }
              },
              child: const Text('Free up space'),
            ),
          ),
        ],
      ],
    );
  }
}

/// Every library this phone is connected to.
///
/// The screen's second subject, and the reason it is no longer only about one
/// machine. A phone can be paired with a laptop and a desktop; each is a
/// library of its own, each is reached separately, and which of them happen to
/// be awake is what decides how much music can be played right now.
///
/// One of them is marked as the one the sync controls above act on. That is a
/// smaller distinction than it looks: streaming and downloading both follow the
/// song's own computer, so choosing here only changes whose library the panels
/// above are describing.
class _Devices extends StatelessWidget {
  const _Devices({required this.mobile, required this.onAdd});

  final MobileController mobile;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final devices = mobile.devices;
    final anyHidden = devices.any((device) => device.hidden);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          // Every pairing, hidden ones included, which is the difference
          // between this list and Explore's. Explore is a place to find music
          // and a hidden library is deliberately not in it; this is the
          // register of what this phone is connected to, and a register that
          // quietly dropped an entry would be the exact failure hiding must
          // never become. So they are listed in place and marked instead.
          title: 'Your libraries',
          count: devices.length,
          actionLabel: mobile.isBusy ? null : 'Check all',
          onAction: mobile.isBusy ? null : () => mobile.connectAll(),
          expressive: false,
        ),
        const SizedBox(height: AppSpace.sm),
        for (final device in devices)
          _DeviceRow(
            mobile: mobile,
            device: device,
            isActive: device.id == mobile.server?.id,
          ),
        const SizedBox(height: AppSpace.sm),
        Text(
          'Music stays in the library it was added to until you download it '
          'here. Anything in a connected library is listed and streams without '
          'being downloaded first.',
          style: AppType.caption.copyWith(color: context.music.textDisabled),
        ),
        if (anyHidden) ...[
          const SizedBox(height: AppSpace.xs),
          Text(
            'A library marked Hidden is still connected and still serves its '
            'music. Hiding only keeps its songs out of the lists you browse, '
            'and its downloads and likes stay on this phone.',
            style: AppType.caption.copyWith(color: context.music.textDisabled),
          ),
        ],
        const SizedBox(height: AppSpace.md),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            onPressed: onAdd,
            child: const Text('Add a library'),
          ),
        ),
      ],
    );
  }
}

/// One library: what it is called, whether it is answering, what it lets this
/// phone do, and — when it is away — when it last was.
///
/// The "last connected" line only appears while the library is away, which is
/// the only time it says anything. Beside "Offline" it turns a status into a
/// history: a machine seen ten minutes ago is one somebody has just shut, and a
/// machine last seen in March is one worth going to look at (§11).
///
/// The glyph, the tone and the word all come from Explore rather than from a
/// switch written here. This row and Explore's [LibraryRow] describe the same
/// objects, and a second private mapping is how one library ends up wearing a
/// computer icon on one screen and a person icon on the next — or the same
/// state painted two different colours. [LibraryRow.iconFor] and
/// [LibraryRow.toneFor] are public for exactly this reason, and the word beside
/// the dot is [MusicLibrary.statusLabel], which knows about lapsed access where
/// a link state alone does not.
class _DeviceRow extends StatelessWidget {
  const _DeviceRow({
    required this.mobile,
    required this.device,
    required this.isActive,
  });

  final MobileController mobile;
  final PairedDevice device;

  /// Whether this is the library the sync controls act on.
  final bool isActive;

  /// What a library permits, said only when it permits less than everything.
  ///
  /// [LibraryGrant.full] is the ordinary case — a person's own computer serving
  /// their own phone — and annotating it would put a line of terms and
  /// conditions under every row on the screen for no information. What is worth
  /// saying is the exception: this one will not let you keep a copy, or the
  /// access somebody gave you has an end.
  ///
  /// Deliberately not the raw booleans in the row's own voice. "Listening only"
  /// tells somebody why the download arrow beside a song from here does
  /// nothing, which is the question the restriction actually raises.
  static String? _grantNote(LibraryGrant grant) {
    final parts = <String>[
      if (!grant.allowStreaming && !grant.allowDownload)
        'Nothing shared from here right now'
      else if (!grant.allowDownload)
        'Listening only — its songs cannot be downloaded'
      else if (!grant.allowStreaming)
        'Downloads only — its songs do not stream',
      // Only the *future* end date. A grant that has already lapsed is what
      // [MusicLibrary.statusLabel] is saying two lines above this note, and
      // repeating it here would put "Access ended" on the row twice.
      if (!grant.hasExpired() && !grant.isPermanent) 'Access has an end date',
    ];
    return parts.isEmpty ? null : parts.join('. ');
  }

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final library = mobile.libraryForDevice(device);
    final label = library.statusLabel;
    final tone = LibraryRow.toneFor(library);
    final grantNote = _grantNote(library.grant);

    // Only worth saying while the library is away: "last connected" beside
    // "Connected" would be a fact about a moment that is still going on.
    final seen = library.lastConnectedAt;
    final lastConnected = library.isReachable || seen == null
        ? null
        : 'Last connected ${formatRelativeTime(seen).toLowerCase()}';

    return Semantics(
      button: true,
      selected: isActive,
      label:
          '${device.name}, $label'
          '${library.hidden ? ', hidden from browsing' : ''}'
          '${grantNote == null ? '' : ', $grantNote'}'
          '${lastConnected == null ? '' : ', $lastConnected'}'
          '${isActive ? ', syncing with this one' : ''}',
      excludeSemantics: true,
      child: Pressable(
        onTap: () => _open(context),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.xxs,
          vertical: AppSpace.sm,
        ),
        child: Row(
          children: [
            Icon(
              LibraryRow.iconFor(library),
              size: 20,
              color: library.isReachable
                  ? music.textPrimary
                  : music.textDisabled,
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          device.name,
                          style: AppType.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      // The mark for "this is the one the panels above are
                      // about". A word rather than a dot: a second coloured
                      // dot beside the status one would be two marks in the
                      // same row meaning different things.
                      if (isActive) ...[
                        const SizedBox(width: AppSpace.xs),
                        Text(
                          'Syncing',
                          style: AppType.caption.copyWith(
                            color: music.textDisabled,
                          ),
                        ),
                      ],
                      // The mark that keeps this list truthful. This screen
                      // lists every pairing including the hidden ones, so
                      // without a word here a hidden library would look
                      // exactly like one that is simply not turning up in
                      // Explore for reasons nobody could name.
                      //
                      // A step brighter than the "Syncing" mark beside it,
                      // and deliberately so: which library the sync panels
                      // describe is a detail of this screen, where being
                      // hidden changes what every other screen shows.
                      if (library.hidden) ...[
                        const SizedBox(width: AppSpace.xs),
                        Text(
                          'Hidden',
                          style: AppType.caption.copyWith(
                            color: music.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: AppSpace.xxs),
                  StatusLabel(label, tone: tone),
                  if (lastConnected != null) ...[
                    const SizedBox(height: AppSpace.xxs),
                    Text(
                      lastConnected,
                      style: AppType.caption.copyWith(
                        color: music.textDisabled,
                      ),
                    ),
                  ],
                  // A step louder than the timestamp above it. What a library
                  // will not let you do changes what the rest of the app can
                  // offer for its music, so it is not a footnote.
                  if (grantNote != null) ...[
                    const SizedBox(height: AppSpace.xxs),
                    Text(
                      grantNote,
                      style: AppType.caption.copyWith(
                        color: music.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Icon(AppIcons.forward, size: 20, color: music.textDisabled),
          ],
        ),
      ),
    );
  }

  /// The menu for one library: what it is, how it stands, and what can be done
  /// about it.
  ///
  /// The message under the title used to be `192.168.1.20:45777`, which is the
  /// single clearest breach of the premise this product is built on — a person
  /// choosing music was shown an address and a port because the row happened to
  /// know them. Nobody has ever acted on that line. What they can act on is
  /// whether the library is answering and, if not, how long it has been away,
  /// which is what decides whether "Reconnect" is worth pressing.
  ///
  /// The address itself is not deleted, only moved: it is in the Advanced
  /// drawer at the foot of this screen, which is where §46 puts hosts, ports
  /// and protocol versions and where somebody diagnosing a stubborn connection
  /// will look for them.
  Future<void> _open(BuildContext context) async {
    final library = mobile.libraryForDevice(device);
    final connected = library.isReachable;
    final seen = library.lastConnectedAt;
    final grantNote = _grantNote(library.grant);

    await showAdaptiveMenu(
      context,
      title: device.name,
      message: [
        if (library.hidden) 'Hidden',
        library.statusLabel,
        if (!connected && seen != null)
          'Last connected ${formatRelativeTime(seen).toLowerCase()}',
        ?grantNote,
      ].join(' · '),
      actions: [
        if (!connected)
          AdaptiveAction(
            label: 'Reconnect to ${device.name}',
            subtitle: 'Both need to be awake and on the same Wi‑Fi.',
            icon: Icons.refresh_rounded,
            onPressed: () async {
              await mobile.connectTo(device);
              if (!context.mounted) return;
              showAppMessage(
                context,
                mobile.isReachable(device.id)
                    ? '${device.name} is connected.'
                    : '${device.name} is still away.',
              );
            },
          ),
        if (!isActive)
          AdaptiveAction(
            label: 'Sync with this one',
            subtitle:
                'Changes which library the sync controls act on. '
                'Nothing already downloaded is affected.',
            icon: Icons.sync_rounded,
            onPressed: () => mobile.setActiveDevice(device.id),
          ),
        // Sits above Disconnect and reads nothing like it, which is the point
        // of it being here at all: the two are next to each other in somebody's
        // head — "I want less of this library" — and only one of them takes
        // anything away. This writes one flag and is offered without a
        // confirmation because it can be undone in a second; the one under it
        // ends a pairing and asks first.
        AdaptiveAction(
          label: library.hidden ? 'Show ${device.name}' : 'Hide ${device.name}',
          subtitle: library.hidden
              ? 'Puts its songs back into the lists you browse.'
              : 'Takes its songs out of the lists you browse. It stays '
                    'connected and keeps syncing, and anything you downloaded '
                    'or liked from it stays on this phone.',
          icon: library.hidden
              ? Icons.visibility_rounded
              : Icons.visibility_off_rounded,
          onPressed: () => library.hidden
              ? showLibrary(context, mobile.remote, library)
              : hideLibrary(context, mobile.remote, library),
        ),
        AdaptiveAction(
          label: 'Disconnect',
          subtitle: 'Its downloaded songs stay on this phone and keep playing.',
          icon: Icons.link_off_rounded,
          isDestructive: true,
          onPressed: () => _confirmDisconnect(context),
        ),
      ],
    );
  }

  Future<void> _confirmDisconnect(BuildContext context) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Disconnect ${device.name}?',
      message:
          'Songs downloaded from it stay on this phone and keep playing. '
          'Anything kept only there stops being playable until you connect it '
          'again.',
      confirmLabel: 'Disconnect',
      isDestructive: true,
    );
    if (confirmed) await mobile.unpairDevice(device.id);
  }
}

/// A row that opens somewhere else: what it is, what it currently says, and a
/// chevron. No card, no fill — the rule under it is the whole decoration.
class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.label,
    required this.value,
    required this.onTap,
  });

  final String label;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: AppRadii.allSmall,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
        child: Row(
          children: [
            Expanded(child: Text(label, style: AppType.body)),
            const SizedBox(width: AppSpace.sm),
            Text(
              value,
              style: AppType.metadata.copyWith(
                color: context.music.textSecondary,
              ),
            ),
            const SizedBox(width: AppSpace.xxs),
            Icon(AppIcons.forward, size: 18, color: context.music.textDisabled),
          ],
        ),
      ),
    );
  }
}

/// The one thing about syncing that is a preference rather than an action.
///
/// It used to carry a second switch — a copy of Settings' "Show hidden tracks"
/// — and two homes for one setting is one too many: the pair could be read as
/// two different switches, and whichever was seen second looked like it had
/// already been flipped by something else. That setting is about what the
/// *library* lists rather than about what the sync fetches, so it lives in
/// Settings, next to the counts that make it mean something, and this screen
/// says where to find it instead of offering it again.
class _SyncSettings extends StatelessWidget {
  const _SyncSettings({required this.mobile});

  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AdaptiveSwitchRow(
          title: 'Sync automatically',
          subtitle:
              'Download new music whenever the app opens near one of '
              'your libraries.',
          value: mobile.autoSync,
          onChanged: mobile.setAutoSync,
        ),
        const SizedBox(height: AppSpace.md),
        Text(
          'Whether music from libraries that are away is listed is in '
          'Settings, under Your music.',
          style: AppType.caption.copyWith(color: context.music.textDisabled),
        ),
      ],
    );
  }
}

/// Versions, addresses and the exact words of whatever went wrong.
///
/// §46: none of this is deleted, because it is what a person diagnosing a
/// stubborn connection actually needs. It is simply not what a music app opens
/// by showing.
class _AdvancedSection extends StatelessWidget {
  const _AdvancedSection({required this.mobile});

  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    final server = mobile.server;
    final stale = mobile.link == LinkState.incompatible;

    return _Advanced(
      children: [
        const _DetailRow(label: 'This phone', value: kAppVersion),
        _DetailRow(
          label: server?.name ?? 'Your library',
          value: mobile.serverVersion.isEmpty
              ? 'Unknown'
              : mobile.serverVersion,
        ),
        if (server?.host != null)
          _DetailRow(
            label: 'Address',
            value: '${server!.host}:${server.port ?? '—'}',
          ),
        _DetailRow(label: 'Protocol', value: '$kProtocolVersion'),
        if (mobile.plan != null)
          _DetailRow(
            label: 'Library version',
            value: '${mobile.plan!.libraryVersion}',
          ),
        if (mobile.lastCheckedAt != null)
          _DetailRow(
            label: 'Last checked',
            value: formatRelativeTime(mobile.lastCheckedAt!),
          ),
        // When the pair is out of date the section above states the case in
        // full, so repeating it here would be the same sentence twice.
        if (mobile.error != null && !stale)
          _DetailRow(label: 'Last problem', value: mobile.error!),
        _DetailRow(label: 'Downloads page', value: releasesPage().toString()),
      ],
    );
  }
}

/// The collapsed technical drawer.
class _Advanced extends StatefulWidget {
  const _Advanced({required this.children});

  final List<Widget> children;

  @override
  State<_Advanced> createState() => _AdvancedState();
}

class _AdvancedState extends State<_Advanced> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          label: 'Advanced',
          excludeSemantics: true,
          child: InkWell(
            onTap: () => setState(() => _open = !_open),
            borderRadius: AppRadii.allSmall,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const UtilityLabel('Advanced'),
                  const SizedBox(width: AppSpace.xxs),
                  AnimatedRotation(
                    turns: _open ? 0.25 : 0,
                    duration: AppMotion.of(context, AppMotion.fast),
                    curve: AppMotion.curve,
                    child: Icon(
                      Icons.chevron_right_rounded,
                      size: 16,
                      color: context.music.textDisabled,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        AnimatedCrossFade(
          firstChild: const SizedBox(width: double.infinity),
          secondChild: Padding(
            padding: const EdgeInsets.only(top: AppSpace.xs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: widget.children,
            ),
          ),
          crossFadeState: _open
              ? CrossFadeState.showSecond
              : CrossFadeState.showFirst,
          duration: AppMotion.of(context, AppMotion.fast),
          sizeCurve: AppMotion.curve,
        ),
      ],
    );
  }
}

/// One line of technical detail: what it is, and what it says.
class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              label,
              style: AppType.metadata.copyWith(
                color: context.music.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: AppSpace.md),
          Flexible(
            child: SelectableText(
              value,
              style: AppType.monoSmall.copyWith(
                color: context.music.textSecondary,
              ),
              textAlign: TextAlign.right,
            ),
          ),
        ],
      ),
    );
  }
}
