import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
import 'package:material_ui/material_ui.dart';

import '../sip_controller.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({required this.controller, super.key});

  final SipController controller;

  @override
  Widget build(BuildContext context) {
    final info = LinphoneSdk.buildInfo;
    return ListView(
      children: [
        ListTile(
          leading: const Icon(Icons.person_outline),
          title: Text(controller.account?.user ?? ''),
          subtitle: Text(controller.account?.server ?? ''),
          trailing: TextButton(
            onPressed: controller.busy || controller.calls.isNotEmpty
                ? null
                : controller.signOut,
            child: const Text('Sign out'),
          ),
        ),
        const Divider(),
        if (controller.supports(SipCapability.doNotDisturb))
          SwitchListTile(
            secondary: const Icon(Icons.do_not_disturb_on_outlined),
            title: const Text('Do not disturb'),
            subtitle: const Text('Decline new calls in this app'),
            value: controller.doNotDisturb,
            onChanged: controller.busy ? null : controller.setDoNotDisturb,
          ),
        if (controller.supports(SipCapability.recording))
          SwitchListTile(
            secondary: const Icon(Icons.fiber_manual_record_outlined),
            title: const Text('Allow call recording'),
            subtitle: const Text(
              'Adds a record button to new calls. Get consent where the law '
              'requires it.',
            ),
            value: controller.allowRecording,
            onChanged: controller.setAllowRecording,
          ),
        for (final path in controller.recordings)
          ListTile(
            leading: const Icon(Icons.audio_file_outlined),
            title: const Text('Recording'),
            subtitle: SelectableText(path),
          ),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.info_outline),
          title: Text('linphone_sdk_flutter ${info.packageVersion}'),
          subtitle: Text('Liblinphone ${info.pinnedNativeSdkVersion}'),
        ),
      ],
    );
  }
}
