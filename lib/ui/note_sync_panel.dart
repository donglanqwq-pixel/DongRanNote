import 'dart:async';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart';

import '../data/library_repository.dart';

import 'package:qr/qr.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../platform/note_sync_controller.dart';
import 'common.dart';
import 'library_background.dart';
import 'note_dialog.dart';
import 'note_dialog_route.dart';
import 'menu_motion.dart';
import 'preference_group.dart';
import 'note_device_presentation.dart';
import 'note_menu.dart' show NoteGlassSurface, noteDestructiveButtonStyleFor;

part 'note_sync_account_section.dart';
part 'note_sync_library_section.dart';

Future<void> showNoteSyncPanel(
  BuildContext context,
  NoteSyncController controller, {
  LibraryRepository? repository,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute<void>(
    builder: (context) {
      final page = Scaffold(
        backgroundColor: Colors.transparent,
        body: LibraryGlassSurface(
          child: SafeArea(
            child: Focus(
              autofocus: true,
              onKeyEvent: (_, event) {
                if (event is! KeyDownEvent ||
                    event.logicalKey != LogicalKeyboardKey.escape ||
                    ModalRoute.isCurrentOf(context) != true) {
                  return KeyEventResult.ignored;
                }
                unawaited(Navigator.of(context).maybePop());
                return KeyEventResult.handled;
              },
              child: NoteSyncPanel(
                controller: controller,
                repository: repository,
              ),
            ),
          ),
        ),
      );
      return repository == null
          ? Material(child: page)
          : LibraryBackground(
              repository: repository,
              blurWallpaper: true,
              child: page,
            );
    },
  ),
);

class NoteSyncPanel extends StatefulWidget {
  const NoteSyncPanel({
    super.key,
    required this.controller,
    this.repository,
    this.onBack,
  });
  final VoidCallback? onBack;
  final LibraryRepository? repository;
  final NoteSyncController controller;

  @override
  State<NoteSyncPanel> createState() => _NoteSyncPanelState();
}

class _NoteSyncPanelState extends State<NoteSyncPanel> {
  bool _working = false;
  String? _error;
  final _scroll = ScrollController();
  int _accountRefresh = 0;
  String? _recipientOwner;
  Future<List<NoteFileRecipient>>? _recipientRead;

  Future<void> _refresh() => _run(() async {
    if (controller.initializationFailed) {
      await controller.initialize();
    } else {
      await controller.refresh();
      _accountRefresh++;
      _recipientRead = SynchronousFuture(
        orderedFileRecipients(controller.cachedFileRecipients),
      );
    }
  });
  NoteSyncController get controller => widget.controller;
  bool get _busy => _working || controller.busy || controller.loading;
  // File delivery belongs to the application, not this route.
  bool _authorizing = false;

  Future<void> _run(
    Future<void> Function() action, {
    bool queue = false,
    bool signIn = false,
  }) async {
    if (_busy && !queue) return;
    setState(() {
      _working = true;
      _authorizing = signIn;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      // Live failures are rendered from the controller. A second local copy
      // would outlive recovery while this panel is open.
      if (mounted &&
          !controller.initializationFailed &&
          controller.failure == null) {
        setState(
          () => _error = switch (error) {
            StateError() => error.message,
            UnsupportedError() => error.message ?? '',
            FormatException() => error.message,
            _ => error.toString(),
          },
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _working = false;
          _authorizing = false;
        });
      }
    }
  }

  NoteLoginRequest? _request;
  _PairCode? _pairCode;
  Timer? _pollTimer;
  bool _browser = false;

  Future<void> _login({required bool browser}) => _run(() async {
    final owner = controller;
    final request = await owner.beginLogin();
    if (request == null) return;
    if (!mounted) {
      await owner.cancelLogin(request.id);
      return;
    }
    setState(() {
      _request = request;
      _pairCode = _PairCode(request.qrPayload);
      _browser = browser;
    });
    if (browser) {
      var launched = false;
      try {
        launched = await launchUrl(
          request.browserUrl,
          mode: LaunchMode.externalApplication,
        );
      } catch (_) {
        launched = false;
      }
      if (!mounted || _request != request) return;
      if (!launched) {
        await _cancelLogin();
        throw StateError('无法打开系统浏览器');
      }
    }
    _schedulePoll(request);
  }, signIn: true);

  void _schedulePoll(NoteLoginRequest request) {
    _pollTimer = Timer(const Duration(seconds: 2), () async {
      if (!mounted || _request != request) return;
      try {
        final finished = await controller.pollLogin(request.id);
        if (!mounted || _request != request) return;
        if (finished) {
          setState(() => _request = null);
        } else {
          _schedulePoll(request);
        }
      } catch (error) {
        if (!mounted || _request != request) return;
        setState(
          () => _error = error is StateError ? error.message : '登录未完成，请重新登录',
        );
        await _cancelLogin();
      }
    });
  }

  Future<void> _cancelLogin() async {
    _pollTimer?.cancel();
    final request = _request;
    if (request == null) return;
    setState(() => _request = null);
    await _discard(controller, request.id);
  }

  static Future<void> _discard(NoteSyncController owner, String id) async {
    try {
      await owner.cancelLogin(id);
    } catch (_) {
      // The request is also invalidated on actor shutdown or next login.
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    _pollTimer?.cancel();
    if (_request case final request?) {
      unawaited(_discard(controller, request.id));
    }
    super.dispose();
  }

  Widget _loginOptions() {
    if (_request case final request?) {
      return Column(
        key: ValueKey(request.id),
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!_browser)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: SizedBox.square(
                dimension: 208,
                child: CustomPaint(
                  key: const ValueKey('note-login-qr'),
                  painter: _pairCode,
                ),
              ),
            ),
          Text(
            _browser ? '等待浏览器授权' : '使用 GlobalSend 扫码确认',
            textAlign: TextAlign.center,
          ),
        ],
      );
    }
    return Wrap(
      key: const ValueKey('note-login-methods'),
      spacing: 12,
      runSpacing: 8,
      children: [
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _login(browser: false),
          icon: const Icon(LucideIcons.qrCode, size: 18),
          label: const Text('扫码登录'),
        ),
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _login(browser: true),
          icon: const Icon(LucideIcons.globe, size: 18),
          label: const Text('账号密码登录'),
        ),
      ],
    );
  }

  Future<void> _associate() => _run(() async {
    await controller.associateWithLocalGlobalSend();
  }, signIn: true);

  Future<void> _exitSync() async {
    final confirmed = await confirmAction(
      context,
      '退出账号？',
      controller.supportsLibraryExchange
          ? '停止本机笔记同步并取消未完成的文件发送任务，保留本地笔记。'
          : '取消本机未完成的文件发送任务，保留本地笔记。',
      action: '退出',
    );
    if (!confirmed || !mounted) return;
    await _run(controller.exitSync, queue: true);
  }

  void _back() {
    if (widget.onBack case final back?) {
      back();
    } else {
      unawaited(Navigator.of(context).maybePop());
    }
  }

  Widget _transition(Widget child) => AnimatedSize(
    duration: const Duration(milliseconds: 220),
    curve: Curves.easeInOutCubic,
    alignment: Alignment.topLeft,
    child: NoteContentTransition(
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.topLeft,
        children: [...previous, ?current],
      ),
      child: child,
    ),
  );

  Widget _devices() {
    final owner = controller.installationId;
    if (_recipientOwner != owner) {
      _recipientOwner = owner;
      _recipientRead = null;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PreferenceHeading('发送设备'),
        PreferenceGroup(
          children: [
            FutureBuilder(
              key: ValueKey((controller, owner)),
              future: _recipientRead ??= controller.fileRecipients().then(
                orderedFileRecipients,
              ),
              builder: (_, state) => _transition(_deviceContents(state)),
            ),
          ],
        ),
      ],
    );
  }

  Widget _deviceContents(AsyncSnapshot<List<NoteFileRecipient>> state) {
    if (state.connectionState == ConnectionState.waiting) {
      return const Padding(
        key: ValueKey('recipients-loading'),
        padding: EdgeInsets.all(14),
        child: LinearProgressIndicator(),
      );
    }
    if (state.hasError) {
      return Padding(
        key: const ValueKey('recipients-error'),
        padding: const EdgeInsets.all(14),
        child: Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text('无法读取发送设备，请重试'),
            TextButton(
              onPressed: () => setState(() => _recipientRead = null),
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    final recipients = state.requireData;
    if (recipients.isEmpty) {
      return const Padding(
        key: ValueKey('recipients-empty'),
        padding: EdgeInsets.all(14),
        child: Text('暂无可发送设备'),
      );
    }
    return Column(
      key: const ValueKey('recipients-list'),
      children: [
        for (final recipient in recipients)
          ListTile(
            leading: Icon(noteDeviceIcon(recipient.platform), size: 20),
            title: Text(recipient.name),
            subtitle: Text(
              [
                notePlatformName(recipient.platform),
                recipient.applicationName,
              ].where((label) => label.isNotEmpty).join(' · '),
            ),
          ),
      ],
    );
  }

  Widget _content() {
    if (!controller.registered) _recipientRead = null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _transition(
          controller.registered
              ? Column(
                  key: const ValueKey('account-content'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    PreferenceHeading(
                      controller.supportsAccountManagement ? '账号与本机' : '本机',
                    ),
                    PreferenceGroup(
                      children: [
                        if (controller.supportsAccountManagement)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 6, 4, 0),
                            child: _AccountSection(
                              key: ValueKey((
                                controller,
                                controller.installationId,
                              )),
                              controller: controller,
                              refresh: _accountRefresh,
                            ),
                          ),
                        ListTile(
                          title: Text('本机：${controller.deviceName ?? '未命名设备'}'),
                          trailing: const Icon(
                            LucideIcons.chevronRight,
                            size: 18,
                          ),
                          onTap: _showConnection,
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    if (controller.supportsLibraryExchange) ...[
                      _LibraryExchangeSection(
                        key: ValueKey((controller, controller.installationId)),
                        controller: controller,
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (controller.supportsImageRelay) ...[
                      _LibraryExchangeSection(
                        key: ValueKey((
                          'image-relay',
                          controller,
                          controller.installationId,
                        )),
                        controller: controller,
                        imageRelay: true,
                        refresh: _accountRefresh,
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (controller.supportsFileDelivery) _devices(),
                  ],
                )
              : Column(
                  key: const ValueKey('login-content'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (controller.supportsIndependentLogin)
                      _transition(_loginOptions()),
                    const SizedBox(height: 12),
                    _transition(
                      _request != null
                          ? Align(
                              key: const ValueKey('cancel-login'),
                              alignment: Alignment.centerLeft,
                              child: OutlinedButton(
                                onPressed: _cancelLogin,
                                child: const Text('取消登录'),
                              ),
                            )
                          : controller.supportsLocalAssociation
                          ? Align(
                              key: const ValueKey('associate-login'),
                              alignment: Alignment.centerLeft,
                              child: FilledButton(
                                key: const ValueKey('note-sync-configure'),
                                onPressed: _busy ? null : _associate,
                                child: const Text('关联 GlobalSend'),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
        ),
        NotePresence(
          visible: (_error ?? controller.failure) != null,
          axis: Axis.vertical,
          child: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              _error ?? controller.failure ?? '',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        ),
      ],
    );
  }

  void _showConnection() => showNoteDialog<void>(
    context: context,
    builder: (detailsContext) => NoteDialog(
      title: '连接信息',
      width: 420,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SelectableText(controller.origin ?? ''),
          const SizedBox(height: 8),
          SelectableText('本机：${controller.deviceId ?? ''}'),
          if (controller.installationId case final installation?)
            SelectableText('安装 ID：$installation'),
          Row(
            children: [
              Expanded(child: Text(controller.deviceName ?? '本机名称')),
              IconButton(
                tooltip: '修改本机名称',
                icon: const Icon(LucideIcons.pencil, size: 18),
                onPressed: () async {
                  final name = await requestText(
                    detailsContext,
                    '修改本机名称',
                    value: controller.deviceName ?? '',
                  );
                  if (name == null || !detailsContext.mounted || !mounted) {
                    return;
                  }
                  Navigator.pop(detailsContext);
                  await _run(() => controller.renameDevice(name), queue: true);
                },
              ),
            ],
          ),
        ],
      ),
      actions: [
        if (controller.canExitSync)
          TextButton(
            key: const ValueKey('note-sync-exit'),
            onPressed: () {
              Navigator.pop(detailsContext);
              unawaited(_exitSync());
            },
            child: const Text('退出账号'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(detailsContext),
          child: const Text('关闭'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Theme(
    data: Theme.of(context).copyWith(visualDensity: VisualDensity.standard),
    child: AnimatedBuilder(
      animation: controller,
      builder: (context, _) => PopScope<void>(
        canPop: !_authorizing,
        child: LayoutBuilder(
          builder: (context, bounds) {
            final inset = bounds.maxWidth < 600 ? 16.0 : 24.0;
            return Column(
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(inset - 8, 8, inset, 8),
                  child: Row(
                    children: [
                      IconButton(
                        key: const ValueKey('note-sync-back'),
                        onPressed: _authorizing ? null : _back,
                        tooltip: '返回',
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 44,
                        ),
                        icon: const Icon(LucideIcons.arrowLeft, size: 21),
                      ),
                      const SizedBox(width: 6),
                      const Expanded(child: _SyncPanelTitle()),
                      if (controller.registered)
                        IconButton(
                          key: const ValueKey('note-sync-info'),
                          tooltip: '连接信息',
                          onPressed: _showConnection,
                          icon: const Icon(LucideIcons.info, size: 20),
                        ),
                      IconButton(
                        key: const ValueKey('note-sync-refresh'),
                        tooltip: controller.initializationFailed
                            ? '重新初始化'
                            : '刷新设备',
                        onPressed: _busy ? null : _refresh,
                        icon: const Icon(LucideIcons.refreshCw, size: 20),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    controller: _scroll,
                    padding: EdgeInsets.fromLTRB(inset, 4, inset, 24),
                    child: _content(),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

class _SyncPanelTitle extends StatelessWidget {
  const _SyncPanelTitle();

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.headlineSmall
        ?.copyWith(fontWeight: FontWeight.bold);
    return LayoutBuilder(
      builder: (context, bounds) {
        final measure = TextPainter(
          text: TextSpan(text: '同步与发送', style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        final fits = measure.width <= bounds.maxWidth;
        measure.dispose();
        return Text(
          fits ? '同步与发送' : '同步\n与发送',
          semanticsLabel: '同步与发送',
          style: style,
        );
      },
    );
  }
}

class _PairCode extends CustomPainter {
  _PairCode(this.payload)
    : image = QrImage(
        QrCode.fromData(
          data: payload,
          errorCorrectLevel: QrErrorCorrectLevel.M,
        ),
      );
  final String payload;
  final QrImage image;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..isAntiAlias = false
      ..color = Colors.white;
    canvas.drawRect(Offset.zero & size, paint);
    final count = image.moduleCount;
    final step = size.shortestSide / (count + 8);
    paint.color = Colors.black;
    for (var y = 0; y < count; y++) {
      for (var x = 0; x < count; x++) {
        if (image.isDark(y, x)) {
          canvas.drawRect(
            Rect.fromLTWH((x + 4) * step, (y + 4) * step, step, step),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_PairCode oldDelegate) => payload != oldDelegate.payload;
}
