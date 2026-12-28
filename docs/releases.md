# Releasing Diagram Studio

Use **Actions → Release → Run workflow** on `develop`. Leave **Publish a GitHub
release after verification** unchecked to rehearse. Both modes send the app
and DMG for each architecture to Apple for notarization and save the DMGs
and SHA-256 files as workflow artifacts. The publish option also creates a
public GitHub release.

Before publishing, set the three-part version in `build-app.sh` to an unused
version. The tag is `v<version>`. The build number is the workflow run number.
The standard direct-download build includes Pandoc, Vale and the command-line
tool. Only Apple silicon includes Graphviz for native PlantUML. Optional local
Swift packages are absent from the hosted builds.

## Signing

Keep the `release` environment restricted to the `develop` branch. Review the
commit before approving the deployment for each workflow run. The
workflow reads the following environment secrets only in the signing step.

| Secret | Value |
| --- | --- |
| CERTIFICATE_P12 | Base64-encoded password-protected Developer ID Application export with private key for Adaptive Constant B.V. |
| CERTIFICATE_PASSWORD | Password for the export |
| NOTARY_KEY | Contents of the App Store Connect API key file |
| NOTARY_KEY_ID | API key ID |
| NOTARY_ISSUER | Team key issuer UUID |

## Local release

With the Developer ID identity installed and a validated `adaptive-constant`
profile in Keychain, run `Scripts/release.sh` in a clean checkout. Set
`DIAGRAM_ARCH=x86_64` to cross-compile for Intel on an Apple silicon Mac.
Run one build at a time because both use the same app directory.
The finished DMGs and checksums are in `dist/`.

After downloading an artifact, run `shasum -a 256 -c *.sha256` in its
directory. Mount the disk image, copy the app to Applications and check
that it opens and that Quick Look previews and Spotlight indexing work.
