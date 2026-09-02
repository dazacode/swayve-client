import 'dart:async';
import 'dart:io' show Platform;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../../core/diagnostics/log.dart';
import '../../core/diagnostics/log_event.dart';
import '../../core/models/installed_plugin.dart';
import '../../core/plugins/plugin_bundle.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/plugins/plugin_host_context.dart';
import '../../core/plugins/plugin_manager.dart';
import '../../core/plugins/plugin_repository.dart';
import '../../core/plugins/plugin_role.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';
import '../library_push/push_library_screen.dart';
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
      slivers: [
        if (installed.isEmpty)
          // `hasScrollBody: false` because [_EmptyPlugins] is an [EmptyState],
          // which centres itself inside whatever height it is given. An
          // ordinary sliver would hand it the height of its own content and
          // the centring would become a no-op.
          const SliverFillRemaining(
            hasScrollBody: false,
            child: _EmptyPlugins(),
          )
        else
          SettingsList.sliver(children: const [_InstalledSections()]),
      ],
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
      message:
          'Paste the GitHub repository of a plugin to add a source or an '
          'add-on, or import a .swayveplugin bundle from this device.',
      actionLabel: manager.isBusy ? null : 'Add plugin…',
      onAction: manager.isBusy ? null : () => addPlugin(context),
    );
  }
}

/// The installed list, split into sources and add-ons.
///
/// One flat "Installed" heading used to cover both, which read as a single
/// undifferentiated pile and quietly made a moving-cover provider look like
/// the same kind of thing as a streaming service. See [PluginRole] for why
/// the two deserve separate headings; the split is derived from declared
/// capabilities, so nothing about a bundle had to change for it.
///
/// A heading with nothing under it is not drawn. Somebody with only sources
/// installed sees exactly the one section they had before, which is why this
/// costs a person with no add-ons nothing at all.
class _InstalledSections extends StatelessWidget {
  const _InstalledSections();

  @override
  Widget build(BuildContext context) {
    final manager = context.watch<PluginManager>();

    final groups = <PluginRole, List<InstalledPlugin>>{
      for (final role in PluginRole.values)
        role: [
          for (final plugin in manager.installed)
            if (plugin.role == role) plugin,
        ],
    };
    final present = [
      for (final entry in groups.entries)
        if (entry.value.isNotEmpty) entry,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, entry) in present.indexed)
          SettingsSection(
            title: entry.key.sectionTitle,
            count: entry.value.length,
            rows: [
              for (final plugin in entry.value)
                _PluginRow(plugin: plugin, manager: manager),
            ],
            // The two import actions belong to the screen, not to either
            // heading — there is one "add a plugin", and which section the
            // result lands in is decided by what it turns out to declare. So
            // they hang off the last section drawn rather than being repeated
            // under both.
            footer: index == present.length - 1
                ? SettingsActions([
                    SettingsAction(
                      label: 'Add from GitHub…',
                      busy: manager.isBusy,
                      onPressed: manager.isBusy
                          ? null
                          : () => importPluginFromGitHub(context),
                    ),
                    SettingsAction(
                      label: 'Import file…',
                      busy: manager.isBusy,
                      onPressed: manager.isBusy
                          ? null
                          : () => importPlugin(context),
                    ),
                  ])
                : null,
          ),
      ],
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

    final row = SettingsRow(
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
            icon: const Icon(Icons.system_update_alt_rounded),
            tooltip: 'Check for updates',
            color: context.music.textSecondary,
            onPressed: manager.isBusy
                ? null
                : () => checkPluginForUpdate(context, plugin),
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline_rounded),
            tooltip: 'Delete',
            color: context.music.textSecondary,
            onPressed: manager.isBusy ? null : () => _delete(context),
          ),
        ],
      ),
    );

    // Two different reasons a row grows a panel beneath it.
    //
    // A plugin that declared `authentication` gets the whole account panel:
    // status line, sign-out, and whichever sign-in surface suits it.
    //
    // A plugin that declared no such thing but *does* declare `secret`
    // settings still has to be given somewhere to put them. `visuals` asks
    // for TIDAL application credentials and has no account to be signed in
    // to; gating the fields on `authentication` alone rendered no field for
    // it at all, which made a required setting unreachable rather than
    // optional — the manifest asked for a value the app never offered to
    // collect.
    final declaresAuth = manager.declaresCapability(
      plugin.id,
      SwayveCapability.authentication,
    );
    // An app update can ship a plugin that asks for more than this install
    // ever agreed to. It is not granted — see
    // [PluginManager.pendingPermissionsFor] — and this is where it is asked
    // for, because a grant withheld with nowhere to say yes is just a broken
    // plugin with no explanation.
    final pending = manager.pendingPermissionsFor(plugin.id);
    if (pending.isEmpty && !declaresAuth && plugin.secretSettings.isEmpty) {
      return row;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        if (pending.isNotEmpty)
          _PendingPermissionsPanel(plugin: plugin, permissions: pending),
        if (declaresAuth || plugin.secretSettings.isNotEmpty)
          _PluginAuthPanel(plugin: plugin, declaresAuth: declaresAuth),
        if (manager.declaresCapability(
          plugin.id,
          SwayveCapability.personalLibraryPush,
        ))
          _PushLibraryAction(plugin: plugin),
      ],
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

