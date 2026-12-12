import 'dart:async';
import 'package:collection/collection.dart';
import 'package:flutter/cupertino.dart' show CupertinoPageRoute;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/send_mode.dart';
import 'package:localsend_app/pages/device_details_page.dart';
import 'package:localsend_app/pages/selected_files_page.dart';
import 'package:localsend_app/pages/tabs/receive_tab.dart';
import 'package:localsend_app/pages/tabs/send_tab_vm.dart';
import 'package:localsend_app/pages/troubleshoot_page.dart';
import 'package:localsend_app/provider/animation_provider.dart';
import 'package:localsend_app/provider/file_transfer_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/scan_facade.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/util/favorites.dart';
import 'package:localsend_app/util/native/file_picker.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_app/web_helper/mailbox.dart';
import 'package:localsend_app/web_helper/panel.dart';
import 'package:localsend_app/web_helper/service.dart';
import 'package:localsend_app/widget/big_button.dart';
import 'package:localsend_app/widget/conversation_split.dart';
import 'package:localsend_app/widget/custom_icon_button.dart';
import 'package:localsend_app/widget/dialogs/add_file_dialog.dart';
import 'package:localsend_app/widget/dialogs/send_mode_help_dialog.dart';
import 'package:localsend_app/widget/file_thumbnail.dart';
import 'package:localsend_app/widget/list_tile/device_list_tile.dart';
import 'package:localsend_app/widget/list_tile/device_placeholder_list_tile.dart';
import 'package:localsend_app/widget/opacity_slideshow.dart';
import 'package:localsend_app/widget/responsive_list_view.dart';
import 'package:localsend_app/widget/responsive_wrap_view.dart';
import 'package:localsend_app/widget/rotating_widget.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:localsend_isolates/util/file_size_helper.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:routerino/routerino.dart';

const _horizontalPadding = 15.0;
final pickerOptions = FilePickerOption.getOptionsForPlatform();

class SendTab extends StatefulWidget {
  final PhoneList? phoneList;
  final bool toolsOnly;
  const SendTab({this.phoneList, this.toolsOnly = false});

  @override
  State<SendTab> createState() => _SendTabState();
}

