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
/// used for the transport control and the progress line only — the two places
/// it reads as Swayve's identity rather than as fighting the platform. The
/// buffering spinner counts as the transport control rather than as a third
/// place for the accent to appear: it stands exactly where the glyph was and
/// is the same control still thinking.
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
  /// `AppSizes.miniPlayerHeight` plus the room the artwork, the 44pt play
  /// target and the progress rail need around it.
  ///
  /// Four points taller than the strip `MiniPlayer` occupies in Dart, and the
  /// four are spent on air rather than on anything drawn. At 64 the artwork
  /// cleared the rail by four points at the bottom against ten at the top, so
  /// the cover sat visibly low in the platter and read as pressed against an
  /// edge it was nearly touching. See [rowInsets] for where that asymmetry
  /// came from; this is the half of the fix that does not involve shrinking
  /// anything.
  static let contentHeight: CGFloat = 68

  private static let artworkSide: CGFloat = 44

  /// The one horizontal figure the row is built from: the artwork's inset from
  /// the leading edge, the gap either side of the text, and the progress
  /// rail's own inset.
  ///
  /// One number rather than three, because the alternative is what this
  /// replaced and it did not look distributed — it looked stretched. The
  /// transport is a 44 point tap target around a glyph of [glyphPointSize], so
  /// it carries about twelve points of *invisible* padding inside its own box.
  /// Stack spacing before it therefore lands on top of that padding rather
  /// than instead of it: ten points of spacing became a twenty-one point
  /// optical gap, against ten from the artwork to the text. So the button is
  /// given no spacing and no trailing margin of its own and its padding is
  /// allowed to be the gap — see [build], where `setCustomSpacing` does
  /// exactly that — which brings every optical gap in the row within a couple
  /// of points of this figure.
  private static let gutter: CGFloat = 12

  /// The row's own margins. The bottom one clears the progress rail, so the
  /// artwork is centred in the space actually available to it rather than in
  /// the whole platter with a rail drawn across the bottom of it.
  private static let rowInsets = NSDirectionalEdgeInsets(
    top: 0, leading: gutter, bottom: 6, trailing: 0
  )

  /// The transport glyph's size, where this was 22 at medium weight.
  ///
  /// The transport is a secondary control inside persistent chrome and it was
  /// not reading as one. `pause.fill` is two solid bars: at 22 points of
  /// medium, filled, in a saturated accent, it carried more weight than the
  /// title beside it and became the first thing the eye found in a bar whose
  /// subject is the record. Two points and a weight step is most of that back,
  /// and none of it touches the 44 point target the thumb is aiming at — which
  /// is the distinction the strip was failing to draw. The *target* has to
  /// stay finger-sized. The *mark* does not.
  private static let glyphPointSize: CGFloat = 20

  /// Built once. `apply` runs about once a second while a track plays, and
  /// there is nothing per-call about this.
  private static let glyphConfiguration = UIImage.SymbolConfiguration(
    pointSize: glyphPointSize,
    weight: .regular
  )

  /// The title's own cut: `.subheadline`'s size in semibold, scaled through
  /// `UIFontMetrics` so Dynamic Type still moves it.
  ///
  /// `.preferredFont(forTextStyle: .subheadline)` alone is regular weight,
  /// which left the record and its maker separated by three points of size and
  /// a label colour and nothing else — at the distance a strip along the
  /// bottom edge is actually read from, that is two equal lines. Weight is the
  /// distinction that survives being glanced at.
  ///
  /// Computed rather than stored, unlike [glyphConfiguration]: a scaled font
  /// held in a `static let` is resolved once for whatever text size the app
  /// happened to launch at, and this is asked for once per view.
  ///
  /// ## Why a strip of chrome caps Dynamic Type where a screen must not
  ///
  /// This is a fixed-height platter. Everything else in the app grows without
  /// limit — the full player, the library, every list — because a screen that
  /// grows can scroll, and somebody who has asked the system for larger text
  /// has asked every one of those for larger text. A sixty-eight point bar
  /// cannot grow. Past a point the two lines stop fitting beside a 44 point
  /// cover, and what "respecting the setting" produces there is not larger
  /// text but *clipped* text, a cover squeezed against both edges, and a
  /// component that reads as stuffed into its own container. Uncapped, at an
  /// accessibility size, `.subheadline` alone passes twenty-five points and
  /// the pair outgrow the platter between them.
  ///
  /// So the cap is not a refusal of the setting; it is a statement about where
  /// the setting is honoured. The mini player is one tap from the full Now
  /// Playing screen, which scales the same two facts as far as anybody asks
  /// for. Chrome says what is playing at a glance. The screen behind it is
  /// where it is read.
  ///
  /// Both ceilings sit a little over one step above their base, so every
  /// ordinary larger-text setting still moves the type and only the
  /// accessibility sizes meet the limit.
  private static var titleFont: UIFont {
    UIFontMetrics(forTextStyle: .subheadline).scaledFont(
      for: .systemFont(ofSize: 15, weight: .semibold),
      maximumPointSize: 19
    )
  }

  /// The artist's cut, capped for the reason [titleFont] is.
  ///
  /// `.footnote`'s own size, taken through `UIFontMetrics` rather than
  /// `.preferredFont(forTextStyle:)` purely so that the ceiling can be stated.
  /// The preferred-font call has nowhere to put one, and it was the line that
  /// let the second row of text grow until the column stood taller than the
  /// cover beside it.
  private static var artistFont: UIFont {
    UIFontMetrics(forTextStyle: .footnote).scaledFont(
      for: .systemFont(ofSize: 13),
      maximumPointSize: 16
    )
  }

  /// How long the transport glyph takes to swap — see [setGlyph]. Long enough
  /// to be seen, short enough that the button still answers a tap rather than
  /// acknowledging it afterwards.
  private static let glyphCrossfade: TimeInterval = 0.18

  /// The largest forward step the progress line will glide across rather than
  /// snap to. One second of a three-minute record is about half a percent;
  /// anything an order of magnitude past that is a seek or a new track, and a
  /// seek that slides is a line pretending the music is still where it was.
  private static let progressGlideLimit: Float = 0.05

  /// How far the card dims under a finger. Deep enough to be visible against
  /// Liquid Glass, which carries plenty of luminance variation of its own, and
  /// stopping short of the dim that would read as a disabled control.
  private static let pressedAlpha: CGFloat = 0.55

  /// Down faster than up. A press wants to be acknowledged as quickly as the
  /// finger lands; the release is the half that should look unhurried.
  private static let pressDownDuration: TimeInterval = 0.08
  private static let pressUpDuration: TimeInterval = 0.22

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

  /// The title and artist column, held as a property rather than built as a
  /// local in [build] so [setCardPressed] can dim exactly what a press on
  /// [cardButton] is about — the record — and leave the transport at full
  /// strength beside it. Dimming the whole row would say the play button was
  /// being pressed too, which is the one thing the card deliberately is not.
  private let textColumn = UIStackView()

  /// The symbol name currently in [playPauseButton], so its cross-dissolve
  /// runs on a real change and not on every position tick. `nil` is a value
  /// this holds rather than an absence: buffering resolves to no glyph at all.
  private var glyphName: String?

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
    // Covers arrive at whatever size their source published, and a 1400pt
    // sleeve landing in a 44pt square is the ordinary case rather than the
    // exception. The default filter aliases fine detail badly at that ratio —
    // a sleeve with type on it shimmers as the row redraws. Trilinear costs
    // one mipmap and is the difference between a small sleeve and a noisy one.
    artworkView.layer.minificationFilter = .trilinear

    titleLabel.font = Self.titleFont
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.numberOfLines = 1

    // `.footnote` rather than the `.caption1` this held. Caption is the size
    // the system uses for text that annotates something else; the artist is
    // not an annotation on the title, it is the second half of what is
    // playing, and a single step down from the title says that where two
    // steps said it was a footnote to it.
    artistLabel.font = Self.artistFont
    artistLabel.adjustsFontForContentSizeCategory = true
    artistLabel.textColor = .secondaryLabel
    artistLabel.lineBreakMode = .byTruncatingTail
    artistLabel.numberOfLines = 1

    // Both labels sit inside a fixed-width column that the title can be longer
    // than, so they must be willing to be squeezed rather than pushing the
    // play button off the end.
    for label in [titleLabel, artistLabel] {
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      label.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    playPauseButton.tintColor = .label
    playPauseButton.addTarget(self, action: #selector(playPausePressed), for: .touchUpInside)
    playPauseButton.accessibilityLabel = NSLocalizedString(
      "Play",
      comment: "Accessibility label for the play control"
    )
    playPauseButton.accessibilityIdentifier = "mini-player-play-pause"
    playPauseButton.showsLargeContentViewer = true
    playPauseButton.largeContentTitle = NSLocalizedString(
      "Play",
      comment: "Large Content Viewer title for the play control"
    )

    spinner.hidesWhenStopped = true
    spinner.color = .secondaryLabel

    // A faint rail behind the fill, where this used to leave the track clear.
    // With nothing behind it the accent segment floats with no extent to
    // measure itself against and reads as a stray mark along the bottom edge;
    // with a rail the same two points of height say how far through a record
    // you are. `.quaternaryLabel` is the system's own faintest fill, which is
    // as much rail as chrome this size can carry.
    progressView.trackTintColor = .quaternaryLabel
    progressView.progressTintColor = .tertiaryLabel
    // Hidden until a duration is actually known. A progress line pinned at
    // zero for a live stream is a worse answer than no line at all.
    progressView.isHidden = true

    textColumn.axis = .vertical
    textColumn.alignment = .leading
    // Two rather than one. A single point set the title on top of the artist
    // with no gap at all at default text size, which reads as one wrapped line
    // rather than two facts; two is still tight enough that they stay a pair.
    textColumn.spacing = 2
    textColumn.addArrangedSubview(titleLabel)
    textColumn.addArrangedSubview(artistLabel)

    let row = UIStackView(
      arrangedSubviews: [artworkView, textColumn, playPauseButton]
    )
    row.axis = .horizontal
    row.alignment = .center
    row.spacing = Self.gutter
    row.isLayoutMarginsRelativeArrangement = true
    row.directionalLayoutMargins = Self.rowInsets
    // Nothing between the text and the transport, because the transport is
    // already carrying its own gap inside its box — see [gutter]. This is the
    // line that stops the row reading as stretched at its trailing end.
    row.setCustomSpacing(0, after: textColumn)
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)

    // Above `row` in z-order so it takes the touch, and stopping short of the
    // play button so that keeps its own.
    cardButton.translatesAutoresizingMaskIntoConstraints = false
    cardButton.addTarget(self, action: #selector(cardPressed), for: .touchUpInside)
    cardButton.accessibilityIdentifier = "mini-player-now-playing"
    cardButton.showsLargeContentViewer = true
    // A `.custom` button with no title, no image and no background has no
    // press appearance of its own, so until this the largest tap target in the
    // app answered a finger with nothing at all — the full player simply
    // arrived, and a tap that missed looked identical to one that landed.
    // Both edges of the drag are wired, so sliding a thumb off the card and
    // back tracks the same way every other iOS control does.
    cardButton.addTarget(
      self,
      action: #selector(cardPressDown),
      for: [.touchDown, .touchDragEnter]
    )
    cardButton.addTarget(
      self,
      action: #selector(cardPressUp),
      for: [.touchUpInside, .touchUpOutside, .touchDragExit, .touchCancel]
    )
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

      progressView.leadingAnchor.constraint(
        equalTo: leadingAnchor,
        constant: Self.gutter
      ),
      progressView.trailingAnchor.constraint(
        equalTo: trailingAnchor,
        constant: -Self.gutter
      ),
      progressView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
      progressView.heightAnchor.constraint(equalToConstant: 2),
    ])

    // Two elements, not five: the card reads as one thing ("Talk About It,
    // Nine Vicious") and the play button as another, rather than VoiceOver
    // walking an image, two label fragments and a progress bar as unrelated
    // items. The artwork and labels are silenced individually below and in
    // `build`; `cardButton`'s own label is rewritten in `apply` as the track
    // changes.
    cardButton.accessibilityHint = NSLocalizedString(
      "Opens the full player",
      comment: "Accessibility hint for the mini-player card"
    )
    titleLabel.isAccessibilityElement = false
    artistLabel.isAccessibilityElement = false
    progressView.isAccessibilityElement = false
    accessibilityIdentifier = "mini-player"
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
    let glyph: String? = state.isBuffering
      ? nil
      : (state.isPlaying ? "pause.fill" : "play.fill")
    setGlyph(glyph)
    playPauseButton.accessibilityLabel = NSLocalizedString(
      state.isPlaying ? "Pause" : "Play",
      comment: "Accessibility label for the play or pause control"
    )
    playPauseButton.accessibilityValue = state.isBuffering
      ? NSLocalizedString("Loading", comment: "Accessibility value while playback is buffering")
      : nil
    playPauseButton.largeContentTitle = playPauseButton.accessibilityLabel
    if state.isBuffering {
      spinner.startAnimating()
    } else {
      spinner.stopAnimating()
    }

    // The transport stays on the accent, not on the full player's ink, and
    // that is the one place these two surfaces are right to differ. `AccentPalette`
    // proves the accent against the app's own canvas; `PosterPalette` proves
    // ink against the record's field. This accessory has no field — it is
    // clear over the system's tab-accessory material — so ink would be a
    // colour proven against a ground that is not underneath it, and a
    // near-black ink from a pale cover would vanish into that material in
    // dark mode.
    if let accent = state.accentColor {
      playPauseButton.tintColor = accent
      spinner.color = accent
      progressView.progressTintColor = accent.withAlphaComponent(0.85)
    } else {
      playPauseButton.tintColor = .label
      spinner.color = .secondaryLabel
      progressView.progressTintColor = .tertiaryLabel
    }

    // What the two surfaces *should* share is the record's ground. The square
    // here is the same cover the full player opens onto, and the colour
    // behind it while that cover loads — or forever, for a track that has
    // none — was a flat system fill that belongs to no record at all. The
    // field is the colour the full player is about to paint the whole screen
    // with, so the swipe up from here now starts and ends in the same
    // atmosphere instead of cutting from grey to the record.
    artworkView.backgroundColor = state.fieldColor ?? .tertiarySystemFill

    if state.duration > 0 {
      progressView.isHidden = false
      let target = Float(min(1, max(0, state.position / state.duration)))
      // Position reaches here about once a second — `NativeNowPlayingRelay`
      // samples it that hard on the way out, because ten channel round trips a
      // second for a two-point line is traffic spent on nothing. Assigning it
      // outright steps the line forward in visible jumps at that rate; gliding
      // the step covers the gap the sampler leaves.
      //
      // Only a small *forward* move glides. A seek, a track change and a
      // restart all land as large or backward jumps, and a line that slides
      // into those is a line insisting the music is still where it was.
      let step = target - progressView.progress
      let advancing = step > 0 && step < Self.progressGlideLimit
      progressView.setProgress(
        target,
        animated: advancing && !UIAccessibility.isReduceMotionEnabled
      )
    } else {
      progressView.isHidden = true
    }

    let title = state.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let artist = state.artist.trimmingCharacters(in: .whitespacesAndNewlines)
    if title.isEmpty && artist.isEmpty {
      cardButton.accessibilityLabel = NSLocalizedString(
        "Now Playing",
        comment: "Accessibility label when track metadata is unavailable"
      )
    } else if artist.isEmpty {
      cardButton.accessibilityLabel = title
    } else if title.isEmpty {
      cardButton.accessibilityLabel = artist
    } else {
      cardButton.accessibilityLabel = "\(title), \(artist)"
    }
    cardButton.largeContentTitle = cardButton.accessibilityLabel
    if state.duration > 0 {
      let percentage = Int(min(100, max(0, state.position / state.duration * 100)).rounded())
      cardButton.accessibilityValue = String.localizedStringWithFormat(
        NSLocalizedString("%d percent played", comment: "Mini-player playback progress"),
        percentage
      )
    } else {
      cardButton.accessibilityValue = nil
    }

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

  /// Puts `name`'s symbol in the transport button, cross-dissolving when the
  /// glyph genuinely changed.
  ///
  /// The guard on [glyphName] is not an optimisation. `apply` runs on every
  /// relayed update, position ticks included, so an unguarded transition would
  /// dissolve the same glyph into itself once a second — a button that shimmers
  /// while nothing at all is happening.
  ///
  /// The dissolve earns its place because play and pause are near-identical
  /// silhouettes at this size: two shapes of the same weight in the same box,
  /// told
  /// apart by a notch. A hard swap between them is genuinely easy to miss on a
  /// target the thumb is already covering, and the motion is what says the tap
  /// was the thing that changed it. The first glyph of a session is not
  /// animated — there is nothing for it to have come from — and Reduce Motion
  /// takes the swap straight, matching what `ReduceMotionBridge` already
  /// promises the Dart side.
  private func setGlyph(_ name: String?) {
    guard name != glyphName else { return }
    let replacing = glyphName != nil
    glyphName = name

    var image: UIImage?
    if let name {
      image = UIImage(systemName: name, withConfiguration: Self.glyphConfiguration)
    }
    let paint = { self.playPauseButton.setImage(image, for: .normal) }

    guard replacing, !UIAccessibility.isReduceMotionEnabled else {
      paint()
      return
    }
    UIView.transition(
      with: playPauseButton,
      duration: Self.glyphCrossfade,
      options: [.transitionCrossDissolve, .allowUserInteraction],
      animations: paint
    )
  }

  /// The card's press appearance — the record dimming under a finger.
  ///
  /// `.beginFromCurrentState` is what makes a fast double-tap look like two
  /// presses rather than one long one: without it the second press down starts
  /// from wherever the first release *would* have finished, not from the alpha
  /// actually on screen. `.allowUserInteraction` keeps the play button live
  /// while the dim is running, which matters because the two controls sit a few
  /// points apart.
  private func setCardPressed(_ pressed: Bool) {
    let alpha: CGFloat = pressed ? Self.pressedAlpha : 1
    guard !UIAccessibility.isReduceMotionEnabled else {
      artworkView.alpha = alpha
      textColumn.alpha = alpha
      return
    }
    UIView.animate(
      withDuration: pressed ? Self.pressDownDuration : Self.pressUpDuration,
      delay: 0,
      options: [.beginFromCurrentState, .allowUserInteraction],
      animations: {
        self.artworkView.alpha = alpha
        self.textColumn.alpha = alpha
      }
    )
  }

  @objc private func cardPressDown() {
    setCardPressed(true)
  }

  @objc private func cardPressUp() {
    setCardPressed(false)
  }

  @objc private func cardPressed() {
    onCardTapped?()
  }

  @objc private func playPausePressed() {
    impact.impactOccurred()
    onPlayPauseTapped?()
  }
}
