// One symbol, and it is not reachable any other way. `CustomSemanticsAction`
// lives in the semantics library and neither `package:flutter/widgets.dart`
// nor `material_ui` re-exports it, so the narrow import is the price of
// putting a rotor action on a row — see [LibraryRow.build].
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/models/music_library.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/sync/remote_library_connections.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';
import '../../mobile/mobile_controller.dart';
import '../pairing/pair_and_sync.dart';
import '../settings/plugins_settings_screen.dart' show addPlugin;

/// Every source this player can reach, and the way to add another one.
///
/// This used to be the top of Explore. It moved here because it answers a
/// different question than Explore does now: Explore is about finding music,
/// this is about where music comes from — a computer in the next room, a
/// friend's shelf, a plugin's catalogue. Nothing about what is drawn changed
/// with the move, only which screen it lives on: the same rows, the same
/// hide and show, the same hidden group and the same reach sentence Explore
/// used to draw above its shelves.
///
/// Reached from the one-line "Libraries · N connected" row Explore keeps in
/// its place — see `_LibrariesSummaryRow` in `explore_screen.dart` — so the
/// footprint this leaves on the screen somebody actually browses music from
/// never grows, however many computers get paired or plugins get imported.
///
/// Shared between both shells rather than forked, the way
/// `PluginsSettingsScreen` and `SettingsScreen` already are: [embedded] tells
/// it whether it owns its own `Scaffold` and back button (the phone, pushed
/// as a route) or sits inside chrome someone else drew (`DesktopShell`'s
/// panel). The rows, the hide/show flow and the reach sentence at the foot are
/// identical either way — what differs is *where the numbers come from*.
/// `MobileController` composes `libraries` from paired computers plus
/// plugins; the desktop has no paired computers to browse (it is the machine
/// other devices sync *from*, not a client of anyone else's), so its version
/// is this device's own folder plus whatever `PluginCatalog` — provided on
/// both shells regardless of role — is running. See [LibrariesData].
class LibrariesScreen extends StatelessWidget {
  const LibrariesScreen({super.key, this.embedded = false});

  /// True when hosted inside `DesktopShell`'s own `Scaffold` and panel chrome.
  /// Suppresses this screen's own `Scaffold` and back button, both of which
  /// the shell already supplies — the same reason `PluginsSettingsScreen`
  /// carries this flag.
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final (data, remote) = LibrariesData.resolve(context);
    final isMobileRole = context.watch<AppRole>().isMobile;
    final libraries = data.libraries;
    final visible = <MusicLibrary>[];
    final hidden = <MusicLibrary>[];
    for (final library in libraries) {
      (library.hidden ? hidden : visible).add(library);
    }

    final gutter = Layout.gutter(Layout.of(context));
    final headerPadding = EdgeInsets.fromLTRB(
      gutter,
      AppSpace.md,
      gutter,
      AppSpace.xs,
    );
    final rowPadding = EdgeInsets.symmetric(horizontal: gutter - AppSpace.xs);

