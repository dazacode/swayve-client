import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/audio/dsp_chain.dart';
import '../../core/audio/equalizer.dart';
import '../../core/audio/output_route.dart';
import '../../core/services/player_controller.dart';
import '../../core/services/sound_controller.dart';
import '../../core/utils/haptics.dart';
import '../../design/design.dart';
import 'sound_tuner_diagrams.dart';

/// The listening test.
///
/// The question this screen exists to answer is not "which of these curves is
/// correct" — nobody knows, because it depends on the ears and the headphones —
/// but "which of these do *you* prefer, on the hardware you actually own". So
/// it asks by playing, never by drawing a graph and hoping somebody can read
/// it. The music the listener already has on carries the whole test.
///
/// Two rules shape everything below.
///
/// The first is that the candidates are **blind**. Told they are hearing "Deep
/// bass", a listener hears deep bass; the label does more work than the filter
/// does, and the result is a preference for a word. Everything is A / B / C
/// until the choice is made, and only then does the screen say what was chosen.
///
/// The second is that **nothing is committed until the last screen**. Every
/// candidate goes through [SoundController.audition], which reaches the
/// hardware and touches nothing that is stored, so somebody who abandons the
/// test half way finds their old setting exactly where they left it. That is
/// also why [SoundController.endTuning] runs from [dispose] rather than from
/// each button that could close this screen — see the note there.
class SoundTunerScreen extends StatefulWidget {
  const SoundTunerScreen({super.key});

  @override
  State<SoundTunerScreen> createState() => _SoundTunerScreenState();
}

/// Where the test has got to.
///
/// A reveal is its own stage rather than a flag on the decision it follows,
/// because it is a different kind of moment: the decision is a comparison with
/// no names in it, and the reveal is the one place a name is allowed.
enum _Stage { opening, tone, toneReveal, space, spaceReveal, result }

/// A candidate's name while it has none: A, B, C.
///
/// A letter rather than a number, because "1" beside "2" reads as an order of
/// preference — first and second — and these are meant to be equals.
String _optionLetter(int index) => String.fromCharCode(65 + index);

class _SoundTunerScreenState extends State<SoundTunerScreen> {
  /// The widest a column of this screen is allowed to get before the layout
  /// forks. Narrower than the prose maximum: this column holds a headline set
  /// at display size, and a display headline needs to break into two or three
  /// words a line to read as a headline rather than as a banner.
  static const double _column = 560;

  /// The two-column composition on a desktop. Wide enough that the narrative
  /// and the candidates are genuinely side by side rather than two thin strips,
  /// and stopped well short of a maximised window — a comparison spread across
  /// a 32-inch monitor puts the two things being compared out of one glance,
  /// which is the only glance that matters here.
  static const double _wideColumn = 980;

  /// The first round's candidates, by preset id.
  ///
  /// Three, not six. The presets differ mostly along one axis — how much bottom
  /// against how much top — so these three span it: weight, a little of both,
  /// and air. `Vocal` and `Late night` are left out because they answer a
  /// different question ("what are you listening to, and how loudly") rather
  /// than "what do these headphones need", and a blind test with six candidates
  /// stops being a listening test and becomes a memory test. All six stay in
  /// Sound settings.
  static const List<String> _firstRoundIds = ['bass', 'signature', 'clarity'];

  /// Order is shuffled per session. Whichever candidate is heard first has an
  /// advantage that has nothing to do with how it sounds, and shuffling is what
  /// stops that advantage attaching to the same preset every time.
  final math.Random _random = math.Random();

  late final SoundController _sound;

  _Stage _stage = _Stage.opening;

  /// The candidates on offer in the tone step, in the order they are drawn.
  late List<EqPreset> _round;
  bool _secondRound = false;

  /// The candidates on offer in the space step.
  List<Crossfeed> _spaceOptions = const [];

  /// Which candidate is in the air right now, as an index into the current
  /// step's list. Null means nothing has been tapped yet.
  int? _heard;

  EqPreset? _tone;
  Crossfeed? _space;

  /// True once [SoundController.adopt] has been called, which is the one exit
  /// path that must not be undone on the way out.
  bool _adopted = false;

