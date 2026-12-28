#!/usr/bin/env python3
"""Verify and package a Spark iOS development build for registered devices."""

import argparse
import datetime as dt
import os
import plistlib
import subprocess
import tempfile
from pathlib import Path

GROUPS = "com.apple.security.application-groups"
TEAM = "com.apple.developer.team-identifier"
APP_ID = "application-identifier"
KEYCHAIN = "keychain-access-groups"


class InvalidPackage(ValueError):
    pass


def run(command, diagnostic):
    result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False)
    if result.returncode:
        raise InvalidPackage(diagnostic)
    return result.stdout


def paths_for(app):
    extensions = sorted((app / "PlugIns").glob("*.appex"))
    if app.suffix != ".app" or not app.is_dir() or len(extensions) != 1:
        raise InvalidPackage("Expected one iOS app and one share extension.")
    return [app, extensions[0]]


def read_signatures(paths):
    run(["/usr/bin/codesign", "--verify", "--deep", "--strict", paths[0]], "Code signature verification failed.")
    helper = Path(__file__).with_name("signing-info.swift")
    return plistlib.loads(run(["/usr/bin/swift", helper, *paths], "Cannot read signed entitlements and certificate."))


def bundle_ids(info, signature):
    entitlements = signature["entitlements"]
    return (info["CFBundleIdentifier"], entitlements[APP_ID], entitlements[TEAM],
            frozenset(entitlements[GROUPS]), frozenset(entitlements.get(KEYCHAIN, [])))


def check_profile(info, signature, profile, now):
    created = profile["CreationDate"]
    expires = profile["ExpirationDate"]
    if profile.get("LocalProvision") or expires - created <= dt.timedelta(days=7):
        raise InvalidPackage("Requires a paid development profile. Local and seven-day profiles are rejected.")
    if created > now or expires <= now:
        raise InvalidPackage("The development profile is not currently valid.")
    devices = set(profile.get("ProvisionedDevices", []))
    permitted = profile["Entitlements"]
    if profile.get("ProvisionsAllDevices") or not devices or permitted.get("get-task-allow") is not True:
        raise InvalidPackage("Expected a development profile for registered devices.")

    bundle, app_id, team, groups, _ = bundle_ids(info, signature)
    entitlements = signature["entitlements"]
    if (entitlements.get("get-task-allow") is not True or profile["TeamIdentifier"] != [team]
            or team != permitted.get(TEAM) or app_id != permitted.get(APP_ID)
            or not app_id.endswith("." + bundle)):
        raise InvalidPackage("Profile and signed app identity differ.")
    if not groups or not groups <= set(permitted.get(GROUPS, [])):
        raise InvalidPackage("The profile does not authorize the signed App Group.")
    if signature["certificate"] not in profile.get("DeveloperCertificates", []):
        raise InvalidPackage("The profile does not authorize the signing certificate.")
    return devices, expires


def verify(app, reference):
    paths = paths_for(app)
    roles = ("App", "Share extension")
    refs = paths_for(reference)
    signatures = read_signatures(paths)
    reference_signatures = read_signatures(refs)
    now = dt.datetime.now(dt.timezone.utc).replace(tzinfo=None)
    verified = []
    for role, path, signature, ref, reference_signature in zip(roles, paths, signatures, refs, reference_signatures, strict=True):
        try:
            info = plistlib.loads((path / "Info.plist").read_bytes())
            ref_info = plistlib.loads((ref / "Info.plist").read_bytes())
            if bundle_ids(info, signature) != bundle_ids(ref_info, reference_signature):
                raise InvalidPackage("Bundle ID, signing team, App Group, or keychain groups differ from the reference.")
            if set(info.get("UIDeviceFamily", [])) != {1, 2}:
                raise InvalidPackage("The build must support both iPhone and iPad.")
            if role == "Share extension" and info["NSExtension"]["NSExtensionPointIdentifier"] != "com.apple.share-services":
                raise InvalidPackage("Expected the share extension.")
            profile = plistlib.loads(run(
                ["/usr/bin/security", "cms", "-D", "-i", path / "embedded.mobileprovision"],
                "Cannot decode the embedded development profile.",
            ))
            verified.append(check_profile(info, signature, profile, now))
        except InvalidPackage as error:
            raise InvalidPackage(f"{role}: {error}") from None
        except (KeyError, OSError, ValueError, TypeError):
            raise InvalidPackage(f"{role}: Missing or invalid signing metadata.") from None
    app_devices, app_expiry = verified[0]
    extension_devices, extension_expiry = verified[1]
    common = app_devices & extension_devices
    if not common:
        raise InvalidPackage("No registered device is covered by both profiles.")
    print(f"App profile expires {app_expiry:%Y-%m-%d %H:%M:%S} UTC ({len(app_devices)} devices).")
    print(f"Share profile expires {extension_expiry:%Y-%m-%d %H:%M:%S} UTC ({len(extension_devices)} devices).")
    print(f"Both profiles cover {len(common)} registered devices.")


def package(app, reference, output):
    if output.suffix.lower() != ".ipa" or output.exists():
        raise InvalidPackage("Choose a new .ipa output path.")
    with tempfile.TemporaryDirectory(prefix=".spark-ipa-", dir=output.parent) as stage:
        stage = Path(stage)
        payload = stage / "Payload"
        payload.mkdir()
        packaged_app = payload / app.name
        run(["/usr/bin/ditto", app, packaged_app], "Cannot stage the signed app.")
        verify(packaged_app, reference)
        archive = stage / "package.ipa"
        run(["/usr/bin/ditto", "-c", "-k", "--keepParent", payload, archive], "Cannot archive the verified app.")
        os.link(archive, output)
    print("Verified IPA created.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--reference", required=True, type=Path, help="Previous signed app with the expected identity.")
    parser.add_argument("--output", type=Path, help="Write a new IPA. Omit to verify only.")
    args = parser.parse_args()
    os.umask(0o077)
    try:
        if args.output is None:
            verify(args.app, args.reference)
        else:
            package(args.app, args.reference, args.output)
    except InvalidPackage as error:
        parser.exit(1, f"Signing rejected. {error}\n")
    except (OSError, ValueError, TypeError):
        parser.exit(1, "Signing rejected. Cannot read signing metadata or write the package.\n")


if __name__ == "__main__":
    main()
