import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoPageRoute;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../../app/theme/platform.dart';
import '../../core/models/track.dart';
import '../../core/plugins/plugin_manager.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../design/design.dart';
import '../settings/settings_kit.dart';
import 'library_push_progress.dart';
import 'library_push_service.dart';

/// Opens the push-to-\[plugin\] flow for one signed-in provider.
///
/// The one line anything else in the app needs — see `openImportMusic` for
/// the same shape doing the same job for the phone-import flow. The route is
/// pushed rather than opened as a sheet because a run in progress needs the
/// same "this is not a dialog you can flick away" weight import already gets.
Future<void> openPushLibrary(BuildContext context, {required String pluginId}) {
  Widget page(BuildContext _) => PushLibraryScreen(pluginId: pluginId);

  return Navigator.of(context).push<void>(
    AppPlatform.isCupertino
        ? CupertinoPageRoute<void>(builder: page)
        : MaterialPageRoute<void>(builder: page),
  );
}

/// Which of the five faces is showing.
enum _Stage { explain, select, configure, working, done }

/// Sends a chosen set of downloaded songs up to a plugin's own service.
///
/// One screen with five faces rather than five routes, for the same reason
/// [ImportMusicScreen] is one screen with three: pushing would give the back
/// gesture a meaning nobody wants half way through an upload, and the only
/// way out during a run is Stop, which says what it will do.
///
/// Takes only [pluginId] — never anything that names which plugin it is —
/// because the whole point of `personal_library_push` being an SDK capability
/// rather than a bespoke "push to iBroadcast" feature is that this screen
/// works for the next provider that declares it too.
class PushLibraryScreen extends StatefulWidget {
  const PushLibraryScreen({required this.pluginId, super.key});

  final String pluginId;

  @override
  State<PushLibraryScreen> createState() => _PushLibraryScreenState();
}

class _PushLibraryScreenState extends State<PushLibraryScreen> {
  late final LibraryPushService _service;

  _Stage _stage = _Stage.explain;
  final Set<String> _selectedIds = {};
  bool _busy = false;
  LibraryPushPlan? _plan;

  /// Set when the dedup check itself could not be reached — the run still
  /// proceeds, treating the whole selection as new, but the configure screen
  /// says so rather than silently reporting zero already-present tracks as if
  /// that were a measurement.
  bool _dedupCheckFailed = false;

  bool _uploadKnownDuplicatesAnyway = false;
  LibraryPushResult? _result;

  /// True once Stop has been pressed and the run is finishing the file it is
  /// on — said out loud, the same convention `ImportMusicScreen._stopping`
  /// follows, because a button that visibly does nothing for a few seconds
  /// gets pressed again.
  bool _stopRequested = false;

  @override
  void initState() {
    super.initState();
    _service = LibraryPushService()..addListener(_onServiceChanged);
  }

  @override
  void dispose() {
    _service.removeListener(_onServiceChanged);
    _service.dispose();
    super.dispose();
  }

  void _onServiceChanged() {
    if (mounted) setState(() {});
  }

