import 'package:file_selector/file_selector.dart';
import 'package:cupertino_ui/cupertino_ui.dart'
    show cupertinoTextSelectionControls;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/theme/platform.dart';
import '../../core/diagnostics/log.dart';
import '../../core/diagnostics/log_event.dart';
import '../../core/models/artist_profile.dart';
import '../../core/models/collections.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/external_url.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';
import '../../desktop/metadata/artist_service.dart';
import '../../desktop/metadata/wikipedia.dart';

/// Saying who an artist is, on the computer that owns the library.
///
/// An artist has no row of their own anywhere — they are whatever the songs'
/// tags agree on — so this is the only screen in the app that creates a record
/// rather than correcting one. Nothing here touches a single audio file, and
/// nothing is fetched from the internet until it is asked for.
///
/// The credit block under the biography is not decoration and is not allowed to
/// be quiet: Wikipedia's prose is CC BY-SA and a Commons photograph carries
/// whatever terms its photographer chose, and both are given away on the
/// condition that they are named and linked. It is set at reading size, with
/// its links intact.
class ArtistEditorScreen extends StatefulWidget {
  const ArtistEditorScreen({required this.artistKey, super.key});

  final String artistKey;

  @override
  State<ArtistEditorScreen> createState() => _ArtistEditorScreenState();
}

class _ArtistEditorScreenState extends State<ArtistEditorScreen> {
  final _name = TextEditingController();
  final _biography = TextEditingController();
  final _query = TextEditingController();

  bool _loaded = false;
  bool _dirty = false;

  List<ArticleMatch> _matches = const [];
  bool _searched = false;

  @override
  void dispose() {
    _name.dispose();
    _biography.dispose();
    _query.dispose();
    super.dispose();
  }

  /// Fills the form from the library, once, and again after a lookup is
  /// applied. Deliberately not on every rebuild — that would fight the cursor.
  void _load(Artist artist) {
    _name.text = artist.name;
    _biography.text = artist.profile?.biography ?? '';
    if (_query.text.trim().isEmpty) _query.text = artist.name;
    _loaded = true;
  }

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryStore>();
    final artists = context.watch<ArtistProfileService>();
    final artist = library.artistByKey(widget.artistKey);

    if (artist == null) {
      return const _EditorShell(
        title: 'Edit artist',
        body: EmptyState(
          headline: 'THAT ARTIST\nIS GONE.',
          message:
              'Every song naming them may have been removed from the '
              'music folder.',
          tone: EmptyTone.warning,
        ),
      );
    }

    if (!_loaded) _load(artist);

    final gutter = Layout.gutter(Layout.of(context));

