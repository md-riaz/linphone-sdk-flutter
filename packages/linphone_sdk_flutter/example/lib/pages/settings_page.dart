import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
import 'package:material_ui/material_ui.dart';

import '../sip_controller.dart';
import '../widgets/avatar.dart';
import 'diagnostics_page.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({required this.controller, super.key});

  final SipController controller;

  @override
  Widget build(BuildContext context) {
    final info = LinphoneSdk.buildInfo;
    final account = controller.account;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        _Section(
          title: 'Account',
          children: [
            ListTile(
              leading: Avatar(name: account?.user ?? ''),
              title: Text(account?.user ?? ''),
              subtitle: Text(account?.server ?? ''),
              trailing: TextButton(
                onPressed: controller.busy || controller.calls.isNotEmpty
                    ? null
                    : controller.signOut,
                child: const Text('Sign out'),
              ),
            ),
          ],
        ),
        _Section(
          title: 'Calls',
          children: [
            if (controller.supports(SipCapability.foregroundService))
              SwitchListTile(
                secondary: const Icon(Icons.notifications_active_outlined),
                title: const Text('Keep running in the background'),
                subtitle: const Text(
                  'Receive calls while the app is closed, with a notification',
                ),
                value: controller.keepRunning,
                onChanged: controller.busy ? null : controller.setKeepRunning,
              ),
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
                  'Applies to new calls and conferences. Get consent where '
                  'the law requires it.',
                ),
                value: controller.allowRecording,
                onChanged: controller.setAllowRecording,
              ),
          ],
        ),
        if (controller.recordings.isNotEmpty)
          _Section(
            title: 'Recordings',
            children: [
              for (final path in controller.recordings)
                ListTile(
                  leading: const Icon(Icons.audio_file_outlined),
                  title: SelectableText(path),
                ),
            ],
          ),
        _Section(
          title: 'About',
          children: [
            if (controller.supports(SipCapability.logs))
              ListTile(
                leading: const Icon(Icons.bug_report_outlined),
                title: const Text('Diagnostics'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => showDiagnostics(context, controller),
              ),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: Text('linphone_sdk_flutter ${info.packageVersion}'),
              subtitle: Text('Liblinphone ${info.pinnedNativeSdkVersion}'),
            ),
          ],
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
              child: Text(
                title,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Card(
              child: Column(
                children: [
                  for (final (index, child) in children.indexed) ...[
                    if (index > 0) const Divider(indent: 56),
                    child,
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
