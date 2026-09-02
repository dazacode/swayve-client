import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/utils/formatting.dart';
import '../../core/widgets/app_page.dart';
// For [showAppMessage] — hiding its own `EmptyState`/`SectionHeader`, which
// are older duplicates of the ones `design/design.dart` already provides.
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';
import 'settings_kit.dart';

/// What the computer can do for a phone that has less room than it does.
///
/// Desktop-only, and always shown inside the settings pane — there is nowhere
/// else in the desktop shell that leads here — so this never wraps itself in
/// a `Scaffold`.
class ConversionSettingsScreen extends StatelessWidget {
  const ConversionSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return AppPage(
      title: 'Converting for phones',
      slivers: [
        SettingsList.sliver(children: const [_ConversionSection()]),
      ],
    );
  }
}

/// Its job is to answer one question honestly: is there an encoder here or
/// not. When there isn't, the app still works — phones receive files exactly as
/// stored — and this section says so plainly rather than leaving someone to
/// wonder why a quality setting on their phone appears to do nothing.
class _ConversionSection extends StatefulWidget {
  const _ConversionSection();

  @override
  State<_ConversionSection> createState() => _ConversionSectionState();
}

class _ConversionSectionState extends State<_ConversionSection> {
  int? _cacheBytes;
  bool _clearing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
  }

  Future<void> _measure() async {
    final desktop = context.read<DesktopController>();
    final size = await desktop.transcoder.cacheSizeBytes();
    if (!mounted) return;
    setState(() => _cacheBytes = size);
  }

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();
    final transcoder = desktop.transcoder;
    final available = transcoder.isAvailable;
    final encoderPath = transcoder.lookup.encoder?.path;

    return SettingsSection(
      title: 'Converting for phones',
      rows: [
        SettingsRow(
          label: 'Encoder',
          trailing: StatusLabel(
            available ? 'Ready' : 'Not available',
            tone: available ? StatusTone.positive : StatusTone.caution,
          ),
        ),
        if (available) ...[
          SettingsRow(
            label: 'Converted copies held',
            value: _cacheBytes == null ? '—' : formatBytes(_cacheBytes!),
            mono: _cacheBytes != null,
          ),
          SettingsRow(
            label: 'Converting now',
            value: transcoder.isConverting
                ? pluralize(transcoder.activeConversions, 'song')
                : 'Nothing',
          ),
        ],
      ],
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SettingsNote(
            'A phone can ask for smaller copies. This computer makes them, '
            'once, and keeps them for next time.',
          ),
          // When there is no encoder the message is a sentence worth reading;
          // when there is one it is an ffmpeg banner, which is a diagnostic and
          // lives under Advanced with the rest of them.
          if (!available) ...[
            const SizedBox(height: AppSpace.xs),
            SettingsNote(transcoder.lookup.message),
          ],
          if (available) ...[
            const SizedBox(height: AppSpace.md),
            SettingsActions([
              SettingsAction(
                label: 'Clear converted copies',
                busy: _clearing,
                onPressed: _clearing ? null : _clear,
              ),
            ]),
            const SizedBox(height: AppSpace.xs),
            const SettingsNote(
              'They rebuild themselves the next time a phone asks, so this '
              'costs time and nothing else.',
              quiet: true,
            ),
          ],
          SettingsAdvanced(
            rows: [
              SettingsRow(
                label: 'Encoder report',
                value: transcoder.lookup.message,
                mono: true,
              ),
              if (encoderPath != null)
                SettingsRow(
                  label: 'Encoder path',
                  value: encoderPath,
                  mono: true,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _clear() async {
    setState(() => _clearing = true);
    final freed = await context.read<DesktopController>().clearTranscodeCache();
    if (!mounted) return;
    setState(() {
      _clearing = false;
      _cacheBytes = 0;
    });
    showAppMessage(context, '${formatBytes(freed)} freed.');
  }
}