/// The consent surface for a permission a plugin's new version asks for.
///
/// A first-party plugin's code is updated by updating the app, which is not
/// an act anybody performs plugin by plugin — so an update that widened what
/// `visuals` or `ibroadcast` can reach would otherwise take effect without
/// ever being mentioned. The refresh that delivers a new manifest deliberately
/// does not deliver its new permissions with it (see
/// [PluginManager.grantPendingPermissions]); this row is the only thing that
/// does, and only when somebody presses it.
///
/// Stated in the same words as the import sheet, because it is the same
/// question asked later: what this plugin will be able to do.
class _PendingPermissionsPanel extends StatelessWidget {
  const _PendingPermissionsPanel({
    required this.plugin,
    required this.permissions,
  });

  final InstalledPlugin plugin;

  /// Newly declared permissions in wire spelling, from
  /// [PluginManager.pendingPermissionsFor].
  final List<String> permissions;

  @override
  Widget build(BuildContext context) {
    final labels = permissions.map(_permissionLabel).toList();
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'This version of ${plugin.name} asks for access it does not have '
            'yet:\n${labels.map((label) => '• $label').join('\n')}',
            style: AppType.metadata.copyWith(
              color: context.music.textSecondary,
            ),
          ),
          const SizedBox(height: AppSpace.xs),
          Align(
            alignment: Alignment.centerLeft,
            child: SettingsAction(
              label: 'Review…',
              onPressed: () => _review(context, labels),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _review(BuildContext context, List<String> labels) async {
    final manager = context.read<PluginManager>();
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Allow ${plugin.name} more access?',
      message:
          '${plugin.name} will also be able to:\n'
          '${labels.map((label) => '• $label').join('\n')}',
      confirmLabel: 'Allow',
    );
    if (!confirmed) return;

    await manager.grantPendingPermissions(plugin.id);
    if (!context.mounted) return;
    final error = manager.error;
    showAppMessage(
      context,
      error ?? '${plugin.name} updated.',
      isError: error != null,
    );
    if (error != null) manager.clearError();
  }
}

/// The account state for one plugin that declared `authentication`, and —
/// while nobody is signed in yet — the sign-in surface itself.
///
/// Built as the general (if minimal) version of the settings-editing UI the
/// SDK's `type: "secret"` settings already assume exists (see
/// `swayve-plugins/docs/permissions.md`'s "Credentials" section) rather than a
/// bespoke "Connect to X" screen — a masked field per declared `secret`
/// setting is the whole of it, because `secret` is the only setting kind this
/// slice builds host UI for at all.
class _PluginAuthPanel extends StatefulWidget {
  const _PluginAuthPanel({required this.plugin, required this.declaresAuth});

  final InstalledPlugin plugin;

  /// Whether the plugin declared `authentication`.
  ///
  /// False for a plugin that reached this panel only because it declares
  /// `secret` settings. Such a plugin has no account, so the status line, the
  /// sign-out action and the sign-in-methods footer are all meaningless for
  /// it and are left out; the masked fields — the entire reason it is here —
  /// stay, and stay visible, because there is no signed-in state that could
  /// ever fold them away.
  final bool declaresAuth;

  @override
  State<_PluginAuthPanel> createState() => _PluginAuthPanelState();
}

class _PluginAuthPanelState extends State<_PluginAuthPanel> {
  /// Whether the cookie-paste field is still on screen, one frame behind
  /// [SwayveAuthState.isSignedIn] itself on the way to `true`.
  ///
  /// A successful [_SecretSettingField._submit] lands in the same handful of
  /// frames as several notifications this app makes on its own —
  /// `PluginCatalog`'s auth-state change and the liked-songs sync it kicks
  /// off in response (`PluginCatalog._handleAuthState`). Removing the field
  /// the instant `signedIn` flips true means detaching a subtree that, a
  /// moment before, held the keyboard focus, in the very same burst of
  /// rebuilds — which collides with a currently open bug in Flutter's own
  /// semantics-tree compiler: a render object detached while its semantics
  /// geometry is still mid-update null-checks a reference that assumed it
  /// couldn't have been (flutter/flutter#189908, #189942, #191220 — all
  /// unresolved as of this comment). This app cannot patch that bug, but it
  /// can stop handing Flutter the exact timing that trips it: waiting for
  /// [WidgetsBinding.addPostFrameCallback] before actually dropping the field
  /// moves its removal to a frame of its own, once that burst has settled,
  /// rather than into the middle of it.
  ///
  /// `null` until the first build has seen the real [SwayveAuthState] and
  /// seeded this without a spurious flash. Signing back out is not softened
  /// the same way — a field *appearing* has no stale geometry to race, since
  /// there is nothing yet for Flutter to have started updating.
  bool? _showFields;
  bool? _lastSignedIn;

