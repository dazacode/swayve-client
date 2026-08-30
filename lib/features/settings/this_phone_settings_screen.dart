import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import 'settings_kit.dart';

/// What this phone calls itself, on whichever library is asking.
class ThisPhoneSettingsScreen extends StatelessWidget {
  const ThisPhoneSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();

    return Scaffold(
      backgroundColor: context.music.canvas,
      body: AppPage(
        title: 'This phone',
        leading: AppIconButton(
          icon: AppIcons.back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        slivers: [
          SettingsList.sliver(
            children: [
              DeviceNameSection(
                title: 'This phone',
                hint: 'What your libraries list this phone as',
                example: 'My iPhone',
                name: mobile.identity.name,
                onRename: mobile.rename,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
