import 'package:flutter/material.dart';
import 'package:localsend_app/util/device_type_ext.dart';
import 'package:localsend_app/widget/custom_progress_bar.dart';
import 'package:localsend_app/widget/device_bage.dart';
import 'package:localsend_app/widget/list_tile/custom_list_tile.dart';
import 'package:localsend_isolates/model/device.dart';

class DeviceListTile extends StatelessWidget {
  final Device device;
  final bool isFavorite;

  /// If not null, this name is used instead of [Device.alias].
  /// This is the case when the device is marked as favorite.
  final String? nameOverride;

  final String? info;
  final double? progress;
  final VoidCallback? onTap;
  final VoidCallback? onDetailsTap;

  const DeviceListTile({
    required this.device,
    this.isFavorite = false,
    this.nameOverride,
    this.info,
    this.progress,
    this.onTap,
    this.onDetailsTap,
  });

  @override
  Widget build(BuildContext context) {
    if (Theme.of(context).platform == TargetPlatform.windows && progress == null && info == null) {
      final name = nameOverride ?? device.alias;
      final details = [
        if (device.deviceModel != null) device.deviceModel!,
        device.ip == null
            ? 'WebRTC'
            : device.https
            ? 'HTTPS'
            : 'HTTP',
      ].join(' · ');
      return ListTile(
        contentPadding: const EdgeInsets.only(left: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        leading: Icon(device.deviceType.icon, size: 20),
        title: Tooltip(
          message: name,
          child: Text(isFavorite ? '★ $name' : name, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        subtitle: Tooltip(
          message: details,
          child: Text(details, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        trailing: onDetailsTap == null ? null : IconButton(tooltip: '设备详情', icon: const Icon(Icons.info_outline, size: 18), onPressed: onDetailsTap),
        onTap: onTap,
      );
    }
    final badgeColor = Color.lerp(Theme.of(context).colorScheme.secondaryContainer, Colors.white, 0.3)!;
    return CustomListTile(
      icon: Icon(device.deviceType.icon, size: 46),
      title: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(nameOverride ?? device.alias, style: const TextStyle(fontSize: 20)),
          if (isFavorite) ...[
            const SizedBox(width: 5),
            Icon(Icons.check_circle, size: 16),
          ],
        ],
      ),
      trailing: onDetailsTap != null
          ? IconButton(
              icon: const Icon(Icons.info_outline),
              onPressed: onDetailsTap,
            )
          : null,
      subTitle: Wrap(
        runSpacing: 10,
        spacing: 10,
        children: [
          if (info != null)
            Text(info!, style: const TextStyle(color: Colors.grey))
          else if (progress != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: CustomProgressBar(progress: progress!),
            )
          else ...[
            if (device.ip != null)
              DeviceBadge(
                backgroundColor: badgeColor,
                foregroundColor: Theme.of(context).colorScheme.onSecondaryContainer,
                label: device.https ? 'HTTPS' : 'HTTP',
              )
            else
              DeviceBadge(
                backgroundColor: badgeColor,
                foregroundColor: Theme.of(context).colorScheme.onSecondaryContainer,
                label: 'WebRTC',
              ),
            if (device.deviceModel != null)
              DeviceBadge(
                backgroundColor: badgeColor,
                foregroundColor: Theme.of(context).colorScheme.onSecondaryContainer,
                label: device.deviceModel!,
              ),
          ],
        ],
      ),
      onTap: onTap,
    );
  }
}
