import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/assist/connection_page.dart';
import 'package:localsend_app/config/init.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/pages/home_page_controller.dart';
import 'package:localsend_app/pages/tabs/receive_tab.dart';
import 'package:localsend_app/pages/tabs/send_tab.dart';
import 'package:localsend_app/pages/tabs/settings_tab.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/util/native/cross_file_converters.dart';
import 'package:localsend_app/web_helper/chat_drop.dart';
import 'package:localsend_app/web_helper/panel.dart' show PhoneList;
import 'package:localsend_app/widget/responsive_builder.dart';
import 'package:refena_flutter/refena_flutter.dart';

enum HomeTab {
  receive(Icons.wifi),
  send(Icons.send),
  settings(Icons.settings),
  receiveFiles(Icons.file_download_outlined),
  assist(Icons.screen_share_outlined)
  ;

  const HomeTab(this.icon);

  final IconData icon;

  String get label {
    switch (this) {
      case HomeTab.receive:
      case HomeTab.receiveFiles:
        return '接受文件';
      case HomeTab.send:
        return '对话';
      case HomeTab.assist:
        return '远程协助';
      case HomeTab.settings:
        return t.settingsTab.title;
    }
  }
}

class HomePage extends StatefulWidget {
  final HomeTab initialTab;

  /// It is important for the initializing step
  /// because the first init clears the cache
  final bool appStart;