  SwayveLibraryPushProvider? _provider(BuildContext context) {
    final providers = context
        .read<PluginManager>()
        .contextFor(widget.pluginId)
        ?.registeredLibraryPushProviders;
    if (providers == null || providers.isEmpty) return null;
    return providers.first;
  }

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Scaffold(
      backgroundColor: music.canvas,
      body: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            Layout.gutter(Layout.of(context)),
            AppSpace.xs,
            Layout.gutter(Layout.of(context)),
            AppSpace.lg,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: TransportButton(
                  icon: AppIcons.back,
                  semanticLabel: 'Back',
                  // Absent mid-run for the same reason it is absent on the
                  // phone-import screen: leaving mid-push is Stop's job.
                  onPressed: _stage == _Stage.working
                      ? null
                      : () => Navigator.of(context).maybePop(),
                ),
              ),
              Expanded(child: _stageView(context)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _stageView(BuildContext context) {
    final pluginName = context.watch<PluginManager>().nameFor(widget.pluginId);

    return switch (_stage) {
      _Stage.explain => _Explain(
        pluginName: pluginName,
        onContinue: _openSelect,
      ),
      _Stage.select => _Select(
        tracks: context.watch<LibraryStore>().downloadedTracks,
        selectedIds: _selectedIds,
        busy: _busy,
        onToggle: (id) => setState(() {
          if (!_selectedIds.remove(id)) _selectedIds.add(id);
        }),
        onSelectAll: (tracks) => setState(() {
          _selectedIds
            ..clear()
            ..addAll(tracks.map((t) => t.id));
        }),
        onClear: () => setState(_selectedIds.clear),
        onContinue: _openConfigure,
      ),
      _Stage.configure => _Configure(
        pluginName: pluginName,
        plan: _plan!,
        dedupCheckFailed: _dedupCheckFailed,
        uploadKnownDuplicatesAnyway: _uploadKnownDuplicatesAnyway,
        onToggleUploadAnyway: (value) =>
            setState(() => _uploadKnownDuplicatesAnyway = value),
        busy: _busy,
        onBack: () => setState(() => _stage = _Stage.select),
        onStart: _startPush,
      ),
      _Stage.working => _Working(
        progress: _service.progress,
        onStop: () => setState(() {
          _stopRequested = true;
          _service.cancel();
        }),
        stopping: _stopRequested,
      ),
      _Stage.done => _Done(
        result: _result!,
        onFinish: () => Navigator.of(context).maybePop(),
        onMore: () => setState(() {
          _selectedIds.clear();
          _plan = null;
          _result = null;
          _stage = _Stage.select;
        }),
      ),
    };
  }

  void _openSelect() => setState(() => _stage = _Stage.select);

  Future<void> _openConfigure() async {
    final provider = _provider(context);
    if (provider == null) return;

    final selection = _selection(context);
    setState(() => _busy = true);

    LibraryPushPlan plan;
    var dedupFailed = false;
    try {
      plan = await _service.plan(selection, provider: provider);
    } catch (_) {
      dedupFailed = true;
      plan = LibraryPushPlan(
        tracks: selection,
        newTracks: selection,
        alreadyPresentTracks: const [],
        totalBytes: selection.fold(0, (total, track) => total + track.heldSize),
      );
    }
    if (!mounted) return;

    setState(() {
      _busy = false;
      _plan = plan;
      _dedupCheckFailed = dedupFailed;
      _stage = _Stage.configure;
    });
  }

  Future<void> _startPush() async {
    final provider = _provider(context);
    final plan = _plan;
    if (provider == null || plan == null) return;

    setState(() {
      _stopRequested = false;
      _stage = _Stage.working;
    });

    final result = await _service.start(
      tracks: plan.tracks,
      provider: provider,
      uploadKnownDuplicatesAnyway: _uploadKnownDuplicatesAnyway,
    );
    if (!mounted) return;

    setState(() {
      _result = result;
      _stage = _Stage.done;
    });
  }

  List<Track> _selection(BuildContext context) {
    final byId = {
      for (final track in context.read<LibraryStore>().downloadedTracks)
        track.id: track,
    };
    return [for (final id in _selectedIds) ?byId[id]];
  }
}

/// The page that says what this does, before anything is chosen.
class _Explain extends StatelessWidget {
  const _Explain({required this.pluginName, required this.onContinue});

  final String pluginName;
  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            children: [
              UtilityLabel('Push to $pluginName'),
              const SizedBox(height: AppSpace.xs),
              Text('SEND SONGS\nUP THERE.', style: AppType.heroFor(width)),
              const SizedBox(height: AppSpace.md),
              Text(
                'Choose songs already on this device and Swayve sends them to '
                'your $pluginName account. Anything $pluginName already has is '
                'skipped, so pushing the same selection twice costs nothing.',
                style: AppType.body.copyWith(color: music.textSecondary),
              ),
              const SizedBox(height: AppSpace.xl),
              Text(
                'This only sends songs — it never deletes or changes anything '
                'on this device or in your $pluginName account.',
                style: AppType.metadata.copyWith(color: music.textSecondary),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpace.lg),
        AppButton(
          label: 'Choose songs',
          size: AppButtonSize.large,
          expand: true,
          onPressed: onContinue,
        ),
      ],
    );
  }
}

/// Picking which downloaded songs to send.
///
/// A plain checkable list of what this device already holds rather than a
/// playlist picker — this app keeps no local playlists of its own, so "a
/// user-made selection" can only mean songs picked here, one at a time or all
/// at once.
class _Select extends StatelessWidget {
  const _Select({
    required this.tracks,
    required this.selectedIds,
    required this.busy,
    required this.onToggle,
    required this.onSelectAll,
    required this.onClear,
    required this.onContinue,
  });

  final List<Track> tracks;
  final Set<String> selectedIds;
  final bool busy;
  final void Function(String id) onToggle;
  final void Function(List<Track> tracks) onSelectAll;
  final VoidCallback onClear;
  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final allSelected =
        tracks.isNotEmpty && selectedIds.length == tracks.length;