class _SendTabState extends State<SendTab> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => defaultTargetPlatform == TargetPlatform.windows;
  String? _peerId;
  BrowserPeer? _conversation;
  bool _multiTools = false;

  Future<void> _openChat(BuildContext context, WidgetBuilder builder) async {
    final animate = context.ref.read(animationProvider) && !MediaQuery.disableAnimationsOf(context);
    await Navigator.of(context).push<void>(
      animate
          ? CupertinoPageRoute<void>(builder: builder)
          : PageRouteBuilder<void>(
              pageBuilder: (context, _, _) => builder(context),
              transitionDuration: Duration.zero,
              reverseTransitionDuration: Duration.zero,
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ViewModelBuilder(
      provider: (ref) => sendTabVmProvider,
      init: (context) async => context.global.dispatchAsync(SendTabInitAction(context)), // ignore: discarded_futures
      builder: (context, vm) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 640;
            final android = Theme.of(context).platform == TargetPlatform.android;
            final desktop = Theme.of(context).platform == TargetPlatform.windows;
            final compactWindows = desktop && !wide && !_multiTools && !widget.toolsOnly;
            if ((widget.phoneList ?? (compactWindows ? PhoneList.chats : null)) case final mode?) {
              return Column(
                children: [
                  ListTile(
                    dense: android || desktop,
                    contentPadding: android ? const EdgeInsets.only(left: 16, right: 4) : null,
                    title: Text(
                      mode == PhoneList.chats ? '会话' : '通讯录',
                      style: desktop ? Theme.of(context).textTheme.titleMedium : Theme.of(context).textTheme.titleLarge,
                    ),
                    trailing: mode == PhoneList.contacts
                        ? PopupMenuButton<int>(
                            tooltip: '更多工具',
                            onSelected: (v) => _openChat(
                              context,
                              (_) => Scaffold(
                                appBar: AppBar(title: Text(v == 0 ? '接收管理' : '发送工具')),
                                body: v == 0 ? const ReceiveTab() : const SendTab(toolsOnly: true),
                              ),
                            ),
                            itemBuilder: (_) => const [PopupMenuItem(value: 0, child: Text('接收管理')), PopupMenuItem(value: 1, child: Text('发送工具'))],
                          )
                        : compactWindows
                        ? Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _ScanButton(ips: vm.localIps, compact: true),
                              IconButton(
                                tooltip: '通讯录',
                                icon: const Icon(Icons.contacts_outlined),
                                onPressed: () => _openChat(
                                  context,
                                  (_) => const Scaffold(
                                    body: SafeArea(child: SendTab(phoneList: PhoneList.contacts)),
                                  ),
                                ),
                              ),
                            ],
                          )
                        : android
                        ? _ScanButton(ips: vm.localIps, compact: true)
                        : null,
                  ),
                  if (android ? mode == PhoneList.contacts : !desktop && mode == PhoneList.chats) _ScanButton(ips: vm.localIps),
                  Expanded(
                    child: BrowserPanel(
                      vm.localIps,
                      {
                        for (final d in vm.nearbyDevices)
                          if (d.ip != null && d.deviceModel != null) d.ip!: d.deviceModel!,
                      },
                      vm.nearbyDevices,
                      (p) => _openChat(context, (_) => Conversation(p)),
                      onRefresh: android ? () => _scanDevices(context, vm.localIps) : null,
                      phoneList: compactWindows && mode == PhoneList.chats ? PhoneList.group : mode,
                    ),
                  ),
                  if (!android && mode == PhoneList.chats)
                    ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: constraints.maxHeight * .33),
                      child: SingleChildScrollView(child: BrowserAccess(vm.localIps)),
                    ),
                ],
              );
            }
            final deviceList = ResponsiveListView(
              tabletPadding: desktop ? EdgeInsets.zero : null,
              padding: EdgeInsets.zero,
              children: [
                BrowserPanel(
                  vm.localIps,
                  {
                    for (final d in vm.nearbyDevices)
                      if (d.ip != null && d.deviceModel != null) d.ip!: d.deviceModel!,
                  },
                  vm.nearbyDevices,
                  (peer) {
                    setState(() {
                      _peerId = null;
                      _conversation = peer;
                    });
                    if (!wide) unawaited(_openChat(context, (_) => Conversation(peer)));
                  },
                  selected: _conversation ?? (_peerId == null ? mailHelper.group : null),
                ),
                Row(
                  children: [
                    SizedBox(width: desktop ? 10 : _horizontalPadding),
                    Flexible(
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: desktop ? 4 : 10),
                        child: Text(
                          desktop ? '附近设备' : t.sendTab.nearbyDevices,
                          style: desktop ? Theme.of(context).textTheme.labelLarge : Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),

                    Tooltip(
                      message: t.sendTab.manualSending,
                      child: CustomIconButton(
                        onPressed: () async => vm.onTapAddress(context),
                        child: const Icon(Icons.ads_click),
                      ),
                    ),
                    Tooltip(
                      message: t.dialogs.favoriteDialog.title,
                      child: CustomIconButton(
                        onPressed: () async => await vm.onTapFavorite(context),
                        child: const Icon(Icons.favorite),
                      ),
                    ),
                    _SendModeButton(
                      onSelect: (mode) async {
                        setState(() => _multiTools = mode == SendMode.multiple);
                        await vm.onTapSendMode(context, mode);
                      },
                    ),
                  ],
                ),
                if (vm.nearbyDevices.isEmpty && !desktop)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 10, left: _horizontalPadding, right: _horizontalPadding),
                    child: Opacity(
                      opacity: 0.3,
                      child: DevicePlaceholderListTile(),
                    ),
                  ),
                ...vm.nearbyDevices.map((device) {
                  final favoriteEntry = vm.favoriteDevices.findDevice(device);
                  return Padding(
                    padding: desktop
                        ? const EdgeInsets.fromLTRB(6, 0, 6, 4)
                        : const EdgeInsets.only(bottom: 10, left: _horizontalPadding, right: _horizontalPadding),
                    child: Hero(
                      tag: 'device-${device.fingerprint}',
                      child: vm.sendMode == SendMode.multiple && (_multiTools || vm.selectedFiles.isNotEmpty || widget.toolsOnly)
                          ? _MultiSendDeviceListTile(
                              device: device,
                              isFavorite: favoriteEntry != null,
                              nameOverride: favoriteEntry?.alias,
                              vm: vm,
                            )
                          : DeviceListTile(
                              device: device,
                              isFavorite: favoriteEntry != null,
                              nameOverride: favoriteEntry?.alias,
                              onDetailsTap: () async => await context.push(() => DeviceDetailsPage(device: device)),
                              onTap: () async {
                                if (Theme.of(context).platform == TargetPlatform.windows &&
                                    vm.selectedFiles.isEmpty &&
                                    device.fingerprint.isNotEmpty) {
                                  await startMail();
                                  if (!context.mounted) return;
                                  if (rememberDevice(device)) {
                                    mailHelper.persist();
                                    mailRevision.value++;
                                  }
                                  final peer = mailHelper.peers['native:${device.fingerprint}']!;
                                  setState(() {
                                    _peerId = null;
                                    _conversation = peer;
                                  });
                                  if (!wide) await _openChat(context, (_) => Conversation(peer));
                                  return;
                                }
                                setState(() {
                                  _peerId = device.fingerprint;
                                  _conversation = null;
                                });
                                if (!wide) {
                                  await _openChat(
                                    context,
                                    (_) => Scaffold(
                                      appBar: AppBar(title: Text(favoriteEntry?.alias ?? device.alias)),
                                      body: SafeArea(child: _Composer(peerId: device.fingerprint)),
                                    ),
                                  );
                                }
                              },
                            ),
                    ),
                  );
                }),
                if (!desktop) const SizedBox(height: 10),
                Center(
                  child: TextButton(
                    onPressed: () async {
                      await context.push(() => const TroubleshootPage());
                    },
                    child: Text(t.troubleshootPage.title),
                  ),
                ),
                if (desktop) ...[
                  const Divider(height: 10, indent: 8, endIndent: 8),
                  BrowserAccess(vm.localIps),
                ] else ...[
                  const SizedBox(height: 20),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: _horizontalPadding),
                    child: Consumer(
                      builder: (context, ref) {
                        final animations = ref.watch(animationProvider);
                        return OpacitySlideshow(
                          durationMillis: 6000,
                          running: animations,
                          children: [
                            Text(
                              t.sendTab.help,
                              style: const TextStyle(color: Colors.grey),
                              textAlign: TextAlign.center,
                            ),
                            if (checkPlatformCanReceiveShareIntent())
                              Text(
                                t.sendTab.shareIntentInfo,
                                style: const TextStyle(color: Colors.grey),
                                textAlign: TextAlign.center,
                              ),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              ],
            );
            final splitPreferences = Theme.of(context).platform == TargetPlatform.windows ? context.read(persistenceProvider) : null;
            final devices = Column(
              children: [
                if (desktop)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 2, 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text('会话', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                        ),
                        _ScanButton(ips: vm.localIps, compact: true),
                      ],
                    ),
                  )
                else
                  _ScanButton(ips: vm.localIps),
                Expanded(child: deviceList),
                if (!desktop) BrowserAccess(vm.localIps),
              ],
            );
            if (vm.sendMode == SendMode.multiple && (_multiTools || vm.selectedFiles.isNotEmpty || widget.toolsOnly)) {
              final files = _Composer(peerId: null, selectionOnly: true);
              return wide
                  ? ConversationSplit(devices: devices, chat: files, preferences: splitPreferences)
                  : Column(
                      children: [
                        Expanded(child: devices),
                        const Divider(height: 1),
                        Expanded(child: files),
                      ],
                    );
            }
            if (!wide) return devices;
            return ConversationSplit(
              preferences: splitPreferences,
              devices: devices,
              chat: TweenAnimationBuilder<double>(
                key: ValueKey<Object?>(_conversation ?? _peerId),
                tween: Tween(begin: 0, end: 1),
                duration: MediaQuery.disableAnimationsOf(context) || !context.watch(animationProvider)
                    ? Duration.zero
                    : const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
                builder: (context, value, child) => Opacity(
                  opacity: value,
                  child: Transform.translate(offset: Offset(4 * (1 - value), 0), child: child),
                ),
                child: _conversation != null
                    ? Conversation(_conversation!)
                    : _peerId == null
                    ? const ConversationHome()
                    : _Composer(peerId: _peerId),
              ),
            );
          },
        );
      },
    );
  }
}

