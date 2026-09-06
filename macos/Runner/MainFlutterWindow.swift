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

    super.awakeFromNib()
  }
}
