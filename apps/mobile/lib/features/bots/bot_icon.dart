import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

enum BotGlyph {
  bot('bot'),
  selected('bot_selected'),
  request('bot_worker_add'),
  schedule('bot_schedule'),
  workers('bot_workers');

  const BotGlyph(this.asset);
  final String asset;
}

class BotIcon extends StatelessWidget {
  const BotIcon(this.glyph, {super.key, this.size, this.color});

  final BotGlyph glyph;
  final double? size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final dimension = size ?? theme.size ?? 24;
    return Center(
      widthFactor: 1,
      heightFactor: 1,
      child: SvgPicture.asset(
        'assets/icons/${glyph.asset}.svg',
        width: dimension,
        height: dimension,
        excludeFromSemantics: true,
        colorFilter: ColorFilter.mode(
          color ?? theme.color ?? Theme.of(context).colorScheme.onSurface,
          BlendMode.srcIn,
        ),
      ),
    );
  }
}
