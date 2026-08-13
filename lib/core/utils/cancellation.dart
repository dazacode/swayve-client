/// Stopping work that is already in flight.
///
/// A boolean checked between items is not a stop button. The thing that takes
/// the time — a forty-megabyte transfer, a computer part-way through encoding a
/// song — is exactly the thing a flag between items cannot interrupt, so
/// pressing Stop appears to do nothing for as long as the current file lasts.
/// This carries the request *into* that work: whoever is waiting registers what
/// to tear down, and [cancel] runs it immediately.
library;

/// A one-shot "stop what you're doing" that in-flight work can listen for.
///
/// Reusable: [reset] arms it again for the next run, so one signal can belong to
/// a long-lived engine rather than being threaded through every call.
class CancelSignal {
  bool _cancelled = false;

  /// Called in registration order when the signal fires. A [Set] rather than a
  /// list because the same teardown may be registered and dropped repeatedly
  /// over one run, and a leaked duplicate would abort the wrong transfer.
  final _listeners = <void Function()>{};

  bool get isCancelled => _cancelled;

  /// Fires every listener. Safe to call twice; the second call does nothing.
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    // Copied first: a listener is free to unregister itself as it runs, and
    // mutating the set mid-iteration would throw.
    for (final listener in [..._listeners]) {
      listener();
    }
    _listeners.clear();
  }

  /// Arms the signal for another run.
  void reset() {
    _cancelled = false;
    _listeners.clear();
  }

  /// Registers [teardown], returning the function that unregisters it.
  ///
  /// Callers are expected to unregister in a `finally`. Without that, a sync of
  /// seven hundred songs would leave seven hundred dead closures holding on to
  /// seven hundred finished sockets.
  ///
  /// Registering after the signal has already fired runs [teardown] at once,
  /// which is what makes "cancelled while the request was being opened" behave
  /// the same as "cancelled while the body was arriving".
  void Function() whenCancelled(void Function() teardown) {
    if (_cancelled) {
      teardown();
      return () {};
    }
    _listeners.add(teardown);
    return () => _listeners.remove(teardown);
  }
}

/// Thrown by work that stopped because it was asked to.
///
/// Deliberately its own type rather than one more error kind: everything else
/// that can end a transfer is a failure worth reporting, and this one is a
/// person pressing a button. Catching it separately is what stops "Sync
/// stopped." from being displayed as though something had gone wrong.
class SyncCancelledException implements Exception {
  const SyncCancelledException();

  @override
  String toString() => 'SyncCancelledException';
}
