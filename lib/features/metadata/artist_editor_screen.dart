import 'package:file_selector/file_selector.dart';
import 'package:flutter/cupertino.dart' show cupertinoTextSelectionControls;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/theme/platform.dart';
import '../../app/theme/tokens.dart';
import '../../core/models/artist_profile.dart';
import '../../core/models/collections.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/external_url.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/app_surface.dart';
import '../../core/widgets/artwork.dart';
import '../../core/widgets/common.dart';
import '../../desktop/metadata/artist_service.dart';
import '../../desktop/metadata/wikipedia.dart';

/// Saying who an artist is, on the computer that owns the library.
///
/// An artist has no row of their own anywhere — they are whatever the songs'
/// tags agree on — so this is the only screen in the app that creates a record
/// rather than correcting one. Nothing here touches a single audio file, and
/// nothing is fetched from the internet until it is asked for.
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
      return Scaffold(
        backgroundColor: AppColors.canvas,
        body: AppPage(
          title: 'Edit artist',
          leading: AppIconButton(
            icon: AppIcons.back,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          body: const EmptyState(
            icon: Icons.person_outline_rounded,
            title: 'That artist is no longer here',
            message: 'Every song naming them may have been removed from the '
                'music folder.',
          ),
        ),
      );
    }

    if (!_loaded) _load(artist);

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: AppPage(
        title: 'Edit artist',
        subtitle: artist.name,
        leading: AppIconButton(
          icon: AppIcons.back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        actions: [
          AppButton(
            label: 'Save',
            icon: Icons.check_rounded,
            onPressed: _dirty ? () => _save(artist) : null,
          ),
        ],
        body: ListView(
          padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
          children: [
            _DetailsCard(
              artist: artist,
              name: _name,
              biography: _biography,
              busy: artists.isBusy,
              onChanged: () => setState(() => _dirty = true),
              onChooseImage: () => _chooseImage(artist),
              onRemoveImage: artist.profile?.hasImage ?? false
                  ? () => _removeImage(artist)
                  : null,
              onRevert:
                  artist.profile == null ? null : () => _revert(artist),
            ),
            const SizedBox(height: AppSpacing.lg),
            _LookupCard(
              artist: artist,
              query: _query,
              matches: _matches,
              searched: _searched,
              onSearch: () => _search(artist),
              onApply: (match) => _apply(artist, match),
            ),
          ],
        ),
      ),
    );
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
      message: 'The name, the biography and the picture are discarded, and '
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
    } catch (error) {
      if (!mounted) return;
      showAppMessage(context, 'Could not open the file picker: $error',
          isError: true);
      return;
    }
    if (picked == null || !mounted) return;

    final artists = context.read<ArtistProfileService>();
    final stored =
        await artists.setImageFromFile(artist: artist, path: picked.path);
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
      message: 'The artist goes back to showing one of their album covers. '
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
        message: 'This sends the artist name you type to Wikipedia and, if you '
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
      message: 'The article\'s opening paragraphs become this artist\'s '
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

/// The picture, the name and the words — everything that can be typed.
class _DetailsCard extends StatelessWidget {
  const _DetailsCard({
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
    final profile = artist.profile;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                children: [
                  Artwork(
                    size: 120,
                    path: artist.artworkPath,
                    seed: artist.key,
                    radius: BorderRadius.circular(120),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  AppButton(
                    label: artist.hasPhoto ? 'Change' : 'Choose a picture',
                    icon: Icons.image_outlined,
                    variant: AppButtonVariant.secondary,
                    size: AppButtonSize.small,
                    onPressed: busy ? null : onChooseImage,
                  ),
                  if (onRemoveImage != null) ...[
                    const SizedBox(height: AppSpacing.sm),
                    AppButton(
                      label: 'Remove',
                      variant: AppButtonVariant.ghost,
                      size: AppButtonSize.small,
                      onPressed: busy ? null : onRemoveImage,
                    ),
                  ],
                ],
              ),
              const SizedBox(width: AppSpacing.xl),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SectionHeader(
                      title: 'The artist',
                      subtitle: 'Shown here and on every paired phone',
                    ),
                    const SizedBox(height: AppSpacing.md),
                    AppTextField(
                      controller: name,
                      label: 'Name',
                      onChanged: (_) => onChanged(),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      'Their songs are tagged "${artist.taggedName}". Clear '
                      'this box to use that.',
                      style: AppText.caption,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          _ProseField(
            controller: biography,
            label: 'Biography',
            hint: 'A few sentences about who they are.',
            onChanged: onChanged,
          ),
          const SizedBox(height: AppSpacing.md),
          _ProvenanceNote(artist: artist),
          if (profile != null && (profile.imageAttribution != null)) ...[
            const SizedBox(height: AppSpacing.xs),
            _AttributionLink(
              label: profile.imageAttribution!,
              url: profile.imageSourceUrl,
            ),
          ],
          if (onRevert != null) ...[
            const SizedBox(height: AppSpacing.md),
            AppButton(
              label: 'Forget these details',
              icon: Icons.undo_rounded,
              variant: AppButtonVariant.ghost,
              size: AppButtonSize.small,
              onPressed: onRevert,
            ),
          ],
        ],
      ),
    );
  }
}

