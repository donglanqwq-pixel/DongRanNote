import 'dart:async';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../core/models.dart' show newId;
import '../platform/note_sync_controller.dart';
import 'common.dart' show confirmAction;
import 'file_delivery_actions.dart' show PreparedNoteFile;
import 'menu_motion.dart';
import 'note_dialog.dart';
import 'note_menu.dart' show NoteGlassSurface;

String noteFileStageLabel(NoteFileDeliveryStage stage) => switch (stage) {
  NoteFileDeliveryStage.queued => '已排队',
  NoteFileDeliveryStage.received => '对方已接收',
  NoteFileDeliveryStage.saved => '已保存',
  NoteFileDeliveryStage.applied => '对方已处理',
  NoteFileDeliveryStage.cancelled => '已取消',
  NoteFileDeliveryStage.recovery => '提交待核对',
};

/// The SDK owns delivery after admission; this panel only observes local state.
class NoteFileSendDialog extends StatefulWidget {
  const NoteFileSendDialog({
    super.key,
    required this.controller,
    required this.prepare,
    required this.sourceIsActive,
    this.closeOnSubmitted = false,
  });
  final NoteFileDeliveryController controller;
  final Future<PreparedNoteFile?> Function() prepare;
  final bool Function() sourceIsActive;
  final bool closeOnSubmitted;
  @override
  State<NoteFileSendDialog> createState() => _NoteFileSendDialogState();
}

