import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoPageRoute;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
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
    final breakpoint = Layout.of(context);

    return CallbackShortcuts(
      // The keyboard half of the flow, and it is here rather than on any one
      // control for `intro_flow.dart`'s reason: there is no one control. Each
      // stage spreads its actions across a headline, a list and a footer, and
      // a keyboard expects to reach the important two without first pointing
      // at anything.
      //
      // This screen and the introduction are the two a stranger meets before
      // the shell exists, which is why they are the first to get this and why
      // it matters more here than in a settings leaf. Between them they are
      // the whole of a first launch, and on a Mac an opening screen that
      // ignores Return and Escape is not read as minimal — Apple's own
      // guidance treats both as a floor.
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter): () =>
            _primary(context, setup),
        // The other Return: a full-size keyboard has two and they are not the
        // same key code. Same reasoning as the introduction's own binding.
        const SingleActivator(LogicalKeyboardKey.numpadEnter): () =>
            _primary(context, setup),
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            _escape(context, setup),
      },
      child: Focus(
        // Somewhere for the key events to arrive, held from the first frame.
        // Without it the bindings are live only once somebody has clicked into
        // the flow, which on a screen reached from a keyboard is exactly when
        // they are needed and exactly when they would not be there.
        autofocus: true,
        child: Scaffold(
          backgroundColor: music.canvas,
          body: SafeArea(
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: Layout.gutter(breakpoint),
                vertical: AppSpace.lg,
              ),
              // The measure the rest of the app already gets and this flow
              // never did. `DesktopShell` applies exactly this token to its
              // content region, but setup runs *before* the shell exists — it
              // is how a library comes to be — so nothing had ever wrapped it
              // in the constraint, and a list of found folders ran the full
              // width of a 1600pt window with one word on each line.
              //
              // Applied once here rather than in each of the four stage views,
              // which is what makes it a property of the flow rather than
              // something three of them remember and the fourth does not.
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: Layout.maxContentWidth(breakpoint),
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
            ),
          ),
        ),
      ),
    );
  }

  /// What Return does — which is, in every stage, exactly what that stage's
  /// primary button does, including doing nothing when that button is
  /// disabled.
  ///
  /// That equivalence is the point rather than a coincidence: the conditions
  /// below are the same ones `_Stage` passes as `onContinue` and `onConfirm`,
  /// so a Return that fired while the button was greyed out would be the
  /// keyboard reaching a state the pointer cannot.
  void _primary(BuildContext context, SetupController setup) {
    switch (setup.stage) {
      case SetupStage.find:
        if (setup.chosen.isNotEmpty) unawaited(setup.review());
      case SetupStage.consent:
        if (setup.mode != null) unawaited(setup.begin());
      case SetupStage.working:
        // A transfer has no primary action while it runs. The one button on
        // screen is Stop, and Return is not how somebody should find it.
        break;
      case SetupStage.done:
        unawaited(Navigator.of(context).maybePop());
    }
  }

  /// What Escape does: cancel the operation in progress, or leave.
  ///
  /// The order is Apple's — Escape cancels what is running before it dismisses
  /// what is showing — and the two places that differ are worth naming.
  ///
  /// A sweep is cancellable and Escape cancels it, because a sweep of a whole
  /// drive is precisely the long operation somebody wants a key for. **A
  /// transfer is not.** Files are being moved; a key pressed by somebody who
  /// meant to dismiss a tooltip must not stop that half way, so `working`
  /// deliberately binds nothing and leaves Stop as a button that has to be
  /// aimed at.
  void _escape(BuildContext context, SetupController setup) {
    switch (setup.stage) {
      case SetupStage.find:
        if (setup.isSweeping) {
          unawaited(setup.stopSweep());
        } else {
          unawaited(Navigator.of(context).maybePop());
        }
      case SetupStage.consent:
        // Back a stage rather than out of the flow: `consent` is the middle of
        // a decision somebody has already put work into, and the view's own
        // corner offers exactly this.
        setup.backToFind();
      case SetupStage.working:
        break;
      case SetupStage.done:
        unawaited(Navigator.of(context).maybePop());
    }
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