  /// Set once someone taps "Enter the cookie manually instead" on a failed
  /// automatic sign-in. Sticky for the rest of this panel's life — once
  /// automatic capture hasn't worked, offering it again on every rebuild
  /// instead of remembering the choice would undo the whole point of the
  /// escape hatch.
  bool _forceManualEntry = false;

  @override
  Widget build(BuildContext context) {
    // `PluginManager` is read here for [PluginManager.contextFor] — the
    // credential store and the registered `SwayveAuthProvider` a secret field
    // has to reach live behind one specific plugin's running instance, not
    // through anything `PluginCatalog` re-derives. `PluginCatalog` is read
    // for [PluginCatalog.authStateFor] instead, because that is the cached
    // answer its own auth-provider subscription already keeps current — see
    // `plugin_catalog.dart`'s "authentication" section — and a second
    // subscription here would just be racing the one that object already
    // owns.
    final manager = context.watch<PluginManager>();
    final catalog = context.watch<PluginCatalog>();
    final pluginContext = manager.contextFor(widget.plugin.id);
    final authState = catalog.authStateFor(widget.plugin.id);
    final music = context.music;
    final signedIn = authState?.isSignedIn ?? false;
    final needsReauth =
        authState?.status == SwayveAuthStatus.expired ||
        authState?.status == SwayveAuthStatus.failed;

    // A plugin that reached this panel on its `secret` settings alone has no
    // account, so there is no signed-in state for the fields to fold away
    // behind and none of the timing care below applies to it.
    final tracksAccount = widget.declaresAuth;
    if (!tracksAccount) {
      _showFields = true;
    } else if (_lastSignedIn == null) {
      _showFields = !signedIn;
    } else if (signedIn && _lastSignedIn == false) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _showFields = false);
      });
    } else if (!signedIn) {
      _showFields = true;
    }
    _lastSignedIn = signedIn;

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (tracksAccount)
            Row(
              children: [
                Expanded(
                  child: Text(
                    _accountLine(
                      authState,
                      pluginRunning: pluginContext != null,
                    ),
                    style: AppType.metadata.copyWith(
                      color: signedIn ? music.positive : music.textSecondary,
                    ),
                  ),
                ),
                // The only way back to the paste-a-cookie field once
                // `authState`'s own optimism has said "signed in" and nothing
                // has since proven otherwise — `authState` never makes a
                // network call, so a cookie that has quietly stopped working
                // can leave this panel reporting "Connected" indefinitely with
                // no field left to fix it from. Signing out costs nothing a
                // fresh sign-in cannot immediately redo, and unlike waiting
                // for something else to notice the cookie is bad, it is always
                // available.
                if (pluginContext != null && signedIn)
                  SettingsAction(
                    label: 'Sign out',
                    tone: SettingsActionTone.quiet,
                    onPressed: () => unawaited(
                      pluginContext.registeredAuthProviders.first.signOut(),
                    ),
                  ),
              ],
            ),
          if (needsReauth && authState?.message != null) ...[
            const SizedBox(height: AppSpace.xxs),
            Text(
              authState!.message!,
              style: AppType.metadata.copyWith(color: music.negative),
            ),
          ],
          if (pluginContext != null && widget.plugin.secretSettings.isNotEmpty)
            AnimatedCrossFade(
              duration: const Duration(milliseconds: 200),
              crossFadeState: (_showFields ?? !signedIn)
                  ? CrossFadeState.showFirst
                  : CrossFadeState.showSecond,
              firstChild:
                  widget.plugin.supportsSessionCapture &&
                      (Platform.isAndroid || Platform.isIOS) &&
                      !_forceManualEntry
                  ? _SessionCaptureSignIn(
                      plugin: widget.plugin,
                      pluginContext: pluginContext,
                      onUseManualEntry: () =>
                          setState(() => _forceManualEntry = true),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: AppSpace.sm),
                        for (final setting in widget.plugin.secretSettings)
                          _SecretSettingField(
                            pluginId: widget.plugin.id,
                            pluginContext: pluginContext,
                            setting: setting,
                          ),
                        // Only meaningful for a plugin whose secret fields
                        // actually are a captured browser session (the
                        // `session_cookie`/`page_id` pair session_capture
                        // fills in, or that a person pastes in by hand on a
                        // platform/plugin without automatic capture — see
                        // _CookieCaptureHelp). A plugin with no
                        // session_capture block asks for something else
                        // entirely — SoundCloud's fields are its own
                        // registered app's client ID/secret, with nothing
                        // "signed in" to revoke this way — and each such
                        // field already carries its own manifest
                        // `description` through _SecretSettingField.
                        if (widget.plugin.supportsSessionCapture) ...[
                          const SizedBox(height: AppSpace.xs),
                          Text(
                            'This gives Swayve the same access your browser '
                            'session has to your ${widget.plugin.name} '
                            'account — you can revoke it any time by signing '
                            'out of that session in your account with the '
                            'service.',
                            style: AppType.caption.copyWith(
                              color: music.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
              secondChild: const SizedBox(width: double.infinity),
            ),
          if (tracksAccount) ...[
            const SizedBox(height: AppSpace.xs),
            Text(
              'More sign-in options coming.',
              style: AppType.caption.copyWith(color: music.textDisabled),
            ),
          ],
        ],
      ),
    );
  }

  String _accountLine(SwayveAuthState? state, {required bool pluginRunning}) {
    if (!pluginRunning) return 'Turn this plugin on to sign in.';
    if (state == null || !state.isSignedIn) return 'Not signed in.';
    return 'Connected as ${state.accountLabel ?? 'your account'}.';
  }
}

