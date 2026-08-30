/// The one question worth asking a phone the moment it is paired.
///
/// Pairing used to end by silently downloading the entire library. On a real
/// collection that is tens of minutes and several gigabytes decided by nobody,
/// and the settings that would have changed it — quality, a size limit, whether
/// to sync at all without being asked — live two screens away in a menu that a
/// person who has just scanned a QR code has no reason to have found yet.
///
/// So it is asked here, once, while the subject is obviously relevant, with the
/// actual numbers of the actual library in front of them. Everything on this
/// sheet also exists in Downloads, and nothing here is a decision that cannot be
/// changed later.
///
/// Two answers come out of it and neither is a refusal of the other. Taking the
/// whole library is one way to own a copy of your music; choosing what goes on
/// a phone that also holds photographs and messages is the other, and it is the
/// one every streaming app makes hardest. It ends by turning off the syncing
/// that would have quietly undone it, and by putting someone where they can act
/// on it.
///
/// There is now a third case, and it is not an answer at all. A library grants
/// what it grants: one that permits streaming and refuses copies has turned
/// every question here into a question about nothing, so the sheet says that
/// once and closes rather than offering a "download everything" that would fail
/// on the first song. Nothing on this sheet names *whose* the music is, either —
/// the machine holding it may be a computer in the next room or somebody else's
/// laptop, and it is called by its own name in both cases.
library;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/audio/sync_profile.dart';
import '../../core/database/app_database.dart';
import '../../core/models/track.dart';
import '../../core/native/chrome_bridge.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import '../../mobile/storage/storage_manager.dart';
import 'manual_download_intro.dart';

/// The two ways this can end, and they are genuinely two.
///
/// The caller needs to know which one happened, because only one of them leaves
/// something to be done: a phone that asked for everything is already busy, and
/// a phone that will pick its own songs has to be shown where and how.
enum SyncSetupChoice { downloadEverything, chooseManually }

/// Presents the setup sheet and starts whatever was chosen.
///
/// Safe to call whenever a pairing has just succeeded; it reads the library
/// first so the sizes it quotes are the real ones. Resolves to null when the
/// sheet was dragged away without an answer, which is not an answer — the
/// question is asked again on the next pairing.
Future<SyncSetupChoice?> showSyncSetupSheet(BuildContext context) async {
  final mobile = context.read<MobileController>();

  // The library has to be known before it can be described. Metadata only —
  // no audio moves until this sheet says so, which is the point of it.
  final pending = mobile.refresh();

  // Reached straight from the shell once pairing's own sheet has already
  // closed (see this function's own doc comment for when) — a standalone
  // presentation, the same shape as `showSearchFilterSheet`'s own note.
  ChromeBridge.push(ChromePresentationKind.popover);
  try {
    return await showModalBottomSheet<SyncSetupChoice>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => _SyncSetupSheet(loading: pending),
    );
  } finally {
    ChromeBridge.pop();
  }
}

/// The library's name as the first word of a sentence.
///
/// The name is interpolated into copy in both positions — "as soon as Sean's PC
/// answers" and "Sean's PC keeps the originals" — and the fallback for a library
/// whose name the phone does not know is the common noun "the library", which
/// is the one that reads wrong at the start of a sentence. A real name is
/// already capitalised and comes back untouched.
String _opening(String name) =>
    name.isEmpty ? name : '${name[0].toUpperCase()}${name.substring(1)}';

class _SyncSetupSheet extends StatefulWidget {
  const _SyncSetupSheet({required this.loading});

  /// The library read that was started before the sheet opened.
  final Future<void> loading;

  @override
  State<_SyncSetupSheet> createState() => _SyncSetupSheetState();
}

