"""Prepare the single-package YanYi/GKME Android build from pinned native sources.

The Flutter asset bundle, AOT snapshots, and compatible native plugin libraries
are inputs. Android activities, services, resources and plugins are compiled
together by Gradle. The checkout and output directories are build workspaces.
"""
import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import zipfile
from pathlib import Path
from xml.etree import ElementTree as ET

PIN = "cd9938e0aeb6fcdbe1b38574ef4cfae3d24462ae"
ANDROID = "{http://schemas.android.com/apk/res/android}"
TOOLS = "{http://schemas.android.com/tools}"
ET.register_namespace("android", ANDROID[1:-1])
ET.register_namespace("tools", TOOLS[1:-1])


def write(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(value, encoding="utf-8")


def literal(path):
    return json.dumps(Path(path).as_posix(), ensure_ascii=False)


def library(directory, namespace, sources, dependencies, manifest, extra_java=()):
    source = sources / "src/main"
    code = [source / "java", source / "kotlin", *extra_java]
    config = f"""
plugins {{ id 'com.android.library' }}
android {{
    namespace '{namespace}'
    compileSdk = 37
    defaultConfig {{ minSdk = 26 }}
    buildFeatures {{ buildConfig = true }}
    compileOptions {{
        sourceCompatibility JavaVersion.VERSION_17
        targetCompatibility JavaVersion.VERSION_17
    }}
    sourceSets.main {{
        manifest.srcFile {literal(manifest)}
        java.setSrcDirs([{', '.join(map(literal, code))}])
        kotlin.setSrcDirs([{', '.join(map(literal, code))}])
        res.setSrcDirs([{literal(source/'res')}])
        assets.setSrcDirs([{literal(source/'assets')}])
    }}
}}
kotlin {{ compilerOptions {{ jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) }} }}
dependencies {{
{chr(10).join('    '+dep for dep in dependencies)}
}}
"""
    write(directory / "build.gradle", config)


def configure(args):
    base, work, app = args.gkme.resolve(), args.work.resolve(), args.app.resolve()
    repo = Path(__file__).resolve().parents[2]
    if subprocess.check_output(["git", "-C", base, "rev-parse", "HEAD"], encoding="utf-8").strip() != PIN:
        raise ValueError("GKME must be checked out at " + PIN)
    android = base / "android"
    engine = Path(args.flutter) / "bin/cache/engine.stamp"
    release = "io.flutter:flutter_embedding_release:1.0.0-" + engine.read_text().strip()
    embed = "api '" + release + "'"
    settings = []
    plugins = json.loads((app / ".flutter-plugins-dependencies").read_text(encoding="utf-8"))["plugins"]["android"]
    projects = []
    for plugin in plugins:
        name = plugin["name"]
        sources = Path(plugin["path"]) / "android"
        if not (sources / "src/main/AndroidManifest.xml").is_file():
            continue
        original = next(sources.glob("build.gradle*")).read_text(encoding="utf-8")
        namespace = re.search(r"""^\s*namespace\s*=?\s*["']([\w.]+)["']""", original, re.M)[1]
        deps = [embed]
        # These plugin Gradle files declare runtime dependencies one per line.
        # Keep their declared versions and resolve version variables from that file.
        for dep in re.findall(r"""^\s*(?:implementation|api)\s*\(?["']([^"']+:[^"']+:[^"']+)["']""", original, re.M):
            if dep.startswith("org.jetbrains.kotlin:kotlin-stdlib"):
                continue
            for key in re.findall(r"\$\{?(\w+)\}?", dep):
                version = re.search(rf"""\b{key}\s*=\s*["']([^"']+)""", original)
                if not version:
                    raise ValueError(f"Unresolved dependency {dep} in {name}")
                dep = dep.replace("${" + key + "}", version[1]).replace("$" + key, version[1])
            deps.append("implementation '" + dep + "'")
        if name in ("file_picker", "image_picker_android", "video_player_android"):
            deps.append("implementation project(':flutter_plugin_android_lifecycle')")
        directory = work / name
        manifest = ET.parse(sources / "src/main/AndroidManifest.xml")
        manifest.getroot().attrib.pop("package", None)
        directory.mkdir(parents=True, exist_ok=True)
        manifest.write(directory/"AndroidManifest.xml", encoding="utf-8")
        library(directory, namespace, sources, deps, directory/"AndroidManifest.xml")
        projects.append(name)

    shell = work / "yanyiShell"
    shell.mkdir(parents=True, exist_ok=True)
    shell_src = app / "android/app"
    manifest = ET.parse(shell_src / "src/main/AndroidManifest.xml")
    manifest.getroot().attrib.pop("package", None)
    manifest.find("application").attrib.pop(ANDROID+"name")
    manifest.write(shell/"AndroidManifest.xml", encoding="utf-8")
    library(shell, "org.localsend.localsend_app", shell_src,
            [embed, "implementation 'androidx.core:core-ktx:1.19.1'"] + ["api project(':" + n + "')" for n in projects], shell/"AndroidManifest.xml")
    for name in projects + ["yanyiShell"]:
        settings.extend([f'include(":{name}")', f'project(":{name}").projectDir = file({literal(work/name)})'])
    settings_file = base / "settings.gradle.kts"
    original = subprocess.check_output(["git", "-C", base, "show", "HEAD:settings.gradle.kts"], encoding="utf-8")
    original = original.replace("mavenCentral()", 'mavenCentral()\n        maven("https://storage.googleapis.com/download.flutter.io")')
    write(settings_file, original + "\n" + "\n".join(settings))
    build = subprocess.check_output(["git", "-C", base, "show", "HEAD:android/build.gradle.kts"], encoding="utf-8")
    build = build.replace('applicationId = "com.zyz4.gkme"', 'applicationId = "io.github.yanyi.transfer"')
    build = build.replace('targetSdk = 36', 'targetSdk = 37')
    build = build.replace('isMinifyEnabled = true', 'isMinifyEnabled = false').replace('isShrinkResources = true','isShrinkResources = false')
    build = build.replace('dependencies {','dependencies {\n    implementation(project(":yanyiShell"))',1)
    abi_list = ['armeabi-v7a', 'arm64-v8a', 'x86_64']
    build = build.replace('"x86", ', '')
    generated = work / "runtime"
    write(android/"build.gradle.kts", build + f"""
android.sourceSets["main"].assets.srcDir({literal(generated/'assets')})
android.sourceSets["main"].jniLibs.srcDir({literal(generated/'jniLibs')})
android.packaging.jniLibs.pickFirsts.add("**/libc++_shared.so")
android.packaging.jniLibs.keepDebugSymbols.addAll(listOf("**/libapp.so", "**/libflutter.so", "**/libdartjni.so", "**/librust_lib_localsend_app.so"))
""")
    assets = generated/"assets/flutter_assets"
    if assets.exists():
        shutil.rmtree(assets)
    with zipfile.ZipFile(args.runtime_apk) as apk:
        if args.aot:
            shutil.copytree(args.aot/"flutter_assets", assets)
        else:
            for entry in apk.infolist():
                if entry.filename.startswith("assets/flutter_assets/") and not entry.is_dir():
                    apk.extract(entry, generated)
        if not (assets/"AssetManifest.bin").is_file():
            raise ValueError("Missing compiled Flutter assets")
        for abi in abi_list:
            prefix = f"lib/{abi}/"
            target = generated/"jniLibs"/abi
            target.mkdir(parents=True, exist_ok=True)
            # Gradle supplies its own DataStore and C++ shared libraries.
            (target/"libdatastore_shared_counter.so").unlink(missing_ok=True)
            for name in ("libflutter.so", "libdartjni.so", "librust_lib_localsend_app.so"):
                (target/name).write_bytes(apk.read(prefix + name))
            if args.aot:
                shutil.copy2(args.aot/abi/"app.so", target/"libapp.so")
            else:
                (target/"libapp.so").write_bytes(apk.read(prefix + "libapp.so"))
    # Reuse the Flutter application's release identity when configured.
    keys = shell_src.parent / "key.properties"
    if keys.is_file():
        with (android/"build.gradle.kts").open("a", encoding="utf-8") as output:
            output.write(f"""
val yanYiKeys = Properties().apply {{ file({literal(keys)}).inputStream().use {{ load(it) }} }}
android.signingConfigs.create("yanYiRelease") {{
    val raw = File(yanYiKeys.getProperty("storeFile"))
    storeFile = if (raw.isAbsolute) raw else File({literal(shell_src)}, raw.path)
    keyAlias = yanYiKeys.getProperty("keyAlias")
    keyPassword = yanYiKeys.getProperty("keyPassword")
    storePassword = yanYiKeys.getProperty("storePassword")
}}
android.buildTypes.getByName("release").signingConfig = android.signingConfigs.getByName("yanYiRelease")
""")
    # The integration patch is deliberately separate from upstream and auditable.
    patch = repo/"support/scripts/gamepad2-android.patch"
    already = subprocess.run(["git","-C",base,"apply","--reverse","--check",patch], capture_output=True)
    if already.returncode:
        subprocess.run(["git","-C",base,"apply","--ignore-space-change",patch], check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--aot", type=Path, help="Use freshly built Flutter assets and AOT snapshots in place of the runtime APK versions")
    parser.add_argument("--gkme", type=Path, help="Dedicated build checkout of the pinned GKME Android source")
    parser.add_argument("--work", type=Path, help="Generated Android library modules directory")
    parser.add_argument("--assemble", action="store_true", help="Build the combined APK after preparing the source tree")
    for name in ("app", "flutter", "runtime-apk"):
        parser.add_argument("--"+name, type=Path, required=True)
    args = parser.parse_args()
    build_root = args.app.resolve()/"build/gamepad2"
    if args.gkme is None:
        # A new integration patch needs a fresh pinned tree. Keep the previous
        # native build usable when rebuilding a newer YanYi version in place.
        patch = Path(__file__).with_name("gamepad2-android.patch")
        patch_id = hashlib.sha256(patch.read_bytes()).hexdigest()[:12]
        args.gkme = build_root/f"upstream-{PIN[:8]}-{patch_id}"
        if not (args.gkme/".git").is_dir():
            subprocess.run(["git", "init", args.gkme], check=True)
        present = subprocess.run(["git", "-C", args.gkme, "rev-parse", "--verify", "HEAD"], capture_output=True)
        if present.returncode:
            subprocess.run(["git", "-C", args.gkme, "fetch", "--depth=1", "https://github.com/4zyz4/GKME.git", PIN], check=True)
            subprocess.run(["git", "-C", args.gkme, "checkout", "--detach", PIN], check=True)
    if args.work is None:
        args.work = build_root/"modules"
    configure(args)
    if args.assemble:
        name, code = re.search(r"(?m)^version:\s*(\S+)\+(\d+)\s*$", (args.app/"pubspec.yaml").read_text(encoding="utf-8")).groups()
        java_home = os.environ.get("JAVA_HOME")
        java = str(Path(java_home)/"bin/java") if java_home else "java"
        subprocess.run([java,"-classpath","gradle/wrapper/gradle-wrapper.jar","org.gradle.wrapper.GradleWrapperMain",
                        "--no-configuration-cache",f"-Pgkme.versionName={name}",f"-Pgkme.versionCode={code}",":android:assembleRelease"],
                       cwd=args.gkme, check=True)
        output = args.gkme/"android/build/outputs/apk/release"
        metadata = json.loads((output/"output-metadata.json").read_text(encoding="utf-8"))
        package = output/metadata["elements"][0]["outputFile"]
        output_dir = args.app/"build/app/outputs/flutter-apk"
        output_dir.mkdir(parents=True, exist_ok=True)
        suffix = "-unsigned" if "unsigned" in package.stem else ""
        destination = output_dir/f"yanyi-{name}-{code}{suffix}.apk"
        shutil.copy2(package, destination)
        print(destination.resolve())