/// The "Push your library…" row for a plugin that declared
/// `personal_library_push`.
///
/// Shown only once somebody is actually signed in — a plugin that has
/// declared the capability but has nobody to push to yet gets nothing here,
/// the same way [_PluginAuthPanel]'s own sign-out action only appears once
/// there is an account to sign out of.
class _PushLibraryAction extends StatelessWidget {
  const _PushLibraryAction({required this.plugin});

  final InstalledPlugin plugin;

  @override
  Widget build(BuildContext context) {
    final catalog = context.watch<PluginCatalog>();
    final signedIn = catalog.authStateFor(plugin.id)?.isSignedIn ?? false;
    if (!signedIn) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.md),
      child: Align(
        alignment: Alignment.centerLeft,
        child: SettingsAction(
          label: 'Push your library…',
          onPressed: () => openPushLibrary(context, pluginId: plugin.id),
        ),
      ),
    );
  }
}

/// One `secret`-typed setting, as a masked field with its own submit action.
///
/// **Validated on submit, not silently.** Writing the value calls the
/// plugin's `authenticate()` immediately and shows the real result inline —
/// "Connected as X" or the specific reason it failed — rather than accepting
/// a paste that only turns out to be wrong later when the library stays
/// empty.
///
/// The field is masked and, whether the submit succeeds or fails, is never
/// left holding what was typed: once a value has left this widget for the
/// credential store there is nothing to gain by keeping a second, unmasked
/// copy of it sitting in a controller, and every real reason to not.
class _SecretSettingField extends StatefulWidget {
  const _SecretSettingField({
    required this.pluginId,
    required this.pluginContext,
    required this.setting,
  });

  /// Carried alongside [pluginContext] purely so this widget's log lines can
  /// name the plugin. The context knows its own id but does not publish it —
  /// a plugin has no business asking which plugin it is — and widening that
  /// for a log line would be the wrong trade.
  final String pluginId;

  final PluginHostContext pluginContext;

  /// One entry from `InstalledPlugin.secretSettings` — `{id, type, label,
  /// description?}`, guaranteed by manifest validation to carry at least an
  /// `id` and a `label`.
  final Map<String, Object?> setting;

  @override
  State<_SecretSettingField> createState() => _SecretSettingFieldState();
}

