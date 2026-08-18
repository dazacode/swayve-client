import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/diagnostics/log.dart';
import '../../core/diagnostics/log_event.dart';
import '../../core/models/installed_plugin.dart';
import '../../core/plugins/plugin_bundle.dart';
import '../../core/plugins/plugin_manager.dart';
import '../../core/plugins/plugin_repository.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';
import 'settings_kit.dart';

/// Importing, listing, enabling, disabling and deleting plugins.
///
/// Deliberately scoped to lifecycle management only: nothing here surfaces a
/// plugin's search results or playback anywhere else in the app yet — that is
/// a separate, larger piece of work. Importing a bundle activates its
/// compiled provider (if this build has one) and keeps it running, but the
/// only thing a person can currently observe from that is this list.
class PluginsSettingsScreen extends StatelessWidget {
  const PluginsSettingsScreen({super.key, this.embedded = false});

  /// True when rendered inside the desktop settings pane.
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final installed = context.watch<PluginManager>().installed;

    final page = AppPage(
      title: 'Plugins',
      leading: embedded
          ? null
          : AppIconButton(
              icon: AppIcons.back,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
      body: installed.isEmpty
          ? const _EmptyPlugins()
          : SettingsList(children: const [_InstalledSection()]),
    );

    if (embedded) return page;
    return Scaffold(backgroundColor: context.music.canvas, body: page);
  }
}

class _EmptyPlugins extends StatelessWidget {
  const _EmptyPlugins();

  @override
  Widget build(BuildContext context) {
    final manager = context.watch<PluginManager>();
    return EmptyState(
      headline: 'NO\nPLUGINS.',
      message: 'Paste the GitHub repository of a plugin to add a source, or '
          'import a .swayveplugin bundle from this device.',
      actionLabel: manager.isBusy ? null : 'Add plugin…',
      onAction: manager.isBusy ? null : () => addPlugin(context),
    );
  }
}

class _InstalledSection extends StatelessWidget {
  const _InstalledSection();

  @override
  Widget build(BuildContext context) {
    final manager = context.watch<PluginManager>();

    return SettingsSection(
      title: 'Installed',
      count: manager.installed.length,
      rows: [
        for (final plugin in manager.installed)
          _PluginRow(plugin: plugin, manager: manager),
      ],
      footer: SettingsActions([
        SettingsAction(
          label: 'Add from GitHub…',
          busy: manager.isBusy,
          onPressed:
              manager.isBusy ? null : () => importPluginFromGitHub(context),
        ),
        SettingsAction(
          label: 'Import file…',
          busy: manager.isBusy,
          onPressed: manager.isBusy ? null : () => importPlugin(context),
        ),
      ]),
    );
  }
}

class _PluginRow extends StatelessWidget {
  const _PluginRow({required this.plugin, required this.manager});

  final InstalledPlugin plugin;
  final PluginManager manager;

  @override
  Widget build(BuildContext context) {
    final capabilities = plugin.capabilities.isEmpty
        ? 'No capabilities declared'
        : plugin.capabilities.join(', ');

    return SettingsRow(
      label: plugin.name,
      subtitle: 'v${plugin.version} · $capabilities',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AdaptiveSwitch(
            value: plugin.enabled,
            onChanged: manager.isBusy
                ? (_) {}
                : (value) => _setEnabled(context, value),
          ),
          const SizedBox(width: AppSpace.xs),
          IconButton(
            icon: const Icon(Icons.delete_outline_rounded),
            tooltip: 'Delete',
            color: context.music.textSecondary,
            onPressed: manager.isBusy ? null : () => _delete(context),
          ),
        ],
      ),
    );
  }

  Future<void> _setEnabled(BuildContext context, bool value) async {
    final manager = context.read<PluginManager>();
    await manager.setEnabled(plugin.id, value);
    if (!context.mounted) return;
    final error = manager.error;
    if (error != null) {
      showAppMessage(context, error, isError: true);
      manager.clearError();
    }
  }

  Future<void> _delete(BuildContext context) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Delete ${plugin.name}?',
      message:
          'This removes it and anything it has stored on this device. '
          'You can import it again later.',
      confirmLabel: 'Delete',
      isDestructive: true,
    );
    if (!confirmed || !context.mounted) return;

    final manager = context.read<PluginManager>();
    await manager.delete(plugin.id);
    if (!context.mounted) return;
    final error = manager.error;
    showAppMessage(
      context,
      error ?? '${plugin.name} removed.',
      isError: error != null,
    );
    if (error != null) manager.clearError();
  }
}

