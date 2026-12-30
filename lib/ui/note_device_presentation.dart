import 'package:flutter/widgets.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../platform/note_file_delivery.dart';

IconData noteDeviceIcon(String platform) => switch (platform.toLowerCase()) {
  'android' || 'ios' => LucideIcons.smartphone,
  'ipados' => LucideIcons.tablet,
  _ => LucideIcons.monitor,
};

List<NoteFileRecipient> orderedFileRecipients(List<NoteFileRecipient> values) =>
    [...values]..sort((a, b) {
      final deviceName = a.name.compareTo(b.name);
      if (deviceName != 0) return deviceName;
      final deviceId = a.deviceId.compareTo(b.deviceId);
      if (deviceId != 0) return deviceId;
      final priority = (a.applicationId == noteGlobalSendApplicationId ? 0 : 1)
          .compareTo(b.applicationId == noteGlobalSendApplicationId ? 0 : 1);
      if (priority != 0) return priority;
      final application = a.applicationId.compareTo(b.applicationId);
      return application != 0
          ? application
          : a.installationId.compareTo(b.installationId);
    });
