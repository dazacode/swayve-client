import 'package:flutter/widgets.dart';

/// Fires [onReachedEnd] as the scroll position nears the bottom of [child].
///
/// Reading the scroll rather than putting a sentinel at the bottom of the
/// list. A sentinel only fires once it has been *built*, which means it has
/// to be reached — and the point of asking early is that it should not have
/// to be.
class WatchingScroll extends StatelessWidget {
  const WatchingScroll({
    required this.reachAhead,
    required this.onReachedEnd,
    required this.child,
    super.key,
  });

  /// How close to the end of the scroll extent counts as "reached".
  final double reachAhead;

  final VoidCallback onReachedEnd;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.metrics.axis == Axis.vertical &&
            notification.metrics.extentAfter < reachAhead) {
          onReachedEnd();
        }
        // False: this is being watched, not consumed. Returning true would
        // stop the notification here and take the scrollbar and the
        // overscroll glow with it.
        return false;
      },
      child: child,
    );
  }
}
