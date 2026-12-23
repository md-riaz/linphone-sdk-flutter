import 'package:material_ui/material_ui.dart';

/// Spreads [children] over the full height, or scrolls if they do not fit.
class FillOrScroll extends StatelessWidget {
  const FillOrScroll({
    required this.children,
    this.maxWidth = 420,
    this.padding = const EdgeInsets.all(24),
    this.alignment = MainAxisAlignment.spaceBetween,
    super.key,
  });

  final List<Widget> children;
  final double maxWidth;
  final EdgeInsets padding;
  final MainAxisAlignment alignment;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => SingleChildScrollView(
      padding: padding,
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: maxWidth,
            minHeight: (constraints.maxHeight - padding.vertical).clamp(
              0,
              double.infinity,
            ),
          ),
          child: Column(
            mainAxisAlignment: alignment,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 24,
            children: children,
          ),
        ),
      ),
    ),
  );
}
