import 'package:material_ui/material_ui.dart';

import '../sip_controller.dart';
import 'call_page.dart';
import 'dialer_page.dart';
import 'history_page.dart';
import 'settings_page.dart';

/// Phones show a call full screen. Wide windows show it beside the pages.
class HomePage extends StatefulWidget {
  const HomePage({required this.controller, super.key});

  final SipController controller;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  static const _tabs = [
    (label: 'Keypad', icon: Icons.dialpad),
    (label: 'Recent', icon: Icons.history),
    (label: 'Settings', icon: Icons.settings_outlined),
  ];

  int _tab = 0;

  /// On a phone, the user can leave the call screen to dial a second call.
  bool _callHidden = false;
  int _callCount = 0;

  SipController get _sip => widget.controller;

  @override
  void initState() {
    super.initState();
    _callCount = _sip.calls.length;
    _sip.addListener(_showNewCall);
  }

  @override
  void dispose() {
    _sip.removeListener(_showNewCall);
    super.dispose();
  }

  void _showNewCall() {
    if (_sip.calls.length > _callCount && _callHidden) {
      setState(() => _callHidden = false);
    }
    _callCount = _sip.calls.length;
  }

  void _addCall() => setState(() {
    _callHidden = true;
    _tab = 0;
  });

  Future<void> _callBack(String address) async {
    if (await _sip.dial(address) && mounted) {
      setState(() => _callHidden = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final inCall = _sip.calls.isNotEmpty;
    if (inCall && !wide && !_callHidden) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (_, _) => setState(() => _callHidden = true),
        child: Scaffold(
          body: SafeArea(
            child: CallPage(controller: _sip, onAddCall: _addCall),
          ),
        ),
      );
    }

    final page = switch (_tab) {
      0 => DialerPage(controller: _sip, onCall: _callBack),
      1 => HistoryPage(controller: _sip, onCall: _callBack),
      _ => SettingsPage(controller: _sip),
    };
    return Scaffold(
      appBar: AppBar(
        title: Text(_tabs[_tab].label),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: _StatusChip(controller: _sip),
          ),
        ],
      ),
      body: SafeArea(
        child: Row(
          children: [
            if (wide)
              NavigationRail(
                selectedIndex: _tab,
                onDestinationSelected: (tab) => setState(() => _tab = tab),
                labelType: NavigationRailLabelType.all,
                destinations: [
                  for (final tab in _tabs)
                    NavigationRailDestination(
                      icon: Icon(tab.icon),
                      label: Text(tab.label),
                    ),
                ],
              ),
            Expanded(
              child: Column(
                children: [
                  if (inCall && !wide)
                    ListTile(
                      tileColor: Theme.of(context).colorScheme.primaryContainer,
                      leading: const Icon(Icons.phone_in_talk),
                      title: const Text('Return to call'),
                      onTap: () => setState(() => _callHidden = false),
                    ),
                  Expanded(child: page),
                ],
              ),
            ),
            if (wide && inCall)
              Card(
                margin: const EdgeInsets.all(16),
                child: SizedBox(
                  width: 380,
                  child: CallPage(controller: _sip, onAddCall: _addCall),
                ),
              ),
          ],
        ),
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: _tab,
              onDestinationSelected: (tab) => setState(() => _tab = tab),
              destinations: [
                for (final tab in _tabs)
                  NavigationDestination(icon: Icon(tab.icon), label: tab.label),
              ],
            ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.controller});

  final SipController controller;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (icon, label, color) = switch (controller) {
      SipController(online: false) => (
        Icons.cloud_off_outlined,
        'Offline',
        colors.error,
      ),
      SipController(doNotDisturb: true) => (
        Icons.do_not_disturb_on_outlined,
        'Do not disturb',
        colors.tertiary,
      ),
      _ => (Icons.check_circle_outline, 'Online', colors.primary),
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        Icon(icon, size: 18, color: color),
        Text(label, style: TextStyle(color: color)),
      ],
    );
  }
}
