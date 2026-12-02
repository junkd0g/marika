"""Check the packaged Store edition before building its installer."""
from pathlib import Path
import plistlib
import subprocess
import sys


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def entitlements(binary):
    data = subprocess.check_output(["codesign", "-d", "--xml", "--entitlements", "-", binary],
                                   stderr=subprocess.DEVNULL)
    return plistlib.loads(data)


def check(app, identifier):
    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == identifier, "Unexpected Store bundle identifier")
    require(info.get("NSLocalNetworkUsageDescription"), "Missing local network purpose")
    require(info.get("DTSDKName", "").startswith("macosx") and info.get("DTXcodeBuild"), "Missing build metadata")
    require(not any(key.startswith("SU") for key in info), "Unexpected Sparkle settings")
    require(not (contents / "Frameworks/Sparkle.framework").exists(), "Unexpected Sparkle framework")
    resources = contents / "Resources"
    for name in ("Privacy.html", "AppIcon.icns", "CodexLicense.txt", "CodexNotice.txt"):
        require((resources / name).stat().st_size > 0, f"Empty resource {name}")
    manifest = plistlib.loads((resources / "PrivacyInfo.xcprivacy").read_bytes())
    require(manifest.get("NSPrivacyCollectedDataTypes"), "Missing Store privacy disclosures")
    require(not (resources / "Tools").exists(), "Editor executables belong in Contents/Helpers")
    grants = entitlements(app)
    require(grants.get("com.apple.security.app-sandbox") is True, "App Sandbox is disabled")
    require(not grants.get("com.apple.security.get-task-allow"), "App allows debugger attachment")
    helpers = contents / "Helpers"
    codex = helpers / "Codex.app/Contents/MacOS"
    executables = [contents / "MacOS/MarikaBrowserMCP"] + [
        codex / name for name in ("codex", "rg", "codex-exec-server", "codex-code-mode-host")]
    executables.extend(path for path in helpers.iterdir() if path.is_file())
    architectures = set(subprocess.check_output(["lipo", "-archs", contents / "MacOS/Marika"], text=True).split())
    for binary in executables:
        grants = entitlements(binary)
        require(all(grants.get(key) is True for key in ("com.apple.security.app-sandbox", "com.apple.security.inherit")),
                f"{binary.name} does not inherit App Sandbox")
        require(not grants.get("com.apple.security.get-task-allow"), f"{binary.name} allows debugger attachment")
        supported = subprocess.check_output(["lipo", "-archs", binary], text=True).split()
        require(architectures.issubset(supported), f"{binary.name} lacks an app architecture")
    print(f"Checked {identifier}, Store metadata, privacy disclosures and {len(executables)} sandboxed helpers.")


if __name__ == "__main__":
    check(Path(sys.argv[1]), sys.argv[2])
