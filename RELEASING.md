# Releasing Whereabouts

## Release a patch

Use the next patch version unless a different version was requested. Push a `vX.Y.Z` tag on a reviewed commit that passed [Build](.github/workflows/build.yml). On a `v*` tag push, [Release](.github/workflows/release.yml) builds the tagged source using the `release` GitHub environment.

| Apple settings in `release` | Result |
| --- | --- |
| All eight absent | Ad-hoc signing, no notarization |
| All eight configured | Developer ID signing and Apple notarization |
| Partial configuration | Release fails |

Signing or notarization failures stop publication without switching to ad-hoc signing. Fix the issue and rerun the tag workflow for a Developer ID release.

Both modes publish `Whereabouts-X.Y.Z.dmg` and `Whereabouts-X.Y.Z.dmg.sha256`. The tag supplies the app version. The GitHub workflow run number supplies the build number.

### Manual ad-hoc release

For an existing tag from `v1.7.7` onward, run the workflow from `main` with the desired tag as input.

```bash
gh workflow run release.yml --ref main -f tag=v1.7.7
```

This builds the tagged source with ad-hoc signing only. It never requests protected release credentials. Ad-hoc builds require manual updates and cannot activate the per-app filter.

## Optional Developer ID setup

1. Export a **Developer ID Application** identity and its private key from Keychain Access as a password-protected `.p12`. Keep the same signing certificate across releases when possible. The updater checks the leaf certificate, so users need to install manually after a certificate change.
2. Create two Developer ID provisioning profiles on the same team. Each must authorize that signing certificate and the [Network Extensions entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.networking.networkextension) value `content-filter-provider-systemextension`.

   | Target | Bundle identifier | Additional capability |
   | --- | --- | --- |
   | App | `com.doxigo.Whereabouts` | System Extension installation |
   | Filter | `com.doxigo.Whereabouts.AppFilter` | None |

   The signing script sets the [macOS app group](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.application-groups) to `TEAMID.com.doxigo.Whereabouts`. It checks the profiles, the [Developer ID signature](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/), the embedded entitlements and the signing certificate for each target.
3. Create an [App Store Connect team API key](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/) with permission to submit software for notarization. Keep the downloaded `.p8`, its key ID and the issuer UUID together. This workflow uses team keys because it passes an issuer ID.

### GitHub environment

Create a [GitHub environment](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments) named `release`. Restrict it to trusted `v*` tags and limit who can create or move those tags. Require approval before signing if your repository supports it. Review the tagged code before approving, especially the build and release scripts.

Add the following **environment variables** and **environment secrets**. Keep the original files outside the checkout. For each file secret, use the [base64 value of the file](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications). On a Mac, `base64 -i /path/to/file | pbcopy` copies it without printing it to the terminal.

| Kind | Name | Value |
| --- | --- | --- |
| Variable | `SIGN_ID` | Full identity name, including the team ID, e.g. `Developer ID Application: Example Company (ABCDE12345)` |
| Variable | `NOTARY_KEY_ID` | App Store Connect key ID |
| Variable | `NOTARY_ISSUER_ID` | Issuer UUID |
| Secret | `DEVELOPER_ID_P12_BASE64` | Base64 of the `.p12` |
| Secret | `P12_PASSWORD` | Password for the `.p12` |
| Secret | `APP_PROFILE_BASE64` | Base64 of the app provisioning profile |
| Secret | `FILTER_PROFILE_BASE64` | Base64 of the filter provisioning profile |
| Secret | `NOTARY_KEY_BASE64` | Base64 of the team API key `.p8` |

### Developer ID checks

The macOS job creates a temporary keychain and runs `./build.sh standalone`. It checks the signed bundle using `./Scripts/check.sh --selftest` and `./Scripts/check.sh --update-selftest --require-signed`, then runs the CPU measurement tests. The signed update test exercises installation on disposable copies and rejects a damaged filter and an ad-hoc replacement.

[Apple notarization](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow) runs first on the app and then on the signed disk image. Both tickets must staple and validate. Test per-app protection on a Mac with the signed filter approved using the [per-app verification steps](README.md#per-app-protection).

## Verify the download

Download both files from the [official release](https://github.com/doxigo/whereabouts/releases/latest). In that folder, substitute the actual version and check the SHA-256 checksum.

```bash
shasum -a 256 -c Whereabouts-X.Y.Z.dmg.sha256
```

Stop if verification fails. A matching checksum confirms file integrity. Ad-hoc builds provide no verified publisher identity. If macOS blocks first launch, use **System Settings > Privacy & Security > Open Anyway** only after verifying the download and confirming you trust its source.

For a Developer ID release, also verify the disk image signature and notarization ticket before opening it.

```bash
codesign --verify --strict Whereabouts-X.Y.Z.dmg
xcrun stapler validate Whereabouts-X.Y.Z.dmg
```