/// Where what is on screen came from, in one line.
class _ProvenanceNote extends StatelessWidget {
  const _ProvenanceNote({required this.artist});

  final Artist artist;

  @override
  Widget build(BuildContext context) {
    final profile = artist.profile;
    if (profile == null) {
      return Text(
        'Nothing has been written about ${artist.taggedName} yet. '
        '${pluralize(artist.tracks.length, 'song')} in the library name them.',
        style: AppText.caption,
      );
    }

    final source = ArtistProfileSource.label(profile.source);
    final fetched = profile.fetchedAt;
    final line =
        fetched == null ? source : '$source · ${formatRelativeTime(fetched)}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(line, style: AppText.caption),
        if (profile.sourceUrl != null) ...[
          const SizedBox(height: AppSpacing.xs),
          _AttributionLink(
            label: 'Wikipedia, licensed CC BY-SA — open the article',
            url: profile.sourceUrl,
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
/// photograph are given away on exactly that condition.
class _AttributionLink extends StatelessWidget {
  const _AttributionLink({required this.label, required this.url});

  final String label;
  final String? url;

  @override
  Widget build(BuildContext context) {
    final target = url == null ? null : Uri.tryParse(url!);
    final style = AppText.caption.copyWith(
      color: target == null ? AppColors.textTertiary : AppColors.accent,
    );

    if (target == null) return Text(label, style: style);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => openExternalUrl(target),
        child: Text(label, style: style),
      ),
    );
  }
}

/// The Wikipedia half.
class _LookupCard extends StatelessWidget {
  const _LookupCard({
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

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(
            title: 'Look them up',
            subtitle: 'Wikipedia for the words, Wikimedia Commons for the '
                'picture. No account and no key. Off until you ask for it.',
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: AppTextField(
                  controller: query,
                  label: 'Search for',
                  hint: artist.name,
                  onSubmitted: (_) => onSearch(),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              AppButton(
                label: 'Search Wikipedia',
                icon: Icons.travel_explore_rounded,
                variant: AppButtonVariant.secondary,
                busy: artists.isBusy,
                onPressed: artists.isBusy ? null : onSearch,
              ),
            ],
          ),
          if (searched && matches.isEmpty && !artists.isBusy) ...[
            const SizedBox(height: AppSpacing.lg),
            Text(
              'Nothing matched. Try the name as it is written on the record, '
              'or add what they do — "Bush band" rather than "Bush".',
              style: AppText.bodySm,
            ),
          ],
          if (matches.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.lg),
            Text(
              'Names are shared. Read the description before choosing — an '
              'encyclopaedia has an article for the band and one for the '
              'politician, and nothing here can tell which record is yours.',
              style: AppText.caption,
            ),
            const SizedBox(height: AppSpacing.md),
            for (final match in matches) ...[
              _MatchRow(match: match, onApply: () => onApply(match)),
              const Divider(height: 1, color: AppColors.border),
            ],
          ],
        ],
      ),
    );
  }
}

class _MatchRow extends StatelessWidget {
  const _MatchRow({required this.match, required this.onApply});

  final ArticleMatch match;
  final VoidCallback onApply;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  match.title,
                  style: AppText.titleSm,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (match.subtitle.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    match.subtitle,
                    style: AppText.caption,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          AppButton(
            label: 'Read it',
            variant: AppButtonVariant.ghost,
            size: AppButtonSize.small,
            onPressed: () => openExternalUrl(match.pageUrl),
          ),
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            label: 'Use this',
            variant: AppButtonVariant.ghost,
            size: AppButtonSize.small,
            onPressed: onApply,
          ),
        ],
      ),
    );
  }
}

/// A text box for a paragraph rather than a line.
///
/// [AppTextField] is deliberately single-line — it was built for pairing codes
/// and settings — and typing a biography into a box one line tall is a way of
/// discouraging anyone from typing one at all. Same surface, same border, same
/// selection behaviour; only the height differs.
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
        Text(label, style: AppText.caption),
        const SizedBox(height: AppSpacing.sm),
        Container(
          decoration: BoxDecoration(
            color: AppColors.surfaceHigh,
            borderRadius: AppRadius.allMd,
            border: Border.all(color: AppColors.border),
          ),
          child: TextField(
            controller: controller,
            onChanged: (_) => onChanged(),
            minLines: 5,
            maxLines: 14,
            keyboardType: TextInputType.multiline,
            textCapitalization: TextCapitalization.sentences,
            style: AppText.body,
            cursorColor: AppColors.accent,
            cursorRadius:
                AppPlatform.isCupertino ? const Radius.circular(2) : null,
            selectionControls:
                AppPlatform.isCupertino ? cupertinoTextSelectionControls : null,
            decoration: InputDecoration(
              hintText: hint,
              hintStyle: AppText.body.copyWith(color: AppColors.textTertiary),
              border: InputBorder.none,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.md,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