  @override
  void initState() {
    super.initState();
    // Held rather than looked up later: [dispose] has to be able to put the
    // engine back, and a provider cannot be read from a widget that is already
    // being taken down.
    _sound = context.read<SoundController>();
    _round = _shuffled([for (final id in _firstRoundIds) presetById(id)]);

    // A comparison against an engine that is switched off is a comparison of
    // one thing with itself. Skipped entirely where there is no engine to
    // switch on, because the screen shows the honest explanation instead.
    if (_sound.hasEngine) unawaited(_sound.beginTuning());
  }

  @override
  void dispose() {
    // Every way out of this screen that is not "keep it" ends here: the close
    // button, the iOS drag-to-dismiss, the Android back button, the desktop
    // Escape key, and the route being torn down under any of them. Restoring
    // the engine from each of those in turn would mean writing down the list of
    // exits, and the cost of getting that list wrong is somebody walking away
    // with their engine switched on and auditioning a chain they never chose.
    // There is exactly one place that cannot be missed, and this is it.
    if (!_adopted) unawaited(_sound.endTuning());
    super.dispose();
  }

  // ------------------------------------------------------------------ the flow

  List<T> _shuffled<T>(List<T> items) {
    final copy = [...items];
    copy.shuffle(_random);
    return copy;
  }

  /// The chain a candidate stands for at the stage it belongs to.
  ///
  /// Crossfeed is held at [Crossfeed.off] through the tone rounds and the curve
  /// is held at the chosen one through the space round, so each comparison
  /// differs in exactly one thing. Two variables moving at once is how a
  /// listening test produces an answer nobody can act on.
  SoundChain _candidateAt(int index) => switch (_stage) {
    _Stage.space => SoundChain(
      curve: _tone!.curve,
      crossfeed: _spaceOptions[index],
    ),
    _ => SoundChain(curve: _round[index].curve),
  };

  /// Everything the test has decided, as one chain.
  SoundChain get _result => SoundChain(
    curve: (_tone ?? presetById('flat')).curve,
    crossfeed: _space ?? Crossfeed.off,
  );

  /// Plays a candidate. Free, instant and repeatable — switching back and forth
  /// is the mechanism of the whole screen, not a vote being cast, so nothing
  /// here is one-way and nothing is written down.
  void _hear(int index) {
    if (_heard != index) Haptics.toggle();
    setState(() => _heard = index);
    unawaited(_sound.audition(_candidateAt(index)));
  }

  void _begin() {
    setState(() {
      _stage = _Stage.tone;
      _heard = 0;
    });
    // Something from the comparison is playing from the first moment, rather
    // than the stored setting — an unlisted fourth sound sitting behind three
    // labelled ones is the sort of thing that makes people distrust the answer.
    // Which candidate that is carries no bias, because the order was shuffled.
    unawaited(_sound.audition(_candidateAt(0)));
  }

  void _commitTone() {
    final chosen = _round[_heard!];

    if (!_secondRound) {
      // The winner now goes up against no processing at all. This is the
      // question a tone test has to be able to answer honestly — plenty of
      // people, on good headphones, prefer the file untouched — and it can only
      // be asked once a colouring has been chosen to ask it about.
      final next = _shuffled([chosen, presetById('flat')]);
      setState(() {
        _secondRound = true;
        _round = next;
        // The sound does not change here; only what it is being compared with.
        // Starting the round on the setting they just picked means the first
        // thing they hear when they tap the other card is the difference, which
        // is the entire question.
        _heard = next.indexOf(chosen);
      });
      return;
    }

    setState(() {
      _tone = chosen;
      _stage = _Stage.toneReveal;
    });
  }

  /// Leaves the tone reveal for whatever comes next.
  void _afterTone() {
    // Crossfeed is a correction for the wall headphones put between the ears.
    // On a car stereo or a laptop speaker the room already does that blending,
    // far better than a filter can, so offering the choice there is offering
    // one that can only make things worse. The step is not shown at all rather
    // than shown and disabled: an option nobody should take is not a decision.
    if (!_sound.crossfeedApplicable) {
      _showResult();
      return;
    }

    final options = _shuffled([Crossfeed.off, Crossfeed.natural]);
    setState(() {
      _stage = _Stage.space;
      _spaceOptions = options;
      _heard = 0;
    });
    unawaited(_sound.audition(_candidateAt(0)));
  }

