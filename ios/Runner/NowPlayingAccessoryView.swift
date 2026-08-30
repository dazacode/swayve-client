import UIKit

/// The mini player, drawn in UIKit, as the content of iOS 26's
/// `UITabAccessory`.
///
/// ## Why this is Swift and not a second Flutter engine
///
/// It used to be one. `SceneDelegate` spawned a whole second `FlutterEngine`
/// on a separate `accessoryMain` entrypoint purely to draw this strip, because
/// iOS Flutter cannot render two simultaneously-visible surfaces from one
/// engine and the app's one real surface was already spoken for. That second
/// engine is what made the accessory's `FlutterViewController` need a parent —
/// a `FlutterViewController` only starts producing frames from its own
/// `viewWillAppear`/`viewDidAppear`, and UIKit only sends those to a
/// controller inside a view-controller hierarchy — and the parent it was given
/// was the `UITabBarController` itself:
///
/// ```swift
/// tabBarController.addChild(accessoryVC)   // <- the bug
/// ```
///
/// `UITabBarController`'s `viewControllers` array *is* its `children`. Calling
/// `addChild` on one does not quietly park a controller off to the side; it
/// appends a fifth tab. That single line produced every symptom at once: a
/// fifth, empty, fully selectable region on the right of the bar, and — since
/// UIKit only sends appearance callbacks to the *selected* tab, which this
/// never was — an accessory whose Flutter engine was never asked for a frame,
/// leaving the sixty-four point glass container on screen and completely
/// blank.
///
/// A `UIView` has no such lifecycle. Handing this class to
/// `UITabAccessory(contentView:)` needs no parent controller, no second
/// engine, no second isolate, and no appearance plumbing — it draws the
/// instant it has state. The whole class of bug is gone rather than worked
/// around, which is why this went native rather than being re-parented.
///
/// ## What this deliberately does not draw
///
/// No background, no blur, no corner radius, no shadow. `UITabAccessory`
/// supplies the Liquid Glass platter this sits inside, and painting a card of
/// our own in here would be a second, worse material stacked on the real one.
/// Colours are `.label`/`.secondaryLabel` so the accessory tracks the system's
/// own vibrancy the way Apple's do; the app's accent, when one is known, is
/// used for the play button's tint and the progress line only — the two places
/// it reads as Swayve's identity rather than as fighting the platform.
///
/// Height is carried as a real `intrinsicContentSize` because
/// `UITabAccessory` puts its content into an Auto Layout hierarchy and asks
/// it how tall it is. Width comes from the accessory, which is the one
/// participant that knows it.
///
/// Carries no `@available(iOS 26.0, *)`, matching `ChromeCoordinator` and the
/// two bridges: nothing in this class's body touches an iOS-26-only API —
/// `UIImageView`, `UILabel`, `UIButton` and `UIProgressView` all long predate
/// it — only the *reason* it exists is 26-only. Gating it would also make it
/// unstorable in `SceneDelegate`'s own ungated property, which is where it
/// actually has to live.
final class NowPlayingAccessoryView: UIView {
  /// Matches `AppSizes.miniPlayerHeight` plus the room the artwork and the
  /// 44pt play target need around it — the same strip `MiniPlayer` occupies
  /// on the platforms that still draw it in Dart.
  static let contentHeight: CGFloat = 64

  private static let artworkSide: CGFloat = 44

  /// Built once. `apply` runs about once a second while a track plays, and
  /// there is nothing per-call about this.
  private static let glyphConfiguration = UIImage.SymbolConfiguration(
    pointSize: 22,
    weight: .medium
  )

  /// Tapping anywhere that isn't the play button opens the full Now Playing
  /// screen; the button toggles playback. Both travel back to the real
  /// `PlayerController` through `NativeNowPlayingBridge` — nothing here acts
  /// on playback locally, because nothing here knows anything about playback.
  var onCardTapped: (() -> Void)?
  var onPlayPauseTapped: (() -> Void)?

  /// The tap target for "open the full player": a real, transparent
  /// `UIButton` spanning the artwork and text rather than a
  /// `UITapGestureRecognizer` on the whole view.
  ///
  /// The gesture version was simpler and inaccessible. A tap recognizer is
  /// invisible to VoiceOver — the only way to expose it is to make the whole
  /// accessory one accessibility element, which then hides the play button
  /// inside it, and the obvious repair (listing `self` and the button in
  /// `accessibilityElements`) is a view containing itself, which UIKit treats
  /// as a cycle. Two real buttons need none of that: VoiceOver finds both on
  /// its own, `accessibilityActivate()` works because there is something real
  /// to activate, and Full Keyboard Access and Switch Control get the same
  /// treatment for free.
  private let cardButton = UIButton(type: .custom)

