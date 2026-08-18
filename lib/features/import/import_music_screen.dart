import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoPageRoute;
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/theme/platform.dart';
import '../../core/database/app_database.dart';
import '../../core/models/track.dart';
import '../../core/services/app_paths.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../design/design.dart';
import '../../mobile/import/phone_import_service.dart';

/// Opens the "music already on this phone" flow.
///
/// The one line anything else in the app needs. Onboarding calls it from
/// *Where's your music?* and Explore calls it from the row that offers it;
/// neither has to know that a service, three phases and a picker are behind it.
///
/// Guarded rather than assumed. The same binary runs on Windows, where the
/// answer to "where's your music?" is a folder somebody points at and a
/// watcher that keeps looking — `lib/features/setup/` — and where a document
/// picker that copies files into the app's private storage would be exactly
/// the wrong thing. A desktop caller gets nothing rather than a screen it
/// should never have been able to reach.
///
/// Returns when the flow is closed. It deliberately does not report what was
/// imported: the caller's next move is the same either way — the library is
/// where it was — and a caller that does want to know can read [LibraryStore],
/// which is already listening. Somebody wiring a "take me to my library" jump
/// should `await` this and then move the tab themselves; the screen's own
/// finishing button pops back to whoever opened it, because a screen reaching
/// into the shell's navigation is how a flow ends up unable to be opened from
/// two places.
Future<void> openImportMusic(BuildContext context) async {
  if (context.read<AppRole>().isDesktop) return;

  Widget page(BuildContext _) => const ImportMusicScreen();

  await Navigator.of(context).push<void>(
    AppPlatform.isCupertino
        ? CupertinoPageRoute<void>(builder: page)
        // Material's own route rather than a hand-rolled transition, so that
        // Android's predictive back gesture — configured in `AppTheme` and only
        // ever consulted by a route that asks — actually runs. The same choice,
        // for the same reason, as every other push in the app.
        : MaterialPageRoute<void>(builder: page),
  );
}

/// Picking music off the phone itself, and watching it become a library.
///
/// ## Why there is a screen before the picker
///
/// Throwing a system document picker at somebody cold is the single most
/// common way a first launch loses a person: a file browser appears, over an
/// app they have not decided about yet, asking a question they were not asked.
/// So the first thing here is a page that says what this does, what it needs —
/// nothing, which is worth saying out loud — and what happens to the files.
/// Only then does anything system-level open.
///
/// ## Why the progress is real
///
/// The number of files is known before the first byte moves, so every figure on
/// the working page is counted rather than estimated. That is not a small
/// distinction: a bar that fills at an invented rate is a lie told at exactly
/// the moment somebody is deciding whether to trust this app with their music,
/// and the phases are named as they happen so a bar that legitimately slows
/// down — a 60 MB FLAC, a cover being written — has a visible reason rather
/// than looking like a hang.
///
/// ## Why one bad file does not end the run
///
/// A selection of forty files is forty separate chances to fail, and the
/// failures are ordinary: a download that never finished, an `.mp3` that is
/// really a web page, a phone with no room left. Every one of them costs its
/// own file and nothing else, and the account at the end names them. The
/// technical detail behind each is kept — see [PhoneImportSkip.detail] — and
/// deliberately not shown; §10 of the design system, and a person who has just
/// lost one song out of forty is owed a sentence rather than an errno.
///
/// ## Why it is one screen with three faces rather than three routes
///
/// Pushing would give the back gesture a meaning nobody wants half way through
/// a file copy. One route, three stages, and the only way out during a run is
/// the Stop button — which stops before the next file rather than unwinding the
/// ones already brought in.
class ImportMusicScreen extends StatefulWidget {
  const ImportMusicScreen({super.key});

  @override
  State<ImportMusicScreen> createState() => _ImportMusicScreenState();
}

/// Which of the three faces is showing.
enum _Stage { explain, working, done }

class _ImportMusicScreenState extends State<ImportMusicScreen> {
  late final PhoneImportService _service;

  _Stage _stage = _Stage.explain;
  PhoneImportProgress? _progress;
  PhoneImportResult? _result;
  PhoneImportCancel? _cancel;

  /// The picker itself refusing to open. Its own state rather than a skipped
  /// file, because nothing was chosen and nothing was attempted — the way out
  /// is to try again, not to read a list.
  String? _pickerProblem;