  void _commitSpace() {
    setState(() {
      _space = _spaceOptions[_heard!];
      _stage = _Stage.spaceReveal;
    });
  }

  void _showResult() {
    setState(() {
      _stage = _Stage.result;
      _heard = null;
    });
    // Playing while it is being read about. The last screen of a listening test
    // is the worst possible place to go quiet.
    unawaited(_sound.audition(_result));
  }

  Future<void> _keep() async {
    // Set before the await rather than after: [dispose] can run while adopt is
    // still in flight, and it must not undo the thing that is being adopted.
    _adopted = true;
    Haptics.press();
    await _sound.adopt(_result);
    if (!mounted) return;
    Navigator.of(context).maybePop();
  }

  /// Leaves without taking the answer. [dispose] does the restoring.
  void _close() => Navigator.of(context).maybePop();

  /// Moves along the candidates with the arrow keys.
  ///
  /// A keyboard makes switching instant in a way tapping never quite is, and
  /// instant switching is what lets somebody hear the difference rather than
  /// remember it. Desktop earns this; nothing is lost anywhere else.
  void _stepCandidate(int delta) {
    final count = _candidateCount;
    if (count == 0) return;
    final from = _heard ?? 0;
    _hear((from + delta) % count);
  }

  int get _candidateCount => switch (_stage) {
    _Stage.tone => _round.length,
    _Stage.space => _spaceOptions.length,
    _ => 0,
  };

  // ------------------------------------------------------------------ progress

  /// How many decisions this test will ask for, including the last one.
  int get _totalSteps => _sound.crossfeedApplicable ? 4 : 3;

  int get _stepNumber => switch (_stage) {
    _Stage.opening => 0,
    _Stage.tone => _secondRound ? 2 : 1,
    _Stage.toneReveal => 2,
    _Stage.space || _Stage.spaceReveal => 3,
    _Stage.result => _totalSteps,
  };

  // -------------------------------------------------------------------- layout