    return _EditorShell(
      title: 'Edit artist',
      subtitle: artist.name,
      actions: [
        FilledButton(
          onPressed: _dirty ? () => _save(artist) : null,
          child: const Text('Save'),
        ),
      ],
      body: ListView(
        padding: EdgeInsets.fromLTRB(gutter, AppSpace.lg, gutter, AppSpace.xxl),
        children: [
          _DetailsSection(
            artist: artist,
            name: _name,
            biography: _biography,
            busy: artists.isBusy,
            onChanged: _markDirty,
            onChooseImage: () => _chooseImage(artist),
            onRemoveImage: artist.profile?.hasImage ?? false
                ? () => _removeImage(artist)
                : null,
            onRevert: artist.profile == null ? null : () => _revert(artist),
          ),
          const _SectionBreak(),
          _LookupSection(
            artist: artist,
            query: _query,
            matches: _matches,
            searched: _searched,
            onSearch: () => _search(artist),
            onApply: (match) => _apply(artist, match),
          ),
        ],
      ),
    );
  }

  void _markDirty() {
    if (_dirty) return;
    setState(() => _dirty = true);
  }

  // ------------------------------------------------------------------ saves

  void _save(Artist artist) {
    context.read<ArtistProfileService>().saveDetails(
      artist: artist,
      name: _name.text,
      biography: _biography.text,
    );

    setState(() {
      _dirty = false;
      _loaded = false;
    });
    showAppMessage(context, 'Saved. Paired phones will pick this up.');
  }

  Future<void> _revert(Artist artist) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Forget these details?',
      message:
          'The name, the biography and the picture are discarded, and '
          '${artist.taggedName} goes back to being whatever their songs say '
          'they are. Their music is not touched.',
      confirmLabel: 'Forget',
      isDestructive: true,
    );
    if (!confirmed || !mounted) return;

    context.read<ArtistProfileService>().revert(artist);
    setState(() {
      _loaded = false;
      _dirty = false;
    });
  }

  // ---------------------------------------------------------------- picture

  Future<void> _chooseImage(Artist artist) async {
    final XFile? picked;
    try {
      picked = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'Pictures',
            extensions: ['jpg', 'jpeg', 'png', 'webp', 'gif'],
          ),
        ],
      );
    } catch (error, stack) {
      // The picker is the platform's, and its failures say so —
      // `PlatformException(channel-error, …)` was what reached the screen.
      // What is worth saying is that no picture was chosen and the artist is
      // unchanged.
      Log.error(
        LogSubsystem.ui,
        'File picker would not open',
        data: {'for': 'artist image'},
        error: error,
        stack: stack,
      );
      if (!mounted) return;
      showAppMessage(
        context,
        "This device wouldn't open its file browser, so nothing was changed. "
        'Try again.',
        isError: true,
      );
      return;
    }
    if (picked == null || !mounted) return;

    final artists = context.read<ArtistProfileService>();
    final stored = await artists.setImageFromFile(
      artist: artist,
      path: picked.path,
    );
    if (!mounted) return;

    if (!stored) {
      showAppMessage(
        context,
        artists.error ?? 'That picture could not be saved.',
        isError: true,
      );
      artists.clearError();
      return;
    }
    setState(() => _loaded = false);
  }

  Future<void> _removeImage(Artist artist) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Remove this picture?',
      message:
          'The artist goes back to showing one of their album covers. '
          'The picture file is left in this app\'s storage in case another '
          'artist is using it.',
      confirmLabel: 'Remove',
      isDestructive: true,
    );
    if (!confirmed || !mounted) return;

    context.read<ArtistProfileService>().clearImage(artist);
    setState(() => _loaded = false);
  }

  // ---------------------------------------------------------------- lookups

  Future<void> _search(Artist artist) async {
    final artists = context.read<ArtistProfileService>();

    if (!artists.lookupAllowed) {
      final agreed = await showAdaptiveConfirm(
        context,
        title: 'Look artists up on Wikipedia?',
        message:
            'This sends the artist name you type to Wikipedia and, if you '
            'accept an article, fetches its summary and picture from Wikipedia '
            'and Wikimedia Commons. Nothing else about your library is sent, '
            'nothing is sent until you press search, and it stays off until '
            'you turn it on here.',
        confirmLabel: 'Turn on and search',
      );
      if (!agreed || !mounted) return;
      // Its own switch, deliberately: agreeing to send an album title to
      // MusicBrainz is not agreeing to send an artist's name to Wikipedia.
      artists.allowLookup();
    }

    final typed = _query.text.trim();
    final results = await artists.search(typed.isEmpty ? artist.name : typed);
    if (!mounted) return;

    setState(() {
      _matches = results;
      _searched = true;
    });

    final error = artists.error;
    if (error != null) {
      showAppMessage(context, error, isError: true);
      artists.clearError();
    }
  }

  Future<void> _apply(Artist artist, ArticleMatch match) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Use "${match.title}"?',
      message:
          'The article\'s opening paragraphs become this artist\'s '
          'biography, credited to Wikipedia and linked back to the article, '
          'and its picture is fetched with whatever credit and licence '
          'Wikimedia Commons records for it. Anything you wrote yourself is '
          'kept. You can undo all of it.',
      confirmLabel: 'Use this article',
    );
    if (!confirmed || !mounted) return;

    final artists = context.read<ArtistProfileService>();
    final outcome = await artists.applyArticle(artist: artist, match: match);
    if (!mounted) return;

    setState(() {
      _loaded = false;
      _dirty = false;
      _matches = const [];
      _searched = false;
    });

    final error = artists.error;
    if (error != null) {
      showAppMessage(context, error, isError: true);
      artists.clearError();
      return;
    }
    showAppMessage(context, outcome.note ?? 'Details updated.');
  }
}

/// The frame every editor screen sits in.
///
/// Utility mode: a compact title rather than a hero, one primary action, and a
/// hairline between the header and the form. Nothing here is a card.
class _EditorShell extends StatelessWidget {
  const _EditorShell({
    required this.title,
    required this.body,
    this.subtitle,
    this.actions = const <Widget>[],
  });

  final String title;
  final String? subtitle;
  final Widget body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final breakpoint = Layout.of(context);
    final gutter = Layout.gutter(breakpoint);