class _SecretSettingFieldState extends State<_SecretSettingField> {
  final TextEditingController _controller = TextEditingController();
  bool _submitting = false;
  String? _result;
  bool _resultIsError = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final label = widget.setting['label'] as String? ?? 'Session value';
    final description = widget.setting['description'] as String?;

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (description != null) ...[
            Text(
              description,
              style: AppType.metadata.copyWith(color: music.textSecondary),
            ),
            const SizedBox(height: AppSpace.xxs),
          ],
          Row(
            children: [
              Expanded(
                child: AppTextField(
                  controller: _controller,
                  hint: label,
                  obscureText: true,
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              SettingsAction(
                label: 'Connect',
                busy: _submitting,
                onPressed: _submitting ? null : _submit,
              ),
            ],
          ),
          if (_result != null) ...[
            const SizedBox(height: AppSpace.xxs),
            Text(
              _result!,
              style: AppType.metadata.copyWith(
                color: _resultIsError ? music.negative : music.positive,
              ),
            ),
          ],
          ..._captureHelpFor(widget.setting['id'] as String?),
        ],
      ),
    );
  }

  Future<void> _submit() async {
    final settingId = widget.setting['id'] as String?;
    final value = _controller.text.trim();
    if (settingId == null || value.isEmpty) {
      // Logged rather than returned silently. An empty field is the one
      // outcome that looks identical to never having pressed the button at
      // all, and it is a real way to end up with a plugin reporting itself
      // unconfigured after somebody is sure they filled the form in — a
      // paste that did not take, or a field cleared by the previous submit
      // and typed into no further.
      Log.info(
        LogSubsystem.plugin,
        'Credential not saved, the field was empty',
        data: {'plugin': widget.pluginId, 'key': settingId ?? 'unknown'},
      );
      return;
    }

    Log.info(
      LogSubsystem.plugin,
      'Saving a credential',
      data: {'plugin': widget.pluginId, 'key': settingId},
    );

    setState(() {
      _submitting = true;
      _result = null;
    });

    try {
      await widget.pluginContext.credentials.writeSecret(settingId, value);
      // Cleared the instant the value has left this widget for the
      // credential store — see the class doc comment for why this happens
      // whether or not the sign-in below actually succeeds.
      _controller.clear();

      final outcome = await _authenticateAndDescribe(widget.pluginContext);
      if (!mounted) return;

      // A successful sign-in makes `_PluginAuthPanel` remove this entire
      // field — including whatever still holds focus, since the user was
      // just typing in it — in the very next build. Dropping focus first,
      // synchronously before that `setState`, keeps the framework from
      // tearing down a focused subtree's semantics node mid-frame, which is
      // otherwise a real crash (`_RenderObjectSemantics` null-checks a
      // geometry it expected the about-to-be-removed node to still have).
      if (outcome.state?.isSignedIn ?? false) {
        FocusManager.instance.primaryFocus?.unfocus();
      }

      setState(() {
        _resultIsError = outcome.isError;
        _result = outcome.message;
      });
    } catch (error) {
      // The one path that can lose a credential outright: the store threw,
      // so nothing was written anywhere, and the field has already been
      // cleared above. The user sees one sentence; the report gets the rest.
      Log.warn(
        LogSubsystem.plugin,
        'Saving a credential failed',
        data: {'plugin': widget.pluginId, 'key': settingId},
        error: error,
      );
      if (!mounted) return;
      setState(() {
        _resultIsError = true;
        _result = "That didn't work — make sure you copied the whole value.";
      });
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }
}

/// Calls the plugin's registered `SwayveAuthProvider.authenticate()` and
/// turns the resulting `SwayveAuthState` into what a panel should show —
/// shared by [_SecretSettingField] and [_SessionCaptureSignIn], which
/// otherwise diverge only in *how* a credential reached the credential store
/// beforehand: one from a pasted field, the other from a webview capture.
///
/// [state] is carried through alongside the formatted [message] because
/// [_SecretSettingField] needs the raw signed-in flag for its own
/// focus-dropping timing (see that class's `_submit`), which the formatted
/// text alone can't distinguish from "no provider registered at all".
Future<({SwayveAuthState? state, bool isError, String message})>
_authenticateAndDescribe(PluginHostContext pluginContext) async {
  final providers = pluginContext.registeredAuthProviders;
  final state = providers.isEmpty ? null : await providers.first.authenticate();
  if (state == null) {
    return (state: null, isError: false, message: 'Saved.');
  }
  return (
    state: state,
    isError: !state.isSignedIn,
    message: state.isSignedIn
        ? 'Connected as ${state.accountLabel ?? 'your account'}.'
        : (state.message ??
              "That didn't work — make sure you copied the whole value."),
  );
}

/// The automatic sign-in surface for a plugin that declared
/// `session_capture`, shown instead of [_SecretSettingField]'s manual-paste
/// fields on Android/iOS. Presents `SessionCaptureController`'s modal web
/// view directly — see `session_capture_controller.dart`'s doc comment for
/// why that call needs no `BuildContext` from here — and, on a successful
/// capture, runs the exact same post-write step
/// [_SecretSettingField._submit] does.
class _SessionCaptureSignIn extends StatefulWidget {
  const _SessionCaptureSignIn({
    required this.plugin,
    required this.pluginContext,
    required this.onUseManualEntry,
  });

  final InstalledPlugin plugin;
  final PluginHostContext pluginContext;

