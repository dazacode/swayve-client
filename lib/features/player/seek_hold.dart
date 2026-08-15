/// Keeping a scrubber where it was let go.
///
/// There are two lags between releasing a scrubber and the bar being right, and
/// each needs a different fix.
///
/// The engine's lag is the long one — `seek` returns as soon as the request is
/// made, and the position stream reports the old position until the backend
/// actually moves. That is held by [PlayerController], so every scrubber gets
/// it and none of them has to know.
///
/// This is the short one, and it is the reason a fix in the controller alone
/// still flickers. A `StreamBuilder` rebuilt by `setState` does not wait for a
/// new event: it rebuilds immediately with the *last* value it was given, which
/// during a drag is wherever the song genuinely was. So a scrubber that drops
/// its drag value the instant the pointer lifts paints one frame — up to a
/// stream tick, around two hundred milliseconds — at the old position before
/// the controller's held target arrives. Dragged to the middle of a six-minute
/// song, that reads as a snap back to thirteen seconds and then a jump forward.
///
/// So the drag value is not dropped. It is held until the stream itself agrees,
/// which takes exactly one event, and then the bar is following the song again
/// with nothing in between.
class SeekHold {
  SeekHold({this.tolerance = 500});

  /// How close the incoming value has to be, in the caller's own units, before
  /// the hold is released. Every caller works in milliseconds.
  final double tolerance;

  double? _target;

  /// True while a released drag is still waiting for the stream to catch up.
  bool get isHolding => _target != null;

  /// Starts holding at [target]. Called as the pointer lifts, alongside the
  /// seek itself.
  void hold(double target) => _target = target;

  /// Forgets the hold outright — a new song, a stop, anything that makes the
  /// old position meaningless before it was ever reached.
  void release() => _target = null;

  /// What the scrubber should draw, given what the stream currently says.
  ///
  /// Releases the hold as a side effect once [actual] has arrived, which is a
  /// cache being invalidated rather than state changing: the value returned for
  /// this frame is decided before it happens, and nothing is scheduled. That is
  /// what makes it safe to call from `build`, which is the only place that
  /// knows what the stream last said.
  double resolve(double actual) {
    final target = _target;
    if (target == null) return actual;
    if ((actual - target).abs() <= tolerance) {
      _target = null;
      return actual;
    }
    return target;
  }
}
