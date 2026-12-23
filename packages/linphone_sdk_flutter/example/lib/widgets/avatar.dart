import 'package:material_ui/material_ui.dart';

/// Initials on a color that stays the same for the same name.
class Avatar extends StatelessWidget {
  const Avatar({required this.name, this.size = 44, super.key});

  final String name;
  final double size;

  static const _colors = [
    Color(0xFF3B5BDB),
    Color(0xFF0B7285),
    Color(0xFF7048A8),
    Color(0xFF9C4221),
    Color(0xFF2F6F4F),
    Color(0xFFA23A66),
  ];

  @override
  Widget build(BuildContext context) {
    final words = name.trim().split(RegExp(r'\s+'));
    final initials = [
      for (final word in words.take(2))
        if (word.isNotEmpty) word.characters.first.toUpperCase(),
    ].join();
    // A plain number has no useful initials.
    final isNumber = RegExp(r'^[\d+*#\s-]*$').hasMatch(name);
    final hash = name.codeUnits.fold(0, (sum, unit) => sum + unit);
    return ExcludeSemantics(
      child: CircleAvatar(
        radius: size / 2,
        backgroundColor: _colors[hash % _colors.length],
        foregroundColor: Colors.white,
        child: isNumber
            ? Icon(Icons.person, size: size * 0.55)
            : Text(
                initials,
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                  fontSize: size * 0.36,
                  fontWeight: FontWeight.w500,
                ),
              ),
      ),
    );
  }
}