/// Picks a `.swayveplugin` file, shows what it would grant, and imports it on
/// confirmation.
///
/// The confirmation happens *after* the bundle has verified — a corrupt or
/// incompatible file is rejected before anyone is asked to approve anything —
/// and it is the only place permissions are shown before they take effect:
/// there is no separate consent screen yet, so declared permissions are
/// granted in full the moment someone confirms an import.
///
/// Public, and reached by name rather than through a class, because it is
/// called from more than one feature: this screen's own "Import file…" action
/// and, through [addPlugin], Explore's "Find more music" row — see
/// `lib/features/explore/libraries_screen.dart`.
///
/// It is no longer the only way in. [importPluginFromGitHub] takes a link
/// instead of a file and ends in this same confirmation, with the same
/// sentences and the same grant.
Future<void> importPlugin(BuildContext context) async {
  final XFile? picked;
  try {
    picked = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'Swayve plugin',
          extensions: ['swayveplugin'],
          // iOS's document picker works off UTIs, not extensions — without
          // one it refuses to open at all rather than just showing every
          // file. The identifier matches the UTExportedTypeDeclarations
          // entry in ios/Runner/Info.plist; other platforms ignore this and
          // filter on `extensions` instead.
          uniformTypeIdentifiers: ['dev.seanmusic.musicSync.swayveplugin'],
        ),
      ],
    );
  } catch (error, stack) {
    // `PlatformException(channel-error, …)` is what this used to put in front
    // of somebody. The picker belongs to the platform rather than to this app,
    // and nobody chose it, so the sentence is about what they were trying to
    // do and the way round it.
    Log.error(
      LogSubsystem.ui,
      'File picker would not open',
      data: {'for': 'plugin bundle'},
      error: error,
      stack: stack,
    );
    if (!context.mounted) return;
    showAppMessage(
      context,
      "This phone wouldn't open its file browser. Try again, or add a plugin "
          'from a link instead.',
      isError: true,
    );
    return;
  }
  if (picked == null || !context.mounted) return;

  final manager = context.read<PluginManager>();
  final PluginManifest manifest;
  try {
    manifest = await manager.inspect(picked.path);
  } on PluginBundleException catch (error) {
    if (!context.mounted) return;
    showAppMessage(context, error.message, isError: true);
    return;
  }
  if (!context.mounted) return;

  final permissions = manifest.permissions.map(_permissionLabel).toList();
  final confirmed = await showAdaptiveConfirm(
    context,
    title: 'Import ${manifest.name}?',
    message: permissions.isEmpty
        ? '${manifest.name} asks for no special access.'
        : '${manifest.name} will be able to:\n'
              '${permissions.map((p) => '• $p').join('\n')}',
    confirmLabel: 'Import',
  );
  if (!confirmed || !context.mounted) return;

  await manager.importFromFile(picked.path);
  if (!context.mounted) return;
  final error = manager.error;
  showAppMessage(
    context,
    error ?? '${manifest.name} imported.',
    isError: error != null,
  );
  if (error != null) manager.clearError();
}

/// The two ways in, offered together.
///
/// What a single "Add plugin…" button has to mean now that there are two
/// answers to "where is it": a link, which is what somebody has when they have
/// found a plugin, and a file, which is what they have when they have already
/// downloaded one. Called from anywhere with room for one action — the empty
/// state here, Explore's "Find more music" row — while the settings list, which
/// has room for both, offers them as two buttons and skips the menu.
Future<void> addPlugin(BuildContext context) async {
  await showAdaptiveMenu(
    context,
    title: 'Add a plugin',
    actions: [
      AdaptiveAction(
        label: 'Paste a GitHub link',
        subtitle: 'From a public repository',
        icon: Icons.link_rounded,
        onPressed: () => importPluginFromGitHub(context),
      ),
      AdaptiveAction(
        label: 'Import a file',
        subtitle: 'A .swayveplugin bundle on this device',
        icon: Icons.folder_open_rounded,
        onPressed: () => importPlugin(context),
      ),
    ],
  );
}