    final page = AppPage(
      title: 'Libraries',
      subtitle:
          '${pluralize(data.reachableLibraryCount, 'library', 'libraries')} '
          'connected',
      leading: embedded
          ? null
          : AppIconButton(
              icon: AppIcons.back,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
      padBody: false,
      slivers: [
        SliverPadding(
          padding: headerPadding,
          sliver: SliverToBoxAdapter(
            child: SectionHeader(
              title: 'Your libraries',
              count: libraries.length,
              expressive: false,
            ),
          ),
        ),
        SliverPadding(
          padding: rowPadding,
          sliver: SliverList.builder(
            itemCount: visible.length,
            itemBuilder: (context, index) {
              final library = visible[index];
              return LibraryRow(
                key: ValueKey(library.id),
                library: library,
                onTap: () => AppNavigator.openLibraryDetail(context, library),
                // Never for this device's own library, for the same reason
                // it never is on mobile — it is the one source that cannot
                // go away. Null on desktop too when nothing has ever been
                // connected out to: a fresh install's plugins have no hide
                // flow of their own yet, and there is nothing else to hide.
                onHide: remote == null || library.isOnThisDevice
                    ? null
                    : () => library.hidden
                          ? showLibrary(context, remote, library)
                          : hideLibrary(context, remote, library),
              );
            },
          ),
        ),
        SliverPadding(
          padding: rowPadding,
          sliver: SliverToBoxAdapter(
            child: Column(
              children: [
                if (isMobileRole)
                  SourceActionRow(
                    icon: Icons.add_rounded,
                    label: LibraryWords.connect,
                    onTap: () => pairAndSync(context),
                  )
                else
                  // The desktop's own front door onto this feature: code-entry
                  // only, since there is no camera to hand this computer's
                  // pairing partner a QR to scan — see `DesktopConnectScreen`.
                  SourceActionRow(
                    icon: Icons.add_rounded,
                    label: 'Connect to Another Computer',
                    onTap: () => AppNavigator.openDesktopConnect(context),
                  ),
                SourceActionRow(
                  icon: Icons.extension_rounded,
                  label: 'Add a plugin…',
                  onTap: () => addPlugin(context),
                ),
              ],
            ),
          ),
        ),
        if (hidden.isNotEmpty) ...[
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              gutter,
              AppSpace.lg,
              gutter,
              AppSpace.xs,
            ),
            sliver: SliverToBoxAdapter(
              child: SectionHeader(
                title: 'Hidden',
                count: hidden.length,
                expressive: false,
              ),
            ),
          ),
          SliverPadding(
            padding: rowPadding,
            sliver: SliverList.builder(
              itemCount: hidden.length,
              itemBuilder: (context, index) {
                final library = hidden[index];
                return _HiddenLibraryRow(
                  key: ValueKey('hidden:${library.id}'),
                  library: library,
                  // The same destination a visible row goes to. A hidden
                  // library is still a library — it has a name, a size, a
                  // state, songs and downloads — and a row whose only
                  // possible outcome was un-hiding it was the one entry in
                  // this screen that could not be opened.
                  onOpen: () =>
                      AppNavigator.openLibraryDetail(context, library),
                  // `remote` is never null here: a hidden library can only
                  // exist because something set the flag, and both roles now
                  // go through the same `RemoteLibraryConnections.
                  // setLibraryHidden` to do it.
                  onShow: () => showLibrary(context, remote!, library),
                );
              },
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(gutter, AppSpace.xs, gutter, 0),
            sliver: SliverToBoxAdapter(
              // The sentence this whole feature turns on, put where
              // somebody is looking at the consequence of having used it.
              child: Text(
                'Hidden libraries stay connected and their songs still '
                'play. Anything downloaded or liked from them is still '
                'yours.',
                style: AppType.caption.copyWith(
                  color: context.music.textDisabled,
                ),
              ),
            ),
          ),
        ],
        SliverPadding(
          padding: EdgeInsets.fromLTRB(gutter, AppSpace.md, gutter, 0),
          sliver: SliverToBoxAdapter(
            child: _Reach(
              thisDevice: data.thisDeviceLibrary,
              availableCount: data.availableTrackCount,
              reachableCount: data.reachableLibraryCount,
              // One library means this phone on its own, and "across 1
              // library" is a sentence about nothing.
              showReach: libraries.length > 1,
              // Both of the figures above exclude hidden libraries, so
              // somebody who has just hidden one watches a total drop.
              // Naming the reason is the difference between an explained
              // number and a wrong one.
              hiddenCount: hidden.length,
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: SizedBox(height: listBottomPadding(context).bottom),
        ),
      ],
    );

    if (embedded) return page;
    return Scaffold(backgroundColor: context.music.canvas, body: page);
  }
}

/// Where a screen reads its library numbers from, resolved once per build
/// behind [AppRole] rather than scattered through the widget as inline
/// ternaries.
///
/// Both factories build the same shape from genuinely different sources:
/// [ofMobile] forwards straight to `MobileController`, which already
/// composes paired computers and plugins into one list; [ofDesktop] has no
/// paired-computer half to forward — the desktop is what other devices sync
/// *from*, not a client of anyone else's library — so it composes this
/// device's own folder with `PluginCatalog` directly. `PluginCatalog` is
/// provided on both shells regardless of role (see `app.dart`), which is what
/// makes a plugin like YouTube Music show up here on desktop the same way it
/// does on the phone.
///
/// Public, and used by [LibraryDetailScreen] as well as this screen: both
/// pages answer "what are this player's libraries, right now" and neither may
/// hard-code `MobileController` to do it — see [resolve].
class LibrariesData {
  const LibrariesData({
    required this.libraries,
    required this.thisDeviceLibrary,
    required this.availableTrackCount,
    required this.reachableLibraryCount,
  });