  @override
  Widget build(BuildContext context) {
    final sound = context.watch<SoundController>();
    final width = MediaQuery.sizeOf(context).width;
    final breakpoint = Layout.fromWidth(width);
    final gutter = Layout.gutter(breakpoint);

    // Past [Breakpoint.expanded] the step is composed as two columns rather
    // than as the phone layout with more air around it — see [_StepBody]. This
    // screen is raised on the root navigator, so no shell is claiming the
    // window's width for it and the clamp has to happen here.
    final wide = breakpoint.isAtLeastExpanded;
    final column = math.min(width, wide ? _wideColumn : _column);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _close,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _stepCandidate(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _stepCandidate(1),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: context.music.canvas,
          body: SafeArea(
            child: Center(
              child: SizedBox(
                width: column,
                height: double.infinity,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _Masthead(
                      gutter: gutter,
                      step: _stepNumber,
                      total: _totalSteps,
                      onClose: _close,
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        // Non-null only inside an iOS sheet, where it makes the
                        // drag-to-dismiss defer to the content's own scrolling.
                        controller: SheetScrollController.maybeOf(context),
                        padding: EdgeInsets.fromLTRB(
                          gutter,
                          AppSpace.lg,
                          gutter,
                          AppSpace.xxl,
                        ),
                        child: AnimatedSwitcher(
                          duration: AppMotion.of(context, AppMotion.standard),
                          transitionBuilder: (child, animation) {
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
                                // The raw (uncurved) animation, not `curved` —
                                // `_StepBody` builds its own two `Interval`
                                // slices of it for the narrative/interaction
                                // stagger, and an `Interval` of an already-
                                // curved animation double-applies the easing.
                                child: _StageTransition(
                                  animation: animation,
                                  child: child,
                                ),
                              ),
                            );
                          },
                          child: KeyedSubtree(
                            key: ValueKey((_stage, _secondRound)),
                            child: _stageBody(sound, width: width, wide: wide),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _stageBody(
    SoundController sound, {
    required double width,
    required bool wide,
  }) {
    // An engine that isn't there cannot be compared with itself. Saying so is
    // the only honest screen available — the alternative is three cards that
    // all sound identical and a result that means nothing.
    if (!sound.hasEngine) {
      return _StepBody(
        width: width,
        wide: wide,
        label: 'Listening test',
        headline: 'Not on this device.',
        prose:
            'This build has no audio effect for ${_platformName()}, so '
            'every option in the test would sound exactly the same. Rather '
            'than walk you through a comparison of nothing with nothing, it '
            'stops here.',
        actions: [
          OutlinedButton(onPressed: _close, child: const Text('Close')),
        ],
      );
    }

    return switch (_stage) {
      _Stage.opening => _opening(sound, width: width, wide: wide),
      _Stage.tone => _toneStep(width: width, wide: wide),
      _Stage.toneReveal => _reveal(
        width: width,
        wide: wide,
        label: 'You chose',
        headline: _tone!.name,
        prose:
            '${_tone!.description} All six settings are in Sound '
            'settings, so this is a starting point rather than a verdict.',
        onContinue: _afterTone,
      ),
      _Stage.space => _spaceStep(width: width, wide: wide),
      _Stage.spaceReveal => _reveal(
        width: width,
        wide: wide,
        label: 'You chose',
        headline: _space!.label,
        prose: _space!.description,
        onContinue: _showResult,
      ),
      _Stage.result => _resultStep(sound, width: width, wide: wide),
    };
  }

  Widget _opening(
    SoundController sound, {
    required double width,
    required bool wide,
  }) {
    final playing = context.select<PlayerController, bool>((p) => p.isPlaying);
    final hasTrack = context.select<PlayerController, bool>((p) => p.hasTrack);

    return _StepBody(
      width: width,
      wide: wide,
      label: 'Listening test',
      headline: 'Let your ears decide.',
      prose:
          'A few short comparisons, about a minute in all. The same passage '
          'plays each way and you pick the one you would rather hear; nothing '
          'is named until after you have chosen, so you are judging the sound '
          'rather than the label on it.\n\n'
          'It needs two things: something playing, and whatever you normally '
          'listen through. Nothing is saved unless you say so at the end, and '
          'you can leave at any point — this is optional, and skipping it '
          'leaves your sound exactly as it is now.',
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _OutputPanel(route: sound.route),
          if (!playing) ...[
            const SizedBox(height: AppSpace.lg),
            _Note(
              hasTrack
                  ? 'Nothing is playing at the moment. Start the song again '
                        'and the test can begin.'
                  // Deliberately not "so here is a song". Picking the music
                  // would mean judging these settings on a record they do not
                  // know, and recognising what changed is the whole mechanism.
                  // Resuming what was already queued is a different act: that
                  // is their music, chosen by them, merely paused.
                  : 'Nothing is playing, and nothing is queued. Close this, '
                        'put on a record you know well, and the comparison will '
                        'mean something.',
            ),
          ],
        ],
      ),
      actions: [
        FilledButton(
          onPressed: playing ? _begin : null,
          child: const Text('Start listening'),
        ),
        if (!playing && hasTrack)
          OutlinedButton(
            onPressed: () => context.read<PlayerController>().togglePlayPause(),
            child: const Text('Start the music again'),
          ),
        TextButton(onPressed: _close, child: const Text('Not now')),
      ],
    );
  }

  Widget _toneStep({required double width, required bool wide}) {
    return _StepBody(
      width: width,
      wide: wide,
      label: 'Tone',
      headline: _secondRound
          ? 'And against nothing?'
          : 'Which one sounds right?',
      prose: _secondRound
          ? 'One of these is what you just picked. The other is the file with '
                'nothing in its way at all. There is no right answer, and on good '
                'headphones plenty of people prefer the second one.'
          : 'Three ways of shaping the same song. Tap between them as often as '
                'you like — the change is immediate and the music keeps playing. '
                'Pick the one you would rather hear a whole album on.',
      diagram: const ToneDiagram(),
      content: _Candidates(
        count: _round.length,
        playing: _heard,
        onSelect: _hear,
        stacked: !wide,
      ),
      actions: [
        FilledButton(
          onPressed: _heard == null ? null : _commitTone,
          child: Text(
            _heard == null ? 'Pick one' : 'Go with ${_optionLetter(_heard!)}',
          ),
        ),
      ],
    );
  }

  Widget _spaceStep({required double width, required bool wide}) {
    return _StepBody(
      width: width,
      wide: wide,
      label: 'Space',
      headline: 'Where does it sit?',
      prose:
          'The same setting, two ways of handling the two channels. One '
          'sends each channel to one ear and nothing else; the other lets a '
          'little of each cross to the far ear, the way a pair of speakers in '
          'a room would. A record with the drums hard in one ear is where the '
          'difference is easiest to hear.',
      diagram: const SpaceDiagram(),
      content: _Candidates(
        count: _spaceOptions.length,
        playing: _heard,
        onSelect: _hear,
        stacked: !wide,
      ),
      actions: [
        FilledButton(
          onPressed: _heard == null ? null : _commitSpace,
          child: Text(
            _heard == null ? 'Pick one' : 'Go with ${_optionLetter(_heard!)}',
          ),
        ),
      ],
    );
  }

  Widget _reveal({
    required double width,
    required bool wide,
    required String label,
    required String headline,
    required String prose,
    required VoidCallback onContinue,
  }) {
    return _StepBody(
      width: width,
      wide: wide,
      label: label,
      headline: headline,
      prose: prose,
      actions: [
        FilledButton(onPressed: onContinue, child: const Text('Carry on')),
      ],
    );
  }

  Widget _resultStep(
    SoundController sound, {
    required double width,
    required bool wide,
  }) {
    final tone = _tone ?? presetById('flat');

    return _StepBody(
      width: width,
      wide: wide,
      label: 'The result',
      headline: tone.name,
      prose:
          'This is what the comparisons landed on, and it is playing now. '
          'Nothing has been written down yet — keep it and it becomes your '
          'setting, or leave and the last few minutes change nothing at all.',
      content: _ResultSummary(
        lines: [
          _SummaryLine(label: 'Tone', value: tone.name, note: tone.description),
          if (_space case final space?)
            _SummaryLine(
              label: 'Space',
              value: space.label,
              note: space.description,
            ),
          _SummaryLine(
            label: 'Kept for',
            value: sound.adaptive ? sound.route.name : 'Every output',
            note: _savedForNote(sound),
          ),
        ],
      ),
      actions: [
        FilledButton(onPressed: _keep, child: const Text('Keep this')),
        TextButton(
          onPressed: _close,
          child: const Text('Leave things as they were'),
        ),
      ],
    );
  }

  /// What "kept for" actually means, which depends on two settings the listener
  /// has not been asked about on this screen and should not have to be.
  String _savedForNote(SoundController sound) {
    if (!sound.adaptive) {
      return 'A setting per output is switched off, so this becomes the one '
          'setting, used everywhere.';
    }
    if (sound.activeSlot == OutputKind.unknown) {
      return 'This device has not said what is connected, so this is kept as '
          'the general setting until it does.';
    }
    return 'Kept as the ${sound.activeSlot.label.toLowerCase()} setting, and '
        'switched back in whenever you are listening on one.';
  }

  String _platformName() => defaultTargetPlatform == TargetPlatform.windows
      ? 'Windows'
      : 'this device';
}

/// The running head: a way out, where you are, and how far there is to go.
class _Masthead extends StatelessWidget {
  const _Masthead({
    required this.gutter,
    required this.step,
    required this.total,
    required this.onClose,
  });

  final double gutter;
  final int step;
  final int total;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.xs,
            AppSpace.xs,
            AppSpace.md,
            AppSpace.none,
          ),
          child: Row(
            children: [
              TransportButton(
                icon: Icons.close_rounded,
                semanticLabel: 'Close the listening test',
                onPressed: onClose,
              ),
              const SizedBox(width: AppSpace.xs),
              Expanded(
                child: UtilityLabel(
                  'Listening test',
                  // No counter on the opening screen: "1 of 4" before anything
                  // has been asked reads as a form to be filled in.
                  trailing: step == 0 ? null : '$step of $total',
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpace.sm),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: ProgressLine(value: total == 0 ? 0 : step / total),
        ),
      ],
    );
  }
}

/// One step, laid out.
///
/// The two compositions are genuinely different rather than one scaled: on a
/// phone the argument is read and then the candidates are tapped, one after the
/// other down the page; on a desktop the argument sits beside the candidates,
/// because there is room for it to and because scrolling away from the thing
/// you are choosing between to read why is the phone's compromise, not a
/// virtue.
class _StepBody extends StatelessWidget {
  const _StepBody({
    required this.width,
    required this.wide,
    required this.label,
    required this.headline,
    required this.prose,
    required this.actions,
    this.content,
    this.diagram,
  });

  /// The screen width, which is what the type ramp is tuned against — not the
  /// column, or a phone in a tablet-sized window would get tablet type.
  final double width;
  final bool wide;

  final String label;
  final String headline;
  final String prose;

  /// A static concept diagram — what the step's question means in general,
  /// never a hint at which lettered candidate answers it. Placed after the
  /// prose and before the interaction split, so it stays firmly on the
  /// explanatory side and never sits beside, or implies anything about, the
  /// candidate cards. Absent on the opening, the reveals and the result.
  final Widget? diagram;

  /// The interactive half: candidates, a summary, an explanation of what is
  /// connected. Absent on the reveals, which are only words.
  final Widget? content;

  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    // The animation the outer [AnimatedSwitcher] is transitioning this step
    // with, so the narrative and interaction halves below can stagger their
    // own entrance off two [Interval] slices of the very same animation
    // rather than a second controller.
    //
    // Read from [_StageTransition] rather than taken as a constructor
    // argument: the real animation for a given step does not exist yet at
    // the point [_SoundTunerScreenState._stageBody] builds that step's
    // [_StepBody] — [AnimatedSwitcher] only creates it afterwards, inside its
    // own `transitionBuilder`. [_StageTransition], an ancestor planted there,
    // is reachable by the time this widget actually *builds*, which the
    // framework does later, walking down from the root.
    final animation = _StageTransition.of(context);

    // Narrative arrives first and interaction catches up rather than the two
    // moving as one block: `0.15` of overlap is enough that they read as one
    // gesture, not a relay race.
    final narrativeCurve = CurvedAnimation(
      parent: animation,
      curve: const Interval(0.0, 0.85, curve: AppMotion.curve),
    );
    final interactionCurve = CurvedAnimation(
      parent: animation,
      curve: const Interval(0.15, 1.0, curve: AppMotion.curve),
    );

    Widget staggered(Widget child, Animation<double> curve) => FadeTransition(
      opacity: curve,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0.03, 0),
          end: Offset.zero,
        ).animate(curve),
        child: child,
      ),
    );

    final narrative = staggered(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          UtilityLabel(label),
          const SizedBox(height: AppSpace.sm),
          Text(headline, style: AppType.displayFor(width)),
          const SizedBox(height: AppSpace.md),
          Text(
            prose,
            style: AppType.body.copyWith(color: context.music.textSecondary),
          ),
          if (diagram case final diagram?) ...[
            const SizedBox(height: AppSpace.lg),
            diagram,
          ],
        ],
      ),
      narrativeCurve,
    );

    final interaction = staggered(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (content case final content?) ...[
            content,
            const SizedBox(height: AppSpace.xl),
          ],
          for (var i = 0; i < actions.length; i++) ...[
            if (i > 0) const SizedBox(height: AppSpace.sm),
            actions[i],
          ],
        ],
      ),
      interactionCurve,
    );

    if (!wide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          narrative,
          const SizedBox(height: AppSpace.xl),
          interaction,
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: 5, child: narrative),
        const SizedBox(width: AppSpace.xxl),
        Expanded(flex: 6, child: interaction),
      ],
    );
  }
}

