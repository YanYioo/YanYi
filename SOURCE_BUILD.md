# 言易 1.0.10（693）源码与构建

[发布仓库](https://github.com/YanYioo/YanYi) · [版本源码](https://github.com/YanYioo/YanYi/tree/v1.0.10)

运行 `python support/scripts/check_yanyi_versions.py v1.0.10` 核对 Flutter、iOS 及鸿蒙工程。每次发版同步更新 `app/pubspec.yaml`、iOS 分享扩展的三个构建配置、鸿蒙 AppScope 与两个 oh-package 文件，以及 CLI、Inno Setup、MSIX 和 AppImage 配置。发布前另外核对 Windows 文件版本及 APK 清单。

iOS 使用 macOS 和 Xcode。仓库的 YanYi iOS build 工作流执行无签名编译并核对主程序与分享扩展版本。在 Xcode 中打开 `app/ios/Runner.xcworkspace`，为两个目标选择自己的开发团队，配置 `group.io.github.yanyi.transfer`、本地网络和必要的授权能力。安装和分发需要匹配的证书和描述文件。鸿蒙原生工程见 [harmony](harmony/README.md)。

以下为原生组件的构建说明。GitHub 自动生成的源代码归档不含第三方原生子工程，请按文中固定提交取得对应源码。

## 版本和平台

- Windows EXE、Android APK、iOS 主程序及分享扩展的版本均为 1.0.10，构建号为 693。
- 原生融合 APK 实际最低版本为 Android 8.0（API 26），包含 ARMv7、ARM64、x86-64。Flutter 外壳中 API 24 的配置不代表最终融合包支持 Android 7。
- Windows 发布目标为 x64。EXE 将文件展开到自身旁边的 YanYi 文件夹后运行。
- Android 包名 `io.github.yanyi.transfer`；更新安装需要沿用原签名身份。仓库不提供签名私钥。

## Flutter 与言易外壳

使用 `.fvmrc` 指定的 Flutter，按根目录 `AGENTS.md` 和 `CONTRIBUTING.md` 安装 Rust、Flutter 和各平台工具链。根目录为 Pub/Cargo workspace。先执行 `flutter pub get`，再在 app 下执行生成代码、`flutter analyze` 和 `flutter test`。

## Android 原生融合

入口为 `support/scripts/compile_android_apk.sh`。先生成 Flutter 的 APK/AOT/资源及匹配的运行库，再由 `prepare_gamepad_android.py` 将言易 Activity、服务、插件与 GKME Android 一起交给 Gradle 编译。脚本固定 GKME 提交 `cd9938e0aeb6fcdbe1b38574ef4cfae3d24462ae`，应用 `gamepad2-android.patch`；不要拿仅含 Flutter 外壳的 APK 代替最终融合包。

早期完整源码包的 `native-sources/GKME-Android` 是该固定提交的源码，构建时仍由上述脚本在独立 checkout 内应用补丁、生成依赖模块。安装 Android SDK 37、匹配的 NDK 和 Java 21。最终输出位于 `app/build/app/outputs/flutter-apk/yanyi-1.0.10-693*.apk`。无签名配置时会产生 unsigned APK，签名后再交付。

## Windows 原生融合

早期完整源码包的 `native-sources/GKME-Windows` 已包含 `gamepad2-windows.patch` 的修改；旁边的 `GKMD` 含有 `gamepad2-gkmd.patch` 中的鼠标读取状态改动。若从上游原始提交重新构建，在 GKME-Windows 和 GKMD 目录分别应用对应补丁。上游基线分别为 GKME-Windows `68002f224ab70aa7e9e183858cbe6c50e78dad69`、GKMD `b6164ef161febf43b96032223427ebe60eadb37c`。使用 .NET 10 SDK、Visual Studio C++ 工具链和 Windows SDK，执行：

```text
dotnet publish GKME.csproj -c Release -r win-x64 --self-contained true -p:PublishAot=false -p:PublishTrimmed=false -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:CETCompat=false -o publish
```

将发布目录的 GKME.exe、依赖 DLL、licenses 和 platform-tools 放入 `app/windows/gamepad_host`。ADB 来自 Android SDK platform-tools；保留其许可证。

Flutter 资源中引用的原版 GKME 安装器不属于源码：从 GKME 4.12.0.0 对应发布取得并放到 `app/assets/native_gamepad/GKME_Setup_4.12.0.0_x64.exe`。随后执行 `flutter build windows --release`，它会编译言易原生协助程序与视频编码器，再运行 `python support/scripts/build_windows_portable.py` 生成便携 EXE。

## 验证范围

通用 APK 的架构、包名、版本、签名连续性、资源与 AOT 对应关系应分别核对。原生测试通过 `YANYI_TEST_HOST`、`YANYI_TEST_AVC_HOST` 指向本次产物运行。测试报告随 Release 提供；本机自动化与触摸模拟不等于所有手机实测，也不等于真实跨网测试。