  const HomePage({
    required this.initialTab,
    required this.appStart,
    super.key,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with Refena {
  bool _dragAndDropIndicator = false;

  @override
  void initState() {
    super.initState();

    ensureRef((ref) async {
      ref.redux(homePageControllerProvider).dispatch(ChangeTabAction(widget.initialTab));
      await postInit(context, ref, widget.appStart);
    });
  }

  @override
  Widget build(BuildContext context) {
    Translations.of(context); // rebuild on locale change
    final vm = context.watch(homePageControllerProvider);

    final alias = context.watch(settingsProvider.select((state) => state.alias));
    final name = Tooltip(
      message: alias,
      child: Text(alias, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: Theme.of(context).textTheme.labelSmall),
    );

    return DropTarget(
      enable: ModalRoute.isCurrentOf(context) != false,
      onDragEntered: (_) {
        if (Platform.isWindows && vm.currentTab == HomeTab.send) return;
        setState(() {
          _dragAndDropIndicator = true;
        });
      },
      onDragExited: (_) {
        setState(() {
          _dragAndDropIndicator = false;
        });
      },
      onDragDone: (event) async {
        if (Platform.isWindows && chatAtDropPosition(context, event.globalPosition) != null) return;
        // the drop may contain a mix of files and directories
        final droppedDirectories = event.files.where((file) => Directory(file.path).existsSync()).toList();
        final droppedFiles = event.files.where((file) => !Directory(file.path).existsSync()).toList();

        for (final directory in droppedDirectories) {
          await ref.redux(selectedSendingFilesProvider).dispatchAsync(AddDirectoryAction(directory.path));
        }

        if (droppedFiles.isNotEmpty) {
          await ref
              .redux(selectedSendingFilesProvider)
              .dispatchAsync(
                AddFilesAction(
                  files: droppedFiles,
                  converter: CrossFileConverters.convertXFile,
                ),
              );
        }
        vm.changeTab(HomeTab.send);
      },
      child: ResponsiveBuilder(
        builder: (sizingInformation) {
          final phone = Platform.isAndroid;
          final compact = phone || sizingInformation.isMobile;
          const tabs = [HomeTab.settings, HomeTab.send, HomeTab.receive, HomeTab.assist];
          return Scaffold(
            body: Row(
              children: [
                if (!compact && Platform.isWindows)
                  DesktopNavigation(current: vm.currentTab, alias: alias, onSelect: vm.changeTab)
                else if (!compact)
                  ColoredBox(
                    color: Theme.of(context).cardColorWithElevation,
                    child: SafeArea(
                      child: SizedBox(
                        width: 76,
                        child: Column(
                          children: [
                            const SizedBox(height: 12),
                            for (final tab in [HomeTab.send, HomeTab.receive, HomeTab.assist, HomeTab.settings]) ...[
                              if (tab == HomeTab.settings) const Spacer(),
                              TextButton(
                                onPressed: () => vm.changeTab(tab),
                                style: TextButton.styleFrom(
                                  backgroundColor: vm.currentTab == tab ? Theme.of(context).colorScheme.secondaryContainer : null,
                                ),
                                child: Column(
                                  children: [
                                    Icon(tab.icon),
                                    FittedBox(fit: BoxFit.scaleDown, child: Text(tab.label)),
                                  ],
                                ),
                              ),
                            ],
                            Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: name),
                            const SizedBox(height: 8),
                          ],
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  child: SafeArea(
                    left: sizingInformation.isMobile,
                    bottom: !phone,
                    child: Stack(
                      children: [
                        PageView(
                          controller: vm.controller,
                          physics: const NeverScrollableScrollPhysics(),
                          children: [
                            if (phone) const SendTab(phoneList: PhoneList.contacts) else const ReceiveTab(),
                            if (phone) const SendTab(phoneList: PhoneList.chats) else const SendTab(),
                            const SettingsTab(),
                            if (phone) const ReceiveTab() else const SizedBox.shrink(),
                            if (vm.currentTab == HomeTab.assist) const AssistConnectionPage(embedded: true) else const SizedBox.shrink(),
                          ],
                        ),
                        if (_dragAndDropIndicator)
                          Container(
                            width: double.infinity,
                            decoration: BoxDecoration(
                              color: Theme.of(context).scaffoldBackgroundColor,
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(Icons.file_download, size: 128),
                                const SizedBox(height: 30),
                                Text(t.sendTab.placeItems, style: Theme.of(context).textTheme.titleLarge),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            bottomNavigationBar: phone
                ? PhoneNavigation(current: vm.currentTab, onSelect: vm.changeTab)
                : compact
                ? SafeArea(
                    top: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        MediaQuery.removePadding(
                          context: context,
                          removeBottom: true,
                          child: NavigationBar(
                            selectedIndex: tabs.indexOf(vm.currentTab),
                            onDestinationSelected: (index) => vm.changeTab(tabs[index]),
                            height: Platform.isWindows ? (40 + MediaQuery.textScalerOf(context).scale(14)).clamp(54, 74).toDouble() : null,
                            destinations: tabs.map((tab) {
                              if (Platform.isWindows) {
                                return NavigationDestination(icon: Icon(_desktopTabs[tab]!.$1), label: _desktopTabs[tab]!.$2, tooltip: tab.label);
                              }
                              return NavigationDestination(icon: Icon(tab.icon), label: tab.label);
                            }).toList(),
                          ),
                        ),
                        if (!Platform.isWindows) ...[
                          Row(
                            children: [
                              Expanded(
                                child: Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: name),
                              ),
                              const Spacer(flex: 2),
                            ],
                          ),
                          const SizedBox(height: 4),
                        ],
                      ],
                    ),
                  )
                : null,
          );
        },
      ),
    );
  }
}

const _desktopTabs = {
  HomeTab.send: (Icons.chat_bubble_outline_rounded, '会话'),
  HomeTab.receive: (Icons.file_download_outlined, '接收'),
  HomeTab.assist: (Icons.screen_share_outlined, '协助'),
  HomeTab.settings: (Icons.settings_outlined, '设置'),
};

class DesktopNavigation extends StatelessWidget {
  final HomeTab current;
  final String alias;
  final ValueChanged<HomeTab> onSelect;
  const DesktopNavigation({super.key, required this.current, required this.alias, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainer,
      child: SafeArea(
        child: SizedBox(
          width: 58,
          child: LayoutBuilder(
            builder: (context, box) {
              final iconsOnly = box.maxHeight < 286 || MediaQuery.textScalerOf(context).scale(12) > 22;
              Widget destination(HomeTab tab) {
                final (icon, label) = _desktopTabs[tab]!;
                final active = tab == current;
                final color = active ? colors.onPrimaryContainer : colors.onSurfaceVariant;
                return Semantics(
                  selected: active,
                  button: true,
                  child: Tooltip(
                    message: tab == HomeTab.receive ? '接收文件' : tab.label,
                    child: Material(
                      color: active ? colors.primaryContainer : Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => onSelect(tab),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(icon, color: color, size: 21),
                              if (!iconsOnly) ...[
                                const SizedBox(height: 2),
                                Text(
                                  label,
                                  style: TextStyle(color: color, fontSize: 12, height: 1.25, fontWeight: active ? FontWeight.w600 : FontWeight.w400),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }

              final buttons = [
                for (final tab in [HomeTab.send, HomeTab.receive, HomeTab.assist]) ...[
                  destination(tab),
                  const SizedBox(height: 4),
                ],
              ];
              final small = box.maxHeight < 190;
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (small)
                      Expanded(child: ListView(children: buttons))
                    else ...[
                      ...buttons,
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, area) {
                            final lineHeight = MediaQuery.textScalerOf(context).scale(12) * 1.3;
                            final count = ((area.maxHeight - 18) / lineHeight).floor();
                            if (alias.isEmpty || count < 1) return const SizedBox.shrink();
                            final chars = alias.characters;
                            final name = chars.length > count ? [...chars.take(count - 1), '…'].join('\n') : chars.join('\n');
                            return Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                Tooltip(
                                  message: alias,
                                  child: Text(
                                    name,
                                    semanticsLabel: alias,
                                    textAlign: TextAlign.center,
                                    softWrap: false,
                                    style: TextStyle(fontSize: 12, height: 1.3, color: colors.onSurfaceVariant),
                                  ),
                                ),
                                const Divider(indent: 7, endIndent: 7, height: 16),
                              ],
                            );
                          },
                        ),
                      ),
                    ],
                    destination(HomeTab.settings),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class PhoneNavigation extends StatelessWidget {
  final HomeTab current;
  final ValueChanged<HomeTab> onSelect;
  const PhoneNavigation({super.key, required this.current, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    const tabs = [HomeTab.send, HomeTab.receive, HomeTab.settings, HomeTab.receiveFiles, HomeTab.assist];
    final dark = current == HomeTab.assist;
    final theme = Theme.of(context);
    // NavigationBar paints its own SafeArea. Keep that inset inside the same
    // surface as the selected page instead of adding an outer white strip.
    final bar = NavigationBar(
      selectedIndex: tabs.indexOf(current),
      onDestinationSelected: (i) => onSelect(tabs[i]),
      height: (36 + MediaQuery.textScalerOf(context).scale(14)).clamp(50, 72).toDouble(),
      backgroundColor: theme.isOled
          ? Colors.black
          : dark
          ? const Color(0xff1d1d1d)
          : null,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      indicatorColor: dark ? const Color(0xff27584e) : Colors.transparent,
      destinations: const [
        NavigationDestination(icon: Icon(Icons.send), label: '会话'),
        NavigationDestination(icon: Icon(Icons.contacts_outlined), label: '通讯录'),
        NavigationDestination(icon: Icon(Icons.settings), label: '设置'),
        NavigationDestination(icon: Icon(Icons.file_download_outlined), label: '接收', tooltip: '接收文件'),
        NavigationDestination(icon: Icon(Icons.screen_share_outlined), label: '协助', tooltip: '远程协助'),
      ],
    );
    if (!dark) return bar;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.light,
        systemNavigationBarContrastEnforced: false,
      ),
      child: Theme(
        data: theme.copyWith(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal, brightness: Brightness.dark),
          navigationBarTheme: NavigationBarThemeData(
            iconTheme: WidgetStateProperty.resolveWith(
              (states) => IconThemeData(color: states.contains(WidgetState.selected) ? Colors.tealAccent : Colors.white70, size: 22),
            ),
            labelTextStyle: WidgetStateProperty.resolveWith(
              (states) => theme.textTheme.labelSmall?.copyWith(color: states.contains(WidgetState.selected) ? Colors.tealAccent : Colors.white70),
            ),
          ),
        ),
        child: bar,
      ),
    );
  }
}
