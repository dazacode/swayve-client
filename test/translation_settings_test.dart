import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/localization/title_display.dart';
import 'package:music_sync/core/localization/translation_service.dart';
import 'package:music_sync/core/plugins/plugin_catalog.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/search/plugin_catalog_gateway.dart';
import 'package:music_sync/core/search/search_coordinator.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/features/settings/title_display_controller.dart';
import 'package:provider/provider.dart';

/// The two things about translation that are worth asserting from outside the
/// service, and the wiring that makes either of them reachable.
///
/// The first is that it is off. Every other preference in this app is a matter
/// of taste and takes effect against data already on the device; this one sends
/// a song title and an artist name to a company that is not us, and a switch
/// like that must not arrive already agreed to. The Appearance screen says so
/// in its own copy, and the default is the part of that promise a test can hold
/// on to — the desktop's MusicBrainz and Wikipedia switches are off for exactly
/// the same reason and are defended the same way.
///
/// The second is that the three objects the localization and search work adds
/// to the tree actually compose. They are built inside `SwayveApp`'s
/// `MultiProvider` rather than in `main()`, which means the first thing that
/// ever proves the constructors line up is a screen asking for one of them —
/// and a `ProviderNotFoundError` on the first search is a poor place to
/// discover that the order was wrong. The composition here mirrors
/// `lib/app/app.dart`'s block deliberately: if that list changes shape, this is
/// where it should hurt.
void main() {
  late AppDatabase db;
  late Directory tempRoot;
  late AppPaths paths;
  late LibraryStore library;
  late PluginManager plugins;
  late PluginCatalog catalog;

  setUp(() async {
    db = AppDatabase.openInMemory();
    tempRoot = Directory.systemTemp.createTempSync('swayve_translation_');
    paths = await AppPaths.forRoot(tempRoot, makeCurrent: false);
    library = LibraryStore(db)..reload();
    plugins = PluginManager(database: db, paths: paths);
    catalog = PluginCatalog(
      plugins: plugins,
      database: db,
      library: library,
      paths: paths,
    );
  });

  tearDown(() {
    catalog.dispose();
    plugins.dispose();
    db.dispose();
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  group('translating titles', () {
    test('is off on a database that has never been asked', () {
      expect(TranslationService(database: db).enabled, isFalse);
    });

    test('stays on once somebody has said so, and goes off again', () async {
      final service = TranslationService(database: db);

      await service.setEnabled(true);
      expect(TranslationService(database: db).enabled, isTrue);

      // The withdrawal half. A consent you cannot take back is not a consent,
      // which is the same argument that moved the desktop's lookup switches out
      // of their one-time dialog and onto a settings screen.
      await service.setEnabled(false);
      expect(TranslationService(database: db).enabled, isFalse);
    });
  });

  group('the providers the tree gains', () {
    testWidgets('compose, in the order app.dart declares them', (tester) async {
      // `mobile` is null here, which is the desktop's shape: there are no
      // paired computers to ask, and the coordinator has to compose its source
      // list from what it was handed rather than from a fixed set.
      late TitleDisplayController titles;
      late TranslationService translation;
      late SearchCoordinator search;

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<AppDatabase>.value(value: db),
            ChangeNotifierProvider<LibraryStore>.value(value: library),
            ChangeNotifierProvider<PluginManager>.value(value: plugins),
            ChangeNotifierProvider<PluginCatalog>.value(value: catalog),
            ChangeNotifierProvider<TitleDisplayController>(
              create: (_) => TitleDisplayController(database: db),
            ),
            ChangeNotifierProvider<TranslationService>(
              create: (_) => TranslationService(database: db),
            ),
            ChangeNotifierProvider<SearchCoordinator>(
              create: (_) => SearchCoordinator(
                library: library,
                plugins: PluginCatalogGateway(catalog),
                // The desktop's shape: nothing to attribute an unstamped row
                // to, because a computer's library is all its own.
                attributeUnstamped: null,
              ),
            ),
          ],
          child: Builder(
            builder: (context) {
              titles = context.read<TitleDisplayController>();
              translation = context.read<TranslationService>();
              search = context.read<SearchCoordinator>();
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      // Each one is asked for something it can only answer if it was actually
      // constructed and restored, rather than merely for being non-null — a
      // provider that resolved to a half-built object would satisfy the latter.
      expect(titles.mode, TitleDisplay.both);
      expect(translation.enabled, isFalse);
      expect(search.query, isEmpty);
      expect(search.results.isEmpty, isTrue);
    });
  });
}