class _Composer extends StatelessWidget {
  final String? peerId;
  final bool selectionOnly;
  const _Composer({required this.peerId, this.selectionOnly = false});

  @override
  Widget build(BuildContext context) {
    final ref = context.ref;
    final vm = context.watch(sendTabVmProvider);
    final device = vm.nearbyDevices.firstWhereOrNull((d) => d.fingerprint == peerId);
    if (!selectionOnly && device == null) {
      return Center(child: Text(peerId == null ? t.sendTab.nearbyDevices : t.general.offline));
    }
    final buttonWidth = BigButton.mobileWidth;
    return ResponsiveListView(
      padding: const EdgeInsets.symmetric(vertical: 12),
      children: [
        if (device != null && MediaQuery.sizeOf(context).width >= 700)
          ListTile(
            leading: const CircleAvatar(child: Icon(Icons.person_outline)),
            title: Text(vm.favoriteDevices.findDevice(device)?.alias ?? device.alias),
          ),
        if (vm.selectedFiles.isEmpty) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: _horizontalPadding),
            child: Text(
              t.sendTab.selection.title,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          ResponsiveWrapView(
            outerHorizontalPadding: 15,
            outerVerticalPadding: 10,
            childPadding: 10,
            minChildWidth: buttonWidth,
            children: pickerOptions.map((option) {
              return BigButton(
                icon: option.icon,
                label: option.label,
                filled: false,
                onTap: () async => ref.global.dispatchAsync(
                  PickFileAction(
                    option: option,
                    context: context,
                  ),
                ),
              );
            }).toList(),
          ),
        ] else ...[
          Card(
            margin: const EdgeInsets.only(bottom: 10, left: _horizontalPadding, right: _horizontalPadding),
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 15, top: 5, bottom: 15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        t.sendTab.selection.title,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const Spacer(),
                      CustomIconButton(
                        onPressed: () => ref.redux(selectedSendingFilesProvider).dispatch(ClearSelectionAction()),
                        child: Icon(Icons.close, color: Theme.of(context).colorScheme.secondary),
                      ),
                      const SizedBox(width: 5),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(t.sendTab.selection.files(files: vm.selectedFiles.length)),
                  Text(t.sendTab.selection.size(size: vm.selectedFiles.fold(0, (prev, curr) => prev + curr.size).asReadableFileSize)),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: defaultThumbnailSize,
                    child: ListView.builder(
                      scrollDirection: Axis.horizontal,
                      itemCount: vm.selectedFiles.length,
                      itemBuilder: (context, index) {
                        final file = vm.selectedFiles[index];
                        return Padding(
                          padding: const EdgeInsets.only(right: 10),
                          child: SmartFileThumbnail.fromCrossFile(file),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor: Theme.of(context).colorScheme.onSurface,
                        ),
                        onPressed: () async {
                          await context.push(() => const SelectedFilesPage());
                        },
                        child: Text(t.general.edit),
                      ),
                      const SizedBox(width: 15),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Theme.of(context).colorScheme.primary,
                          foregroundColor: Theme.of(context).colorScheme.onPrimary,
                        ),
                        onPressed: () async {
                          if (pickerOptions.length == 1) {
                            // open directly
                            await ref.global.dispatchAsync(
                              PickFileAction(
                                option: pickerOptions.first,
                                context: context,
                              ),
                            );
                            return;
                          }
                          await AddFileDialog.open(
                            context: context,
                            options: pickerOptions,
                          );
                        },
                        icon: const Icon(Icons.add),
                        label: Text(t.general.add),
                      ),
                      const SizedBox(width: 15),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
        if (device != null)
          Padding(
            padding: const EdgeInsets.all(15),
            child: FilledButton.icon(
              onPressed: vm.selectedFiles.isEmpty ? null : () => vm.onTapDevice(context, device),
              icon: const Icon(Icons.upload),
              label: Text(t.sendTab.title),
            ),
          ),
      ],
    );
  }
}