/// Hands the outer stage transition's animation down to whichever
/// [_StepBody] is currently building, so it can slice its own [Interval]s
/// out of it. See the comment in [_StepBody.build] for why this has to be an
/// [InheritedWidget] rather than a constructor argument passed at the call
/// site.
class _StageTransition extends InheritedWidget {
  const _StageTransition({required this.animation, required super.child});

  final Animation<double> animation;

  /// Falls back to an animation permanently at rest on 1 — full opacity, no
  /// offset — so a [_StepBody] built outside this scope (or reduce-motion's
  /// zero-duration transition) needs no special-casing to render correctly.
  static Animation<double> of(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<_StageTransition>();
    return scope?.animation ?? kAlwaysCompleteAnimation;
  }

  @override
  bool updateShouldNotify(_StageTransition oldWidget) =>
      oldWidget.animation != animation;
}

/// The blind candidates.
///
/// A letter and nothing else. Everything the design system would normally put
/// on a control here — a name, a description, an icon that hints at what it
/// does — is precisely the information that would decide the answer before the
/// listener heard anything.
class _Candidates extends StatelessWidget {
  const _Candidates({
    required this.count,
    required this.playing,
    required this.onSelect,
    required this.stacked,
  });

  final int count;
  final int? playing;
  final ValueChanged<int> onSelect;