    return Scaffold(
      backgroundColor: context.music.canvas,
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                AppSpace.xs,
                AppSpace.xs,
                gutter,
                AppSpace.sm,
              ),
              child: Row(
                children: [
                  TransportButton(
                    icon: AppIcons.back,
                    semanticLabel: 'Back',
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: AppSpace.xs),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          style: AppType.section,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (subtitle != null)
                          Text(
                            subtitle!,
                            style: AppType.metadata.copyWith(
                              color: context.music.textSecondary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                  for (final action in actions) ...[
                    const SizedBox(width: AppSpace.md),
                    action,
                  ],
                ],
              ),
            ),
            const Divider(),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: Layout.maxContentWidth(breakpoint),
                  ),
                  child: body,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Space, a hairline, space. What separates two sections here instead of a
/// second card inside the first one.
class _SectionBreak extends StatelessWidget {
  const _SectionBreak();

  @override
  Widget build(BuildContext context) {
    return const Column(
      children: [
        SizedBox(height: AppSpace.xl),
        Divider(),
        SizedBox(height: AppSpace.xl),
      ],
    );
  }
}

/// The picture, the name and the words — everything that can be typed.
class _DetailsSection extends StatelessWidget {
  const _DetailsSection({
    required this.artist,
    required this.name,
    required this.biography,
    required this.busy,
    required this.onChanged,
    required this.onChooseImage,
    required this.onRemoveImage,
    required this.onRevert,
  });

  final Artist artist;
  final TextEditingController name;
  final TextEditingController biography;
  final bool busy;
  final VoidCallback onChanged;
  final VoidCallback onChooseImage;
  final VoidCallback? onRemoveImage;
  final VoidCallback? onRevert;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'The artist', expressive: false),
        const SizedBox(height: AppSpace.xs),
        Text(
          'Shown here and on every paired phone.',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
        const SizedBox(height: AppSpace.lg),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Column(
              children: [
                MusicArtwork(
                  size: 120,
                  shape: ArtworkShape.artist,
                  path: artist.artworkPath,
                  label: artist.name,
                ),
                const SizedBox(height: AppSpace.sm),
                OutlinedButton(
                  onPressed: busy ? null : onChooseImage,
                  child: Text(artist.hasPhoto ? 'Change' : 'Choose a picture'),
                ),
                if (onRemoveImage != null)
                  TextButton(
                    onPressed: busy ? null : onRemoveImage,
                    child: const Text('Remove'),
                  ),
              ],
            ),
            const SizedBox(width: AppSpace.xl),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _Field(label: 'Name', controller: name, onChanged: onChanged),
                  const SizedBox(height: AppSpace.xs),
                  Text(
                    'Their songs are tagged "${artist.taggedName}". Clear this '
                    'box to use that.',
                    style: AppType.metadata.copyWith(
                      color: music.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSpace.lg),
                  _ProseField(
                    controller: biography,
                    label: 'Biography',
                    hint: 'A few sentences about who they are.',
                    onChanged: onChanged,
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.lg),
        _Provenance(artist: artist),
        if (onRevert != null) ...[
          const SizedBox(height: AppSpace.xs),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: onRevert,
              child: const Text('Forget these details'),
            ),
          ),
        ],
      ],
    );
  }
}

/// Where what is on screen came from, and who has to be credited for it.
///
/// This block is a legal obligation rather than a nicety. Wikipedia's text is
/// CC BY-SA: quoting it obliges the app to say so and to link the article, so
/// the authors and the edit history stay reachable. A Commons photograph
/// carries its own terms, file by file, and those are shown as the file itself
/// records them. A picture whose credit could not be read still links its
/// description page, which is where the authoritative wording lives.
class _Provenance extends StatelessWidget {
  const _Provenance({required this.artist});

  final Artist artist;

  @override
  Widget build(BuildContext context) {
    final profile = artist.profile;
    final music = context.music;

    if (profile == null) {
      return Text(
        'Nothing has been written about ${artist.taggedName} yet. '
        '${pluralize(artist.tracks.length, 'song')} in the library name them.',
        style: AppType.metadata.copyWith(color: music.textSecondary),
      );
    }

    final fetched = profile.fetchedAt;
    final source = ArtistProfileSource.label(profile.source);
    final line = fetched == null
        ? source
        : '$source · ${formatRelativeTime(fetched)}';

    // Shown whenever there is a source to name, not only when the biography
    // still reads exactly as it was fetched: editing a few words of CC BY-SA
    // text produces a derivative, which carries the same condition.
    final textCredit =
        profile.textAttribution ??
        (profile.sourceUrl == null
            ? null
            : 'From Wikipedia, licensed CC BY-SA');

    final imageCredit =
        profile.imageAttribution ??
        (profile.hasImage && profile.imageSourceUrl != null
            ? 'Photo: terms are on its page at Wikimedia Commons'
            : null);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const UtilityLabel('Where this came from'),
        const SizedBox(height: AppSpace.xs),
        Text(
          line,
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
        if (textCredit != null) ...[
          const SizedBox(height: AppSpace.xs),
          _AttributionLink(
            label: textCredit,
            linkLabel: 'Open the article',
            url: profile.sourceUrl,
          ),
        ],
        if (imageCredit != null) ...[
          const SizedBox(height: AppSpace.xs),
          _AttributionLink(
            label: imageCredit,
            linkLabel: 'Open the picture\'s page',
            url: profile.imageSourceUrl,
          ),
        ],
      ],
    );
  }
}