  private let artworkView = UIImageView()
  private let titleLabel = UILabel()
  private let artistLabel = UILabel()
  private let playPauseButton = UIButton(type: .system)
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let progressView = UIProgressView(progressViewStyle: .bar)

  /// Which artwork the view is currently showing or fetching, so a decode or
  /// download that finishes after the track already changed is dropped instead
  /// of painting the cover of something that is no longer playing. The same
  /// guard `AccentController._generation` exists for on the Dart side.
  private var artworkToken: String?

  /// The play/pause haptic. Held rather than created per tap: a freshly
  /// constructed generator has to spin the Taptic Engine up before it can
  /// fire, which is exactly the latency that makes a tap feel unacknowledged.
  private let impact = UIImpactFeedbackGenerator(style: .light)

  override init(frame: CGRect) {
    super.init(frame: frame)
    build()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: Self.contentHeight)
  }

  private func build() {
    backgroundColor = .clear

    artworkView.contentMode = .scaleAspectFill
    artworkView.clipsToBounds = true
    artworkView.layer.cornerRadius = 8
    artworkView.layer.cornerCurve = .continuous
    // Visible before any artwork arrives, and for tracks that simply have
    // none — an empty square reads as a failed image, a filled one reads as a
    // record with no cover.
    artworkView.backgroundColor = .tertiarySystemFill
    artworkView.tintColor = .secondaryLabel
    artworkView.isAccessibilityElement = false

    titleLabel.font = .preferredFont(forTextStyle: .subheadline)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.lineBreakMode = .byTruncatingTail

    artistLabel.font = .preferredFont(forTextStyle: .caption1)
    artistLabel.adjustsFontForContentSizeCategory = true
    artistLabel.textColor = .secondaryLabel
    artistLabel.lineBreakMode = .byTruncatingTail

    // Both labels sit inside a fixed-width column that the title can be longer
    // than, so they must be willing to be squeezed rather than pushing the
    // play button off the end.
    for label in [titleLabel, artistLabel] {
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      label.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    playPauseButton.tintColor = .label
    playPauseButton.addTarget(self, action: #selector(playPausePressed), for: .touchUpInside)
    playPauseButton.accessibilityLabel = "Play"

    spinner.hidesWhenStopped = true
    spinner.color = .secondaryLabel

    progressView.trackTintColor = .clear
    progressView.progressTintColor = .tertiaryLabel
    // Hidden until a duration is actually known. A progress line pinned at
    // zero for a live stream is a worse answer than no line at all.
    progressView.isHidden = true

    let text = UIStackView(arrangedSubviews: [titleLabel, artistLabel])
    text.axis = .vertical
    text.alignment = .leading
    text.spacing = 1

    let row = UIStackView(arrangedSubviews: [artworkView, text, playPauseButton])
    row.axis = .horizontal
    row.alignment = .center
    row.spacing = 10
    row.isLayoutMarginsRelativeArrangement = true
    row.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: 0, leading: 10, bottom: 0, trailing: 6
    )
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)

    // Above `row` in z-order so it takes the touch, and stopping short of the
    // play button so that keeps its own.
    cardButton.translatesAutoresizingMaskIntoConstraints = false
    cardButton.addTarget(self, action: #selector(cardPressed), for: .touchUpInside)
    addSubview(cardButton)

    spinner.translatesAutoresizingMaskIntoConstraints = false
    addSubview(spinner)

    progressView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(progressView)

    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor),
      row.trailingAnchor.constraint(equalTo: trailingAnchor),
      row.topAnchor.constraint(equalTo: topAnchor),
      row.bottomAnchor.constraint(equalTo: bottomAnchor),

      cardButton.leadingAnchor.constraint(equalTo: leadingAnchor),
      cardButton.trailingAnchor.constraint(equalTo: playPauseButton.leadingAnchor),
      cardButton.topAnchor.constraint(equalTo: topAnchor),
      cardButton.bottomAnchor.constraint(equalTo: bottomAnchor),

      artworkView.widthAnchor.constraint(equalToConstant: Self.artworkSide),
      artworkView.heightAnchor.constraint(equalToConstant: Self.artworkSide),

      playPauseButton.widthAnchor.constraint(equalToConstant: 44),
      playPauseButton.heightAnchor.constraint(equalToConstant: 44),

      spinner.centerXAnchor.constraint(equalTo: playPauseButton.centerXAnchor),
      spinner.centerYAnchor.constraint(equalTo: playPauseButton.centerYAnchor),

      progressView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      progressView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
      progressView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
      progressView.heightAnchor.constraint(equalToConstant: 2),
    ])

    // Two elements, not five: the card reads as one thing ("Talk About It,
    // Nine Vicious") and the play button as another, rather than VoiceOver
    // walking an image, two label fragments and a progress bar as unrelated
    // items. The artwork and labels are silenced individually below and in
    // `build`; `cardButton`'s own label is rewritten in `apply` as the track
    // changes.
    cardButton.accessibilityHint = "Opens the full player"
    titleLabel.isAccessibilityElement = false
    artistLabel.isAccessibilityElement = false
    progressView.isAccessibilityElement = false
  }

  /// Paints `state`. Called on every relayed update, which is once per
  /// `PlayerController` notification — including position ticks — so
  /// everything here has to be cheap and idempotent. The one expensive thing,
  /// decoding artwork, guards itself on [artworkToken] and does no work at all
  /// while the cover is unchanged.
  func apply(_ state: NowPlayingState) {
    titleLabel.text = state.title
    artistLabel.text = state.artist
    artistLabel.isHidden = state.artist.isEmpty

    // Buffering swaps the glyph for a spinner rather than showing both: a
    // spinner beside a play button invites a second tap on a control that is
    // already working on the first one.
    //
    // The glyph goes, the *button* stays. Hiding the button itself would take
    // it out of `row`'s arrangement, collapsing the 44pt slot and letting
    // `cardButton` — which is pinned to this button's leading edge — slide
    // across underneath the spinner, so a tap meant for the transport would
    // open the full player instead. It also stays enabled: stopping a track
    // that is still buffering is a thing people legitimately want to do.
    playPauseButton.setImage(
      state.isBuffering
        ? nil
        : UIImage(
            systemName: state.isPlaying ? "pause.fill" : "play.fill",
            withConfiguration: Self.glyphConfiguration
          ),
      for: .normal
    )
    playPauseButton.accessibilityLabel = state.isPlaying ? "Pause" : "Play"
    if state.isBuffering {
      spinner.startAnimating()
    } else {
      spinner.stopAnimating()
    }

    if let accent = state.accentColor {
      playPauseButton.tintColor = accent
      progressView.progressTintColor = accent.withAlphaComponent(0.85)
    } else {
      playPauseButton.tintColor = .label
      progressView.progressTintColor = .tertiaryLabel
    }

    if state.duration > 0 {
      progressView.isHidden = false
      progressView.progress = Float(min(1, max(0, state.position / state.duration)))
    } else {
      progressView.isHidden = true
    }

    cardButton.accessibilityLabel = state.artist.isEmpty
      ? state.title
      : "\(state.title), \(state.artist)"

    loadArtwork(state.artworkPath)
  }

  /// Resolves `path` to an image, from disk or over the network, and only
  /// paints it if the track it belongs to is still the one playing.
  ///
  /// Both shapes are handled because both occur: locally-synced records carry
  /// a real file path (the same one `PlayerController` hands
  /// `MediaItem.artUri` as a `file:` URL), while a plugin's streaming rows
  /// carry whatever cover URL that service published. Guessing one and
  /// treating the other as a decode failure would leave half the library with
  /// a blank square.
  private func loadArtwork(_ path: String?) {
    guard let path, !path.isEmpty else {
      artworkToken = nil
      showPlaceholder()
      return
    }
    guard path != artworkToken else { return }
    artworkToken = path

    // Placeholder first, before anything is loaded, and this is load-bearing
    // rather than tidy. A failed load leaves whatever was already in the image
    // view, so without this the accessory keeps showing the *previous* track's
    // cover next to the new track's title — which reads as the app having got
    // the song wrong rather than as a missing file. It is not a rare path
    // either: the plugin artwork cache is currently full of entries whose
    // files are gone (`PathNotFoundException` in the artwork log), so on a
    // streaming queue this is the common case, not the edge case.
    showPlaceholder()

    if let url = URL(string: path), let scheme = url.scheme,
       scheme == "http" || scheme == "https" {
      URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
        guard let data, let image = UIImage(data: data) else { return }
        DispatchQueue.main.async {
          // The track can have changed while this was in flight.
          guard let self, self.artworkToken == path else { return }
          self.show(image)
        }
      }.resume()
      return
    }

    let file = path.hasPrefix("file://") ? (URL(string: path)?.path ?? path) : path
    // Off the main thread: a full-size cover decode is tens of milliseconds,
    // and this runs on the same notification that carries position ticks.
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let image = UIImage(contentsOfFile: file) else { return }
      DispatchQueue.main.async {
        guard let self, self.artworkToken == path else { return }
        self.show(image)
      }
    }
  }

  private func showPlaceholder() {
    artworkView.contentMode = .center
    artworkView.image = UIImage(systemName: "music.note")
  }

  private func show(_ image: UIImage) {
    artworkView.contentMode = .scaleAspectFill
    artworkView.image = image
  }

  @objc private func cardPressed() {
    onCardTapped?()
  }

  @objc private func playPausePressed() {
    impact.impactOccurred()
    onPlayPauseTapped?()
  }
}
