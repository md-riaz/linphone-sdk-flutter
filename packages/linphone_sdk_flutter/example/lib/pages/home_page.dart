import 'package:material_ui/material_ui.dart';

import '../sip_controller.dart';
import '../theme.dart';
import '../widgets/avatar.dart';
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
    final wide = MediaQuery.sizeOf(context).width >= 1000;
    final inCall = _sip.calls.isNotEmpty;
    if (inCall && !wide && !_callHidden) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (_, _) => setState(() => _callHidden = true),
        child: Scaffold(
          body: CallPage(controller: _sip, onAddCall: _addCall),
        ),
      );
    }

    final page = switch (_tab) {
      0 => DialerPage(controller: _sip, onCall: _callBack),
      1 => HistoryPage(controller: _sip, onCall: _callBack),
      _ => SettingsPage(controller: _sip),
    };
    final content = Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
          child: Row(
            spacing: 12,
            children: [
              Expanded(
                child: Text(
                  _tabs[_tab].label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.headlineSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              if (!wide) _Status(controller: _sip),
            ],
          ),
        ),
        if (inCall && !wide)
          ListTile(
            tileColor: CallColors.answer,
            textColor: Colors.white,
            iconColor: Colors.white,
            leading: const Icon(Icons.phone_in_talk),
            title: const Text('Return to call'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => setState(() => _callHidden = false),
          ),
        Expanded(child: page),
      ],
    );
    return Scaffold(
      body: SafeArea(
        child: !wide
            ? content
            : Row(
                children: [
                  _Sidebar(
                    controller: _sip,
                    selected: _tab,
                    onSelected: (tab) => setState(() => _tab = tab),
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(child: content),
                  if (inCall)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: SizedBox(
                          width: 400,
                          child: CallPage(
                            controller: _sip,
                            onAddCall: _addCall,
                          ),
                        ),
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

/// Navigation and account for wide windows.
class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.controller,
    required this.selected,
    required this.onSelected,
  });

  final SipController controller;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final user = controller.account?.user ?? '';
    return Material(
      color: colors.surfaceContainerLowest,
      child: SizedBox(
        width: 232,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            spacing: 4,
            children: [
              Expanded(
                child: ListView(
                  children: [
                    for (final (index, tab) in _HomePageState._tabs.indexed)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: ListTile(
                          leading: Icon(tab.icon),
                          title: Text(tab.label),
                          selected: index == selected,
                          selectedTileColor: colors.primary.withValues(
                            alpha: 0.1,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          onTap: () => onSelected(index),
                        ),
                      ),
                  ],
                ),
              ),
              const Divider(),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                leading: Avatar(name: user, size: 40),
                title: Text(user, overflow: TextOverflow.ellipsis),
                subtitle: _Status(controller: controller),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Status extends StatelessWidget {
  const _Status({required this.controller});

  final SipController controller;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (label, color) = switch (controller) {
      SipController(online: false) => ('Offline', colors.error),
      SipController(doNotDisturb: true) => (
        'Do not disturb',
        const Color(0xFFD97706),
      ),
      _ => ('Online', const Color(0xFF17A34A)),
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 8,
      children: [
        Icon(Icons.circle, size: 10, color: color),
        Flexible(
          child: Text(
            label,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: colors.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}