  @override
  void initState() {
    super.initState();
    _service = PhoneImportService(
      database: context.read<AppDatabase>(),
      library: context.read<LibraryStore>(),
      // Not from Provider, because it is not in it: storage is a process-wide
      // singleton established during bootstrap, before any widget exists.
      paths: AppPaths.instance,
    );
  }

  /// Opens the system picker and runs whatever comes back.
  Future<void> _choose() async {
    setState(() => _pickerProblem = null);

    final List<XFile> picked;
    try {
      picked = await openFiles(acceptedTypeGroups: [_audioFiles]);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _pickerProblem = "Swayve couldn't open the file picker. Try again.";
      });
      return;
    }

    if (picked.isEmpty || !mounted) return;

    final cancel = PhoneImportCancel();
    setState(() {
      _stage = _Stage.working;
      _cancel = cancel;
      _progress = null;
      _result = null;
    });

    final result = await _service.importFiles(
      picked.map((file) => file.path).toList(),
      cancel: cancel,
      onProgress: (progress) {
        if (!mounted) return;
        setState(() => _progress = progress);
      },
    );

    if (!mounted) return;
    setState(() {
      _stage = _Stage.done;
      _result = result;
      _cancel = null;
      _progress = null;
    });
  }

  /// What the picker is allowed to return.
  ///
  /// All three fields are filled because the three platforms ask three
  /// different questions and each throws rather than guessing when its own is
  /// missing: iOS filters on uniform type identifiers, Android on MIME types
  /// and extensions, and the desktop implementations on extensions. The
  /// extension list is [supportedAudioExtensions] itself, so the picker offers
  /// exactly what the app can play and there is no second list to fall out of
  /// step with the first.
  static final _audioFiles = XTypeGroup(
    label: 'Audio',
    extensions: supportedAudioExtensions.toList(),
    mimeTypes: const [
      'audio/mpeg',
      'audio/mp4',
      'audio/aac',
      'audio/flac',
      'audio/x-flac',
      'audio/wav',
      'audio/x-wav',
    ],
    uniformTypeIdentifiers: const [
      'public.mp3',
      'public.mpeg-4-audio',
      'public.aac-audio',
      'org.xiph.flac',
      'com.microsoft.waveform-audio',
    ],
  );

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final gutter = Layout.gutter(Layout.of(context));

    return Scaffold(
      backgroundColor: music.canvas,
      body: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(gutter, AppSpace.xs, gutter, AppSpace.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: TransportButton(
                  icon: AppIcons.back,
                  semanticLabel: 'Back',
                  // Absent while files are being copied. Leaving mid-run is the
                  // Stop button's job, and it says what it will do; a back
                  // arrow beside a progress bar reads as "cancel and lose this"
                  // whether or not that is what it means.
                  onPressed: _stage == _Stage.working
                      ? null
                      : () => Navigator.of(context).maybePop(),
                ),
              ),
              Expanded(child: _stageView()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _stageView() => switch (_stage) {
        _Stage.explain => _Explain(
            problem: _pickerProblem,
            onChoose: _choose,
          ),
        _Stage.working => _Working(
            progress: _progress,
            onStop: () => setState(() => _cancel?.cancel()),
            stopping: _cancel?.isCancelled ?? false,
          ),
        _Stage.done => _Done(
            result: _result!,
            onFinish: () => Navigator.of(context).maybePop(),
            onMore: _choose,
          ),
      };
}

/// The page that comes before the picker.
class _Explain extends StatelessWidget {
  const _Explain({required this.problem, required this.onChoose});

  final String? problem;
  final VoidCallback onChoose;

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
              const UtilityLabel('Add music'),
              const SizedBox(height: AppSpace.xs),
              Text("WHERE'S\nYOUR MUSIC?", style: AppType.heroFor(width)),
              const SizedBox(height: AppSpace.md),
              Text(
                'Pick audio files that are already on this phone and they '
                'become part of your library. Nothing is uploaded and nothing '
                'leaves the phone.',
                style: AppType.body.copyWith(color: music.textSecondary),
              ),
              const SizedBox(height: AppSpace.xl),
              const _Points(),
              if (problem != null) ...[
                const SizedBox(height: AppSpace.xl),
                StatusLabel(problem!, tone: StatusTone.negative),
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpace.lg),
        AppButton(
          label: 'Choose files',
          size: AppButtonSize.large,
          expand: true,
          onPressed: onChoose,
        ),
      ],
    );
  }
}