  /// Escape hatch to the classic cookie-paste fields, offered alongside
  /// automatic capture rather than only after [_signIn] has actually
  /// failed. Automatic capture is meant to be the better path, not the
  /// only one — the webview sign-in can succeed and still leave the host
  /// unable to detect it (a redirect the completion check doesn't
  /// recognise, a page that never finishes loading cleanly), and someone
  /// who has already sat through that once should not have to fail the
  /// same way again just to find the door out.
  final VoidCallback onUseManualEntry;

  @override
  State<_SessionCaptureSignIn> createState() => _SessionCaptureSignInState();
}

class _SessionCaptureSignInState extends State<_SessionCaptureSignIn> {
  bool _busy = false;
  String? _result;
  bool _resultIsError = false;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: AppSpace.sm),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Swayve will detect your sign-in automatically after you '
                  'finish signing in below.',
                  style: AppType.metadata.copyWith(color: music.textSecondary),
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              SettingsAction(
                label: 'Sign in',
                busy: _busy,
                onPressed: _busy ? null : _signIn,
              ),
            ],
          ),
          if (_result != null) ...[
            const SizedBox(height: AppSpace.xxs),
            Text(
              _result!,
              style: AppType.metadata.copyWith(
                color: _resultIsError ? music.negative : music.positive,
              ),
            ),
          ],
          const SizedBox(height: AppSpace.xxs),
          GestureDetector(
            onTap: widget.onUseManualEntry,
            child: Text(
              'Or enter the cookie manually',
              style: AppType.metadata.copyWith(
                color: music.accent,
                decoration: TextDecoration.underline,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _signIn() async {
    final rawHosts = widget.plugin.sessionCaptureManifest?['hosts'];
    final hosts = rawHosts is List<Object?>
        ? rawHosts.whereType<String>().toSet()
        : const <String>{};
    if (hosts.isEmpty) {
      setState(() {
        _resultIsError = true;
        _result = "This plugin didn't declare where to sign in.";
      });
      return;
    }
    final start = Uri.https(hosts.first, '/');

    setState(() {
      _busy = true;
      _result = null;
    });

    // Set the moment a finished load lands somewhere `hosts` doesn't
    // declare — the sign-in flow itself passing through
    // accounts.google.com and friends. Below, this makes "have we actually
    // been through that and come back" the completion signal, in place of
    // the `url != start` proxy that used to stand here: confirmed live, a
    // YouTube Music sign-in can finish by redirecting straight back to
    // literally `start` — no query string, no path difference — which the
    // old check could never recognise as anything but the very first load
    // repeating, leaving the sheet open with no way to notice a real,
    // completed sign-in already sitting behind it.
    var hasLeftDeclaredHosts = false;

    final SwayveSessionCaptureResult captured;
    try {
      captured = await widget.pluginContext.sessionCapture
          .presentForSessionCapture(
            start,
            isComplete: (url) {
              final onDeclaredHost = hosts.contains(url.host);
              // `«host»` in a Diagnostics report never shows which host
              // this actually was, only whether it was one of the plugin's
              // own declared ones — logged here rather than left to be
              // inferred from the boolean `session_capture: page finished`
              // already reports, since that line cannot tell "still on the
              // way through sign-in" apart from "declared host, too early"
              // the way `hasLeftDeclaredHosts`'s own value can.
              Log.debug(
                LogSubsystem.plugin,
                'plugins_settings: session_capture completion check',
                data: {
                  'onDeclaredHost': onDeclaredHost,
                  'hasLeftDeclaredHosts': hasLeftDeclaredHosts,
                },
              );
              if (!onDeclaredHost) {
                hasLeftDeclaredHosts = true;
                return false;
              }
              return hasLeftDeclaredHosts;
            },
          );
    } on SwayvePluginException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _resultIsError = true;
        _result = error.message;
      });
      return;
    }
    if (!mounted) return;

    if (captured.outcome == SwayveSessionCaptureOutcome.dismissed) {
      setState(() => _busy = false);
      return;
    }
    if (!captured.isSuccess) {
      setState(() {
        _busy = false;
        _resultIsError = true;
        _result = "That didn't work — try signing in again.";
      });
      return;
    }

    final outcome = await _authenticateAndDescribe(widget.pluginContext);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _resultIsError = outcome.isError;
      _result = outcome.message;
    });
  }
}

/// The capture help shown beneath one `secret` field, keyed by the
/// setting's own `id`.
///
/// Kept here rather than in the manifest: every `secret` setting this build
/// knows how to help with is still just these two, and a per-setting host
/// widget is far less machinery than a manifest-declared capture method
/// would be for two cases. A third plugin needing the same treatment is the
/// point at which that trade flips.
List<Widget> _captureHelpFor(String? settingId) => switch (settingId) {
  'session_cookie' => const [
    SizedBox(height: AppSpace.sm),
    _CookieCaptureHelp(),
  ],
  'page_id' => const [SizedBox(height: AppSpace.sm), _PageIdCaptureHelp()],
  _ => const [],
};

