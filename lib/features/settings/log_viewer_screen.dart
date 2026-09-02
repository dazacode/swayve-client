import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../core/diagnostics/crash_reporter.dart';
import '../../core/diagnostics/log.dart';
import '../../core/diagnostics/log_event.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
// For [showAppMessage] — hiding its own `SectionHeader`, which is an older
// duplicate of the one `design/design.dart` already provides.
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';

/// Which of the two logs is being read.
///
/// One screen rather than two, because the reading experience is identical and
/// the difference is only where the lines come from: the in-memory ring, which
/// is structured and can therefore be filtered, or the crash file, which is
/// text somebody's earlier session left behind. Splitting them would have
/// duplicated the monospace list, the copy action and the empty state to gain
/// one filter row.
enum LogViewerSource {
  /// This session's events, straight out of [Log].
  errorLog,

  /// Whatever `CrashReporter` wrote to disk, in earlier sessions and this one.
  crashLog,
}

/// How much of the log is on screen.
enum _LogFilter {
  all('All', LogLevel.debug),
  warnings('Warnings', LogLevel.warn),
  errors('Errors', LogLevel.error);

  const _LogFilter(this.label, this.minimum);

  final String label;

  /// The lowest level this filter lets through.
  final LogLevel minimum;
}

/// A log, read on the device that produced it.
///
/// The point of this screen is that a developer standing next to a tester can
/// see what actually happened without a cable, a laptop or a debug build. So
/// it is deliberately plain: monospace, one event per line, oldest at the top
/// and newest at the bottom the way a terminal would have shown them, and
/// every line individually selectable so a single one can be copied out and
/// pasted into a message.
///
/// It is built on [SliverList.builder] rather than on a column of every event,
/// because the ring holds a thousand of them and a thousand `Text` widgets
/// built on every frame is a screen that janks precisely when somebody is
/// trying to demonstrate a performance problem.
class LogViewerScreen extends StatefulWidget {
  const LogViewerScreen({
    super.key,
    this.source = LogViewerSource.errorLog,
    this.embedded = false,
  });

  /// The error log — this session's events, filterable by level.
  const LogViewerScreen.errors({Key? key, bool embedded = false})
    : this(key: key, source: LogViewerSource.errorLog, embedded: embedded);

  /// The crash log — what earlier sessions left behind.
  const LogViewerScreen.crashes({Key? key, bool embedded = false})
    : this(key: key, source: LogViewerSource.crashLog, embedded: embedded);

  final LogViewerSource source;

  /// True when rendered inside the desktop settings pane.
  final bool embedded;

  @override
  State<LogViewerScreen> createState() => _LogViewerScreenState();
}

class _LogViewerScreenState extends State<LogViewerScreen> {
  _LogFilter _filter = _LogFilter.all;

  /// The crash file's contents, split into lines, or null while it is being
  /// read. Empty means the file was read and had nothing in it, which is not
  /// the same thing and must not draw the same way.
  List<String>? _crashLines;

  /// Set when the crash file could not be opened at all.
  String? _crashFailure;

  bool get _isCrashLog => widget.source == LogViewerSource.crashLog;

  @override
  void initState() {
    super.initState();
    if (_isCrashLog) _loadCrashLog();
  }

  Future<void> _loadCrashLog() async {
    try {
      final text = await CrashReporter.read();
      if (!mounted) return;
      setState(() {
        _crashLines = text.trim().isEmpty
            ? const <String>[]
            : text.trimRight().split('\n');
        _crashFailure = null;
      });
    } on Object catch (error) {
      if (!mounted) return;
      // Deliberately not the exception's own text on screen — the screen says
      // what happened in words and the exception goes where exceptions go.
      Log.warn(LogSubsystem.ui, 'Crash log could not be read', error: error);
      setState(() {
        _crashLines = const <String>[];
        _crashFailure = "The crash log couldn't be opened.";
      });
    }
  }

