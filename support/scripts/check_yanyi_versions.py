"""Check release metadata before tagging a YanYi release."""
import json
import plistlib
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[2]


def source(name):
    return (root / name).read_text(encoding="utf-8")


version, build = re.search(r"^version: (\d+\.\d+\.\d+)\+(\d+)$", source("app/pubspec.yaml"), re.M).groups()
if len(sys.argv) > 1:
    assert sys.argv[1] == "v" + version, "Tag must match pubspec"
project = source("app/ios/Runner.xcodeproj/project.pbxproj")
assert project.count(f"MARKETING_VERSION = {version};") == 3
assert project.count(f"CURRENT_PROJECT_VERSION = {build};") == 3
assert project.count("PRODUCT_BUNDLE_IDENTIFIER = io.github.yanyi.transfer.ShareExtension;") == 3
for target, short, number in [
    ("Runner", "$(FLUTTER_BUILD_NAME)", "$(FLUTTER_BUILD_NUMBER)"),
    ("ShareExtension", "$(MARKETING_VERSION)", "$(CURRENT_PROJECT_VERSION)"),
]:
    info = plistlib.loads(source(f"app/ios/{target}/Info.plist").encode())
    assert (info["CFBundleShortVersionString"], info["CFBundleVersion"]) == (short, number)
app = json.loads(source("harmony/AppScope/app.json5"))["app"]
assert app["versionName"] == version and app["versionCode"] == int(build)
for path in ["harmony", "harmony/entry"]:
    assert json.loads(source(path + "/oh-package.json5"))["version"] == version
assert f'version = "{version}"' in source("cli/Cargo.toml")
assert f'name = "localsend-cli"\nversion = "{version}"' in source("Cargo.lock")
assert f'#define MyAppVersion "{version}"' in source("support/scripts/compile_windows_exe-inno.iss")
assert f' Version="{version}.0"' in source("support/build/msix/content/AppxManifest.xml")
for arch in ["arm_64", "x86_64"]:
    assert f"    version: {version}" in source(f"support/build/appimage/AppImageBuilder_{arch}.yml")
print(f"YanYi {version}+{build} metadata verified")
