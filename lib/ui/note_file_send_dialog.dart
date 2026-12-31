import 'dart:async';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../core/models.dart' show newId;
import '../platform/note_sync_controller.dart';
import 'common.dart' show confirmAction;
import 'file_delivery_actions.dart' show PreparedNoteFile;
import 'menu_motion.dart';
import 'note_device_presentation.dart';
import 'note_dialog.dart';
import 'note_menu.dart'
    show
        NoteGlassSurface,
        noteCommandMenuEntries,
        noteCommandMenuMinWidth,
        selectedMenuItem;
import 'toolbar_popover.dart';

String noteFileStageLabel(NoteFileDeliveryStage stage) => switch (stage) {
  NoteFileDeliveryStage.queued => '已排队',
  NoteFileDeliveryStage.received => '对方已接收',
  NoteFileDeliveryStage.saved => '已保存',
  NoteFileDeliveryStage.applied => '对方已处理',
  NoteFileDeliveryStage.cancelled => '已取消',
  NoteFileDeliveryStage.recovery => '提交待核对',
};

/// The SDK owns delivery after admission; this panel only observes local state.
abstract class _FileSendView extends StatefulWidget {
  const _FileSendView({
    super.key,
    required this.controller,
    required this.prepare,
    required this.sourceIsActive,
    this.closeOnSubmitted = false,
    this.prepareOnSelection = false,
  });
  final NoteFileDeliveryController controller;
  final Future<PreparedNoteFile?> Function() prepare;
  final bool Function() sourceIsActive;
  final bool closeOnSubmitted;
  final bool prepareOnSelection;
  @override
  State<_FileSendView> createState() => _FileSendState();
}

class NoteFileSendDialog extends _FileSendView {
  const NoteFileSendDialog({
    super.key,
    required super.controller,
    required super.prepare,
    required super.sourceIsActive,
    super.closeOnSubmitted,
    super.prepareOnSelection,
  });
}

class NoteFileShareMenu extends _FileSendView {
  const NoteFileShareMenu({
    super.key,
    required super.controller,
    required super.prepare,
    required super.sourceIsActive,
  }) : super(closeOnSubmitted: true);
}

/// Only an explicit absence from the local journal permits resubmission.
enum _Admission { submitting, unknown, absent, confirmed }

class _FileAttempt {
  _FileAttempt(this.recipient, PreparedNoteFile prepared)
    : filename = prepared.filename,
      file = prepared;
  final String id = newId('note-export');
  final NoteFileRecipient recipient;
  final String filename;
  PreparedNoteFile? file;
  _Admission state = _Admission.submitting;
}

class _FileSendState extends State<_FileSendView> {
  bool get _quick => widget is NoteFileShareMenu;
  List<NoteFileRecipient> _recipients = [];
  List<NoteFileTransfer> _transfers = [];
  NoteFileRecipient? _selected;
  _FileAttempt? _attempt;
  String? get _requestId => _attempt?.id;
  bool get _retryAllowed => _attempt?.state == _Admission.absent;
  Future<PreparedNoteFile?>? _preparing;
  String? _error, _recipientError, _historyError;
  bool _busy = false, _refreshing = false, _historyExpanded = false;
  Object? _historyRead;
  Timer? _observation, _submissionTimer;
  static const _readTimeout = Duration(seconds: 10);
  static const _submissionWait = Duration(seconds: 15);
  bool get _active =>
      mounted &&
      widget.sourceIsActive() &&
      ModalRoute.of(context)?.isCurrent != false;
  @override
  void initState() {
    super.initState();
    final controller = widget.controller;
    if (controller is NoteSyncController &&
        controller.cachedFileRecipients.isNotEmpty) {
      _recipients = orderedFileRecipients(controller.cachedFileRecipients);
      if (!_quick) _loadHistory();
    } else {
      _load();
    }
  }

  @override
  void dispose() {
    _observation?.cancel();
    _submissionTimer?.cancel();
    super.dispose();
  }