/// A button that opens a popup menu to select [T].
/// This is used for the scan button and the send mode button.
class _CircularPopupButton<T> extends StatelessWidget {
  final String tooltip;
  final PopupMenuItemBuilder<T> itemBuilder;
  final PopupMenuItemSelected<T>? onSelected;
  final Widget child;

  const _CircularPopupButton({
    required this.tooltip,
    required this.onSelected,
    required this.itemBuilder,
    required this.child,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(9999),
      child: Material(
        type: MaterialType.transparency,
        child: DividerTheme(
          data: DividerThemeData(
            color: Theme.of(context).brightness == Brightness.light ? Colors.teal.shade100 : Colors.grey.shade700,
          ),
          child: PopupMenuButton(
            offset: const Offset(0, 40),
            onSelected: onSelected,
            tooltip: tooltip,
            itemBuilder: itemBuilder,
            child: child,
          ),
        ),
      ),
    );
  }
}

/// The scan button that uses [_CircularPopupButton].
Future<void> _scanDevices(BuildContext context, List<String> ips) async {
  final state = context.read(nearbyDevicesProvider);
  if (state.runningFavoriteScan || state.runningIps.isNotEmpty) return;
  if (ips.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('请先连接局域网')));
    return;
  }
  await context.global.dispatchAsync(StartLegacySubnetScan(subnets: ips.toSet().toList()));
}

