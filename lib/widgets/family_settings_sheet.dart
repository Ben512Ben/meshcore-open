import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/l10n.dart';
import '../models/channel.dart';
import '../services/background_service.dart';
import '../services/family_tracking_service.dart';
import '../utils/platform_info.dart';

String familyStatusText(BuildContext context, FamilyTrackingStatus status) {
  final l10n = context.l10n;
  return switch (status) {
    FamilyTrackingStatus.off => l10n.family_statusOff,
    FamilyTrackingStatus.waitingForRadio => l10n.family_statusWaiting,
    FamilyTrackingStatus.channelMissing => l10n.family_statusChannel,
    FamilyTrackingStatus.noGps => l10n.family_statusNoGps,
    FamilyTrackingStatus.gpsOff => l10n.family_statusGpsOff,
    FamilyTrackingStatus.acquiring => l10n.family_statusAcquiring,
    FamilyTrackingStatus.noFreshFix => l10n.family_statusNoFix,
    FamilyTrackingStatus.unmoved => l10n.family_statusUnmoved,
    FamilyTrackingStatus.sent => l10n.family_statusSent,
    FamilyTrackingStatus.sendFailed => l10n.family_statusFailed,
  };
}

Future<void> showFamilySettingsSheet(BuildContext context, Channel channel) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => SafeArea(child: _FamilySettings(channel: channel)),
  );
}

class _FamilySettings extends StatelessWidget {
  final Channel channel;

  const _FamilySettings({required this.channel});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final family = context.watch<FamilyTrackingService>();
    final config = family.config;
    final enabled = family.isFamilyChannel(channel);

    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SwitchListTile(
            title: Text(l10n.family_useChannel),
            value: enabled,
            onChanged: (value) =>
                unawaited(family.setChannel(value ? channel : null)),
          ),
          if (enabled) ...[
            SwitchListTile(
              title: Text(l10n.family_share),
              subtitle: Text(l10n.family_shareHint),
              value: config.share,
              onChanged: (value) => unawaited(family.setShare(value)),
            ),
            _choice(
              label: l10n.family_interval,
              value: config.intervalMinutes,
              values: const [1, 2, 5, 10, 15, 30, 60],
              text: l10n.family_minutes,
              onChanged: family.setIntervalMinutes,
            ),
            _choice(
              label: l10n.family_trail,
              value: config.trailHours,
              values: const [1, 6, 24, 0],
              text: (h) => h == 0 ? l10n.family_all : l10n.family_hours(h),
              onChanged: family.setTrailHours,
            ),
            ListTile(
              leading: const Icon(Icons.clear_all),
              title: Text(l10n.family_clear),
              onTap: () => unawaited(family.clearTrails()),
            ),
            if (PlatformInfo.isAndroid)
              ListTile(
                leading: const Icon(Icons.battery_saver),
                title: Text(l10n.family_battery),
                onTap: BackgroundService.openBatteryOptimizationSettings,
              ),
          ],
        ],
      ),
    );
  }

  Widget _choice({
    required String label,
    required int value,
    required List<int> values,
    required String Function(int) text,
    required Future<void> Function(int) onChanged,
  }) {
    return ListTile(
      title: Text(label),
      trailing: DropdownButton<int>(
        value: values.contains(value) ? value : null,
        items: [
          for (final v in values)
            DropdownMenuItem(value: v, child: Text(text(v))),
        ],
        onChanged: (v) {
          if (v != null) unawaited(onChanged(v));
        },
      ),
    );
  }
}
