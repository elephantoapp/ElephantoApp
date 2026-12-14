# Elephanto for macOS

Elephanto is a native Mac app for folder backups, Storage Explorer, and Cache Review.

- [Download the latest stable macOS installer](https://www.elephantoapp.com/api/download)
- [Release notes](https://www.elephantoapp.com/release-notes)
- [Support](https://www.elephantoapp.com/support)

## Build a disposable local copy

Use macOS and Xcode with the macOS SDK. Select an isolated DerivedData directory outside your normal Xcode products. From the repository root on Apple Silicon:

    scratch="$(mktemp -d /private/tmp/ElephantoContributor.XXXXXX)"
    xcodebuild -project Elephanto.xcodeproj -scheme Elephanto -configuration Release \
      -destination 'platform=macOS,arch=arm64' -derivedDataPath "$scratch/DerivedData" \
      -jobs 1 ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO build

This produces an unsigned local build, not a distributable installer. Use synthetic files and disposable backup destinations. Do not use real backup folders, credentials, active schedules, or existing archives when validating a change. This snapshot does not include the publisher’s internal QA suite or release-signing tooling. Describe which checks you ran and which you did not in your pull request.

## Contributing and license

See [Contributing](CONTRIBUTING.md), [Security](SECURITY.md), and the [license](LICENSE). The repository is source-visible under the Elephanto license; public access is not permission to redistribute or sell the app.