    if (tracks.isEmpty) {
      return const EmptyState(
        headline: 'NOTHING\nTO SEND.',
        message:
            'Songs downloaded to this device show up here. Download a '
            'few, then come back.',
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'CHOOSE\nSONGS.',
                style: AppType.heroFor(MediaQuery.sizeOf(context).width),
              ),
            ),
            SettingsAction(
              label: allSelected ? 'Clear' : 'Select all',
              onPressed: allSelected ? onClear : () => onSelectAll(tracks),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.xs),
        Text(
          selectedIds.isEmpty
              ? 'Nothing chosen yet.'
              : '${pluralize(selectedIds.length, 'song')} chosen.',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
        const SizedBox(height: AppSpace.sm),
        Expanded(
          child: ListView.builder(
            itemCount: tracks.length,
            itemBuilder: (context, index) {
              final track = tracks[index];
              final selected = selectedIds.contains(track.id);
              return MusicTrackRow(
                key: ValueKey(track.id),
                track: track,
                onTap: () => onToggle(track.id),
                trailing: Icon(
                  selected
                      ? Icons.check_box_rounded
                      : Icons.check_box_outline_blank_rounded,
                  color: selected ? music.accent : music.textDisabled,
                ),
              );
            },
          ),
        ),
        const SizedBox(height: AppSpace.lg),
        AppButton(
          label: 'Continue',
          size: AppButtonSize.large,
          expand: true,
          busy: busy,
          onPressed: (busy || selectedIds.isEmpty) ? null : onContinue,
        ),
      ],
    );
  }
}

/// What the selection would do, and the one choice worth making about it
/// before anything is sent.
class _Configure extends StatelessWidget {
  const _Configure({
    required this.pluginName,
    required this.plan,
    required this.dedupCheckFailed,
    required this.uploadKnownDuplicatesAnyway,
    required this.onToggleUploadAnyway,
    required this.busy,
    required this.onBack,
    required this.onStart,
  });

  final String pluginName;
  final LibraryPushPlan plan;
  final bool dedupCheckFailed;
  final bool uploadKnownDuplicatesAnyway;
  final ValueChanged<bool> onToggleUploadAnyway;
  final bool busy;
  final VoidCallback onBack;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final music = context.music;
    final alreadyPresent = plan.alreadyPresentTracks.length;
    final willSend = uploadKnownDuplicatesAnyway
        ? plan.tracks.length
        : plan.newTracks.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            children: [
              const UtilityLabel('Ready to send'),
              const SizedBox(height: AppSpace.xs),
              Text(
                '${pluralize(plan.tracks.length, 'SONG')}\nCHOSEN.'
                    .toUpperCase(),
                style: AppType.heroFor(width),
              ),
              const SizedBox(height: AppSpace.md),
              Text(
                '${pluralize(willSend, 'song')} · ${formatBytes(plan.totalBytes)}',
                style: AppType.section,
              ),
              if (dedupCheckFailed) ...[
                const SizedBox(height: AppSpace.sm),
                StatusLabel(
                  "Couldn't check what $pluginName already has, so nothing "
                  'was skipped.',
                  tone: StatusTone.negative,
                ),
              ] else if (alreadyPresent > 0) ...[
                const SizedBox(height: AppSpace.lg),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${pluralize(alreadyPresent, 'song')} already on '
                        '$pluginName.',
                        style: AppType.metadata.copyWith(
                          color: music.textSecondary,
                        ),
                      ),
                    ),
                    AdaptiveSwitch(
                      value: uploadKnownDuplicatesAnyway,
                      onChanged: onToggleUploadAnyway,
                    ),
                  ],
                ),
                const SizedBox(height: AppSpace.xxs),
                Text(
                  uploadKnownDuplicatesAnyway
                      ? 'Sent again anyway.'
                      : "Skipped — $pluginName already has ${alreadyPresent == 1 ? 'it' : 'them'}.",
                  style: AppType.caption.copyWith(color: music.textDisabled),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpace.lg),
        AppButton(
          label: 'Back',
          variant: AppButtonVariant.secondary,
          size: AppButtonSize.large,
          expand: true,
          onPressed: busy ? null : onBack,
        ),
        const SizedBox(height: AppSpace.sm),
        AppButton(
          label: 'Start',
          size: AppButtonSize.large,
          expand: true,
          busy: busy,
          onPressed: (busy || willSend == 0) ? null : onStart,
        ),
      ],
    );
  }
}

/// The run, drawn so it cannot be mistaken for a stall.
///
/// [LibraryPushProgress.fraction] answers null between files the same way
/// [PhoneImportProgress.fraction] does when a phase has nothing to be a
/// fraction of — see that class's own doc comment — except here it is
/// permanent for the file in flight rather than a phase passing through: no
/// primitive in the SDK can report how far into one upload a provider has
/// got, so the line goes indeterminate for the whole of it rather than
/// inventing a number.
class _Working extends StatelessWidget {
  const _Working({
    required this.progress,
    required this.onStop,
    required this.stopping,
  });

