import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoPageRoute;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/theme/platform.dart';
import '../../core/database/app_database.dart';
import '../../core/models/intake.dart';
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';
import 'find_music_view.dart';
import 'intake_consent_view.dart';
import 'intake_progress_view.dart';
import 'setup_controller.dart';

/// Opens the setup flow.
///
/// The controller is created here, for the route, and disposed with it. It
/// deliberately does not live for the app's lifetime: it holds a sweep of
/// somebody's whole computer and a selection they made minutes ago, and both
/// go stale the moment the flow is closed. The *work* it starts does not —
/// intake belongs to [DesktopController] and carries on regardless of this
/// screen, which is what lets somebody close the window mid-transfer.
Future<void> openSetup(BuildContext context) {
  final desktop = context.read<DesktopController>();
  final database = context.read<AppDatabase>();

  Widget build(BuildContext routeContext) => ChangeNotifierProvider(
    create: (_) => SetupController(desktop: desktop, database: database),
    child: const SetupScreen(),
  );

  return Navigator.of(context).push<void>(
    AppPlatform.isCupertino
        ? CupertinoPageRoute<void>(builder: build)
        : PageRouteBuilder<void>(
            transitionDuration: AppMotion.of(context, AppMotion.standard),
            reverseTransitionDuration: AppMotion.of(context, AppMotion.fast),
            pageBuilder: (routeContext, _, _) => build(routeContext),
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

/// Setting up a library, from "I store it in many places" to "here it is".
///
/// Four stages behind one screen rather than four pushed routes. Pushing would
/// give the back gesture a meaning nobody wants half way through a file
/// transfer, and it would make the flow's state belong to the navigator — so
/// closing the window during an intake would abandon it, where here the
/// transfer belongs to a service that outlives every screen showing it.
class SetupScreen extends StatelessWidget {
  const SetupScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final setup = context.watch<SetupController>();
    final music = context.music;

    return Scaffold(
      backgroundColor: music.canvas,
      body: SafeArea(
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: Layout.gutter(Layout.of(context)),
            vertical: AppSpace.lg,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (setup.error != null) ...[
                _Problem(message: setup.error!),
                const SizedBox(height: AppSpace.md),
              ],
              Expanded(child: _Stage(setup: setup)),
            ],
          ),
        ),
      ),
    );
  }
}

class _Stage extends StatelessWidget {
  const _Stage({required this.setup});

  final SetupController setup;

  @override
  Widget build(BuildContext context) {
    switch (setup.stage) {
      case SetupStage.find:
        return FindMusicView(
          sweeping: setup.isSweeping,
          hasSwept: setup.hasSwept,
          places: setup.places,
          selected: setup.selected,
          currentPath: setup.currentPath,
          filesSoFar: setup.filesSoFar,
          onToggle: setup.toggle,
          onSweep: setup.sweep,
          onStop: setup.stopSweep,
          onAddFolder: setup.addFolder,
          onContinue: setup.chosen.isEmpty ? null : setup.review,
        );

      case SetupStage.consent:
        final facts = setup.facts;
        if (facts == null) return const SizedBox.shrink();
        return IntakeConsentView(
          facts: facts,
          mode: setup.mode,
          onModeChanged: setup.chooseMode,
          onChangeDestination: setup.changeDestination,
          onConfirm: setup.mode == null ? null : setup.begin,
          onBack: setup.backToFind,
        );

      case SetupStage.working:
      case SetupStage.done:
        return _Working(setup: setup);
    }
  }
}

/// The transfer, and the account of it afterwards.
///
/// Reads the live progress off the service rather than the finished batch
/// while a run is going, because the batch row is only as fresh as the last
/// write to it — and the thing on screen has to move at the speed of the
/// copy, not the speed of the journal.
///
/// The numbers are read live off the service every build, and the builds
/// themselves come from [SetupController] — which subscribes to the desktop
/// controller precisely so that they do. See the constructor there: without
/// that subscription this widget is built exactly twice, at either end of a
/// transfer that runs for minutes, and everything below is drawn once and left.
class _Working extends StatelessWidget {
  const _Working({required this.setup});

  final SetupController setup;

  @override
  Widget build(BuildContext context) {
    final progress = setup.intake.progress;
    final batch = setup.batch;

    // Nothing to report yet: the run has been asked for and has not published
    // its first tick. A spinner rather than a bar at zero, which would claim a
    // denominator that has not been counted.
    if (progress == null && batch == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final live = progress == null
        ? batch!
        : IntakeBatch(
            id: progress.batch,
            mode: progress.mode,
            state: setup.intake.isRunning
                ? IntakeState.running
                : (batch?.state ?? IntakeState.done),
            roots: batch?.roots ?? const [],
            startedAt: batch?.startedAt ?? DateTime.now(),
            totalFiles: progress.totalFiles,
            totalBytes: progress.totalBytes,
            doneFiles: progress.doneFiles,
            doneBytes: progress.doneBytes,
            duplicateFiles: progress.duplicateFiles,
            failedFiles: progress.failedFiles,
          );

    return IntakeProgressView(
      batch: live,
      progress: progress,
      destination: setup.destination,
      // The transfer is over and the library is being read back. Shown as part
      // of this screen rather than left to happen behind a finished one: it is
      // the last minutes of setting up a library, and until it appeared here
      // the app said "YOUR MUSIC IS HERE" and then made somebody wait anyway.
      indexing: setup.isIndexing,
      indexedFiles: setup.indexedFiles,
      indexTotal: setup.indexTotal,
      onStop: setup.stop,
      onDone: () => Navigator.of(context).maybePop(),
      onUndo: live.canUndo ? setup.undo : null,
    );
  }
}

/// Something went wrong, said once, at the top, where it cannot be missed.
class _Problem extends StatelessWidget {
  const _Problem({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const StatusLabel('Problem', tone: StatusTone.negative),
        const SizedBox(width: AppSpace.sm),
        Expanded(
          child: Text(
            message,
            style: AppType.metadata.copyWith(color: music.textSecondary),
          ),
        ),
      ],
    );
  }
}