  void _put(NoteFileTransfer transfer) {
    _historyRead = null;
    if (transfer.requestId == _requestId &&
        transfer.stage != NoteFileDeliveryStage.recovery) {
      // The SDK now owns the original bytes, including network retries.
      _attempt!
        ..state = _Admission.confirmed
        ..file = null;
    }
    final index = _transfers.indexWhere(
      (e) => e.requestId == transfer.requestId,
    );
    if (index < 0) {
      _transfers = [transfer, ..._transfers];
    } else {
      _transfers = [..._transfers]..[index] = transfer;
    }
  }

  bool _finishSubmission(NoteFileTransfer transfer) {
    if (!widget.closeOnSubmitted ||
        !_active ||
        transfer.requestId != _requestId ||
        transfer.stage == NoteFileDeliveryStage.recovery ||
        transfer.stage == NoteFileDeliveryStage.cancelled) {
      return false;
    }
    if (_quick) {
      closeToolbarPopover(context, false);
    } else {
      Navigator.of(context).pop(true);
    }
    return true;
  }

  Future<void> _loadHistory() async {
    if (_attempt != null && _attempt!.state != _Admission.confirmed) return;
    final read = Object();
    setState(() {
      _historyRead = read;
      _historyError = null;
    });
    try {
      final transfers = await widget.controller.fileTransfers().timeout(
        _readTimeout,
      );
      if (!mounted || _historyRead != read) return;
      _transfers = transfers;
    } catch (error) {
      if (!mounted || _historyRead != read) return;
      _historyError = error is TimeoutException
          ? '读取发送记录超时，请刷新重试'
          : '读取发送记录失败：$error';
    } finally {
      if (mounted && _historyRead == read) {
        setState(() => _historyRead = null);
        _watchPending();
      }
    }
  }

