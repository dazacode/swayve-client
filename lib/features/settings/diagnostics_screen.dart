import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../../core/database/app_database.dart';
import '../../core/diagnostics/crash_reporter.dart';
import '../../core/diagnostics/diagnostic_report.dart';
import '../../core/diagnostics/log.dart';
import '../../core/diagnostics/log_event.dart';
import '../../core/plugins/plugin_manager.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/services/sound_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
// For [showAppMessage] — hiding its own `SectionHeader`, which is an older
// duplicate of the one `design/design.dart` already provides.
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';
import '../../mobile/mobile_controller.dart';
import 'log_viewer_screen.dart';
import 'settings_kit.dart';

/// Settings → Beta → Diagnostics.
///
/// The screen exists for one situation: a tester says *"it stopped working"*
/// and the developer is standing next to them with no cable, no laptop and no
/// debug build. Everything on it is something that would otherwise have to be
/// guessed at — which build this is, what the library thinks it holds, which
/// sources are answering, what the audio engine last refused to do, and what
/// the log has been saying about it.
///
/// It is very nearly a *reading* screen, and that is deliberate: looking at
/// the diagnostics must not become part of the bug. The exceptions are named
/// and few — the verbose-logging switch and the button that empties the log,
/// both under Recording, both about what the app writes down rather than about
/// anything it plays or holds. Nothing on this screen can change the library,
/// a source, a pairing or a queue.
///
/// The gathering lives in [DiagnosticReport], not here. That is what lets the
/// exported document and the rows on screen agree with each other: they are
/// the same snapshot rendered twice, rather than two passes over a moving app.
class DiagnosticsScreen extends StatefulWidget {
  const DiagnosticsScreen({super.key, this.embedded = false});

  /// True when rendered inside the desktop settings pane.
  final bool embedded;

  @override
  State<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends State<DiagnosticsScreen> {
  /// Counting crash reports means opening a file, which cannot happen inside
  /// `build`. It is fetched once here and handed to every snapshot until the
  /// person asks for a refresh.
  CrashFacts _crashes = CrashFacts.unknown;

  /// What the last export did, in words, shown under the buttons. Null until
  /// something has been exported, so the screen does not open with a status
  /// line about an event that has not happened.
  String? _exportOutcome;

  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _loadCrashes();
  }

  Future<void> _loadCrashes() async {
    try {
      final count = await CrashReporter.count();
      final text = count == 0 ? '' : await CrashReporter.read();
      if (!mounted) return;
      setState(
        () => _crashes = CrashFacts.fromCrashLog(count: count, text: text),
      );
    } on Object catch (error) {
      Log.warn(LogSubsystem.ui, 'Crash log could not be counted', error: error);
      if (!mounted) return;
      setState(() => _crashes = CrashFacts.unknown);
    }
  }

  /// Reads the whole app, right now.
  ///
  /// Called from `build` and watching every controller it reads, so the screen
  /// is live: start a song in the background and the playback section moves.
  /// The role decides which of the two controllers exists at all — a phone has
  /// no [DesktopController] in its provider tree and a computer has no
  /// [MobileController], so asking for the wrong one is a crash rather than a
  /// null.
  DiagnosticReport _gather(BuildContext context) {
    final role = context.read<AppRole>();
    return DiagnosticReport.gather(
      role: role,
      library: context.watch<LibraryStore>(),
      player: context.watch<PlayerController>(),
      sound: context.watch<SoundController>(),
      plugins: context.watch<PluginManager>(),
      mobile: role.isMobile ? context.watch<MobileController>() : null,
      desktop: role.isDesktop ? context.watch<DesktopController>() : null,
      crashes: _crashes,
    );
  }