class _SyncSetupSheetState extends State<_SyncSetupSheet> {
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    widget.loading.whenComplete(() {
      if (mounted) setState(() => _ready = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final library = context.watch<LibraryStore>();
    final pending = mobile.plan?.missing ?? const <Track>[];
    final profile = mobile.downloadProfile;
    final projected = _projectedBytes(pending, profile);

    // The library these answers are about, called by its own name wherever the
    // phone knows one. "Sean's PC" is a thing somebody recognises; "your PC" is
    // an assumption this product no longer makes, because the machine holding
    // the music may not be theirs at all.
    final source = mobile.server;
    final name = source?.name ?? 'the library';

    // What it agreed this phone may do with the music. A library that permits
    // streaming and refuses copies turns every question below into a question
    // about nothing.
    final allowsDownload = source?.grant.allowDownload ?? true;

    // Three states, not two: the library is still being read, it never said
    // what it has, or the numbers are real. Only the last of them can put a
    // size on either choice, and neither choice needs one to be made.
    final counted = _ready && mobile.plan != null;
    final everythingDetail = counted
        ? 'All ${pluralize(pending.length, 'song')} come over at '
            '${profile.label}, about ${formatBytes(projected)}. It can be '
            'stopped part-way, and whatever has arrived stays.'
        : _ready
            ? 'Everything comes over at ${profile.label} as soon as $name '
                'answers.'
            : 'Working out how much there is to bring over…';
    // Explore, not Library. Library is what this person has already saved — On
    // device and Liked — so it is the one tab that will *not* be listing the
    // songs this choice leaves behind. Explore is where every library and
    // everything on it is listed, which is where the picking actually happens.
    final chooseDetail = counted
        ? 'Nothing is downloaded now. All '
            '${pluralize(pending.length, 'song')} stay listed in Explore, and '
            'you bring them over a song or an album at a time.'
        : 'Nothing is downloaded now. Every song $name has stays listed in '
            'Explore, and you bring them over a song or an album at a time.';

    return DraggableScrollableSheet(
      expand: false,
      // The stream-only sheet is four lines and a button. Opening it at the
      // full height of the download questions would be a screen of empty space
      // pretending there was something in it.
      initialChildSize: allowsDownload ? 0.85 : 0.45,
      minChildSize: allowsDownload ? 0.5 : 0.3,
      maxChildSize: 0.95,
      builder: (context, scrollController) => ListView(
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(
          AppSpace.lg,
          AppSpace.sm,
          AppSpace.lg,
          AppSpace.xxl,
        ),
        children: [
          Center(
            child: Container(
              width: 36,
              height: AppSpace.xxs,
              decoration: BoxDecoration(
                color: context.music.dividerStrong,
                borderRadius: AppRadii.allPill,
              ),
            ),
          ),
          const SizedBox(height: AppSpace.xl),
          if (!allowsDownload) ...[
            // Every answer on this sheet is about which copies to take and how
            // much of the phone they may fill, and this library has not agreed
            // to any copies being taken. Asking anyway would end in a
            // "download everything" that fails on the first song, so the sheet
            // says what it knows and gets out of the way.
            const Text('Nothing to bring over', style: AppType.heading),
            const SizedBox(height: AppSpace.xs),
            Text(
              '${_opening(name)} allows listening but not downloading, so '
              'there is nothing for this phone to copy. Its music plays while '
              'the two can reach each other.',
              style: AppType.body.copyWith(color: context.music.textSecondary),
            ),
            const SizedBox(height: AppSpace.xl),
            FilledButton(
              onPressed: () => _finish(context, null),
              child: const Text('Done'),
            ),
          ] else ...[
            const Text('How should this phone sync?', style: AppType.heading),
            const SizedBox(height: AppSpace.xs),
            Text(
              _summary(
                ready: _ready,
                planKnown: mobile.plan != null,
                count: pending.length,
                bytes: projected,
                name: name,
              ),
              style: AppType.body.copyWith(color: context.music.textSecondary),
            ),
            const SizedBox(height: AppSpace.xl),
            _QualitySection(
              profile: profile,
              name: name,
              // The whole library when nothing is queued yet, hidden songs
              // included: this is sizing a sync that has not been planned, and
              // what it would fetch is everything the phone does not hold.
              tracks: pending.isEmpty ? library.allTracks : pending,
              onChanged: mobile.setDownloadProfile,
            ),
            const SizedBox(height: AppSpace.xl),
            _LimitSection(mobile: mobile),
            const SizedBox(height: AppSpace.xl),
            AdaptiveSwitchRow(
              title: 'Keep it up to date on its own',
              subtitle: 'New music added to $name arrives whenever this app is '
                  'open near it. Off means nothing downloads until you ask.',
              value: mobile.autoSync,
              onChanged: mobile.setAutoSync,
            ),
            const SizedBox(height: AppSpace.xl),
            const Divider(),
            const SizedBox(height: AppSpace.lg),
            // Two options, weighted the same, because they are the same size of
            // decision. The old shape — a filled button over an apologetic "not
            // now" link — asked the question and answered it in the same breath,
            // and picking your own music is not a refusal to sync.
            if (counted && pending.isEmpty)
              FilledButton(
                onPressed: () => _finish(context, null),
                child: const Text('Done'),
              )
            else ...[
              _ChoiceRow(
                title: 'Download everything now',
                detail: everythingDetail,
                onTap: _ready
                    ? () => _finish(context, SyncSetupChoice.downloadEverything)
                    : null,
              ),
              const Divider(),
              _ChoiceRow(
                title: 'Let me choose what to sync',
                detail: chooseDetail,
                // The consequence stated rather than performed. Leaving "keep
                // it up to date on its own" switched on would contradict the
                // choice within a minute of it being made: the next time the
                // app opened near the library it would quietly fetch the whole
                // thing anyway, which is what was just declined.
                note: 'Keeping up to date on its own switches off with this, so '
                    'nothing arrives unasked. Downloads can turn it back on.',
                onTap: () => _finish(context, SyncSetupChoice.chooseManually),
              ),
            ],
            const SizedBox(height: AppSpace.lg),
            Text(
              'All of this lives in Downloads afterwards, and a sync can be '
              'stopped at any time without losing what has already arrived.',
              style:
                  AppType.caption.copyWith(color: context.music.textDisabled),
              textAlign: TextAlign.center,
            ),
          ],
        ],
      ),
    );
  }

  /// Records the answer and acts on it, then gets out of the way.
  ///
  /// A null [choice] is the case where there was nothing to decide — the phone
  /// already holds everything the computer has — so the question is marked as
  /// asked and nothing else happens.
  void _finish(BuildContext context, SyncSetupChoice? choice) {
    final mobile = context.read<MobileController>();
    mobile.markSyncSetupDone();

    if (choice == SyncSetupChoice.chooseManually) {
      mobile.setAutoSync(false);
      ManualDownloadIntro.owe(context.read<AppDatabase>());
    }

    Navigator.of(context).pop(choice);
    if (choice == SyncSetupChoice.downloadEverything) mobile.syncAll();
  }

  static String _summary({
    required bool ready,
    required bool planKnown,
    required int count,
    required int bytes,
    required String name,
  }) {
    if (!ready) return 'Reading the library…';
    // "Nothing to bring over" and "we never found out" both leave the same
    // empty list, and only one of them is good news. Saying the phone already
    // holds everything when the library simply went quiet would be the sheet's
    // one outright untruth.
    if (!planKnown) {
      return '${_opening(name)} went quiet before it could say what it has. '
          'The answers below still hold, and take effect as soon as the two '
          'find each other again.';
    }
    if (count == 0) {
      return 'Everything $name has is already on this phone.';
    }
    return '${pluralize(count, 'song')} to bring over, about '
        '${formatBytes(bytes)} at the quality below.';
  }

  static int _projectedBytes(List<Track> tracks, SyncProfile profile) {
    return tracks.fold<int>(
      0,
      (total, track) =>
          total +
          profile.estimateBytes(
            source: track.spec,
            duration: track.duration,
            sourceBytes: track.fileSize,
          ),
    );
  }
}

/// One of the two ways this can end: a heading, what actually happens, and —
/// where there is one — the setting the choice carries with it.
///
/// A row on the canvas rather than a panel. Two filled cards side by side would
/// be two things to read; two runs of type separated by a rule are two things
/// to choose between.
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({
    required this.title,
    required this.detail,
    required this.onTap,
    this.note,
  });

  final String title;
  final String detail;
  final String? note;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;

    return InkWell(
      onTap: onTap,
      borderRadius: AppRadii.allSmall,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: AppType.title.copyWith(
                      color: enabled
                          ? context.music.textPrimary
                          : context.music.textDisabled,
                    ),
                  ),
                  const SizedBox(height: AppSpace.xxs),
                  Text(
                    detail,
                    style: AppType.metadata
                        .copyWith(color: context.music.textSecondary),
                  ),
                  if (note != null) ...[
                    const SizedBox(height: AppSpace.xs),
                    Text(
                      note!,
                      style: AppType.caption.copyWith(
                        color: context.music.textDisabled,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            // The same marker the pairing screen puts on a computer you can
            // choose. Two runs of prose with nothing on them would read as
            // things to consider rather than things to press.
            const SizedBox(width: AppSpace.sm),
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.xxs),
              child: Icon(
                AppIcons.forward,
                size: 20,
                color: enabled
                    ? context.music.textSecondary
                    : context.music.textDisabled,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Quality, quoted in the size it would make *this* library.
class _QualitySection extends StatelessWidget {
  const _QualitySection({
    required this.profile,
    required this.name,
    required this.tracks,
    required this.onChanged,
  });

  final SyncProfile profile;

  /// What the library is called, so the reassurance names the machine keeping
  /// the originals rather than assuming whose it is.
  final String name;

  final List<Track> tracks;
  final ValueChanged<SyncProfile> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Quality', expressive: false),
        const SizedBox(height: AppSpace.xxs),
        Text(
          '${_opening(name)} keeps the originals either way.',
          style: AppType.metadata.copyWith(color: context.music.textSecondary),
        ),
        const SizedBox(height: AppSpace.xs),
        for (final option in SyncProfile.values)
          _ProfileRow(
            profile: option,
            selected: option.id == profile.id,
            projected: _SyncSetupSheetState._projectedBytes(tracks, option),
            onTap: () => onChanged(option),
          ),
      ],
    );
  }
}

class _ProfileRow extends StatelessWidget {
  const _ProfileRow({
    required this.profile,
    required this.selected,
    required this.projected,
    required this.onTap,
  });

  final SyncProfile profile;
  final bool selected;
  final int projected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      inMutuallyExclusiveGroup: true,
      selected: selected,
      button: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: AppRadii.allSmall,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  selected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  size: 20,
                  color: selected
                      ? context.music.accent
                      : context.music.textDisabled,
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(profile.label, style: AppType.title),
                        ),
                        const SizedBox(width: AppSpace.sm),
                        Text(
                          '≈ ${formatBytes(projected)}',
                          style: AppType.monoSmall.copyWith(
                            color: selected
                                ? context.music.accent
                                : context.music.textSecondary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpace.xxs),
                    Text(
                      profile.summary,
                      style: AppType.caption.copyWith(
                        color: context.music.textDisabled,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The storage ceiling, set here rather than found later.
class _LimitSection extends StatelessWidget {
  const _LimitSection({required this.mobile});

  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    final budget = mobile.storage.budget;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Storage limit', expressive: false),
        const SizedBox(height: AppSpace.xxs),
        Text(
          'The most of this phone the music may ever use.',
          style: AppType.metadata.copyWith(color: context.music.textSecondary),
        ),
        const SizedBox(height: AppSpace.md),
        Wrap(
          spacing: AppSpace.xs,
          runSpacing: AppSpace.xs,
          children: [
            _LimitChip(
              label: 'No limit',
              selected: budget == null,
              onTap: () => mobile.setStorageBudget(null),
            ),
            for (final choice in StorageManager.budgetChoices)
              _LimitChip(
                label: formatBytes(choice),
                selected: budget == choice,
                onTap: () => mobile.setStorageBudget(choice),
              ),
          ],
        ),
        if (budget != null) ...[
          const SizedBox(height: AppSpace.md),
          AdaptiveSwitchRow(
            title: 'Make room automatically',
            subtitle: 'When a sync would go over, the songs played longest ago '
                'come off first. Off means it stops and tells you instead.',
            value: mobile.storage.autoFree,
            onChanged: mobile.setAutoFreeSpace,
          ),
        ],
      ],
    );
  }
}

/// A size to stop at. A pill because the shape is doing semantic work here —
/// this is a chosen option out of a row of them, which is the one case §8
/// leaves the pill for.
class _LimitChip extends StatelessWidget {
  const _LimitChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      inMutuallyExclusiveGroup: true,
      selected: selected,
      button: true,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppMotion.instant),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.sm,
            vertical: AppSpace.xs,
          ),
          decoration: BoxDecoration(
            color:
                selected ? context.music.accentWash : context.music.surface,
            borderRadius: AppRadii.allPill,
            border: Border.all(
              color: selected ? context.music.accent : context.music.divider,
            ),
          ),
          child: Text(
            label,
            style: AppType.utility.copyWith(
              color: selected
                  ? context.music.accent
                  : context.music.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
