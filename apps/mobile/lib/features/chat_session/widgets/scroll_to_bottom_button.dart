import 'package:material_ui/material_ui.dart';

import '../../../widgets/frosted_action_button.dart';

class ScrollToBottomButton extends StatelessWidget {
  final VoidCallback onPressed;

  const ScrollToBottomButton({super.key, required this.onPressed});

  @override
  Widget build(BuildContext context) => FrostedActionButton(
    tapKey: const ValueKey('scroll_to_bottom_button'),
    label: 'Scroll to bottom',
    onPressed: onPressed,
    child: const Icon(Icons.keyboard_arrow_down_rounded),
  );
}