  /// The events this screen is showing, oldest first.
  ///
  /// [Log.events] is already in that order, so the filter is the only work
  /// done here. [Log.recent] would have been the wrong call: it answers
  /// newest-first with a cap, which is the shape the diagnostics summary
  /// wants and the opposite of the one a scrollback wants.
  List<LogEvent> get _events {
    final all = Log.events;
    if (_filter == _LogFilter.all) return all;
    return all
        .where((event) => event.level >= _filter.minimum)
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final page = AppPage(
      title: _isCrashLog ? 'Crash log' : 'Error log',
      subtitle: _subtitle,
      leading: widget.embedded
          ? null
          : AppIconButton(
              icon: AppIcons.back,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
      actions: [
        AppIconButton(
          icon: Icons.copy_all_rounded,
          tooltip: 'Copy everything',
          onPressed: _copyAll,
        ),
      ],
      slivers: _slivers(context),
    );

    if (widget.embedded) return page;
    return Scaffold(backgroundColor: context.music.canvas, body: page);
  }

  /// A count, so the filter row's effect is visible and an empty list is
  /// obviously empty rather than obviously broken.
  String get _subtitle {
    if (_isCrashLog) {
      final lines = _crashLines;
      if (lines == null) return 'Reading…';
      return lines.isEmpty ? 'Nothing on record' : '${lines.length} lines';
    }
    final count = _events.length;
    return count == 1 ? '1 line' : '$count lines';
  }

  /// The filter row and the log, as one run of slivers.
  ///
  /// The filter used to be pinned chrome — a `Padding` in a `Column` above an
  /// `Expanded` list — and it is a plain first sliver now, so it scrolls away
  /// with the lines. That is the right trade on a phone: this screen is read
  /// by scrolling a long way down and the level is chosen once at the start,
  /// so three segments holding a permanent 44pt of a small screen is rent the
  /// control does not pay. Scrolling back to the top to change it is the same
  /// gesture as scrolling back to the top to re-read the first line.
  List<Widget> _slivers(BuildContext context) {
    if (_isCrashLog) return _crashSlivers(context);

    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(bottom: AppSpace.md),
          child: AdaptiveSegmentedControl(
            labels: [for (final filter in _LogFilter.values) filter.label],
            index: _filter.index,
            onChanged: (index) =>
                setState(() => _filter = _LogFilter.values[index]),
          ),
        ),
      ),
      ..._eventSlivers(context),
    ];
  }

  List<Widget> _eventSlivers(BuildContext context) {
    final events = _events;
    if (events.isEmpty) {
      // `hasScrollBody: false` because [EmptyState] centres itself in the
      // height it is given, and an ordinary sliver would give it only its own.
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: EmptyState(
            headline: 'NOTHING HERE',
            message: _filter == _LogFilter.all
                ? 'The app has not logged anything this session.'
                : 'Nothing at this level has happened since the app was '
                      'opened.',
          ),
        ),
      ];
    }

    return [
      SliverPadding(
        padding: EdgeInsets.only(
          bottom: AppSpace.xxl + MediaQuery.paddingOf(context).bottom,
        ),
        sliver: SliverList.builder(
          itemCount: events.length,
          itemBuilder: (context, index) {
            final event = events[index];
            return _LogLine(
              text: event.line,
              ink: _inkFor(context, event.level),
            );
          },
        ),
      ),
    ];
  }

  List<Widget> _crashSlivers(BuildContext context) {
    final lines = _crashLines;
    // Nothing at all while the file is being opened, rather than a spinner:
    // reading a file that is almost always a few kilobytes takes one frame,
    // and a spinner that flashes for one frame is a flicker. The page's
    // subtitle already says "Reading…" for the rare slow case.
    if (lines == null) return const <Widget>[];

    if (lines.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: EmptyState(
            headline: _crashFailure == null
                ? 'NO CRASHES'
                : 'COULD NOT READ IT',
            message:
                _crashFailure ??
                'Nothing has crashed on this device since the app was '
                    'installed.',
          ),
        ),
      ];
    }

    return [
      SliverPadding(
        padding: EdgeInsets.only(
          bottom: AppSpace.xxl + MediaQuery.paddingOf(context).bottom,
        ),
        sliver: SliverList.builder(
          itemCount: lines.length,
          itemBuilder: (context, index) => _LogLine(text: lines[index]),
        ),
      ),
    ];
  }

  /// Errors are picked out in the negative ink and warnings in the caution
  /// ink; everything else stays secondary. Colour is doing the scanning work
  /// here — a person looking for the one red line in six hundred should find
  /// it with their eyes and not with the filter.
  Color _inkFor(BuildContext context, LogLevel level) {
    final music = context.music;
    return switch (level) {
      LogLevel.fatal || LogLevel.error => music.negative,
      LogLevel.warn => music.caution,
      LogLevel.info => music.textSecondary,
      LogLevel.debug => music.textDisabled,
    };
  }

  Future<void> _copyAll() async {
    final text = _isCrashLog
        ? (_crashLines ?? const <String>[]).join('\n')
        : _events.map((event) => event.lineWithStack).join('\n');

    if (text.isEmpty) {
      showAppMessage(context, 'There is nothing to copy.');
      return;
    }

    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    showAppMessage(context, 'Copied to the clipboard.');
  }
}

/// One line of a log, selectable on its own.
///
/// [SelectableText] per line rather than one selectable block for the whole
/// log: a block would have to be built in full to be selectable, which is the
/// thousand-widget column this screen exists to avoid. The trade is that a
/// selection cannot span two lines — and the thing people actually do with a
/// log line is copy the one that mentions the failure, which this supports and
/// the Copy everything action covers the rest of.
///
/// Lines wrap rather than scrolling sideways. A log line with a stack fragment
/// in it is wider than a phone, and per-row horizontal scrolling is a gesture
/// nobody discovers.
class _LogLine extends StatelessWidget {
  const _LogLine({required this.text, this.ink});

  final String text;

  /// Null for the crash log, whose lines carry no level this screen can read.
  final Color? ink;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.xxs),
      child: SelectableText(
        text,
        style: AppType.monoSmall.copyWith(
          color: ink ?? context.music.textSecondary,
          height: 1.4,
        ),
      ),
    );
  }
}
