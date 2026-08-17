import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/models/installed_plugin.dart';
import '../../core/plugins/plugin_bundle.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/plugins/plugin_manager.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' hide EmptyState, SectionHeader;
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
          : SettingsList(
              children: const [_InstalledSection(), _RepairSection()],
            ),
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
      message: 'Import a .swayveplugin bundle to add a new source.',
      actionLabel: manager.isBusy ? null : 'Import plugin…',
      onAction: manager.isBusy ? null : () => importPlugin(context),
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
          label: 'Import plugin…',
          busy: manager.isBusy,
          onPressed: manager.isBusy ? null : () => importPlugin(context),
        ),
      ]),
    );
  }
}

/// Putting plugin rows back to what their own service says about them.
///
/// This exists because of a specific, shipped mistake rather than as a general
/// maintenance tool: for a while a plugin search also looked the release up in
/// MusicBrainz and wrote its answer — titles, credits, years, track numbers —
/// over the rows the service had described. Where the match was wrong, and it
/// often was, correctly credited songs ended up under somebody else's name.
///
/// The bad values went into the track table rather than the corrections
/// overlay, so there is nothing to revert and no marker saying which rows were
/// hit. Re-asking each plugin is the repair, and it is offered as a button
/// rather than run on launch: it costs a request per release to somebody's
/// service, and a person who never hit the bug should not silently pay for it.
class _RepairSection extends StatefulWidget {
  const _RepairSection();

  @override
  State<_RepairSection> createState() => _RepairSectionState();
}

class _RepairSectionState extends State<_RepairSection> {
  /// The plan, and the libraries it describes.
  ///
  /// Held rather than worked out in [build]. A plan is a query per plugin and
  /// this widget rebuilds on every notification the catalogue makes — including
  /// one per release while a repair is running — so computing it inline would
  /// put the database on the platform thread throughout, to produce a number
  /// that only moves when the set of plugin rows does. `librariesSignature`
  /// exists for exactly this and is free to compare.
  MetadataRepairPlan? _plan;
  String? _planFor;

  @override
  Widget build(BuildContext context) {
    final catalog = context.watch<PluginCatalog>();
    final progress = catalog.repairProgress;

    // Not while a repair is running: it bumps the signature per release, and
    // the plan is not on screen then anyway — the progress line is.
    if (!catalog.isRepairing) {
      final signature = catalog.librariesSignature;
      if (_planFor != signature) {
        _planFor = signature;
        _plan = catalog.planRepair();
      }
    }
    final plan = catalog.isRepairing ? null : _plan;

    return SettingsSection(
      title: 'Repairing metadata',
      rows: [
        SettingsRow(
          label: 'Restore from the source',
          subtitle: progress != null
              ? 'Asked about ${progress.releasesDone} of '
                    '${progress.releasesTotal} releases · '
                    '${progress.tracksRepaired} songs put right'
              : plan == null || plan.isEmpty
              ? 'Nothing to repair: no plugin release is filed on this device.'
              : 'Re-asks each plugin about '
                    '${_count(plan.releases.length, 'release')} covering '
                    '${_count(plan.trackCount, 'song')}, and puts back what '
                    'the service itself says. Downloads, likes and play '
                    'counts are kept.',
        ),
      ],
      footer: SettingsActions([
        if (catalog.isRepairing)
          SettingsAction(
            label: 'Stop',
            tone: SettingsActionTone.danger,
            onPressed: catalog.cancelRepair,
          )
        else
          SettingsAction(
            label: 'Repair metadata',
            tone: SettingsActionTone.secondary,
            onPressed: plan == null || plan.isEmpty
                ? null
                : () => _repair(context, plan),
          ),
        if (catalog.isRepairing)
          const SettingsAction(label: 'Repairing…', busy: true),
      ]),
    );
  }

  Future<void> _repair(BuildContext context, MetadataRepairPlan plan) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Repair ${_count(plan.trackCount, 'song')}?',
      message:
          'Each plugin is asked to describe '
          '${_count(plan.releases.length, 'release')} again, one at a time, '
          'and whatever it says replaces the titles and credits on those rows. '
          'Nothing you have downloaded, liked or played is touched. You can '
          'stop it at any point and what it has already fixed stays fixed.',
      confirmLabel: 'Repair',
    );
    if (!confirmed || !context.mounted) return;

    final catalog = context.read<PluginCatalog>();
    final outcome = await catalog.repairPluginMetadata();
    if (!context.mounted) return;
    showAppMessage(
      context,
      _describe(outcome),
      isError: outcome.stoppedOn != null,
    );
  }

  /// What actually happened, in a sentence somebody can act on.
  ///
  /// Says what is *left* as well as what was done. A repair that could not
  /// reach a switched-off plugin has a next step, and a message that only
  /// reported the good half would hide it.
  static String _describe(MetadataRepairOutcome outcome) {
    final parts = <String>[];

    if (outcome.stoppedOn != null) {
      parts.add(outcome.stoppedOn!);
    } else if (outcome.tracksRepaired == 0) {
      parts.add(
        outcome.cancelled
            ? 'Stopped before anything needed changing.'
            : 'Nothing needed repairing — every song already matches its '
                  'source.',
      );
    } else {
      parts.add(
        '${_count(outcome.tracksRepaired, 'song')} put back to what '
        '${outcome.releasesAnswered == 1 ? 'its' : 'their'} source says.',
      );
    }

    if (outcome.sleevesDropped > 0) {
      parts.add(
        '${_count(outcome.sleevesDropped, 'cover')} dropped; the '
        "plugins' own artwork is being fetched again.",
      );
    }
    if (outcome.cancelled && outcome.stoppedOn == null) {
      parts.add('Stopped early — run it again to finish.');
    }
    if (outcome.releasesUnanswered > 0) {
      parts.add(
        '${_count(outcome.releasesUnanswered, 'release')} could not be '
        'described; try again later.',
      );
    }
    if (outcome.unreachableRows > 0) {
      parts.add(
        '${_count(outcome.unreachableRows, 'song')} left alone because '
        '${outcome.unreachablePlugins.join(', ')} is not running — switch it '
        'on and repeat this to finish them.',
      );
    }

    return parts.join(' ');
  }

  /// `1 song` / `12 songs`, because "1 songs" in a report about somebody's
  /// music library reads as a bug in the thing reporting it.
  static String _count(int n, String noun) => '$n $noun${n == 1 ? '' : 's'}';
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
/// Public, and imported by name (`show importPlugin`) rather than reached
/// through a class, because it is now called from two features rather than
/// one: this screen's own "Import plugin…" action, and Explore's "Find more
/// music" row — see `lib/features/explore/libraries_screen.dart`. Everything
/// else about it — the manifest inspection, the permission summary, the error
/// handling — stays exactly what it was.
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
  } catch (error) {
    if (!context.mounted) return;
    showAppMessage(
      context,
      'Could not open the file picker: $error',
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