class _ScanButton extends StatelessWidget {
  final bool compact;
  final List<String> ips;

  const _ScanButton({
    this.compact = false,
    required this.ips,
  });

  @override
  Widget build(BuildContext context) {
    final (scanningFavorites, scanningIps) = context.ref.watch(nearbyDevicesProvider.select((s) => (s.runningFavoriteScan, s.runningIps)));
    final animations = context.ref.watch(animationProvider);

    final spinning = (scanningFavorites || scanningIps.isNotEmpty) && animations;
    final iconColor = !animations && scanningIps.isNotEmpty ? Theme.of(context).colorScheme.warning : null;

    final networks = ips.toSet().toList();
    final busy = scanningFavorites || scanningIps.isNotEmpty;
    final refresh = RotatingWidget(
      duration: const Duration(seconds: 2),
      spinning: spinning,
      reverse: true,
      child: Icon(Icons.refresh, color: iconColor),
    );
    final label = busy ? '正在扫描…' : '扫描设备';
    final scan = busy || networks.isEmpty ? null : () => _scanDevices(context, ips);
    return Row(
      mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
      children: [
        if (compact)
          IconButton(icon: refresh, tooltip: label, onPressed: scan)
        else
          Expanded(
            child: TextButton.icon(icon: refresh, label: Text(label), onPressed: scan),
          ),
        PopupMenuButton<String>(
          tooltip: '单独扫描',
          enabled: !busy && (networks.isNotEmpty || mailHelper.nativeAddresses.isNotEmpty),
          icon: const Icon(Icons.arrow_drop_down),
          itemBuilder: (_) => [
            for (final ip in networks) PopupMenuItem(value: ip, child: Text('网络 · $ip')),
            for (final entry in mailHelper.nativeAddresses.entries.where((e) => e.value['ip'] != null))
              PopupMenuItem(value: entry.key, child: Text("${entry.value['alias']} · ${entry.value['ip']}")),
          ],
          onSelected: (value) async {
            if (value.startsWith('native:')) {
              final found = await refreshNativePeer(context.ref, value);
              if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(found ? '设备在线' : '设备离线')));
            } else {
              final settings = context.read(settingsProvider);
              await context.redux(nearbyDevicesProvider).dispatchAsync(StartLegacyScan(localIp: value, https: settings.https, port: settings.port));
            }
          },
        ),
      ],
    );
  }
}

class _SendModeButton extends StatelessWidget {
  final void Function(SendMode mode) onSelect;

  const _SendModeButton({required this.onSelect});