/// A credit line that opens the page it credits.
///
/// The link is the point rather than a nicety: crediting a source without
/// saying where it is credits nobody, and both Wikipedia's text and a Commons
/// photograph are given away on exactly that condition. Set at body size — a
/// credit nobody can read is not a credit.
class _AttributionLink extends StatefulWidget {
  const _AttributionLink({
    required this.label,
    required this.linkLabel,
    required this.url,
  });

  final String label;

  /// What the tappable half says. Only rendered when there is a [url].
  final String linkLabel;
  final String? url;

  @override
  State<_AttributionLink> createState() => _AttributionLinkState();
}

class _AttributionLinkState extends State<_AttributionLink> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final target = widget.url == null ? null : Uri.tryParse(widget.url!);
    final music = context.music;
    final label = Text(
      widget.label,
      style: AppType.body.copyWith(color: music.textSecondary),
    );

    if (target == null) return label;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        label,
        MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            onTap: () => openExternalUrl(target),
            behavior: HitTestBehavior.opaque,
            child: Semantics(
              link: true,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpace.xxs),
                child: Text(
                  widget.linkLabel,
                  style: AppType.body.copyWith(
                    color: _hovered ? music.textPrimary : music.textSecondary,
                    decoration: TextDecoration.underline,
                    decorationColor: music.textDisabled,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// An uppercase label over a box.
class _Field extends StatelessWidget {
  const _Field({
    required this.label,
    required this.controller,
    this.onChanged,
    this.hint,
    this.onSubmitted,
  });

  final String label;
  final TextEditingController controller;
  final VoidCallback? onChanged;
  final String? hint;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        UtilityLabel(label),
        const SizedBox(height: AppSpace.xs),
        TextField(
          controller: controller,
          onChanged: onChanged == null ? null : (_) => onChanged!(),
          onSubmitted: onSubmitted,
          style: AppType.body,
          decoration: InputDecoration(hintText: hint),
        ),
      ],
    );
  }
}

/// A text box for a paragraph rather than a line.
///
/// Same surface, same border and same selection behaviour as every other box
/// on the screen; only the height differs. Typing a biography into a box one
/// line tall is a way of discouraging anyone from typing one at all.
class _ProseField extends StatelessWidget {
  const _ProseField({
    required this.controller,
    required this.label,
    required this.onChanged,
    this.hint,
  });

  final TextEditingController controller;
  final String label;
  final String? hint;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        UtilityLabel(label),
        const SizedBox(height: AppSpace.xs),
        TextField(
          controller: controller,
          onChanged: (_) => onChanged(),
          minLines: 5,
          maxLines: 14,
          keyboardType: TextInputType.multiline,
          textCapitalization: TextCapitalization.sentences,
          style: AppType.body,
          cursorRadius: AppPlatform.isCupertino
              ? const Radius.circular(2)
              : null,
          selectionControls: AppPlatform.isCupertino
              ? cupertinoTextSelectionControls
              : null,
          decoration: InputDecoration(hintText: hint),
        ),
      ],
    );
  }
}

/// The Wikipedia half.
///
/// Every candidate is shown and none of them is applied: the search puts
/// articles on screen, and a confirmation dialog is still between the row and
/// the library.
class _LookupSection extends StatelessWidget {
  const _LookupSection({
    required this.artist,
    required this.query,
    required this.matches,
    required this.searched,
    required this.onSearch,
    required this.onApply,
  });

  final Artist artist;
  final TextEditingController query;
  final List<ArticleMatch> matches;
  final bool searched;
  final VoidCallback onSearch;
  final ValueChanged<ArticleMatch> onApply;