  @override
  Widget build(BuildContext context) {
    final report = _gather(context);

    final page = AppPage(
      title: 'Diagnostics',
      subtitle: 'What this build is doing, and what it has been saying.',
      leading: widget.embedded
          ? null
          : AppIconButton(
              icon: AppIcons.back,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
      actions: [
        AppIconButton(
          icon: Icons.refresh_rounded,
          tooltip: 'Take the readings again',
          onPressed: _refresh,
        ),
      ],
      slivers: [
        SettingsList.sliver(
          children: [
            _appSection(report),
            _deviceSection(report),
            _librarySection(report),
            _sourcesSection(report),
            _playbackSection(report),
            _errorsSection(context, report),
            _crashesSection(context, report),
            _recordingSection(context),
            _exportSection(context, report),
          ],
        ),
      ],
    );

    if (widget.embedded) return page;
    return Scaffold(backgroundColor: context.music.canvas, body: page);
  }

  void _refresh() {
    // The controllers are watched, so the only reading that does not refresh
    // itself is the crash file. Re-reading it also rebuilds everything else,
    // which is what the button is understood to promise.
    unawaited(_loadCrashes());
    setState(() {});
  }

  // ------------------------------------------------------------------ app

  Widget _appSection(DiagnosticReport report) {
    final app = report.app;
    final session = app.sessionLength(report.capturedAt);

    return SettingsSection(
      title: 'App',
      rows: [
        SettingsRow(label: 'Version', value: app.version, mono: true),
        SettingsRow(label: 'Build', value: '${app.buildNumber}', mono: true),
        SettingsRow(label: 'Channel', value: app.channel),
        SettingsRow(label: 'Mode', value: app.isRelease ? 'Release' : 'Debug'),
        SettingsRow(
          label: 'Session',
          value: session == null
              ? 'Not available'
              : formatDurationLong(session),
          subtitle: 'Measured from the first line in the log.',
        ),
      ],
      footer: SettingsAdvanced(
        rows: [
          SettingsRow(label: 'Build label', value: app.buildLabel, mono: true),
        ],
      ),
    );
  }

  // --------------------------------------------------------------- device

  Widget _deviceSection(DiagnosticReport report) {
    final device = report.device;

    return SettingsSection(
      title: 'Device',
      rows: [
        SettingsRow(label: 'Platform', value: device.platform),
        SettingsRow(
          label: 'Operating system',
          value: device.osVersion,
          mono: true,
        ),
        SettingsRow(
          label: 'Role',
          value: device.role.isDesktop ? 'Library' : 'Player',
          subtitle: device.role.isDesktop
              ? 'This machine holds the music and serves it.'
              : 'This device syncs from a computer and plays.',
        ),
      ],
      footer: const SettingsNote(DeviceFacts.modelNote),
    );
  }

  // -------------------------------------------------------------- library

  Widget _librarySection(DiagnosticReport report) {
    final library = report.library;

    return SettingsSection(
      title: 'Library',
      rows: [
        SettingsRow(
          label: 'Tracks',
          value: '${library.trackCount}',
          mono: true,
        ),
        SettingsRow(
          label: 'Albums',
          value: '${library.albumCount}',
          mono: true,
        ),
        SettingsRow(
          label: 'Artists',
          value: '${library.artistCount}',
          mono: true,
        ),
        SettingsRow(
          label: 'On this device',
          value: '${library.downloadedCount}',
          mono: true,
          subtitle: 'Playable with the network off.',
        ),
        SettingsRow(
          label: 'Storage used',
          value: formatBytes(library.storageUsedBytes),
          mono: true,
        ),
        SettingsRow(
          label: 'Working',
          value: library.activity ?? 'Idle',
          trailing: library.isBusy
              ? const StatusLabel('Busy', tone: StatusTone.active)
              : null,
        ),
        if (library.pendingCount > 0)
          SettingsRow(
            label: 'Not fetched yet',
            value: '${library.pendingCount}',
            mono: true,
          ),
        if (library.lastScanAt != null)
          SettingsRow(
            label: 'Last scan',
            value: formatRelativeTime(library.lastScanAt!),
          ),
        if (library.lastSyncAt != null)
          SettingsRow(
            label: 'Last sync',
            value: formatRelativeTime(library.lastSyncAt!),
          ),
      ],
    );
  }

  // -------------------------------------------------------------- sources

  Widget _sourcesSection(DiagnosticReport report) {
    final sources = report.sources;

    return SettingsSection(
      title: 'Sources',
      count: sources.isEmpty ? null : sources.length,
      rows: [
        for (final source in sources)
          SettingsRow(
            label: source.title,
            value: source.state,
            subtitle: joinParts([_describeKind(source.kind), source.detail]),
          ),
      ],
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (sources.isEmpty)
            const SettingsNote(
              'Nothing is registered yet. Music reaches this app from a paired '
              'computer or from a plugin, and neither has been set up.',
            ),
          if (sources.isNotEmpty)
            SettingsAdvanced(
              label: 'Identifiers',
              rows: [
                for (final source in sources)
                  SettingsRow(
                    label: source.title,
                    value: source.label,
                    mono: true,
                  ),
              ],
            ),
        ],
      ),
    );
  }

  String _describeKind(SourceKind kind) => switch (kind) {
    SourceKind.musicFolder => 'Music folder',
    SourceKind.server => 'Server',
    SourceKind.computer => 'Computer',
    SourceKind.pairedPhone => 'Phone',
    SourceKind.plugin => 'Plugin',
  };

  // ------------------------------------------------------------- playback

  Widget _playbackSection(DiagnosticReport report) {
    final playback = report.playback;
    final failure = playback.lastFailure;

    return SettingsSection(
      title: 'Playback',
      rows: [
        SettingsRow(label: 'Engine', value: playback.engineState),
        SettingsRow(
          label: 'Queue',
          value: playback.queueLength == 0
              ? 'Empty'
              : '${playback.queueIndex + 1} of ${playback.queueLength}',
          mono: playback.queueLength != 0,
        ),
        if (playback.hasTrack) ...[
          SettingsRow(label: 'Source', value: playback.sourceType),
          SettingsRow(label: 'Format', value: playback.format, mono: true),
        ],
        SettingsRow(label: 'Output', value: playback.outputRoute),
        SettingsRow(
          label: 'Sound engine',
          value: playback.hasSoundEngine
              ? playback.soundEngine
              : 'None on this platform',
        ),
        if (playback.lastError != null)
          SettingsRow(
            label: 'Last message',
            value: playback.lastError,
            valueColor: context.music.negative,
          ),
        if (failure != null)
          SettingsRow(
            label: 'Last logged failure',
            value: failure.clock,
            mono: true,
            subtitle: failure.message,
          ),
      ],
    );
  }

  // --------------------------------------------------------------- errors

  Widget _errorsSection(BuildContext context, DiagnosticReport report) {
    final errors = report.errors;

    return SettingsSection(
      title: 'Errors',
      rows: [
        SettingsRow(label: 'Warnings', value: '${errors.warnings}', mono: true),
        SettingsRow(
          label: 'Errors',
          value: '${errors.errors}',
          mono: true,
          valueColor: errors.errors > 0 ? context.music.negative : null,
        ),
        for (final event in errors.recent)
          SettingsRow(
            label: event.message,
            value: event.clock,
            mono: true,
            subtitle: joinParts([event.subsystem.name, event.error]),
          ),
      ],
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (errors.isClean)
            const SettingsNote(
              'Nothing has gone wrong since the app was opened.',
            ),
          const SizedBox(height: AppSpace.md),
          SettingsActions([
            SettingsAction(
              label: 'View error log',
              onPressed: () => _open(const LogViewerScreen.errors()),
            ),
          ]),
        ],
      ),
    );
  }

  // -------------------------------------------------------------- crashes

  Widget _crashesSection(BuildContext context, DiagnosticReport report) {
    final crashes = report.crashes;

    return SettingsSection(
      title: 'Crashes',
      rows: [
        SettingsRow(
          label: 'On record',
          value: crashes.available ? '${crashes.count}' : 'Not available',
          mono: crashes.available,
          valueColor: crashes.count > 0 ? context.music.negative : null,
        ),
        if (crashes.available && crashes.mostRecent != null)
          SettingsRow(
            label: 'Most recent',
            value: formatRelativeTime(crashes.mostRecent!),
          ),
      ],
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsNote(
            crashes.available
                ? 'A crash report is written when the app stops unexpectedly. '
                      'It stays on this device until it is exported.'
                : "The crash log couldn't be read on this device.",
          ),
          const SizedBox(height: AppSpace.md),
          SettingsActions([
            SettingsAction(
              label: 'View crash log',
              onPressed: () => _open(const LogViewerScreen.crashes()),
            ),
          ]),
        ],
      ),
    );
  }

  // --------------------------------------------------------------- export

  /// How much the app writes down, and the one control on this screen that
  /// changes what the app does rather than reporting on it.
  ///
  /// Debug events are the ones written on the assumption nobody is reading —
  /// a lifecycle transition, a resolution starting, a decision about a frame.
  /// They are exactly what is wanted when somebody is standing next to a
  /// tester trying to reproduce something, and exactly what should not be on
  /// for a week: the ring holds a thousand events, and at debug level a busy
  /// minute can fill it, so leaving this on quietly costs you the errors from
  /// half an hour ago.
  ///
  /// Written to the database *and* to the static in the same breath. The
  /// static is what the next log call reads, so the switch takes effect on the
  /// event after the tap rather than after a relaunch; the row is what makes
  /// that survive one. There is deliberately no "restart to apply" here —
  /// asking somebody mid-investigation to close the app is asking them to
  /// throw away the session they are investigating.
  Widget _recordingSection(BuildContext context) {
    final database = context.read<AppDatabase>();

    return SettingsSection(
      title: 'Recording',
      rows: [
        SettingsSwitchRow(
          title: 'Verbose logging',
          subtitle:
              'Records the small, frequent events as well as the '
              'notable ones. Useful while reproducing a problem; best left '
              'off otherwise, because the extra detail pushes older events '
              'out of the log sooner.',
          value: Log.verbose,
          onChanged: (value) {
            setState(() {
              Log.verbose = value;
              database.setBoolSetting(SettingKeys.verboseLogging, value);
            });
            Log.info(
              LogSubsystem.app,
              'Verbose logging ${value ? 'enabled' : 'disabled'}',
            );
          },
        ),
      ],
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: AppSpace.md),
          SettingsActions([
            SettingsAction(
              label: 'Clear the log',
              tone: SettingsActionTone.quiet,
              onPressed: () async {
                await Log.clear();
                await CrashReporter.clear();
                if (!context.mounted) return;
                Log.info(LogSubsystem.app, 'Log cleared from Diagnostics');
                _refresh();
              },
            ),
          ]),
          const SizedBox(height: AppSpace.xs),
          const SettingsNote(
            'Clears the events and the crash reports on this device. Worth '
            'doing just before reproducing something, so what is left is only '
            'what happened next.',
            quiet: true,
          ),
        ],
      ),
    );
  }

  Widget _exportSection(BuildContext context, DiagnosticReport report) {
    // Only where the file lands somewhere a person can actually open it. On
    // iOS the app's documents folder is not exposed to the Files app, and on
    // modern Android the app's own storage is not browsable either — so a
    // "Save to a file" button on a phone would write to a place nobody can
    // reach and report success. The clipboard works everywhere, needs no new
    // dependency and no permission, and is what a tester will use anyway.
    final canSaveFile =
        Platform.isWindows || Platform.isMacOS || Platform.isLinux;

    return SettingsSection(
      title: 'Export',
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SettingsNote(
            'The report is everything on this screen plus the last '
            '$kReportLogLines lines of the log, as plain text you can paste '
            'into a message.',
          ),
          const SizedBox(height: AppSpace.xs),
          const SettingsNote(
            'It contains no music, no account details and no passwords or '
            'tokens — this app has none. Device names, network addresses and '
            'file paths are left out on purpose.',
          ),
          const SizedBox(height: AppSpace.md),
          SettingsActions([
            SettingsAction(
              label: 'Copy report',
              tone: SettingsActionTone.primary,
              busy: _exporting,
              onPressed: _exporting ? null : () => _copyReport(report),
            ),
            SettingsAction(
              label: 'Read it first',
              tone: SettingsActionTone.quiet,
              onPressed: () => _open(_ReportTextScreen(text: report.render())),
            ),
            if (canSaveFile)
              SettingsAction(
                label: 'Save to a file',
                busy: _exporting,
                onPressed: _exporting ? null : () => _saveReport(report),
              ),
          ]),
          if (_exportOutcome != null) ...[
            const SizedBox(height: AppSpace.sm),
            SettingsNote(_exportOutcome!, quiet: true),
          ],
        ],
      ),
    );
  }

  Future<void> _copyReport(DiagnosticReport report) async {
    setState(() => _exporting = true);
    await Clipboard.setData(ClipboardData(text: report.render()));
    Log.info(LogSubsystem.ui, 'Diagnostic report copied');
    if (!mounted) return;
    setState(() {
      _exporting = false;
      _exportOutcome = 'Copied. Paste it into a message to whoever asked.';
    });
  }

  /// Writes the report next to the person's own documents, on the platforms
  /// where that folder is somewhere they can open.
  Future<void> _saveReport(DiagnosticReport report) async {
    setState(() => _exporting = true);

    try {
      final documents = await getApplicationDocumentsDirectory();
      final folder = Directory(p.join(documents.path, 'Swayve diagnostics'));
      await folder.create(recursive: true);

      final file = File(p.join(folder.path, _fileName(report.capturedAt)));
      await file.writeAsString(report.render());

      Log.info(LogSubsystem.ui, 'Diagnostic report written to a file');
      if (!mounted) return;
      setState(() {
        _exporting = false;
        // The full path is fine here and nowhere else: this is the person's
        // own screen, on their own machine. It never goes into the document.
        _exportOutcome = 'Saved to ${file.path}';
      });
    } on Object catch (error) {
      Log.warn(
        LogSubsystem.ui,
        'Diagnostic report could not be saved',
        error: error,
      );
      if (!mounted) return;
      setState(() {
        _exporting = false;
        _exportOutcome =
            "It couldn't be saved. Copy it to the clipboard instead.";
      });
    }
  }

  /// `swayve-diagnostics-2026-08-18-1403.txt` — sortable, and distinct enough
  /// that two reports taken minutes apart do not overwrite each other.
  static String _fileName(DateTime at) {
    String two(int value) => value.toString().padLeft(2, '0');
    return 'swayve-diagnostics-${at.year}-${two(at.month)}-${two(at.day)}'
        '-${two(at.hour)}${two(at.minute)}${two(at.second)}.txt';
  }

  void _open(Widget screen) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
  }
}

/// The exported document, on screen.
///
/// The honest answer to "share it" on a phone. iOS will not show the app's
/// documents folder in Files and Android will not browse the app's own
/// storage, so there is no file a tester could hand over — but there is always
/// a screen a developer can read over their shoulder, and text they can select
/// a paragraph of. It is the same string the clipboard gets, rendered once.
class _ReportTextScreen extends StatelessWidget {
  const _ReportTextScreen({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.music.canvas,
      body: AppPage(
        title: 'Diagnostic report',
        leading: AppIconButton(
          icon: AppIcons.back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        actions: [
          AppIconButton(
            icon: Icons.copy_all_rounded,
            tooltip: 'Copy everything',
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (context.mounted) {
                showAppMessage(context, 'Diagnostic report copied.');
              }
            },
          ),
        ],
        slivers: [
          SliverPadding(
            padding: EdgeInsets.only(
              bottom: AppSpace.xxl + MediaQuery.paddingOf(context).bottom,
            ),
            sliver: SliverList.list(
              children: [
                SelectableText(
                  text,
                  style: AppType.monoSmall.copyWith(
                    color: context.music.textSecondary,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