/// Explains how to pull a working session cookie out of a browser's own
/// DevTools, for a `secret` setting whose description names the site it
/// belongs to.
///
/// This used to be a one-click `javascript:` bookmarklet that read
/// `document.cookie` on the target site. That could never actually work:
/// `document.cookie` only exposes cookies without the `HttpOnly` flag, and
/// the cookies that make a Google session read as *signed in* server-side
/// (`SID`, `HSID`, `SSID`, `__Secure-1PSID` and friends) are `HttpOnly` —
/// deliberately, so page script can never read them. A bookmarklet built on
/// `document.cookie` can only ever capture the smaller, JS-visible subset
/// (`SAPISID` among them), which is enough to compute an auth header but not
/// enough to be recognised as a real session — indistinguishable, from
/// inside this app, from "the pasted value was wrong". The Network tab is
/// the only place in a browser that shows the `cookie` header exactly as it
/// left the browser, `HttpOnly` cookies included, because DevTools is
/// reading what already left, not asking script to read it. This is also
/// what every other unofficial client asks for.
class _CookieCaptureHelp extends StatelessWidget {
  const _CookieCaptureHelp();

  @override
  Widget build(BuildContext context) {
    return Text(
      'To get this: open DevTools (F12), go to the Network tab and reload '
      'the page, click any request to the site, then find "cookie" under '
      'Request Headers and copy its whole value.',
      style: AppType.metadata.copyWith(color: context.music.textSecondary),
    );
  }
}

/// The value a `page_id` setting wants is a channel identity, not a cookie —
/// unlike [_CookieCaptureHelp]'s subject, it lives in `window.ytcfg.data_`
/// (or the older `yt.config_`), which is ordinary page-readable JavaScript
/// state rather than an `HttpOnly` cookie. A bookmarklet genuinely works
/// here for exactly the reason it cannot for the session cookie above.
///
/// [_pageIdBookmarklet] reads `DELEGATED_SESSION_ID` directly when present,
/// and otherwise parses it out of `DATASYNC_ID` — documented as
/// `"delegated_id||user_id"` for a secondary/brand channel, or
/// `"user_id||"` (nothing before the `||`) for the account's own default
/// channel. See yt-dlp's `_extract_delegated_session_id` /
/// `_parse_data_sync_id`, the same extraction this mirrors. Finding neither
/// half means there is no secondary channel to select, so the bookmarklet
/// says so instead of showing an empty box.
class _PageIdCaptureHelp extends StatelessWidget {
  const _PageIdCaptureHelp();

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          "This one's ordinary page data, not a protected cookie — a "
          'bookmarklet can read it directly.',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
        const SizedBox(height: AppSpace.xxs),
        Text(
          '1. Copy the bookmarklet below.\n'
          '2. Create a new browser bookmark and paste it as the URL '
          '(bookmark manager, not the address bar).\n'
          '3. Open music.youtube.com, signed in, and click that bookmark.',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
        const SizedBox(height: AppSpace.xxs),
        SettingsAction(
          label: 'Copy bookmarklet',
          tone: SettingsActionTone.quiet,
          onPressed: () async {
            await Clipboard.setData(
              const ClipboardData(text: _pageIdBookmarklet),
            );
            if (context.mounted) {
              showAppMessage(context, 'Bookmarklet copied.');
            }
          },
        ),
      ],
    );
  }
}

/// See [_PageIdCaptureHelp] for what this does and why it can work at all.
const String _pageIdBookmarklet =
    "javascript:(function(){"
    "var cfg=(window.ytcfg&&window.ytcfg.data_)||(window.yt&&window.yt.config_)||{};"
    "var pageId=cfg.DELEGATED_SESSION_ID||null;"
    "if(!pageId&&cfg.DATASYNC_ID){"
    "var parts=String(cfg.DATASYNC_ID).split('||');"
    "if(parts[1])pageId=parts[0];"
    "}"
    "var overlay=document.createElement('div');"
    "overlay.style.cssText='position:fixed;inset:10px;z-index:2147483647;"
    "background:#111;color:#0f0;font:13px monospace;padding:12px;overflow:auto;"
    "border:2px solid #0f0;';"
    "var note=document.createElement('div');"
    "note.style.marginBottom='8px';"
    "overlay.appendChild(note);"
    "if(pageId){"
    "note.textContent='Swayve channel ID — select all (Ctrl+A) and copy "
    "(Ctrl+C), then paste it into Swayve. Click outside this box to close it.';"
    "var ta=document.createElement('textarea');"
    "ta.value=pageId;"
    "ta.style.cssText='width:100%;height:2.4em;background:#111;color:#0f0;"
    "font:13px monospace;';"
    "overlay.appendChild(ta);"
    "overlay.addEventListener('click',function(e){if(e.target===overlay)overlay.remove();});"
    "document.body.appendChild(overlay);"
    "ta.focus();"
    "ta.select();"
    "}else{"
    "note.textContent='No secondary channel here — you\\'re already on "
    "your account\\'s default channel. Leave Swayve\\'s channel ID field "
    "blank.';"
    "overlay.addEventListener('click',function(){overlay.remove();});"
    "document.body.appendChild(overlay);"
    "}"
    "})();";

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
    message:
        'Paste the address of a public repository that publishes a '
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
    message:
        'v${manifest.version}, from ${chosen.location}.\n\n'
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

