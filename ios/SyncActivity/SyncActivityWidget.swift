import ActivityKit
import SwiftUI
import WidgetKit

/// The sync's progress as it appears outside the app.
///
/// Three states, and only three, because only three are true: songs are
/// arriving, the sync is paused and waiting for the app to be opened again, or
/// it has finished. There is deliberately no "downloading in the background"
/// — iOS suspends this app within seconds of it leaving the screen, and the
/// sync is stopped on the way out precisely so that nothing is lost. Saying
/// otherwise here would be the one thing a progress display must never do.
@main
struct SyncActivityBundle: WidgetBundle {
  var body: some Widget {
    SyncProgressActivity()
  }
}

struct SyncProgressActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: SyncActivityAttributes.self) { context in
      LockScreenView(copy: SyncCopy(state: context.state, stale: context.isStale))
        .activityBackgroundTint(SyncPalette.background)
        .activitySystemActionForegroundColor(SyncPalette.accent)
    } dynamicIsland: { context in
      let copy = SyncCopy(state: context.state, stale: context.isStale)

      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Image(systemName: copy.symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundColor(copy.tint)
        }
        DynamicIslandExpandedRegion(.trailing) {
          Text(copy.counter)
            .font(.system(size: 13, weight: .medium))
            .monospacedDigit()
            .foregroundColor(SyncPalette.secondary)
        }
        DynamicIslandExpandedRegion(.bottom) {
          VStack(alignment: .leading, spacing: 6) {
            Text(copy.headline)
              .font(.system(size: 15, weight: .semibold))
              .foregroundColor(SyncPalette.primary)
            Text(copy.detail)
              .font(.system(size: 13))
              .foregroundColor(SyncPalette.secondary)
              .lineLimit(2)
            if copy.showsProgress {
              ProgressView(value: copy.fraction)
                .progressViewStyle(.linear)
                .tint(copy.tint)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      } compactLeading: {
        // Sized explicitly. Left to itself a symbol in the compact pill takes
        // the body size it inherits, which is larger than the space beside the
        // camera and gets clipped rather than scaled.
        Image(systemName: copy.symbol)
          .font(.system(size: 14, weight: .semibold))
          .foregroundColor(copy.tint)
      } compactTrailing: {
        Text(copy.compact)
          .font(.system(size: 13, weight: .medium))
          .monospacedDigit()
          .lineLimit(1)
          .foregroundColor(copy.tint)
      } minimal: {
        Image(systemName: copy.symbol)
          .font(.system(size: 14, weight: .semibold))
          .foregroundColor(copy.tint)
      }
    }
  }
}

// MARK: - Lock screen

private struct LockScreenView: View {
  let copy: SyncCopy

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: copy.symbol)
          .font(.system(size: 16, weight: .semibold))
          .foregroundColor(copy.tint)
          .frame(width: 20)

        VStack(alignment: .leading, spacing: 3) {
          Text(copy.headline)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(SyncPalette.primary)
          Text(copy.detail)
            .font(.system(size: 13))
            .foregroundColor(SyncPalette.secondary)
            .lineLimit(2)
        }

        Spacer(minLength: 8)

        Text(copy.counter)
          .font(.system(size: 13, weight: .medium))
          .monospacedDigit()
          .foregroundColor(SyncPalette.secondary)
      }

      if copy.showsProgress {
        ProgressView(value: copy.fraction)
          .progressViewStyle(.linear)
          .tint(copy.tint)
      }
    }
    .padding(16)
  }
}

// MARK: - Words and numbers

/// Everything the views need, worked out once.
///
/// Kept apart from the layout so that the lock screen and all three Dynamic
/// Island sizes say the same thing — a compact view that rounded differently
/// from the expanded one would look like a bug in the sync rather than in the
/// widget.
private struct SyncCopy {
  let headline: String
  let detail: String
  let counter: String
  let compact: String
  let symbol: String
  let tint: Color
  let fraction: Double
  let showsProgress: Bool

  init(state: SyncActivityAttributes.ContentState, stale: Bool) {
    fraction = state.fraction

    // A running state that has gone stale means the app was suspended before
    // it could say so. It is paused; nothing is being transferred. Rendering
    // it as still running would be a lie the widget is in a position to know
    // about, so it doesn't tell it.
    let running = state.isRunning && !stale

    if state.isFinished {
      let songs = state.completed == 1 ? "song" : "songs"
      headline = "Sync finished"
      detail = state.failures == 0
        ? "\(state.completed) \(songs) arrived."
        : "\(state.completed) \(songs) arrived, \(state.failures) could not be transferred."
      counter = "\(state.completed)"
      compact = "\(state.completed)"
      symbol = "checkmark.circle.fill"
      tint = SyncPalette.done
      showsProgress = false
      return
    }

    counter = state.total > 0 ? "\(state.completed) of \(state.total)" : "Music Sync"
    showsProgress = state.total > 0

    if running {
      headline = "Syncing music"
      detail = state.song.isEmpty ? "Transferring from your computer." : state.song
      compact = state.total > 0 ? "\(Int(state.fraction * 100))%" : "Syncing"
      symbol = "arrow.down.circle.fill"
      tint = SyncPalette.accent
      return
    }

    let songs = state.remaining == 1 ? "song" : "songs"
    headline = "Sync paused"
    detail = state.remaining > 0
      ? "\(state.remaining) \(songs) left — open Music Sync to continue."
      : "Open Music Sync to continue."
    // Never empty, and this is not a detail. The compact pill beside the camera
    // is two views wide: a symbol on the left and this on the right. A paused
    // sync used to put an empty string there, so the Dynamic Island appeared —
    // correctly, and on cue — showing a tiny icon and a blank space, which
    // reads as a broken widget rather than as a paused one. Whatever the state,
    // there is now something to read.
    // A bare number, because the pill is about forty points wide and a word
    // would be truncated into one. Beside a pause symbol, "682" reads as what
    // is left; with nothing left it falls back to what arrived.
    compact = state.remaining > 0 ? "\(state.remaining)" : "\(state.completed)"
    symbol = "pause.circle.fill"
    tint = SyncPalette.paused
  }
}

/// The app's own colours, spelled out rather than shared.
///
/// The widget is a separate binary and cannot reach into the Flutter side's
/// theme, so these are the values from `lib/app/theme/tokens.dart` written
/// again here. They are the only duplication in this feature, and the comment
/// is where anyone changing the palette finds out about it.
private enum SyncPalette {
  /// tokens.dart: canvas, #08080D
  static let background = Color(red: 0.031, green: 0.031, blue: 0.051)
  /// tokens.dart: textPrimary, #F4F4F8
  static let primary = Color(red: 0.957, green: 0.957, blue: 0.973)
  /// tokens.dart: textSecondary, #A3A3B2
  static let secondary = Color(red: 0.639, green: 0.639, blue: 0.698)
  /// tokens.dart: accent, #6C5CE7
  static let accent = Color(red: 0.424, green: 0.361, blue: 0.906)
  /// tokens.dart: accentLight, #8B7BF0 — the paused state reads as the same
  /// family as the running one, only quieter, because it is the same job.
  static let paused = Color(red: 0.545, green: 0.482, blue: 0.941)
  /// tokens.dart: success, #3ECF7E
  static let done = Color(red: 0.243, green: 0.812, blue: 0.494)
}