/// The three things somebody wants to know before a system picker opens.
///
/// Sentences rather than icons and rather than a card each. The first is the
/// one that matters and it is genuinely unusual — most music apps ask for the
/// whole media library here, and this one asks for nothing at all.
class _Points extends StatelessWidget {
  const _Points();

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    const lines = <(String, String)>[
      (
        'No permission needed',
        "Swayve uses the phone's own file picker, so it never asks to read "
            'your whole library — only the files you hand it.',
      ),
      (
        'Your copy stays yours',
        'Swayve takes its own copy, so these songs keep playing even if you '
            'move or delete the originals. Nothing you have now is changed.',
      ),
      (
        'What it can play',
        'MP3, M4A, AAC, FLAC and WAV.',
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (label, body) in lines)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                UtilityLabel(label),
                const SizedBox(height: AppSpace.xxs),
                Text(
                  body,
                  style: AppType.metadata.copyWith(color: music.textSecondary),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// The run, drawn so it cannot be mistaken for a stall.
///
/// Every number here is counted. The files were counted before anything was
/// touched and the albums were counted before their covers were, so the line is
/// a measurement — and where a phase genuinely has nothing to be a fraction of,
/// [PhoneImportProgress.fraction] answers null and the line goes indeterminate
/// rather than a percentage being invented to fill it.
class _Working extends StatelessWidget {
  const _Working({
    required this.progress,
    required this.onStop,
    required this.stopping,
  });

  final PhoneImportProgress? progress;
  final VoidCallback onStop;

  /// True once Stop has been pressed and the run is finishing the file it is
  /// on. Said out loud, because a button that does nothing visible for two
  /// seconds gets pressed again.
  final bool stopping;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final music = context.music;
    final phase = progress?.phase ?? PhoneImportPhase.copying;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            children: [
              UtilityLabel(_step(phase)),
              const SizedBox(height: AppSpace.xs),
              Text('BRINGING\nYOUR MUSIC IN.', style: AppType.heroFor(width)),
              const SizedBox(height: AppSpace.xl),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(child: Text(_caption(phase), style: AppType.section)),
                  if (progress != null && progress!.total > 0)
                    Text(
                      '${progress!.done} of ${progress!.total}',
                      style:
                          AppType.metadata.copyWith(color: music.textSecondary),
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
                _note(phase),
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

  /// The small label above the headline, which is where the phase is named.
  ///
  /// The headline stays put through all of this deliberately: it is the answer
  /// to "what is happening to my music", and that answer does not change
  /// between copying and reading tags. What changes is which part is under way,
  /// and that is a caption rather than a title.
  static String _step(PhoneImportPhase phase) => switch (phase) {
        PhoneImportPhase.copying => 'Copying',
        PhoneImportPhase.reading => 'Reading',
        PhoneImportPhase.artwork => 'Cover art',
        PhoneImportPhase.indexing => 'Nearly there',
      };

  static String _caption(PhoneImportPhase phase) => switch (phase) {
        PhoneImportPhase.copying => 'Copying your files.',
        PhoneImportPhase.reading => 'Reading the tags.',
        PhoneImportPhase.artwork => 'Looking for cover art.',
        PhoneImportPhase.indexing => 'Adding them to your library.',
      };

  static String _note(PhoneImportPhase phase) => switch (phase) {
        PhoneImportPhase.copying =>
          'Swayve is taking its own copy of each one. The files you chose are '
              'not being changed, moved or deleted.',
        PhoneImportPhase.reading =>
          'Titles, artists and albums, read out of the files themselves. A '
              'file with no tags is named after its filename.',
        PhoneImportPhase.artwork =>
          'One picture per album, saved once and shared by every song on it.',
        PhoneImportPhase.indexing =>
          'Writing everything down. This is the quick part.',
      };
}

/// The account of what happened, and the way out.
class _Done extends StatelessWidget {
  const _Done({
    required this.result,
    required this.onFinish,
    required this.onMore,
  });

  final PhoneImportResult result;
  final VoidCallback onFinish;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final music = context.music;
    final nothing = result.importedNothing;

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
              if (!nothing) ...[
                // The sentence the whole flow exists to be able to end on, in
                // the numbers somebody actually has rather than the numbers
                // this run produced. The second import is the one that proves
                // the point: it says how big their library is now, not how many
                // files they just handed over.
                Text(
                  '${_grouped(result.librarySongs)} '
                  '${result.librarySongs == 1 ? 'song' : 'songs'} · '
                  '${_grouped(result.libraryAlbums)} '
                  '${result.libraryAlbums == 1 ? 'album' : 'albums'} · '
                  '${_grouped(result.libraryArtists)} '
                  '${result.libraryArtists == 1 ? 'artist' : 'artists'}',
                  style: AppType.section,
                ),
                const SizedBox(height: AppSpace.xs),
                Text(
                  _thisRun(result),
                  style: AppType.metadata.copyWith(color: music.textSecondary),
                ),
                const SizedBox(height: AppSpace.xl),
              ],
              if (result.alreadyHad > 0 && nothing) ...[
                Text(
                  '${pluralize(result.alreadyHad, 'song')} was already in your '
                  'library, so nothing was brought in twice.',
                  style: AppType.body.copyWith(color: music.textSecondary),
                ),
                const SizedBox(height: AppSpace.xl),
              ],
              if (result.skipped.isNotEmpty) _Skipped(skipped: result.skipped),
            ],
          ),
        ),
        const SizedBox(height: AppSpace.lg),
        AppButton(
          label: nothing ? 'Choose files' : 'Choose more files',
          variant: AppButtonVariant.secondary,
          size: AppButtonSize.large,
          expand: true,
          onPressed: onMore,
        ),
        const SizedBox(height: AppSpace.sm),
        AppButton(
          label: nothing ? 'Not now' : 'Take me to my library',
          size: AppButtonSize.large,
          expand: true,
          onPressed: onFinish,
        ),
      ],
    );
  }

  static String _headline(PhoneImportResult result) {
    if (result.importedNothing) return 'NOTHING\nCAME IN.';
    if (result.stopped) return 'STOPPED.\nWHAT ARRIVED\nSTAYED.';
    return 'YOUR LIBRARY\nIS READY.';
  }

  /// What this particular run did, under the figure for the whole library.
  static String _thisRun(PhoneImportResult result) {
    final parts = <String>[
      '${pluralize(result.added, 'song')} added',
      if (result.alreadyHad > 0) '${result.alreadyHad} already had',
      if (result.skipped.isNotEmpty)
        '${result.skipped.length} skipped',
    ];
    return parts.join(' · ');
  }

  /// `1,284`.
  ///
  /// Written here rather than taken from `lib/core/utils/formatting.dart`,
  /// which has no grouped-integer formatter and is not this feature's file to
  /// add one to. Four figures is where an unseparated number stops being read
  /// as a quantity and starts being read as an id, and this line is the one
  /// place in the flow where the number is the point.
  static String _grouped(int value) {
    final digits = value.abs().toString();
    final buffer = StringBuffer(value < 0 ? '-' : '');
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
      buffer.write(digits[i]);
    }
    return buffer.toString();
  }
}

/// The files that did not make it.
///
/// Named, with a reason each, because "3 songs could not be brought in" is a
/// sentence somebody can do nothing with — and the three are very often three
/// different problems. The reasons are plain words by construction; the
/// underlying failure is on [PhoneImportSkip.detail] and stays off the screen.
class _Skipped extends StatelessWidget {
  const _Skipped({required this.skipped});

  final List<PhoneImportSkip> skipped;

  /// Enough to see the shape of the problem without the page becoming a log.
  static const _shown = 8;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final listed = skipped.take(_shown).toList();
    final rest = skipped.length - listed.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const StatusLabel("Couldn't bring in", tone: StatusTone.negative),
        const SizedBox(height: AppSpace.xs),
        Text(
          '${pluralize(skipped.length, 'file')} could not be brought in. '
          'Everything else did, and nothing you chose was changed.',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
        const SizedBox(height: AppSpace.md),
        for (final skip in listed)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  skip.name,
                  style: AppType.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  skip.reason,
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
