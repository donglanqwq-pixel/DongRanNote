import '../data/note_sync_profile.dart';
import 'native_sync_sdk.dart';

/// Cancel only the confirmed snapshot of queued batches for a deselected route.
int cancelQueuedNoteSyncBatches({
  required NativeBatchStore store,
  required String instanceId,
  required String groupId,
  required NativeDispatchTarget target,
  required Iterable<String> batchIds,
  required List<Map<String, dynamic>> selected,
}) {
  if (selected.any(
    (row) =>
        row['deviceId'] == target.deviceId &&
        row['applicationId'] == target.applicationId &&
        row['installationId'] == target.installationId &&
        row['spaceId'] == target.spaceId,
  )) {
    throw StateError('请先取消勾选此设备');
  }
  var cancelled = 0;
  for (final batchId in batchIds.toSet()) {
    final plan = store.dispatchPlan(batchId);
    if (plan == null ||
        plan.service != 'syncBatch' ||
        plan.instanceId != instanceId ||
        plan.groupId != groupId ||
        !plan.targets.any(
          (route) =>
              route.deviceId == target.deviceId &&
              route.applicationId == target.applicationId &&
              route.installationId == target.installationId &&
              route.spaceId == target.spaceId,
        )) {
      continue;
    }
    final progress = store.progress(batchId, target.deviceId);
    if (progress == null ||
        progress.stage != NativeBatchStage.queued ||
        progress.cancelled) {
      continue;
    }
    store.cancel(batchId, targets: [target.deviceId]);
    cancelled++;
  }
  return cancelled;
}

// Native plans identify progress by device. Keep every exact selected route,
// distributing repeated devices across the minimum number of stable plans.
List<List<NativeDispatchTarget>> partitionNoteSyncTargets(
  List<Map<String, dynamic>> targets,
) {
  const fields = ['deviceId', 'applicationId', 'installationId', 'spaceId'];
  final sorted = List<Map<String, dynamic>>.of(targets)
    ..sort((a, b) {
      for (final field in fields) {
        final order = (a[field] as String).compareTo(b[field] as String);
        if (order != 0) return order;
      }
      return 0;
    });
  final groups = <List<NativeDispatchTarget>>[];
  final occurrences = <String, int>{};
  for (final target in sorted) {
    final device = target['deviceId'] as String;
    final index = occurrences[device] ?? 0;
    occurrences[device] = index + 1;
    if (groups.length <= index) groups.add([]);
    groups[index].add(
      NativeDispatchTarget(
        deviceId: device,
        applicationId: target['applicationId'] as String,
        installationId: target['installationId'] as String,
        spaceId: target['spaceId'] as String,
      ),
    );
  }
  return groups;
}

/// Retain selected persisted routes when absent from the current catalog.
/// Only newly selected installations acquire their identity from that catalog.
List<Map<String, dynamic>> selectNoteSyncTargets(
  Set<String> ids,
  List<Map<String, dynamic>> targets,
  List<Map<String, dynamic>> rows,
) {
  final existing = {
    for (final target in targets) target['installationId'] as String: target,
  };
  final selected = <Map<String, dynamic>>[];
  for (final id in ids) {
    final matches = rows.where((r) => r['installationId'] == id).toList();
    final previous = existing[id];
    if (previous != null) {
      if (matches.length > 1 ||
          (matches.isNotEmpty &&
              (matches.single['deviceId'] != previous['deviceId'] ||
                  matches.single['applicationId'] !=
                      previous['applicationId']))) {
        throw StateError('目标安装身份已改变，原目标保持不变');
      }
      selected.add(Map<String, dynamic>.of(previous));
    } else {
      if (matches.length != 1) throw StateError('目标安装已不在当前名册');
      final row = matches.single;
      selected.add({
        'deviceId': row['deviceId'],
        'applicationId': NoteSyncProfile.applicationId,
        'installationId': id,
        'name': row['name'],
        'spaceId': NoteSyncProfile.spaceId,
      });
    }
  }
  return selected;
}