  factory LibrariesData.ofMobile(MobileController mobile) => LibrariesData(
    libraries: mobile.libraries,
    thisDeviceLibrary: mobile.thisDeviceLibrary,
    availableTrackCount: mobile.availableTrackCount,
    reachableLibraryCount: mobile.reachableLibraryCount,
  );

  factory LibrariesData.ofDesktop(
    DesktopController desktop,
    LibraryStore library,
    PluginCatalog plugins,
  ) {
    // `library.downloadedCount` rather than `.trackCount`: the two agree on
    // desktop (every scanned file lands as [SyncState.downloaded] — see
    // `library_scanner.dart`) but this is the same field
    // `MobileController.thisDeviceLibrary` reads, so the two platforms are
    // asking the store the same question rather than two that happen to
    // agree today.
    final thisDevice = MusicLibrary.onThisDevice(
      name: desktop.identity.name,
      trackCount: library.downloadedCount,
    );
    final remote = desktop.remoteComputers;
    final libraries = [
      thisDevice,
      for (final device in remote.devices) remote.libraryForDevice(device),
      ...plugins.libraries,
    ];
    return LibrariesData(
      libraries: libraries,
      thisDeviceLibrary: thisDevice,
      // A remote computer this desktop has connected to can be reachable or
      // not, exactly as it can on the phone — so this is no longer always
      // "everything", the way it was before a desktop could be a client of
      // anyone else's library.
      availableTrackCount: library.allTracks
          .where(
            (t) =>
                !remote.isHiddenLibraryTrack(t) &&
                (t.isPlayableOffline || remote.standingFor(t).isPlayable),
          )
          .length,
      reachableLibraryCount:
          1 +
          remote.devices.where((d) => !d.hidden && remote.isReachable(d.id)).length +
          plugins.libraries.length,
    );
  }

  final List<MusicLibrary> libraries;
  final MusicLibrary thisDeviceLibrary;
  final int availableTrackCount;
  final int reachableLibraryCount;

  /// The one call both screens make: watches whichever sources this build's
  /// role actually has, and answers with the composed list alongside the
  /// shared connections engine behind hide/show ([LibraryDetailScreen]'s
  /// downloads-from-library reads `MobileController` directly, since that
  /// question — and plugin composition — stays mobile-only).
  ///
  /// Written once so neither screen re-derives "which role is this, and which
  /// providers does it watch" on its own; the day a third screen needs this
  /// list, it reaches for this rather than copying [build]'s old ternary a
  /// second time.
  static (LibrariesData, RemoteLibraryConnections?) resolve(
    BuildContext context,
  ) {
    final mobile = context.watch<AppRole>().isMobile
        ? context.watch<MobileController>()
        : null;
    if (mobile != null) {
      return (LibrariesData.ofMobile(mobile), mobile.remote);
    }

    final desktop = context.watch<DesktopController>();
    final data = LibrariesData.ofDesktop(
      desktop,
      context.watch<LibraryStore>(),
      context.watch<PluginCatalog>(),
    );
    // Null rather than always the (empty) instance: a desktop that has never
    // connected out to anyone has nothing to hide, and `LibraryRow.onHide`
    // reads null the same way it does when there is no `MobileController` at
    // all — no long-press offered for a row with nothing behind it.
    final remote = desktop.remoteComputers.devices.isEmpty
        ? null
        : desktop.remoteComputers;
    return (data, remote);
  }
}

/// One source of music, as a row.
///
/// Public because the way a library describes its own state is this screen's
/// vocabulary rather than this row's: the library detail page reads
/// [LibraryRow.toneFor] for the heading of the page this row opens, so one
/// library can never wear two different colours for one word across the two
/// screens.
///
/// A library that cannot be reached still shows its name and its size. That is
/// what [MusicLibrary.trackCount] is cached for: a source that forgets how big
/// it is the moment a laptop lid closes reads as broken, where one that says
/// "Offline · Last connected 2 hr ago" reads as away.
class LibraryRow extends StatelessWidget {
  const LibraryRow({
    required this.library,
    required this.onTap,
    this.onHide,
    super.key,
  });

