import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/theme/tokens.dart';
import '../../core/database/app_database.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../albums/albums_screen.dart';
import '../artists/artists_screen.dart';
import '../sync/manual_download_intro.dart';
import '../sync/sync_status_chip.dart';
import 'songs_screen.dart';

/// The phone's Library tab: songs, albums and artists behind one segmented
/// control, so the tab bar stays at three items.
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, this.pushed = false});

  /// True when the library has been pushed onto a stack rather than reached
  /// from its own tab — the one case where it needs a way back, because the tab
  /// bar is not what put you here.
  final bool pushed;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  int _segment = 0;

  /// Whether this phone is owed the one-time explanation of how to download
  /// music by hand.
  ///
  /// Asked once, on the way in, rather than on every build: it is a fact about
  /// the database that nothing but this screen can change, and re-reading it as
  /// the library scrolls would be a query per frame for an answer that cannot
  /// have moved. It is only settled when somebody dismisses the card, so an
  /// explanation that was never actually looked at is still waiting next time.
  late bool _showIntro = ManualDownloadIntro.isOwed(context.read<AppDatabase>());

  void _dismissIntro() {
    ManualDownloadIntro.settle(context.read<AppDatabase>());
    setState(() => _showIntro = false);
  }

  static const _labels = ['Songs', 'Albums', 'Artists'];

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryStore>();

    return AppPage(
      title: 'Library',
      subtitle: '${pluralize(library.downloadedCount, 'song')} downloaded'
          '${library.trackCount > library.downloadedCount ? ' · ${library.trackCount - library.downloadedCount} to sync' : ''}',
      leading: widget.pushed
          ? AppIconButton(
              icon: AppIcons.back,
              onPressed: () => Navigator.of(context).maybePop(),
              tooltip: 'Back',
            )
          : null,
      actions: const [SyncStatusChip()],
      body: Column(
        children: [
          if (_showIntro) ...[
            ManualDownloadIntroCard(onDismiss: _dismissIntro),
            const SizedBox(height: AppSpacing.lg),
          ],
          _Segments(
            labels: _labels,
            index: _segment,
            onChanged: (next) => setState(() => _segment = next),
          ),
          const SizedBox(height: AppSpacing.lg),
          Expanded(
            child: IndexedStack(
              index: _segment,
              children: const [
                SongsScreen(embedded: true),
                AlbumsScreen(embedded: true),
                ArtistsScreen(embedded: true),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Segments extends StatelessWidget {
  const _Segments({
    required this.labels,
    required this.index,
    required this.onChanged,
  });

  final List<String> labels;
  final int index;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: AppRadius.allPill,
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++)
            Expanded(
              child: GestureDetector(
                onTap: () => onChanged(i),
                behavior: HitTestBehavior.opaque,
                child: AnimatedContainer(
                  duration: AppMotion.fast,
                  curve: AppMotion.curve,
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm + 2),
                  decoration: BoxDecoration(
                    color: i == index ? AppColors.surfaceHigh : Colors.transparent,
                    borderRadius: AppRadius.allPill,
                  ),
                  child: Text(
                    labels[i],
                    textAlign: TextAlign.center,
                    style: AppText.label.copyWith(
                      color: i == index
                          ? AppColors.textPrimary
                          : AppColors.textTertiary,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