  final LibraryPushProgress? progress;
  final VoidCallback onStop;
  final bool stopping;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final music = context.music;
    final total = progress?.totalFiles ?? 0;
    final done = progress?.doneFiles ?? 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            children: [
              const UtilityLabel('Sending'),
              const SizedBox(height: AppSpace.xs),
              Text('SENDING\nYOUR MUSIC.', style: AppType.heroFor(width)),
              const SizedBox(height: AppSpace.xl),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  const Expanded(
                    child: Text('Uploading', style: AppType.section),
                  ),
                  if (total > 0)
                    Text(
                      '$done of $total',
                      style: AppType.metadata.copyWith(
                        color: music.textSecondary,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: AppSpace.xs),
              ProgressLine(value: progress?.fraction),
              if (progress?.currentName != null) ...[
                const SizedBox(height: AppSpace.sm),
                Text(
                  progress!.currentName!,
                  style: AppType.monoSmall.copyWith(color: music.textDisabled),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              const SizedBox(height: AppSpace.lg),
              Text(
                'Every song stays exactly as it is on this device — this only '
                'sends a copy.',
                style: AppType.metadata.copyWith(color: music.textDisabled),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpace.lg),
        if (stopping)
          Text(
            'Stopping after this song.',
            style: AppType.metadata.copyWith(color: music.textSecondary),
            textAlign: TextAlign.center,
          )
        else
          AppButton(
            label: 'Stop',
            variant: AppButtonVariant.secondary,
            size: AppButtonSize.large,
            expand: true,
            onPressed: onStop,
          ),
      ],
    );
  }
}

/// The account of what happened, and the way out.
class _Done extends StatelessWidget {
  const _Done({
    required this.result,
    required this.onFinish,
    required this.onMore,
  });

  final LibraryPushResult result;
  final VoidCallback onFinish;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            children: [
              UtilityLabel(result.stopped ? 'Stopped' : 'Done'),
              const SizedBox(height: AppSpace.xs),
              Text(_headline(result), style: AppType.heroFor(width)),
              const SizedBox(height: AppSpace.lg),
              Text(
                _summary(result),
                style: AppType.metadata.copyWith(color: music.textSecondary),
              ),
              if (result.failed.isNotEmpty) ...[
                const SizedBox(height: AppSpace.xl),
                _Failures(failures: result.failed),
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpace.lg),
        AppButton(
          label: 'Push more songs',
          variant: AppButtonVariant.secondary,
          size: AppButtonSize.large,
          expand: true,
          onPressed: onMore,
        ),
        const SizedBox(height: AppSpace.sm),
        AppButton(
          label: 'Done',
          size: AppButtonSize.large,
          expand: true,
          onPressed: onFinish,
        ),
      ],
    );
  }

  static String _headline(LibraryPushResult result) {
    if (result.pushedNothing && result.failed.isEmpty) return 'NOTHING\nNEW.';
    if (result.stopped) return 'STOPPED.\nWHAT SENT\nSTAYED.';
    return 'SENT.';
  }

  static String _summary(LibraryPushResult result) {
    final parts = <String>[
      '${pluralize(result.uploaded, 'song')} sent',
      if (result.alreadyPresent > 0) '${result.alreadyPresent} already there',
      if (result.failed.isNotEmpty) '${result.failed.length} failed',
    ];
    return parts.join(' · ');
  }
}

/// The songs that did not make it, named with a reason each — the same
/// treatment [PhoneImportSkip] gets on the import screen and for the same
/// reason: a count nobody can act on, next to a list they can.
class _Failures extends StatelessWidget {
  const _Failures({required this.failures});

  final List<LibraryPushFailure> failures;

  static const _shown = 8;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final listed = failures.take(_shown).toList();
    final rest = failures.length - listed.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const StatusLabel("Couldn't send", tone: StatusTone.negative),
        const SizedBox(height: AppSpace.xs),
        Text(
          '${pluralize(failures.length, 'song')} could not be sent. Nothing '
          'already there was changed.',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
        const SizedBox(height: AppSpace.md),
        for (final failure in listed)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  failure.name,
                  style: AppType.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  failure.reason,
                  style: AppType.metadata.copyWith(color: music.textDisabled),
                ),
              ],
            ),
          ),
        if (rest > 0)
          Text(
            'and $rest more',
            style: AppType.caption.copyWith(color: music.textDisabled),
          ),
      ],
    );
  }
}