class _NoteFileSendDialogState extends State<NoteFileSendDialog> {
  List<NoteFileRecipient> _recipients = [];
  List<NoteFileTransfer> _transfers = [];
  NoteFileRecipient? _selected, _attemptRecipient;
  PreparedNoteFile? _file;
  String? _requestId, _error, _recipientError, _historyError;
  bool _busy = false,
      _loadingHistory = false,
      _retryAllowed = false,
      _polling = false;
  bool _refreshing = false;
  bool _historyExpanded = false;
  bool _admissionUncertain = false;
  bool _submissionPending = false;
  int _historyGeneration = 0, _historyMutation = 0;
  int _observationGeneration = 0;
  Timer? _timer, _submissionTimer;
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
      _recipients = _sortRecipients(controller.cachedFileRecipients);
      _loadHistory();
    } else {
      _load();
    }
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _submissionTimer?.cancel();
    super.dispose();
  }

  void _put(NoteFileTransfer transfer) {
    _historyMutation++;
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
    Navigator.of(context).pop(true);
    return true;
  }

  List<NoteFileRecipient> _sortRecipients(List<NoteFileRecipient> values) =>
      [...values]..sort((a, b) {
        final deviceName = a.name.compareTo(b.name);
        if (deviceName != 0) return deviceName;
        final deviceId = a.deviceId.compareTo(b.deviceId);
        if (deviceId != 0) return deviceId;
        final priority =
            (a.applicationId == noteGlobalSendApplicationId ? 0 : 1).compareTo(
              b.applicationId == noteGlobalSendApplicationId ? 0 : 1,
            );
        if (priority != 0) return priority;
        final application = a.applicationId.compareTo(b.applicationId);
        return application != 0
            ? application
            : a.installationId.compareTo(b.installationId);
      });

  Future<void> _loadHistory() async {
    if (_submissionPending || _admissionUncertain) return;
    final generation = ++_historyGeneration;
    final mutation = _historyMutation;
    setState(() {
      _loadingHistory = true;
      _historyError = null;
    });
    try {
      final transfers = await widget.controller.fileTransfers().timeout(
        _readTimeout,
      );
      if (!mounted || generation != _historyGeneration) return;
      // A snapshot started before a send, cancellation or status update is stale.
      if (mutation == _historyMutation) setState(() => _transfers = transfers);
    } on TimeoutException {
      if (mounted && generation == _historyGeneration) {
        setState(() => _historyError = '读取发送记录超时，请刷新重试');
      }
    } catch (e) {
      if (mounted && generation == _historyGeneration) {
        setState(() => _historyError = '读取发送记录失败：$e');
      }
    } finally {
      if (mounted && generation == _historyGeneration) {
        setState(() => _loadingHistory = false);
      }
    }
  }

  Future<void> _load() async {
    if (_busy || _refreshing) return;
    setState(() {
      _refreshing = true;
      _recipientError = null;
    });
    unawaited(_loadHistory());
    try {
      final recipients = _sortRecipients(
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

  Future<void> _poll() async {
    if (_busy || _submissionPending || _polling || !_active) return;
    _polling = true;
    final generation = _observationGeneration;
    try {
      final ids = {
        for (final t in _transfers)
          if (t.canCancel || t.stage == NoteFileDeliveryStage.recovery)
            t.requestId,
        ?_requestId,
      };
      for (final id in ids) {
        final current = await widget.controller.fileTransfer(id);
        if (!mounted || generation != _observationGeneration) return;
        setState(() {
          if (current != null) {
            _put(current);
            if (id == _requestId &&
                current.stage != NoteFileDeliveryStage.recovery) {
              _admissionUncertain = false;
            }
          }
          if (id == _requestId) {
            _retryAllowed =
                current == null && _file != null && _admissionUncertain;
            if (_retryAllowed) {
              _transfers = _transfers.where((e) => e.requestId != id).toList();
            }
          }
        });
        if (current != null && _finishSubmission(current)) return;
      }
    } catch (_) {
      // A failed observation cannot establish that an unknown commit failed.
      if (mounted) setState(() => _retryAllowed = false);
    } finally {
      _polling = false;
    }
  }

  Future<void> _send() async {
    if (_busy ||
        !_active ||
        _selected == null ||
        (_requestId != null && !_retryAllowed)) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _historyError = null;
      _loadingHistory = false;
      // Retire history reads without cancelling or altering SDK submission.
      _historyGeneration++;
    });
    _observationGeneration++;
    _historyMutation++;
    try {
      _attemptRecipient ??= _selected;
      _requestId ??= newId('note-export');
      if (!_active) return;
      _file ??= await widget.prepare();
      if (!_active || _file == null) {
        if (_file == null) {
          _requestId = null;
          _attemptRecipient = null;
        }
        return;
      }
      _retryAllowed = false;
      _admissionUncertain = false;
      final file = _file!;
      _submissionPending = true;
      _submissionTimer = Timer(_submissionWait, () {
        if (!mounted) return;
        // This only releases the panel, never the original admission request.
        setState(() => _busy = false);
      });
      final result = await widget.controller.sendFile(
        requestId: _requestId!,
        recipient: _attemptRecipient!,
        bytes: file.bytes,
        filename: file.filename,
        mimeType: file.mimeType,
      );
      if (mounted) {
        setState(() {
          _put(result);
          _admissionUncertain = result.stage == NoteFileDeliveryStage.recovery;
        });
        _finishSubmission(result);
      }
    } catch (e) {
      if (mounted) setState(() => _error = '发送失败：$e');
      if (_file == null) {
        _requestId = null;
        _attemptRecipient = null;
        return;
      }
      _admissionUncertain = true;
      // Only a successful local lookup with no original record permits retry.
      try {
        final current = _requestId == null
            ? null
            : await widget.controller.fileTransfer(_requestId!);
        if (mounted) {
          setState(() {
            if (current != null) {
              _put(current);
              if (current.stage != NoteFileDeliveryStage.recovery) {
                _admissionUncertain = false;
              }
            }
            _retryAllowed = current == null;
          });
        }
      } catch (_) {
        /* Keep the original request pending reconciliation. */
      }
    } finally {
      _submissionTimer?.cancel();
      _submissionPending = false;
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancel(NoteFileTransfer transfer) async {
    if (_busy || !transfer.canCancel) return;
    final confirmed = await confirmAction(
      context,
      '取消发送？',
      '${_transferTitle(transfer)}\n'
          '${_platform(transfer.recipient.platform)} · ${transfer.recipient.name} · ${transfer.recipient.applicationName}',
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
    setState(() {
      _busy = true;
      _error = null;
    });
    _observationGeneration++;
    _historyMutation++;
    try {
      await widget.controller.cancelFileTransfer(transfer.requestId);
      final current = await widget.controller.fileTransfer(transfer.requestId);
      if (mounted && current != null) setState(() => _put(current));
    } catch (e) {
      if (mounted) setState(() => _error = '取消失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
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
  IconData _platformIcon(String platform) => switch (platform.toLowerCase()) {
    'android' || 'ios' => LucideIcons.smartphone,
    'ipados' => LucideIcons.tablet,
    _ => LucideIcons.monitor,
  };
  String _platform(String value) => switch (value.toLowerCase()) {
    'windows' => 'Windows',
    'android' => 'Android',
    'ios' => 'iOS',
    'ipados' => 'iPadOS',
    'macos' || 'mac' => 'macOS',
    _ => value,
  };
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
                  transfer.requestId == _requestId && _file != null
                      ? _file!.filename
                      : _transferTitle(transfer),
                ),
                Text(
                  '${_platform(transfer.recipient.platform)} · ${transfer.recipient.name} · ${transfer.recipient.applicationName}',
                ),
                NoteContentTransition(
                  layoutBuilder: (current, previous) => Stack(
                    alignment: Alignment.centerLeft,
                    children: [...previous, ?current],
                  ),
                  child: Text(
                    noteFileStageLabel(transfer.stage),
                    key: ValueKey((transfer.requestId, transfer.stage)),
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

  @override
  Widget build(BuildContext context) {
    final fg = NoteGlassSurface.foregroundOf(context);
    final style = TextButton.styleFrom(
      foregroundColor: fg,
      minimumSize: const Size(44, 44),
      alignment: Alignment.centerLeft,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    );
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
                                : () => setState(() => _selected = recipient),
                            child: Row(
                              children: [
                                Icon(
                                  _selected?.key == recipient.key
                                      ? LucideIcons.circleCheck
                                      : _platformIcon(recipient.platform),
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
                                        '${_platform(recipient.platform)} · ${recipient.applicationName}',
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
                              child: _loadingHistory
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
                            onPressed: _loadingHistory ? null : _loadHistory,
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