  Future<void> _load() async {
    if (_busy || _refreshing) return;
    setState(() {
      _refreshing = true;
      _recipientError = null;
    });
    if (!_quick || _historyExpanded) unawaited(_loadHistory());
    try {
      final recipients = orderedFileRecipients(
        await widget.controller.fileRecipients().timeout(_readTimeout),
      );
      if (!mounted) return;
      setState(() {
        _recipients = recipients;
        if (_requestId == null &&
            !recipients.any((e) => e.key == _selected?.key)) {
          _selected = null;
        }
      });
    } on TimeoutException {
      if (mounted) setState(() => _recipientError = '读取设备超时，请刷新重试');
    } catch (e) {
      if (mounted) setState(() => _recipientError = '读取设备失败：$e');
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Iterable<String> get _pendingIds sync* {
    final attempt = _attempt;
    if (attempt != null && attempt.state == _Admission.unknown) {
      yield attempt.id;
    }
    for (final transfer in _transfers) {
      if (transfer.canCancel ||
          transfer.stage == NoteFileDeliveryStage.recovery) {
        yield transfer.requestId;
      }
    }
  }

  // A one-shot timer also identifies the outstanding read. Cancelling a send
  // retires that read; no periodic timer survives a terminal receipt.
  void _watchPending() {
    if (!mounted ||
        _busy ||
        _observation != null ||
        _attempt?.state == _Admission.submitting ||
        _pendingIds.isEmpty) {
      return;
    }
    _observation = Timer(const Duration(seconds: 1), () => _poll());
  }

  Future<void> _poll() async {
    final watch = _observation;
    try {
      if (!_active) return;
      for (final id in _pendingIds.toSet()) {
        NoteFileTransfer? current;
        try {
          current = await widget.controller.fileTransfer(id);
        } catch (_) {
          // A failed observation says nothing about this or other requests.
          if (!mounted || watch != _observation) return;
          continue;
        }
        if (!mounted || watch != _observation) return;
        if (_observe(id, current)) return;
      }
    } finally {
      if (watch == _observation) {
        _observation = null;
        _watchPending();
      }
    }
  }

  bool _observe(String id, NoteFileTransfer? current) {
    if (current == null) {
      if (_requestId == id && _attempt?.state == _Admission.unknown) {
        setState(() {
          _attempt!.state = _Admission.absent;
          _transfers = _transfers.where((e) => e.requestId != id).toList();
        });
      }
      return false;
    }
    final previous = _transfers
        .where((task) => task.requestId == id)
        .firstOrNull;
    if (previous?.stage != current.stage ||
        previous?.activity != current.activity ||
        previous?.fileCount != current.fileCount) {
      setState(() => _put(current));
    }
    return _finishSubmission(current);
  }

  void _beginAction() {
    _observation?.cancel();
    _observation = null;
    setState(() {
      _historyRead = null;
      _busy = true;
      _error = null;
    });
  }

  void _endAction() {
    if (!mounted) return;
    setState(() => _busy = false);
    _watchPending();
  }

  void _select(NoteFileRecipient recipient) {
    setState(() => _selected = recipient);
    // Only immutable captures opt in. No request or transfer exists until
    // Send; changing the target reuses the same pixels.
    if (widget.prepareOnSelection && _preparing == null && _attempt == null) {
      _preparing = Future.sync(widget.prepare);
      _preparing!.ignore(); // A cancelled dialog has no waiter for errors.
    }
  }

  Future<void> _send() async {
    final recipient = _selected;
    if (_busy ||
        !_active ||
        recipient == null ||
        (_attempt != null && !_retryAllowed)) {
      return;
    }
    _beginAction();
    _historyError = null;
    try {
      var attempt = _attempt;
      if (attempt == null) {
        final preparing = _preparing;
        _preparing = null;
        final file = await (preparing ?? widget.prepare());
        if (!_active || file == null) return;
        _attempt = attempt = _FileAttempt(recipient, file);
      }
      attempt.state = _Admission.submitting;
      _submissionTimer = Timer(_submissionWait, () {
        // Only release the panel. The original request is still running.
        if (mounted) setState(() => _busy = false);
      });
      final file = attempt.file!;
      final result = await widget.controller.sendFile(
        requestId: attempt.id,
        recipient: attempt.recipient,
        bytes: file.bytes,
        filename: file.filename,
        mimeType: file.mimeType,
      );
      if (!mounted) return;
      attempt.state = _Admission.unknown;
      _observe(attempt.id, result);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '发送失败：$error');
      final attempt = _attempt;
      if (attempt == null) return;
      attempt.state = _Admission.unknown;
      try {
        final current = await widget.controller.fileTransfer(attempt.id);
        if (mounted) _observe(attempt.id, current);
      } catch (_) {
        // Keep the same request, recipient and bytes until its status is known.
      }
    } finally {
      _submissionTimer?.cancel();
      _endAction();
    }
  }

  Future<void> _cancel(NoteFileTransfer transfer) async {
    if (_busy || !transfer.canCancel) return;
    final confirmed = await confirmAction(
      context,
      '取消发送？',
      '${_transferTitle(transfer)}\n'
          '${notePlatformName(transfer.recipient.platform)} · ${transfer.recipient.name} · ${transfer.recipient.applicationName}',
      action: '停止发送',
      destructive: true,
    );
    if (!confirmed ||
        !_active ||
        _busy ||
        !_transfers.any(
          (e) => e.requestId == transfer.requestId && e.canCancel,
        )) {
      return;
    }
    _beginAction();
    try {
      await widget.controller.cancelFileTransfer(transfer.requestId);
      final current = await widget.controller.fileTransfer(transfer.requestId);
      if (mounted && current != null) setState(() => _put(current));
    } catch (e) {
      if (mounted) setState(() => _error = '取消失败：$e');
    } finally {
      _endAction();
    }
  }

  // Only structural identities change this key, not per-second status reads.
  // Public motion retains outgoing rows but immediately isolates their input.
  Widget _listTransition(Widget child) => ClipRect(
    child: AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeInOutCubic,
      alignment: Alignment.topLeft,
      child: NoteContentTransition(
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.topLeft,
          children: [
            for (final old in previous)
              Positioned.fill(
                child: OverflowBox(
                  alignment: Alignment.topLeft,
                  minHeight: 0,
                  maxHeight: double.infinity,
                  child: old,
                ),
              ),
            ?current,
          ],
        ),
        child: child,
      ),
    ),
  );
  String _transferTitle(NoteFileTransfer transfer) {
    final match = RegExp(r'^note-export_([0-9a-z]+)_[0-9a-z]+$')
        .firstMatch(transfer.requestId);
    final micros = match == null ? null : int.tryParse(match[1]!, radix: 36);
    DateTime? time;
    if (micros != null && micros > 0 && micros <= 8640000000000000000) {
      time = DateTime.fromMicrosecondsSinceEpoch(micros).toLocal();
    }
    final count = '${transfer.fileCount} 个文件';
    if (time == null) return count;
    String two(int value) => value.toString().padLeft(2, '0');
    return '$count · ${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  Widget _transferRows(
    List<NoteFileTransfer> transfers,
    ButtonStyle style,
  ) => _listTransition(
    Column(
      key: ValueKey((
        'transfers',
        transfers.map((e) => e.requestId).join('\n'),
      )),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final transfer in transfers)
          Padding(
            key: ValueKey(('file-transfer', transfer.requestId)),
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  transfer.requestId == _requestId
                      ? _attempt!.filename
                      : _transferTitle(transfer),
                ),
                Text(
                  '${notePlatformName(transfer.recipient.platform)} · ${transfer.recipient.name} · ${transfer.recipient.applicationName}',
                ),
                NoteContentTransition(
                  layoutBuilder: (current, previous) => Stack(
                    alignment: Alignment.centerLeft,
                    children: [...previous, ?current],
                  ),
                  child: Text(
                    transfer.activity ?? noteFileStageLabel(transfer.stage),
                    key: ValueKey((
                      transfer.requestId,
                      transfer.stage,
                      transfer.activity,
                    )),
                  ),
                ),
                NotePresence(
                  visible: transfer.canCancel,
                  axis: Axis.vertical,
                  alignment: Alignment.centerRight,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      style: style,
                      onPressed: _busy ? null : () => _cancel(transfer),
                      child: const Text('取消发送'),
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    ),
  );

  String _targetTitle(NoteFileRecipient recipient) {
    final duplicates = _recipients.where(
      (other) =>
          other.key != recipient.key &&
          other.name == recipient.name &&
          other.platform == recipient.platform &&
          other.applicationId == recipient.applicationId,
    );
    if (duplicates.isEmpty) return recipient.name;
    final id = recipient.installationId;
    var suffix = id.length > 6 ? id.substring(id.length - 6) : id;
    if (duplicates.any((other) => other.installationId.endsWith(suffix))) {
      suffix = id;
    }
    return '${recipient.name} · $suffix';
  }

  Widget _quickMenu(BuildContext context, ButtonStyle style) {
    final fg = NoteGlassSurface.foregroundOf(context);
    final attempt = _attempt;
    final available = !_busy && attempt == null;
    final active = _transfers
        .where((e) => e.requestId == _requestId)
        .firstOrNull;
    final message =
        _error ??
        _recipientError ??
        (_busy
            ? '正在提交…'
            : _retryAllowed
            ? '可重试原请求'
            : attempt != null
            ? (active?.stage == NoteFileDeliveryStage.cancelled
                  ? '已取消'
                  : '提交待核对')
            : _refreshing
            ? '正在查找设备…'
            : _recipients.isEmpty
            ? '暂无可接收设备'
            : null);
    Widget action(IconData icon, String title) => Row(
      children: [
        Icon(icon, size: 18),
        const SizedBox(width: 10),
        Flexible(child: Text(title)),
      ],
    );
    final entries = <PopupMenuEntry<void>>[
      PopupMenuItem(
        enabled: available,
        onTap: () => closeToolbarPopover(context, true),
        child: action(LucideIcons.share2, '系统分享'),
      ),
      const PopupMenuDivider(),
      PopupMenuItem(
        enabled: false,
        child: Semantics(
          header: true,
          child: Text(
            '发送至设备',
            style: TextStyle(
              color: fg.withValues(alpha: .75),
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
      for (final recipient in _recipients)
        PopupMenuItem(
          enabled: available,
          onTap: () {
            if (_busy || _attempt != null) return;
            _select(recipient);
            unawaited(_send());
          },
          child: Row(
            key: ValueKey(('file-recipient', recipient.key)),
            children: [
              Icon(noteDeviceIcon(recipient.platform), size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _targetTitle(recipient),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      [
                        notePlatformName(recipient.platform),
                        recipient.applicationName,
                      ].where((s) => s.isNotEmpty).join(' · '),
                      style: TextStyle(
                        color: fg.withValues(alpha: available ? .75 : .45),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      if (message != null)
        PopupMenuItem(
          enabled: false,
          child: Text(message, style: TextStyle(color: fg)),
        ),
      if (_retryAllowed)
        PopupMenuItem(
          onTap: _send,
          child: action(LucideIcons.refreshCw, '重试发送'),
        ),
      if (available) ...[
        const PopupMenuDivider(),
        PopupMenuItem(
          enabled: !_refreshing,
          onTap: _load,
          child: action(LucideIcons.refreshCw, '刷新设备'),
        ),
        PopupMenuItem(
          onTap: () {
            setState(() => _historyExpanded = true);
            _loadHistory();
          },
          child: action(LucideIcons.history, '发送记录'),
        ),
      ],
    ];
    return ToolbarPopoverBackScope(
      canPop: !_busy,
      child: _historyExpanded
          ? SizedBox(
              width: 320,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      IconButton(
                        tooltip: '返回',
                        onPressed: _busy
                            ? null
                            : () => setState(() => _historyExpanded = false),
                        icon: const Icon(LucideIcons.arrowLeft),
                      ),
                      const Expanded(child: Text('发送记录')),
                      IconButton(
                        tooltip: '刷新记录',
                        onPressed: _busy || _refreshing ? null : _load,
                        icon: const Icon(LucideIcons.refreshCw),
                      ),
                    ],
                  ),
                  if (_historyRead != null) const LinearProgressIndicator(),
                  if (_historyError != null)
                    Text(_historyError!)
                  else if (_historyRead == null && _transfers.isEmpty)
                    const Text('暂无发送记录'),
                  Flexible(
                    child: SingleChildScrollView(
                      primary: false,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: _transferRows(_transfers, style),
                    ),
                  ),
                ],
              ),
            )
          : ConstrainedBox(
              key: ValueKey((_busy, _refreshing, attempt?.state, _error)),
              constraints: const BoxConstraints(
                minWidth: noteCommandMenuMinWidth,
                maxWidth: 320,
              ),
              child: noteCommandMenuEntries<void>(
                entries: entries,
                compactReadOnly: true,
                onSelected: (i) => selectedMenuItem(entries, i)?.onTap?.call(),
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final fg = NoteGlassSurface.foregroundOf(context);
    final style = TextButton.styleFrom(
      foregroundColor: fg,
      minimumSize: const Size(44, 44),
      alignment: Alignment.centerLeft,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    );
    if (_quick) return _quickMenu(context, style);
    final hasAttempt = _requestId != null;
    return PopScope(
      canPop: !_busy,
      child: NoteDialog(
        width: 560,
        title: '发送到设备',
        titleTrailing: IconButton(
          tooltip: '刷新设备',
          onPressed: _busy || _refreshing ? null : _load,
          icon: const Icon(LucideIcons.refreshCw, size: 20),
        ),
        content: DefaultTextStyle.merge(
          style: TextStyle(fontSize: 16, color: fg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              NotePresence(
                visible: _busy || _refreshing,
                axis: Axis.vertical,
                child: const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: LinearProgressIndicator(),
                ),
              ),
              NotePresence(
                visible: _error != null || _recipientError != null,
                axis: Axis.vertical,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    _error ?? _recipientError ?? '',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ),
              _listTransition(
                Column(
                  key: ValueKey((
                    'recipients',
                    _recipients.map((e) => e.key).join('\n'),
                    _recipients.isEmpty && !_refreshing,
                  )),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!_refreshing &&
                        _recipients.isEmpty &&
                        _recipientError == null)
                      const Text('暂无可接收设备'),
                    for (final recipient in _recipients)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Semantics(
                          selected: _selected?.key == recipient.key,
                          child: TextButton(
                            key: ValueKey(('file-recipient', recipient.key)),
                            style: style.copyWith(
                              backgroundColor: WidgetStatePropertyAll(
                                _selected?.key == recipient.key
                                    ? fg.withValues(alpha: .08)
                                    : Colors.transparent,
                              ),
                            ),
                            onPressed: _busy || hasAttempt
                                ? null
                                : () => _select(recipient),
                            child: Row(
                              children: [
                                Icon(
                                  _selected?.key == recipient.key
                                      ? LucideIcons.circleCheck
                                      : noteDeviceIcon(recipient.platform),
                                  size: 20,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        recipient.name,
                                        style: const TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      Text(
                                        '${notePlatformName(recipient.platform)} · ${recipient.applicationName}',
                                        style: const TextStyle(fontSize: 16),
                                      ),
                                      if (_recipients
                                              .where(
                                                (e) =>
                                                    e.deviceId ==
                                                        recipient.deviceId &&
                                                    e.applicationId ==
                                                        recipient.applicationId,
                                              )
                                              .length >
                                          1)
                                        Text(
                                          recipient.installationId,
                                          style: const TextStyle(fontSize: 16),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              _transferRows(
                _transfers.where((e) => e.requestId == _requestId).toList(),
                style,
              ),
              Row(
                key: const ValueKey('file-history-header'),
                children: [
                  Expanded(
                    child: TextButton(
                      key: const ValueKey('file-history-toggle'),
                      style: style,
                      onPressed: () =>
                          setState(() => _historyExpanded = !_historyExpanded),
                      child: Row(
                        children: [
                          const Text('发送记录'),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: _historyRead != null
                                  ? const SizedBox(
                                      key: ValueKey('file-history-loading'),
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : _historyError != null
                                  ? Tooltip(
                                      message: _historyError!,
                                      child: const Icon(
                                        LucideIcons.circleAlert,
                                        size: 20,
                                      ),
                                    )
                                  : Text(
                                      '${_transfers.where((e) => e.requestId != _requestId).length}',
                                    ),
                            ),
                          ),
                          Icon(
                            _historyExpanded
                                ? LucideIcons.chevronUp
                                : LucideIcons.chevronDown,
                            size: 20,
                          ),
                        ],
                      ),
                    ),
                  ),
                  // Reserve this slot in every state so asynchronous feedback
                  // never changes the centred dialog or recipient coordinates.
                  SizedBox(
                    width: 44,
                    height: 44,
                    child: _historyError == null
                        ? null
                        : IconButton(
                            tooltip: '重试读取发送记录',
                            onPressed: _historyRead != null
                                ? null
                                : _loadHistory,
                            icon: const Icon(LucideIcons.refreshCw, size: 20),
                          ),
                  ),
                ],
              ),
              NotePresence(
                visible: _historyExpanded,
                axis: Axis.vertical,
                child: SizedBox(
                  height: MediaQuery.sizeOf(context).height * .3,
                  child: SingleChildScrollView(
                    primary: false,
                    child: _transferRows(
                      _transfers
                          .where((e) => e.requestId != _requestId)
                          .toList(),
                      style,
                    ),
                  ),
                ),
              ),
              NotePresence(
                visible:
                    hasAttempt &&
                    _transfers.every((e) => e.requestId != _requestId) &&
                    !_retryAllowed &&
                    !_busy,
                axis: Axis.vertical,
                alignment: Alignment.topLeft,
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [Text('提交待核对'), Text('仍在确认发送结果，可关闭面板；请勿重复发送。')],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
          FilledButton(
            onPressed:
                _busy || _selected == null || (hasAttempt && !_retryAllowed)
                ? null
                : _send,
            child: Text(hasAttempt && _retryAllowed ? '重试发送' : '发送'),
          ),
        ],
      ),
    );
  }
}
