import 'package:material_ui/material_ui.dart';

/// The twelve telephone keys. Used for dialing and for in-call tones.
class Keypad extends StatelessWidget {
  const Keypad({required this.onKey, this.onLongPressZero, super.key});

  final ValueChanged<String> onKey;
  final VoidCallback? onLongPressZero;

  static const _rows = [
    [('1', ''), ('2', 'ABC'), ('3', 'DEF')],
    [('4', 'GHI'), ('5', 'JKL'), ('6', 'MNO')],
    [('7', 'PQRS'), ('8', 'TUV'), ('9', 'WXYZ')],
    [('*', ''), ('0', '+'), ('#', '')],
  ];

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 14,
      children: [
        for (final row in _rows)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: 24,
            children: [
              for (final (key, letters) in row)
                SizedBox.square(
                  dimension: 76,
                  child: TextButton(
                    key: Key('key $key'),
                    style: TextButton.styleFrom(
                      shape: const CircleBorder(),
                      padding: EdgeInsets.zero,
                      backgroundColor: colors.surfaceContainerHigh,
                      foregroundColor: colors.onSurface,
                    ),
                    onPressed: () => onKey(key),
                    onLongPress: key == '0' ? onLongPressZero : null,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          key,
                          textScaler: TextScaler.noScaling,
                          style: const TextStyle(
                            fontSize: 30,
                            height: 1.1,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                        if (letters.isNotEmpty)
                          Text(
                            letters,
                            textScaler: TextScaler.noScaling,
                            style: TextStyle(
                              fontSize: 10,
                              letterSpacing: 1.5,
                              fontWeight: FontWeight.w500,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
      ],
    );
  }
}
