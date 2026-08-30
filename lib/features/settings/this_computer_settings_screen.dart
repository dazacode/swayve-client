import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/widgets/app_page.dart';
import '../../desktop/desktop_controller.dart';
import 'settings_kit.dart';

/// What this computer calls itself, on whichever phone is asking.
///
/// Desktop-only, and always shown inside the settings pane rather than pushed
/// — there is nowhere else in the desktop shell that leads here — so unlike
/// most of the settings screens this one never wraps itself in a `Scaffold`.
class ThisComputerSettingsScreen extends StatelessWidget {
  const ThisComputerSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();

    return AppPage(
      title: 'This computer',
      slivers: [
        SettingsList.sliver(
          children: [
            DeviceNameSection(
              title: 'This computer',
              hint: 'Shown on your phone when pairing',
              example: 'My PC',
              name: desktop.identity.name,
              onRename: desktop.rename,
            ),
          ],
        ),
      ],
    );
  }
}