/// Asks a GitHub repository whether it has a newer version of [plugin].
///
/// The bundled manifest is the only thing that has ever spoken for a
/// first-party plugin's version, and it is refreshed from the code compiled
/// into this build — correct, but it means the app can only tell you about
/// versions it already shipped. A plugin's own repository knows sooner. So
/// this asks it directly, at the address the person pastes, and remembers that
/// address so the next check does not ask for it again.
///
/// What can be done with the answer depends on where the plugin's code lives,
/// and the two cases are genuinely different rather than two spellings of one:
///
/// * A plugin this build compiled in ([PluginManager.isCompiledInto]) cannot
///   be updated from a repository. Its Dart is linked into the binary, so only
///   a manifest would arrive, and importing that would declare settings no
///   running code reads. A newer version there is a reason to update Swayve
///   itself, and this says so rather than offering a button that would look
///   like it worked.
/// * Anything else keeps the manifest it was imported with, so a newer one can
///   be imported over it — the same [PluginManager.importManifest] path the
///   first install used, permission summary and all.
Future<void> checkPluginForUpdate(
  BuildContext context,
  InstalledPlugin plugin,
) async {
  final manager = context.read<PluginManager>();
  final remembered = manager.updateSourceFor(plugin.id);

  final input = await showAdaptivePrompt(
    context,
    title: 'Check for updates',
    message: remembered == null
        ? 'Paste the address of the public repository that publishes '
              '${plugin.name}.'
        : 'Checking ${plugin.name} against the repository you used last '
              'time. Paste a different one to change it.',
    hint: 'github.com/owner/repo',
    initialValue: remembered ?? '',
    confirmLabel: 'Check',
  );
  if (input == null || input.trim().isEmpty || !context.mounted) return;

  final result = await manager.checkRepositoryForUpdate(
    pluginId: plugin.id,
    input: input.trim(),
  );
  if (!context.mounted) return;

  switch (result.outcome) {
    case PluginUpdateOutcome.unreadable:
      showAppMessage(
        context,
        manager.error ?? 'That repository could not be read.',
        isError: true,
      );
      manager.clearError();
      return;

    case PluginUpdateOutcome.notInRepository:
      showAppMessage(
        context,
        'That repository does not publish ${plugin.name}.',
        isError: true,
      );
      return;

    case PluginUpdateOutcome.upToDate:
      showAppMessage(
        context,
        '${plugin.name} v${plugin.version} is the newest published version.',
      );
      return;

    case PluginUpdateOutcome.updateAvailable:
      break;
  }

  final found = result.plugin!;
  final available = found.manifest.version;

  // Reported the same way the other three outcomes are, rather than as a
  // dialog: a confirmation with nothing to confirm would be asking somebody to
  // approve a fact.
  if (manager.isCompiledInto(plugin.id)) {
    showAppMessage(
      context,
      '${plugin.name} v$available is out. It is built into Swayve, so it '
      'arrives when Swayve does — check for an app update.',
    );
    return;
  }

  final permissions = found.manifest.permissions.map(_permissionLabel).toList();
  final grants = permissions.isEmpty
      ? '${found.manifest.name} asks for no special access.'
      : '${found.manifest.name} will be able to:\n'
            '${permissions.map((p) => '• $p').join('\n')}';
  final confirmed = await showAdaptiveConfirm(
    context,
    title: 'Update ${plugin.name} to v$available?',
    message: 'You have v${plugin.version}. From ${found.location}.\n\n$grants',
    confirmLabel: 'Update',
  );
  if (!confirmed || !context.mounted) return;

  await manager.importManifest(found.manifest);
  if (!context.mounted) return;
  final error = manager.error;
  showAppMessage(
    context,
    error ?? '${found.manifest.name} updated to v$available.',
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
