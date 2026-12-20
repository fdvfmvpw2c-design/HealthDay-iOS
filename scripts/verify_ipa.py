import plistlib
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1]) as archive:
    bad = archive.testzip()
    assert bad is None, f"Damaged archive entry: {bad}"
    names = archive.namelist()
    assert "Payload/HealthDay.app/HealthDay" in names, "Missing device executable"
    info = plistlib.loads(archive.read("Payload/HealthDay.app/Info.plist"))
    assert info["CFBundleIdentifier"] == "personal.healthday.iphone"
    assert info["CFBundleExecutable"] == "HealthDay"
    assert "iPhoneOS" in info["CFBundleSupportedPlatforms"], "Simulator build cannot be installed on iPhone"
    assert not any(name.endswith((".p12", ".env", ".sqlite")) for name in names)
    print("IPA structure verified; signature and installation must still be verified through AltStore on iPhone.")
