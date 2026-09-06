import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  /// The size Swayve opens at the first time, matching Windows
  /// (`windows/runner/main.cpp`) and Linux (`gtk_window_set_default_size` in
  /// `linux/runner/my_application.cc`) rather than inventing a third answer.
  /// The three desktops are the same product and should not disagree about how
  /// big it is.
  private static let defaultSize = NSSize(width: 1360, height: 840)

  /// Below this the desktop shell stops being the thing it is.
  ///
  /// 900 is not arbitrary: it is `_expandedFrom` in
  /// `lib/design/tokens/app_breakpoints.dart`, the width at which the layout
  /// becomes `Breakpoint.expanded`. Narrower than that and the sidebar, the
  /// content region and the transport are competing for a phone's worth of
  /// room, which is a composition the desktop shell was never drawn for — and
  /// on a Mac, unlike a phone, the person can drag a window to any size they
  /// like unless told otherwise.
  private static let minimumSize = NSSize(width: 900, height: 600)

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    self.contentMinSize = Self.minimumSize

    // Let the app draw its own top edge.
    //
    // `fullSizeContentView` extends the content view up under the titlebar and
    // `titlebarAppearsTransparent` stops AppKit painting a bar over it, so the
    // canvas runs to the very top of the window the way Music.app's sidebar
    // does. The titlebar view itself is still there — which is what keeps the
    // top strip draggable — it is simply see-through, so no
    // `isMovableByWindowBackground` is needed and none is set: that would make
    // the whole window drag from anywhere, including from the middle of a
    // list.
    //
    // `titleVisibility` goes with it. The window has no title to show once the
    // app is drawing that region: leaving it visible puts the word "Swayve"
    // over the top bar's search control.
    self.styleMask.insert(.fullSizeContentView)
    self.titlebarAppearsTransparent = true
    self.titleVisibility = .hidden

    // Come back where you were left. `setFrameAutosaveName` is AppKit's own
    // window-restoration mechanism: it persists the frame under this key in
    // the app's defaults and reapplies it on the next launch, which is what
    // every native Mac app does and what its absence makes conspicuous.
    //
    // It is set *after* `setFrame` above so that a stored frame wins over the
    // nib's, and the default size is applied only when there is nothing
    // stored — that is, on a genuine first run. `setFrameAutosaveName` returns
    // false when the name is already in use, which is not a case that can
    // arise for a single-window app but is worth not silently ignoring.
    let hadStoredFrame = self.setFrameAutosaveName("SwayveMainWindow")
      && self.setFrameUsingName("SwayveMainWindow")
    if !hadStoredFrame {
      self.setContentSize(Self.defaultSize)
      self.center()
    }

    RegisterGeneratedPlugins(registry: flutterViewController)

    // After the chrome above is set, so the first measurement describes the
    // window the app actually got rather than the nib's.
    WindowChromeBridge.attach(
      to: self,
      messenger: flutterViewController.engine.binaryMessenger
    )

    // Swayve in Control Centre and on the media keys. Attached here, beside
    // the bridge above, because this is where the engine's messenger first
    // exists — and before Dart runs, which matters: `NativeNowPlayingRelay`
    // seeds native from its own constructor, and a handler installed after
    // that would miss the first snapshot and show nothing until the next
    // track change.
    MacNowPlayingBridge.attach(
      messenger: flutterViewController.engine.binaryMessenger
    )

    super.awakeFromNib()
  }
}

