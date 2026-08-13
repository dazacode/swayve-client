import Foundation

#if canImport(ActivityKit)
import ActivityKit

/// The shape of the sync Live Activity, shared by the app and the widget.
///
/// A Live Activity works by both halves agreeing on one Codable type: the app
/// hands ActivityKit a `ContentState`, and the widget extension — a separate
/// process, built as a separate binary — decodes it and draws. They must agree
/// exactly, so this file is compiled into both targets rather than duplicated.
/// For a payload this small that is the whole of what a shared framework would
/// have bought, without adding another embedded binary to a build that already
/// carries Flutter's.
///
/// Everything here is marked available from 16.2 because the Runner target
/// still deploys to iOS 13. Nothing in this file is referenced without an
/// `#available` check on that side, so a phone too old for Live Activities
/// never touches it.
@available(iOS 16.2, *)
struct SyncActivityAttributes: ActivityAttributes {
  /// Everything about a sync that changes while it runs.
  struct ContentState: Codable, Hashable {
    /// What the sync is doing, as one of the constants below.
    ///
    /// A string rather than an enum with a synthesised representation, because
    /// the app and the extension are separately compiled binaries that a
    /// sideloading tool may well have assembled from different builds. An
    /// unrecognised string renders as "paused", which is both the safe answer
    /// and usually the true one; a mismatched enum would fail to decode and
    /// take the whole activity with it.
    var phase: String

    /// Songs that have landed, counted across the whole run — a sync resumed
    /// three times still reads as one job.
    var completed: Int

    /// Songs the run set out to fetch.
    var total: Int

    /// The song transferring right now. One is enough: a lock screen is not
    /// the place to publish somebody's record collection.
    var title: String
    var artist: String

    /// How far through the current file, 0 to 1, so the bar moves during the
    /// minute a large FLAC takes rather than sitting still between songs.
    var fileProgress: Double

    /// Songs that could not be transferred, mentioned only at the end.
    var failures: Int

    static let running = "running"
    static let paused = "paused"
    static let finished = "finished"

    var isRunning: Bool { phase == ContentState.running }
    var isFinished: Bool { phase == ContentState.finished }

    /// How many songs are still to come.
    var remaining: Int { max(total - completed, 0) }

    /// Progress across the whole run, including the file in flight.
    var fraction: Double {
      guard total > 0 else { return 0 }
      let partial = isRunning ? min(max(fileProgress, 0), 1) : 0
      return min(max((Double(completed) + partial) / Double(total), 0), 1)
    }

    /// The song line, folded down to whatever is actually known.
    var song: String {
      let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
      let by = artist.trimmingCharacters(in: .whitespacesAndNewlines)
      if name.isEmpty { return by }
      if by.isEmpty { return name }
      return "\(name) — \(by)"
    }
  }
}
#endif