  @override
  Widget build(BuildContext context) {
    final artists = context.watch<ArtistProfileService>();
    final profile = artist.profile;
    final keepsBiography =
        (profile?.isManual(ArtistProfileField.biography) ?? false) &&
        (profile?.hasBiography ?? false);
    final keepsImage =
        (profile?.isManual(ArtistProfileField.image) ?? false) &&
        (profile?.hasImage ?? false);
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Look them up', expressive: false),
        const SizedBox(height: AppSpace.xs),
        Text(
          'Wikipedia for the words, Wikimedia Commons for the picture. No '
          'account and no key, and nothing leaves this computer until you ask '
          'for it.',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
        const SizedBox(height: AppSpace.md),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: _Field(
                label: 'Search for',
                controller: query,
                hint: artist.name,
                onSubmitted: (_) => onSearch(),
              ),
            ),
            const SizedBox(width: AppSpace.md),
            OutlinedButton(
              onPressed: artists.isBusy ? null : onSearch,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (artists.isBusy) ...[
                    const AdaptiveSpinner(size: 14),
                    const SizedBox(width: AppSpace.xs),
                  ],
                  Text(artists.isBusy ? 'Searching…' : 'Search Wikipedia'),
                ],
              ),
            ),
          ],
        ),
        if (searched && matches.isEmpty && !artists.isBusy) ...[
          const SizedBox(height: AppSpace.lg),
          const SizedBox(
            height: 240,
            child: EmptyState(
              headline: 'NO\nMATCHES.',
              message:
                  'Try the name as it is written on the record, or add '
                  'what they do — "Bush band" rather than "Bush".',
              tone: EmptyTone.warning,
            ),
          ),
        ],
        if (matches.isNotEmpty) ...[
          const SizedBox(height: AppSpace.lg),
          Text(
            'Nothing is applied until you confirm it. Names are shared — an '
            'encyclopaedia has an article for the band and one for the '
            'politician, and nothing here can tell which record is yours, so '
            'read the description before choosing.',
            style: AppType.metadata.copyWith(color: music.textSecondary),
          ),
          const SizedBox(height: AppSpace.md),
          const Divider(),
          for (final match in matches)
            _MatchRow(
              match: match,
              keepsBiography: keepsBiography,
              keepsImage: keepsImage,
              onApply: () => onApply(match),
            ),
        ],
      ],
    );
  }
}

/// One candidate article, and what accepting it would change.
class _MatchRow extends StatelessWidget {
  const _MatchRow({
    required this.match,
    required this.keepsBiography,
    required this.keepsImage,
    required this.onApply,
  });

  final ArticleMatch match;

  /// Set when this artist's biography or picture was written or chosen here.
  /// A lookup leaves those alone, and the row says so rather than promising a
  /// change that will not happen.
  final bool keepsBiography;
  final bool keepsImage;

  final VoidCallback onApply;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // The circle says "a person or a band" before a word is read.
              // Deliberately the initials rather than the search thumbnail:
              // drawing that would fetch a picture from Wikimedia before
              // anybody had chosen this article.
              MusicArtwork(
                size: AppSizes.rowArtwork,
                shape: ArtworkShape.artist,
                label: match.title,
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      match.title,
                      style: AppType.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (match.subtitle.isNotEmpty) ...[
                      const SizedBox(height: AppSpace.xxs),
                      Text(
                        match.subtitle,
                        style: AppType.metadata.copyWith(
                          color: context.music.textSecondary,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                    const SizedBox(height: AppSpace.sm),
                    _ProposalLine(
                      label: 'Biography',
                      value: keepsBiography
                          ? 'kept — you wrote this one yourself'
                          : 'replaced by the article\'s opening paragraphs, '
                                'credited to Wikipedia under CC BY-SA and linked '
                                'back to it',
                    ),
                    _ProposalLine(
                      label: 'Picture',
                      value: keepsImage
                          ? 'kept — you chose this one yourself'
                          : 'the article\'s picture, if it has a freely '
                                'licensed one, with the credit and licence '
                                'Commons records for it',
                    ),
                    const _ProposalLine(
                      label: 'Name',
                      value:
                          'unchanged — the article title is only used to '
                          'find it',
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpace.md),
              TextButton(
                onPressed: () => openExternalUrl(match.pageUrl),
                child: const Text('Read it'),
              ),
              const SizedBox(width: AppSpace.xs),
              TextButton(onPressed: onApply, child: const Text('Use this')),
            ],
          ),
        ),
        const Divider(),
      ],
    );
  }
}

/// `PICTURE   the article's picture, if it has a freely licensed one`.
///
/// What one field would become. The row exists so nobody has to accept a
/// lookup to find out what it does.
class _ProposalLine extends StatelessWidget {
  const _ProposalLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 104, child: UtilityLabel(label)),
          const SizedBox(width: AppSpace.xs),
          Expanded(
            child: Text(
              value,
              style: AppType.metadata.copyWith(
                color: context.music.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