  @override
  Widget build(BuildContext context) {
    return _CircularPopupButton<int>(
      tooltip: t.sendTab.sendMode,
      onSelected: (mode) async {
        switch (mode) {
          case 0:
            onSelect(SendMode.single);
            break;
          case 1:
            onSelect(SendMode.multiple);
            break;
          case 2:
            onSelect(SendMode.link);
            break;
          case -1:
            await showDialog(context: context, builder: (_) => const SendModeHelpDialog());
            break;
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 0,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Consumer(
                builder: (context, ref) {
                  final sendMode = ref.watch(settingsProvider.select((s) => s.sendMode));
                  return Visibility(
                    visible: sendMode == SendMode.single,
                    maintainSize: true,
                    maintainAnimation: true,
                    maintainState: true,
                    child: const Icon(Icons.check_circle),
                  );
                },
              ),
              const SizedBox(width: 10),
              Text(t.sendTab.sendModes.single),
            ],
          ),
        ),
        PopupMenuItem(
          value: 1,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Consumer(
                builder: (context, ref) {
                  final sendMode = ref.watch(settingsProvider.select((s) => s.sendMode));
                  return Visibility(
                    visible: sendMode == SendMode.multiple,
                    maintainSize: true,
                    maintainAnimation: true,
                    maintainState: true,
                    child: const Icon(Icons.check_circle),
                  );
                },
              ),
              const SizedBox(width: 10),
              Text(t.sendTab.sendModes.multiple),
            ],
          ),
        ),
        PopupMenuItem(
          value: 2,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Visibility(
                visible: false,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: Icon(Icons.check_circle),
              ),
              const SizedBox(width: 10),
              Text(t.sendTab.sendModes.link),
            ],
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: -1,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Directionality(
                textDirection: TextDirection.ltr,
                child: Icon(Icons.help),
              ),
              const SizedBox(width: 10),
              Text(t.sendTab.sendModeHelp),
            ],
          ),
        ),
      ],
      child: const Padding(
        padding: EdgeInsets.all(8),
        child: Icon(Icons.settings),
      ),
    );
  }
}

/// An advanced list tile which shows the progress of the file transfer.
class _MultiSendDeviceListTile extends StatelessWidget {
  final Device device;
  final bool isFavorite;
  final String? nameOverride;
  final SendTabVm vm;

  const _MultiSendDeviceListTile({
    required this.device,
    required this.isFavorite,
    required this.nameOverride,
    required this.vm,
  });

  @override
  Widget build(BuildContext context) {
    final ref = context.ref;
    final session = ref.watch(sendProvider).values.firstWhereOrNull((s) => s.target.ip == device.ip);
    final String? info;
    final double? progress;
    if (session != null) {
      final files = session.files.values.where((f) => f.token != null);
      final transferNotifier = ref.watch(fileTransferProvider);
      final currBytes = files.fold<int>(
        0,
        (prev, curr) => prev + ((transferNotifier.getProgress(sessionId: session.sessionId, fileId: curr.file.id) * curr.file.size).round()),
      );
      final totalBytes = files.fold<int>(0, (prev, curr) => prev + curr.file.size);
      progress = totalBytes == 0 ? 0 : currBytes / totalBytes;
      info = session.hashedFileCount < session.files.length
          ? t.sendPage.calculatingChecksum(curr: session.hashedFileCount, n: session.files.length)
          : session.status.humanString;
    } else {
      progress = null;
      info = null;
    }
    return DeviceListTile(
      device: device,
      info: info,
      progress: progress,
      isFavorite: isFavorite,
      nameOverride: nameOverride,
      onDetailsTap: () async => await context.push(() => DeviceDetailsPage(device: device)),
      onTap: () async => await vm.onTapDeviceMultiSend(context, device),
    );
  }
}

extension on SessionStatus {
  String? get humanString {
    switch (this) {
      case SessionStatus.waiting:
        return t.sendPage.waiting;
      case SessionStatus.recipientBusy:
        return t.sendPage.busy;
      case SessionStatus.declined:
        return t.sendPage.rejected;
      case SessionStatus.tooManyAttempts:
        return t.sendPage.tooManyAttempts;
      case SessionStatus.sending:
        return null;
      case SessionStatus.finished:
        return t.general.finished;
      case SessionStatus.finishedWithErrors:
        return t.progressPage.total.title.finishedError;
      case SessionStatus.canceledBySender:
        return t.progressPage.total.title.canceledSender;
      case SessionStatus.canceledByReceiver:
        return t.progressPage.total.title.canceledReceiver;
    }
  }
}