  /// Down the page rather than across it. Three 40pt letters side by side on a
  /// phone leaves each card too narrow to be a comfortable target.
  final bool stacked;

  @override
  Widget build(BuildContext context) {
    _CandidateCard card(int index) => _CandidateCard(
      letter: _optionLetter(index),
      playing: playing == index,
      stacked: stacked,
      onTap: () => onSelect(index),
    );

    if (stacked) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < count; i++) ...[
            if (i > 0) const SizedBox(height: AppSpace.sm),
            card(i),
          ],
        ],
      );
    }

    return Row(
      children: [
        for (var i = 0; i < count; i++) ...[
          if (i > 0) const SizedBox(width: AppSpace.sm),
          Expanded(child: card(i)),
        ],
      ],
    );
  }
}

class _CandidateCard extends StatefulWidget {
  const _CandidateCard({
    required this.letter,
    required this.playing,
    required this.stacked,
    required this.onTap,
  });

  final String letter;
  final bool playing;
  final bool stacked;
  final VoidCallback onTap;

  @override
  State<_CandidateCard> createState() => _CandidateCardState();
}

class _CandidateCardState extends State<_CandidateCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  );

  /// 1.0 → 1.04 → 1.0. The one overshoot anywhere in this screen — everywhere
  /// else decelerates flat, to [AppMotion.curve]. Reserved for the single
  /// playful moment in this redesign: the instant a candidate starts playing.
  static final Animatable<double> _pulse = TweenSequence<double>([
    TweenSequenceItem(
      weight: 45,
      tween: Tween(
        begin: 1.0,
        end: 1.04,
      ).chain(CurveTween(curve: Curves.easeOutCubic)),
    ),
    TweenSequenceItem(
      weight: 55,
      tween: Tween(
        begin: 1.04,
        end: 1.0,
      ).chain(CurveTween(curve: Curves.easeOutBack)),
    ),
  ]);

  late final Animation<double> _scale = _pulse.animate(_pulseController);

  @override
  void didUpdateWidget(_CandidateCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.playing && !oldWidget.playing) {
      // Reduce-motion gets the state change with none of the flourish.
      if (AppMotion.of(context, AppMotion.fast) == Duration.zero) return;
      _pulseController.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    final mark = Text(
      widget.letter,
      style: AppType.display.copyWith(
        color: widget.playing ? music.accent : music.textPrimary,
      ),
    );

    // The state is carried by a word as well as by the accent, which is the
    // rule everywhere else in the product and matters more here than usual:
    // this control has no other text on it to fall back on. The glyph beside
    // the word is decoration on top of that word, never a replacement for it.
    final state = widget.playing
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const StatusLabel('Playing', tone: StatusTone.active),
              const SizedBox(width: AppSpace.xxs),
              EqualizerGlyph(animating: true, color: music.accent),
            ],
          )
        : const UtilityLabel('Tap to hear');

    return Semantics(
      button: true,
      selected: widget.playing,
      label: 'Option ${widget.letter}',
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: ScaleTransition(
            scale: _scale,
            child: AnimatedContainer(
              duration: AppMotion.of(context, AppMotion.fast),
              curve: AppMotion.curve,
              padding: const EdgeInsets.all(AppSpace.md),
              decoration: BoxDecoration(
                color: widget.playing ? music.accentWash : music.surface,
                borderRadius: AppRadii.allMedium,
                border: Border.all(
                  color: widget.playing ? music.accent : music.divider,
                ),
              ),
              child: widget.stacked
                  ? Row(
                      children: [
                        mark,
                        const SizedBox(width: AppSpace.md),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: state,
                          ),
                        ),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        mark,
                        const SizedBox(height: AppSpace.xs),
                        state,
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What the app thinks you are listening through.
///
/// Shown before anything else is asked, because "we think you are on AirPods"
/// is the single most reassuring sentence this screen has — and because being
/// wrong about it in public is far better than being wrong about it quietly and
/// saving the answer against the wrong pair of headphones.
class _OutputPanel extends StatelessWidget {
  const _OutputPanel({required this.route});

  final OutputRoute route;

  @override
  Widget build(BuildContext context) {
    final identified = route.kind != OutputKind.unknown;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const UtilityLabel('Listening through'),
        const SizedBox(height: AppSpace.xs),
        Row(
          children: [
            Expanded(
              child: Text(
                route.name,
                style: AppType.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (identified) ...[
              const SizedBox(width: AppSpace.sm),
              StatusLabel(route.kind.label, showDot: false),
            ],
            // Off-iOS this renders nothing, so the row loses nothing by
            // always reserving the space for it.
            const SizedBox(width: AppSpace.sm),
            const OutputRouteButton(),
          ],
        ),
        const SizedBox(height: AppSpace.xs),
        _Note(
          identified
              ? route.kind.linkDescription
              : 'This device has not said what is connected. The test still '
                    'works — the answer is simply kept as your general setting '
                    'rather than against one pair of headphones.',
        ),
      ],
    );
  }
}

/// The result step's summary lines, arriving one after another rather than
/// all at once — the same "read, then take it in" pacing the rest of the
/// screen has, given to the one step that is otherwise a flat list of facts.
///
/// Its own short-lived controller rather than the outer stage transition's:
/// this stagger belongs to the block of rows, not to the step as a whole, and
/// [_resultStep] has no [_StepBody.diagram] competing with it for the same
/// entrance.
class _ResultSummary extends StatefulWidget {
  const _ResultSummary({required this.lines});

  final List<Widget> lines;

  @override
  State<_ResultSummary> createState() => _ResultSummaryState();
}

class _ResultSummaryState extends State<_ResultSummary>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.standard,
  );

  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Guarded rather than run from initState: the reduce-motion query needs
    // an inherited MediaQuery, which isn't available until this callback —
    // and guarded so a later, unrelated dependency change can't restart it.
    if (_started) return;
    _started = true;
    if (AppMotion.of(context, AppMotion.standard) == Duration.zero) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < widget.lines.length; i++) ...[
          if (i > 0) const SizedBox(height: AppSpace.md),
          _staggered(widget.lines[i], i),
        ],
      ],
    );
  }

  Widget _staggered(Widget child, int i) {
    final curve = CurvedAnimation(
      parent: _controller,
      curve: Interval(i * 0.15, 0.7 + i * 0.15, curve: AppMotion.curve),
    );
    return FadeTransition(
      opacity: curve,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, 0.08),
          end: Offset.zero,
        ).animate(curve),
        child: child,
      ),
    );
  }
}

/// One line of the result: what was decided, and what it means.
class _SummaryLine extends StatelessWidget {
  const _SummaryLine({
    required this.label,
    required this.value,
    required this.note,
  });

  final String label;
  final String value;
  final String note;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        UtilityLabel(label),
        const SizedBox(height: AppSpace.xxs),
        Text(value, style: AppType.title),
        const SizedBox(height: AppSpace.xxs),
        _Note(note),
      ],
    );
  }
}

/// Supporting prose, set quietly. The same weight the Sound screen gives its
/// own explanations, so the two screens sound like one product.
class _Note extends StatelessWidget {
  const _Note(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: AppType.metadata.copyWith(color: context.music.textSecondary),
    );
  }
}
