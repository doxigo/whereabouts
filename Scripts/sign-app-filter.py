"""Assemble and sign the native filter inside Whereabouts.app."""
import datetime
import plistlib
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


def load_profile(path):
    return plistlib.loads(subprocess.check_output(["security", "cms", "-D", "-i", str(path)]))


def entitlements(profile, bundle_id, team, host):
    granted = profile["Entitlements"]
    network_key = "com.apple.developer.networking.networkextension"
    capability = "content-filter-provider-systemextension"
    app_id = f"{team}.{bundle_id}"
    if (team not in profile["TeamIdentifier"] or granted.get("com.apple.application-identifier") != app_id
            or granted.get("com.apple.developer.team-identifier", team) != team
            or capability not in granted.get(network_key, [])
            or profile["ExpirationDate"] <= datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)):
        raise SystemExit(f"Expected a current Developer ID content-filter profile for {bundle_id}.")
    values = {
        "com.apple.application-identifier": app_id,
        "com.apple.developer.team-identifier": team,
        network_key: [capability],
        "com.apple.security.application-groups": [f"{team}.com.doxigo.Whereabouts"],
    }
    if host:
        if not granted.get("com.apple.developer.system-extension.install"):
            raise SystemExit("The host profile must allow System Extension installation.")
        values["com.apple.developer.system-extension.install"] = True
        values["com.apple.security.automation.apple-events"] = True
    return values


def verify_distribution_signature(bundle, profile, bundle_id, team, rights):
    requirement = (f'=anchor apple generic and identifier "{bundle_id}" and certificate leaf[subject.OU] = "{team}" '
                   'and certificate 1[field.1.2.840.113635.100.6.2.6] exists '
                   'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists')
    subprocess.run(["codesign", "--verify", "--strict", "-R", requirement, str(bundle)], check=True)
    with tempfile.TemporaryDirectory() as work:
        prefix = Path(work) / "signer-"
        subprocess.run(["codesign", "--display", f"--extract-certificates={prefix}", str(bundle)], check=True)
        leaf = Path(f"{prefix}0").read_bytes()
    if leaf not in profile["DeveloperCertificates"]:
        raise SystemExit(f"The provisioning profile for {bundle_id} does not authorize the signing certificate.")
    signed = plistlib.loads(subprocess.check_output(["codesign", "--display", "--xml", "--entitlements", "-", str(bundle)]))
    if any(signed.get(key) != value for key, value in rights.items()):
        raise SystemExit(f"The signed entitlements differ from the requested rights for {bundle_id}.")
    return leaf


def main():
    app = Path(sys.argv[1])
    identity, app_profile, filter_profile = sys.argv[2:]
    if bool(app_profile) != bool(filter_profile):
        raise SystemExit("The host and filter profiles must be supplied together.")
    host = app / "Contents"
    host_info = plistlib.loads((host / "Info.plist").read_bytes())
    host_id = host_info["CFBundleIdentifier"]
    filter_id = host_id + ".AppFilter"
    extension = host / "Library" / "SystemExtensions" / (filter_id + ".systemextension")
    (extension / "Contents" / "MacOS").mkdir(parents=True, exist_ok=True)
    shutil.copy2(".build/release/WhereaboutsFilter", extension / "Contents/MacOS/WhereaboutsFilter")
    filter_info = {
        "CFBundleIdentifier": filter_id, "CFBundleExecutable": "WhereaboutsFilter",
        "CFBundleName": "Whereabouts App Filter", "CFBundlePackageType": "SYSX",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleShortVersionString": host_info["CFBundleShortVersionString"],
        "CFBundleVersion": host_info["CFBundleVersion"], "LSMinimumSystemVersion": "14.0",
        "NSSystemExtensionUsageDescription": "Whereabouts filters connections from the apps you select.",
        "NetworkExtension": {
            "NEProviderClasses": {"com.apple.networkextension.filter-data": "WAFilterDataProvider"},
        },
    }
    profiles = {}
    if app_profile:
        if host_id != "com.doxigo.Whereabouts":
            raise SystemExit("The app identifier must match the network filter policy.")
        if not identity.startswith("Developer ID Application:"):
            raise SystemExit("Set SIGN_ID to a Developer ID Application identity for this build.")
        profiles = {app: load_profile(app_profile), extension: load_profile(filter_profile)}
        team = profiles[app]["TeamIdentifier"][0]
        if len(team) != 10 or not team.isascii() or not team.isalnum():
            raise SystemExit("Invalid team identifier in the app profile.")
        filter_info["NetworkExtension"]["NEMachServiceName"] = f"{team}.{host_id}.filter"
        host_info["NSSystemExtensionUsageDescription"] = filter_info["NSSystemExtensionUsageDescription"]
        (host / "Info.plist").write_bytes(plistlib.dumps(host_info))
    (extension / "Contents/Info.plist").write_bytes(plistlib.dumps(filter_info))

    signer = None
    for bundle, profile_path, bundle_id in ((extension, filter_profile, filter_id), (app, app_profile, host_id)):
        signing = ["codesign", "--force", "--sign", identity]
        if profiles:
            rights = entitlements(profiles[bundle], bundle_id, team, bundle == app)
            shutil.copyfile(profile_path, bundle / "Contents/embedded.provisionprofile")
            rights_path = app.parent / (bundle.stem + ".entitlements")
            rights_path.write_bytes(plistlib.dumps(rights))
            signing += ["--timestamp", "--options", "runtime", "--entitlements", str(rights_path)]
        subprocess.run([*signing, str(bundle)], check=True)
        if profiles:
            leaf = verify_distribution_signature(bundle, profiles[bundle], bundle_id, team, rights)
            if signer is not None and signer != leaf:
                raise SystemExit("The app and filter use different signing certificates.")
            signer = leaf
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)


if __name__ == "__main__":
    main()