/// Asks for a repository address, shows what its plugin would grant, and
/// imports it on confirmation.
///
/// The shape is deliberately [importPlugin]'s, one step longer: a repository
/// can hold more than one plugin, so where the file picker's answer is a single
/// bundle this one may be a list to choose from. Everything after the choice —
/// the permission summary, the grant, the error handling — is the same code
/// path and the same sentences.
///
/// Worth being plain about what arrives over the wire: a manifest, and nothing
/// else. `runtime: compiled` plugins run code that was linked into this build
/// (see `compiled_plugins.dart`), so a repository whose plugin this build was
/// not compiled against gets as far as the confirmation and is then refused by
/// name. Pasting a link cannot make this app run somebody's Dart, and does not
/// pretend to.
Future<void> importPluginFromGitHub(BuildContext context) async {
  final input = await showAdaptivePrompt(
    context,
    title: 'Add from GitHub',
    message: 'Paste the address of a public repository that publishes a '
        'Swayve plugin.',
    hint: 'github.com/owner/repo',
    confirmLabel: 'Find',
  );
  if (input == null || !context.mounted) return;

  final manager = context.read<PluginManager>();
  final found = await manager.discoverInRepository(input);
  if (!context.mounted) return;
  if (found.isEmpty) {
    showAppMessage(
      context,
      manager.error ?? 'No Swayve plugin in that repository.',
      isError: true,
    );
    manager.clearError();
    return;
  }

  final chosen = found.length == 1
      ? found.first
      : await _chooseRepositoryPlugin(context, found);
  if (chosen == null || !context.mounted) return;

  final manifest = chosen.manifest;
  final permissions = manifest.permissions.map(_permissionLabel).toList();
  final confirmed = await showAdaptiveConfirm(
    context,
    title: 'Import ${manifest.name}?',
    message: 'v${manifest.version}, from ${chosen.location}.\n\n'
        '${permissions.isEmpty ? '${manifest.name} asks for no special access.' : '${manifest.name} will be able to:\n${permissions.map((p) => '• $p').join('\n')}'}',
    confirmLabel: 'Import',
  );
  if (!confirmed || !context.mounted) return;

  await manager.importManifest(manifest);
  if (!context.mounted) return;
  final error = manager.error;
  showAppMessage(
    context,
    error ?? '${manifest.name} imported.',
    isError: error != null,
  );
  if (error != null) manager.clearError();
}

/// Which of a repository's plugins to add, when it publishes several.
///
/// Named by where each one lives rather than by its id: a repository with two
/// plugins in it calls them `youtube_music` and `soundcloud`, and that is the
/// name somebody browsing it has already read.
Future<RepositoryPlugin?> _chooseRepositoryPlugin(
  BuildContext context,
  List<RepositoryPlugin> found,
) async {
  RepositoryPlugin? chosen;
  await showAdaptiveMenu(
    context,
    title: 'Which plugin?',
    actions: [
      for (final plugin in found)
        AdaptiveAction(
          label: plugin.manifest.name,
          subtitle: 'v${plugin.manifest.version} · ${plugin.location}',
          onPressed: () => chosen = plugin,
        ),
    ],
  );
  return chosen;
}

/// Plain-English descriptions of the SDK's permission vocabulary, for the
/// pre-import confirmation. Kept here rather than on the SDK, which has no
/// business knowing how any one host phrases things to a person.
String _permissionLabel(String wire) => switch (wire) {
  'network' => 'Connect to the internet',
  'webview' => 'Show an in-app web view',
  'external_auth' => 'Sign in to an external account',
  'local_plugin_storage' => 'Store its own data on this device',
  'clipboard' => 'Write to the clipboard',
  _ => wire,
};