/// Tells Dart how much of the window AppKit is drawing over, now that
/// `MainFlutterWindow` has handed it the whole thing.
///
/// `fullSizeContentView` buys an unbroken window and charges for it: the app's
/// first 28pt are underneath a titlebar that is still there, still dragging
/// the window, and still holding three buttons Flutter cannot see. Every
/// full-window screen — the setup flow, the intro — would otherwise lay its
/// top-left content out beneath the traffic lights.
///
/// Both numbers are **measured, not assumed**, and that is the point of the
/// class rather than a detail of it. 28pt is the titlebar height today, and
/// the constant would be right until the first of: full screen, where AppKit
/// hides the titlebar entirely and any fixed inset becomes a dead band across
/// the top of the window; and whatever Apple does to window chrome next. Both
/// values fall out of AppKit's own geometry, so both are correct in states
/// nobody thought to enumerate:
///
/// * `titlebar` — `contentView.bounds.height` minus `contentLayoutRect.height`,
///   which is AppKit's own answer to "how much of the content view is spoken
///   for". Zero in full screen, without a special case for it.
/// * `trafficLights` — the right edge of the zoom button, the last of the
///   three. Zero when the buttons are hidden, which is again what full screen
///   does rather than something this class arranges.
///
/// Push *and* pull. Native publishes on every notification that can move
/// either number, and Dart asks once on startup, because neither alone is
/// enough: a push before the Dart handler is installed is dropped, and a
/// single pull would go stale the first time somebody entered full screen.
final class WindowChromeBridge: NSObject {
  static let channelName = "dev.seanmusic.music_sync/window_chrome"

  /// Held for the life of the process for the same reason
  /// `ReduceMotionBridge` holds itself: the channel keeps only a weak
  /// reference back, so without this the bridge is deallocated as soon as
  /// `attach` returns and the notifications go nowhere.
  private static var attached: WindowChromeBridge?

  private weak var window: NSWindow?
  private var channel: FlutterMethodChannel?

  static func attach(to window: NSWindow, messenger: FlutterBinaryMessenger) {
    let bridge = WindowChromeBridge()
    bridge.window = window

    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak bridge] call, result in
      switch call.method {
      case "read":
        result(bridge?.insets() ?? WindowChromeBridge.none)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    bridge.channel = channel
    bridge.observe(window)
    attached = bridge
  }

  /// What a window that is not there yet, or has no content view, is covering:
  /// nothing. Dart's own default, so the two halves agree about the state
  /// before the first measurement rather than only after it.
  private static let none: [String: Double] = ["titlebar": 0, "trafficLights": 0]

  private func insets() -> [String: Double] {
    guard let window, let contentView = window.contentView else { return Self.none }

    let titlebar = max(0, contentView.bounds.height - window.contentLayoutRect.height)

    // `.zoomButton` because it is the rightmost of the three, so its right
    // edge is the whole cluster's.
    //
    // Gated on there being a titlebar at all, and that gate is here because
    // running it proved the obvious test wrong. In full screen the buttons are
    // **not** hidden and their frames do not move: AppKit relocates the cluster
    // into the titlebar accessory that slides down with the menu bar rather
    // than taking it out of the window, so `isHidden` stays false and
    // `frame.maxX` still reads 69. Trusting that alone reserved room in a
    // window where nothing was overlaying anything.
    //
    // The honest question is not "do the buttons exist" but "is something
    // drawn over the app's own top-left corner", and `titlebar` is already the
    // answer to it. `isHidden` is kept as well, for the states nobody has
    // enumerated.
    let zoom = window.standardWindowButton(.zoomButton)
    let trafficLights = (titlebar == 0 || zoom == nil || zoom!.isHidden)
      ? 0
      : Double(zoom!.frame.maxX)

    return ["titlebar": Double(titlebar), "trafficLights": trafficLights]
  }

  private func observe(_ window: NSWindow) {
    // Resize covers the ordinary cases and the first half of a full-screen
    // transition; the two full-screen notifications cover the second half,
    // where the titlebar and the buttons settle *after* the window has
    // finished changing size. Publishing on resize alone reports the old
    // titlebar height for the frame that matters most.
    for name in [
      NSWindow.didResizeNotification,
      NSWindow.didEnterFullScreenNotification,
      NSWindow.didExitFullScreenNotification,
    ] {
      NotificationCenter.default.addObserver(
        self,
        selector: #selector(publish),
        name: name,
        object: window
      )
    }

    // The buttons are not laid out yet inside `awakeFromNib`, so measuring
    // here reports a zoom button at the origin. One turn of the runloop later
    // it is where it will stay.
    DispatchQueue.main.async { [weak self] in self?.publish() }
  }

  @objc private func publish() {
    channel?.invokeMethod("insets", arguments: insets())
  }
}