  final MusicLibrary library;
  final VoidCallback onTap;

  /// Changes whether this library's music is in the browsing lists. Null where
  /// there is nothing to offer — this phone's own row, which can never be
  /// hidden.
  ///
  /// Named for the direction it is nearly always going, but it is the whole
  /// switch rather than one throw of it: the menu below words itself from
  /// [MusicLibrary.hidden], so a caller that hands this row a hidden library
  /// has to hand it the callback that puts the library back. The row is public
  /// and the two other screens carrying this action already branch that way;
  /// hard-coding one direction here is how a row ends up offering "Hide" for
  /// something that is already hidden.
  ///
  /// Reached by a long press rather than by a control on the row, and that is
  /// the platform's answer rather than a way of saving 24pt. A trailing button
  /// beside the chevron would put a second target inside a row whose whole job
  /// is to be tapped, on a screen where the primary act is *opening* a library;
  /// iOS has one gesture for "what else can I do with this thing", and it is
  /// this one. Nothing depends on somebody discovering it: the library's own
  /// page carries the same action in its overflow, and the muted Hidden group
  /// at the foot of the list is how anything comes back.
  final VoidCallback? onHide;

  static const _tile = AppSizes.rowArtwork;

  /// What kind of thing this is, as a glyph. Shape rather than a type label
  /// (§5): a phone, a computer, a person.
  static IconData iconFor(MusicLibrary library) => switch (library.kind) {
    LibraryKind.thisDevice => Icons.smartphone_rounded,
    LibraryKind.myComputer => Icons.computer_rounded,
    LibraryKind.sharedLibrary => Icons.person_rounded,
    // A globe rather than a puzzle piece. The other three name a *place*
    // the music is — in your hand, in the next room, at somebody's house —
    // and the place this music is happens to be the internet. A plugin
    // glyph would name the mechanism instead, which is the one thing about
    // this row nobody chooses music by.
    LibraryKind.pluginSource => Icons.public_rounded,
  };

  /// How the state should read.
  ///
  /// Never colour alone — the word comes from [MusicLibrary.statusLabel] and
  /// this only decides which of the five tones carries it. Offline is
  /// [StatusTone.neutral] deliberately: a computer that is asleep is the
  /// ordinary state of a machine you are not standing next to, and painting it
  /// as a fault would put an alarm on this screen every time somebody left the
  /// house.
  static StatusTone toneFor(MusicLibrary library) {
    if (library.grant.hasExpired()) return StatusTone.caution;
    if (library.needsUpdate) return StatusTone.caution;
    if (library.isSearching) return StatusTone.active;
    return library.isReachable ? StatusTone.positive : StatusTone.neutral;
  }

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final count = pluralize(library.trackCount, 'song');
    final seen = library.lastConnectedAt;

