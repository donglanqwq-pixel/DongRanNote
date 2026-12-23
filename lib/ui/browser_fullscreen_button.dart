import 'package:material_ui/material_ui.dart';

import 'menu_motion.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../platform/browser_fullscreen.dart';

class BrowserFullscreenButton extends StatefulWidget {
  const BrowserFullscreenButton({super.key, this.controller});
  final BrowserFullscreen? controller;
  @override
  State<BrowserFullscreenButton> createState() =>
      _BrowserFullscreenButtonState();
}

class _BrowserFullscreenButtonState extends State<BrowserFullscreenButton> {
  late final BrowserFullscreen controller;
  bool pending = false;
  @override
  void initState() {
    super.initState();
    controller = widget.controller ?? createBrowserFullscreen();
    controller.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _toggle() async {
    if (pending) return;
    final route = ModalRoute.of(context);
    setState(() => pending = true);
    // Direct call preserves browser user activation.
    final result = await controller.toggle();
    if (!mounted) return;
    setState(() => pending = false);
    if (route != null && !route.isCurrent) return;
    final message = switch (result) {
      FullscreenResult.changed => null,
      FullscreenResult.unsupported => '此浏览器不支持全屏，可继续使用。',
      FullscreenResult.denied => '未能进入或退出全屏，可继续使用。',
    };
    if (message != null) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  void dispose() {
    controller.removeListener(_changed);
    if (widget.controller == null) controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return NotePresence(
      visible: controller.available,
      axis: Axis.horizontal,
      child: IconButton(
        tooltip: controller.active ? '退出全屏' : '全屏',
        onPressed: pending ? null : _toggle,
        icon: Icon(
          controller.active ? LucideIcons.minimize : LucideIcons.maximize,
        ),
      ),
    );
  }
}