    return Semantics(
      button: true,
      // The hint is not padding. A row that announces itself as a button and
      // says nothing else reads as a row with exactly one thing behind it, and
      // the whole of hiding lives behind a gesture nobody can see.
      label:
          '${library.name}, ${library.statusLabel}, $count'
          '${onHide == null ? '' : '. More actions available'}',
      onTap: onTap,
      // Kept, and not sufficient on its own. TalkBack does surface
      // `SemanticsAction.longPress` as an action, so this is what an Android
      // reader finds — but Flutter's iOS bridge has no mapping for it, and iOS
      // is where this app mostly ships. Left in rather than replaced, because
      // dropping it would take the action away from the platform that does
      // understand it in order to give it to the one that does not.
      onLongPress: onHide == null ? null : () => _menu(context),
      // The half VoiceOver can reach. Custom actions land in the rotor, which
      // is the platform's own answer to "what else can I do with this thing" —
      // the same question the long press asks for a thumb.
      //
      // It opens the sheet rather than hiding on the spot, so that both
      // accessibility paths arrive where the sighted one does. The sheet's
      // subtitle is the sentence that makes this safe to agree to — that the
      // library stays connected and its downloads and likes stay put — and a
      // rotor entry that skipped it would be the one route in the app where
      // that promise is never read.
      customSemanticsActions: onHide == null
          ? null
          : {
              CustomSemanticsAction(
                label: library.hidden
                    ? 'Show ${library.name}'
                    : 'Hide ${library.name}',
              ): () =>
                  _menu(context),
            },
      excludeSemantics: true,
      child: Pressable(
        onTap: onTap,
        onLongPress: onHide == null ? null : () => _menu(context),
        padding: const EdgeInsets.all(AppSpace.xs),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
          child: Row(
            children: [
              Container(
                width: _tile,
                height: _tile,
                decoration: BoxDecoration(
                  color: music.surfaceRaised,
                  borderRadius: ArtworkShape.collection.radius(_tile),
                ),
                child: Icon(
                  iconFor(library),
                  size: 20,
                  // Full-strength ink for a library that can serve music, and
                  // the disabled step for one that cannot — the same
                  // distinction the word beside it is making, said twice so
                  // that neither is carrying it alone.
                  color: library.isReachable
                      ? music.textPrimary
                      : music.textDisabled,
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      library.name,
                      style: AppType.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: AppSpace.xxs),
                    Row(
                      children: [
                        Flexible(
                          child: StatusLabel(
                            library.statusLabel,
                            tone: toneFor(library),
                          ),
                        ),
                        // Written out rather than hoisted into a bool: the
                        // null check has to be in the condition itself for
                        // [seen] to be readable inside the branch.
                        if (!library.isReachable && seen != null) ...[
                          const SizedBox(width: AppSpace.xs),
                          Flexible(
                            child: Text(
                              '· Last connected '
                              '${formatRelativeTime(seen).toLowerCase()}',
                              style: AppType.caption.copyWith(
                                color: music.textDisabled,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              Text(
                count,
                style: AppType.metadata.copyWith(color: music.textSecondary),
              ),
              const SizedBox(width: AppSpace.xxs),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: music.textDisabled,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// What else can be done with this library, on a long press.
  ///
  /// The subtitle is doing the most important work on this screen. Somebody
  /// about to hide a friend's library is, at that moment, wondering whether the
  /// four albums they downloaded from it are about to go with it — and the
  /// answer is no, in the sentence they read before they decide. That is why
  /// this is a menu rather than a bare toggle, and equally why there is no
  /// confirmation dialog behind it: the sentence has already been read, the
  /// act writes one flag, and the undo is waiting the second it lands.
  ///
  /// Worded from [MusicLibrary.hidden] rather than from where the row happens
  /// to be used. The library's own page and the sync screen's row both branch
  /// this way for the same action, and this row is public — so the wording
  /// belongs to the library's state, not to the one list that draws it today.
  Future<void> _menu(BuildContext context) async {
    final toggle = onHide;
    if (toggle == null) return;
    Haptics.press();

    final hidden = library.hidden;

    await showAdaptiveMenu(
      context,
      title: library.name,
      // Said first, and said as a word, for the same reason the library's own
      // page says it: hidden is the one thing about a library that is
      // invisible from the library itself, and the state beside it is still
      // its real one — Connected, Offline — so neither stands in for the other.
      message: [
        if (hidden) 'Hidden',
        library.statusLabel,
        pluralize(library.trackCount, 'song'),
      ].join(' · '),
      actions: [
        AdaptiveAction(
          label: hidden ? 'Show ${library.name}' : 'Hide ${library.name}',
          subtitle: hidden
              ? 'Puts its songs back into the lists you browse.'
              : 'Takes its songs out of the lists you browse. It stays '
                    'connected, and anything you downloaded or liked from it '
                    'stays on this phone.',
          icon: hidden
              ? Icons.visibility_rounded
              : Icons.visibility_off_rounded,
          onPressed: toggle,
        ),
      ],
    );
  }
}

/// One library somebody has tidied out of the way, in the muted group at the
/// foot of the list.
///
/// Quiet, and deliberately not dim in the way an unreachable row is dim. Those
/// two states look alike and mean opposite things: an offline library cannot
/// serve music, and a hidden one can — it is answering, its songs stream, and
/// the copies already on this phone play with or without it. So the row carries
/// its real state as well as the word "Hidden", and neither of them is drawn in
/// [StatusTone.caution]. Nothing is wrong here; somebody made a choice.
///
/// Tapping it opens it, exactly as tapping a visible row does, and **Show** is
/// a control of its own at the end of the row.
///
/// It used to be the other way round — the whole row was the un-hide — and the
/// cost of that was a page. A hidden library had no way in at all: it could not
/// be browsed, its songs could not be shuffled, and its downloads could not be
/// cleared from the one screen that is about it. Half of
/// `LibraryDetailScreen` was written for this state and was unreachable unless
/// somebody hid a library while standing on its page.
///
/// So tap opens and the explicit control unhides, which is also the rule
/// everywhere else in this list: a row is a way in, and what else can be done
/// with the thing is offered beside it. The way back is still one press and
/// still costs less than hiding did.
class _HiddenLibraryRow extends StatelessWidget {
  const _HiddenLibraryRow({
    required this.library,
    required this.onOpen,
    required this.onShow,
    super.key,
  });

  final MusicLibrary library;

  /// Opens the library's own page — the same destination a visible row has.
  final VoidCallback onOpen;

  /// Puts it back into the browsing lists.
  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final count = pluralize(library.trackCount, 'song');

    // Two nodes rather than one, and the split is forced: `excludeSemantics`
    // swallows whatever is inside it, so a Show button drawn within this node
    // would not exist for a screen reader at all. The row describes itself and
    // the button describes itself, which is the same arrangement a search
    // result uses for its heart.
    final body = Semantics(
      button: true,
      label: '${library.name}, hidden, ${library.statusLabel}, $count',
      onTap: onOpen,
      excludeSemantics: true,
      child: Row(
        children: [
          Icon(
            LibraryRow.iconFor(library),
            size: 18,
            color: music.textDisabled,
          ),
          const SizedBox(width: AppSpace.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  library.name,
                  style: AppType.body.copyWith(color: music.textSecondary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: AppSpace.xxs),
                Row(
                  children: [
                    // Neutral, and without the dot. A hidden library is not a
                    // degraded one, and a second coloured mark in this group
                    // would be arguing with the group's whole point — that it
                    // is quiet.
                    const StatusLabel(
                      'Hidden',
                      tone: StatusTone.neutral,
                      showDot: false,
                    ),
                    const SizedBox(width: AppSpace.xs),
                    // Its actual standing, still said out loud. This is the
                    // line that stops a hidden library reading as an
                    // unavailable one.
                    Flexible(
                      child: Text(
                        '· ${library.statusLabel} · $count',
                        style: AppType.caption.copyWith(
                          color: music.textDisabled,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );

    // The row's semantics are [body]'s, and [Pressable] excludes its own by
    // default — left in, this detector would wrap the labelled node in a second
    // tappable one with nothing to say.
    return Pressable(
      onTap: onOpen,
      padding: const EdgeInsets.all(AppSpace.xs),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
        child: Row(
          children: [
            Expanded(child: body),
            const SizedBox(width: AppSpace.xxs),
            _ShowButton(library: library, onPressed: onShow),
          ],
        ),
      ),
    );
  }
}

/// The one control on a hidden row: the way back.
///
/// A word rather than an icon, because "show" is the whole affordance and an
/// eye glyph on its own would be a guess about which direction it goes. Drawn
/// in the accent, which this group otherwise has none of — that is deliberate
/// now that the row around it is tappable for something else. Two targets sit
/// side by side and only one of them is this, so the one that is has to be
/// visibly separable from the label beside it rather than reading as one more
/// piece of quiet metadata.
///
/// The full touch minimum, given to a word about four characters wide. It is
/// the smallest thing on this screen and the only way out of a state somebody
/// may have entered by accident.
class _ShowButton extends StatelessWidget {
  const _ShowButton({required this.library, required this.onPressed});

  final MusicLibrary library;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      // Named, never just "Show". A reader arriving at this node has moved on
      // from the row's own label, and "Show" on its own is a verb with no
      // object (§9).
      label: 'Show ${library.name}',
      excludeSemantics: true,
      // No haptic here. [showLibrary] answers in the hand itself, and two of
      // them for one press is a stutter rather than an acknowledgement — which
      // is what [PressHaptic.none] exists to say.
      child: Pressable(
        onTap: onPressed,
        haptic: PressHaptic.none,
        borderRadius: AppRadii.allPill,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: AppSizes.minTouchTarget,
            minHeight: AppSizes.minTouchTarget,
          ),
          // Shrink-wrapped in both directions so the constraints above are what
          // decide the size. Without the factors this sits in a row of
          // unbounded height and asks for all of it.
          child: Center(
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs),
              child: Text(
                'SHOW',
                style: AppType.utility.copyWith(color: context.music.accent),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Hides [library], says what that did *not* do, and offers the way straight
/// back.
///
/// Lives here, beside [LibraryRow], for the reason that row's own statics do:
/// three screens can hide a library and all three have to describe it in the
/// same words. A second copy of this sentence written on the sync screen is how
/// one screen ends up promising that downloads stay while another quietly does
/// not mention it.
///
/// No confirmation. [RemoteLibraryConnections.setLibraryHidden] writes one
/// flag and re-derives the listings; nothing is deleted, nothing is
/// disconnected, and the undo below is live before the sheet has finished
/// closing. A dialog in front of that would be asking somebody to agree to
/// something reversible.
Future<void> hideLibrary(
  BuildContext context,
  RemoteLibraryConnections remote,
  MusicLibrary library,
) async {
  // The phone is not a thing that can be hidden. Guarded here as well as at
  // every call site, because this is the function a fourth screen will reach
  // for and the guard should not be a thing it has to remember.
  if (library.isOnThisDevice) return;

  Haptics.toggle();
  await remote.setLibraryHidden(library.id, true);
  if (!context.mounted) return;

  _showUndoMessage(
    context,
    '${library.name} is hidden. Its downloads and likes stay on this device.',
    label: 'Undo',
    onPressed: () => remote.setLibraryHidden(library.id, false),
  );
}

/// Puts [library] back into the browsing lists.
///
/// No undo offered on this side, and that is not an oversight: the thing that
/// just happened is a library reappearing, and the way to reverse it is the
/// long press that is now available on the row it reappeared in.
Future<void> showLibrary(
  BuildContext context,
  RemoteLibraryConnections remote,
  MusicLibrary library,
) async {
  Haptics.toggle();
  await remote.setLibraryHidden(library.id, false);
  if (!context.mounted) return;
  showAppMessage(context, '${library.name} is back in your lists.');
}

/// The app's own transient message, with one thing to press.
///
/// `showAppMessage` is the house style and takes no action, which is exactly
/// the wrong shape for the one message in this feature that needs one: hiding
/// is offered without a confirmation *because* it is instantly reversible, and
/// a notice that says so without providing the way back is only half the
/// argument. Built on the same `ScaffoldMessenger` that function uses, so the
/// two look like the same object, and falls back to it wherever there is no
/// messenger to talk to.
///
/// Six seconds rather than four. A message somebody is expected to read and
/// then decide about needs longer than one they only read.
void _showUndoMessage(
  BuildContext context,
  String message, {
  required String label,
  required VoidCallback onPressed,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) {
    showAppMessage(context, message);
    return;
  }

  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(label: label, onPressed: onPressed),
      ),
    );
}

/// A way to add a new source — connecting a computer, or importing a plugin.
///
/// A row rather than a button, because that is what it is next to: one more
/// entry in the list of libraries, or a line in "Find more music" on Explore.
/// Drawn in the accent because it is the only thing on either screen that
/// makes something new rather than describing what already exists.
class SourceActionRow extends StatelessWidget {
  const SourceActionRow({
    required this.icon,
    required this.label,
    required this.onTap,
    super.key,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  static const _tile = AppSizes.rowArtwork;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Semantics(
      button: true,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      // The one row on either screen that *makes* something, and until now the
      // only feedback it gave was the screen that eventually appeared over it.
      // See [Pressable].
      child: Pressable(
        onTap: onTap,
        padding: const EdgeInsets.all(AppSpace.xs),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
          child: Row(
            children: [
              SizedBox(
                width: _tile,
                height: _tile,
                child: Icon(icon, size: 22, color: music.accent),
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Text(
                  label,
                  style: AppType.title.copyWith(color: music.accent),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What this player can reach, said as a reach rather than as a shortfall.
///
/// The interface used to count what was *missing* — "412 songs not available
/// right now" — which is a true sentence that describes the product as broken.
/// Music on a computer that is asleep has not failed; it is simply somewhere
/// else, and the number worth putting on screen is how much can be played this
/// second (§11).
class _Reach extends StatelessWidget {
  const _Reach({
    required this.thisDevice,
    required this.availableCount,
    required this.reachableCount,
    required this.showReach,
    required this.hiddenCount,
  });

  final MusicLibrary thisDevice;
  final int availableCount;

  /// Libraries answering right now, this phone included — the number every
  /// "across N libraries" sentence in the product counts.
  final int reachableCount;

  final bool showReach;

  /// How many libraries have been hidden.
  ///
  /// Both figures above are counted with hidden libraries left out, which is
  /// the right way to count them — a library deliberately taken out of the
  /// lists is not part of what somebody is browsing. But it means the totals
  /// visibly fall the moment one is hidden, and a number that drops without
  /// explanation is read as a number that is wrong. So the block says which of
  /// its own terms it is leaving out.
  final int hiddenCount;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // The shared word for the figure, not this screen's own. The phone's
        // name is above, on its own row in the list of libraries, where it
        // names a *place*; this line counts what is held, and that count is
        // called the same thing on Home, on Library and in Settings (§45).
        _Line(
          label: Availability.onDevice,
          value: pluralize(thisDevice.trackCount, 'song'),
        ),
        if (showReach) ...[
          const SizedBox(height: AppSpace.xxs),
          _Line(
            label: 'Available now',
            value:
                '${pluralize(availableCount, 'song')} across '
                '${pluralize(reachableCount, 'library', 'libraries')}',
          ),
        ],
        if (hiddenCount > 0) ...[
          const SizedBox(height: AppSpace.xs),
          // Only the reconciliation. What hiding does *not* do is said in full
          // by the group directly above this block, and saying it twice in
          // four lines would make it sound like a disclaimer.
          Text(
            '${pluralize(hiddenCount, 'library', 'libraries')} hidden, and '
            'not counted in these figures.',
            style: AppType.caption.copyWith(color: context.music.textDisabled),
          ),
        ],
      ],
    );
  }
}

/// One line of the reach block: a quiet name and the figure it belongs to.
class _Line extends StatelessWidget {
  const _Line({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Semantics(
      label: '$label, $value',
      excludeSemantics: true,
      child: Row(
        // Centred rather than baseline-aligned: both halves are set in the same
        // style, so the two agree anyway, and a baseline row with an `Expanded`
        // in it is a constraint nobody reading this later should have to check.
        children: [
          Expanded(
            child: Text(
              label,
              style: AppType.metadata.copyWith(color: music.textSecondary),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: AppSpace.sm),
          Text(
            value,
            style: AppType.metadata.copyWith(color: music.textPrimary),
          ),
        ],
      ),
    );
  }
}
