# Elephanto for macOS

**Keep what matters. Make room for more.**

Elephanto brings folder backups, Restore, Storage Explorer, and Cache Review together in one native Mac app. Back up selected folders to an external drive or a writable network folder, see what’s taking up space, and review what you can safely clear.

**[Download Elephanto for Mac](https://www.elephantoapp.com/api/download)**  
Free · macOS 13 or later · Apple silicon and Intel · No account required

[See Elephanto in action](https://www.elephantoapp.com/inside-the-app) · [Latest GitHub release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Release notes](https://www.elephantoapp.com/release-notes) · [Support](https://www.elephantoapp.com/support)

## What you can do

| Tool | What it does |
| --- | --- |
| **Dashboard** | See running and scheduled plans, plus any destinations that need attention. |
| **Elephanto Plan** | Choose what to back up, where to put it, and when to run it. Add a secondary destination for another copy. |
| **Restore** | Browse backups and retained archives, then recover selected files to a separate folder. |
| **Storage Explorer** | Use a visual folder map to see what’s taking up space on your Mac or drives. |
| **Cache Review** | Review eligible app and developer caches, select what to clear, and move those items to the Trash. Emptying the Trash is a separate step. |

## Choose a backup mode

| Mode | Use it when you want to… |
| --- | --- |
| **Live** | Keep a mirror of your source folder while the destination is available. |
| **Snapshot** | Back up a folder on a schedule and review the recorded activity. |
| **Archive Only** | Keep dated archives without maintaining a live mirror. |

Live and Snapshot plans can also create scheduled archives. Archive Protection lets you encrypt new archives and unlock them with a password or recovery key.

## Privacy and permissions

Elephanto runs backups locally between folders available on your Mac. There’s no Elephanto account, backup cloud-upload service, or in-app analytics. You can get started without Full Disk Access; granting it lets Elephanto reach protected folders that macOS would otherwise block. [See the privacy policy](https://www.elephantoapp.com/privacy.html).

## Build a disposable local copy

If you just want to use the app, download the stable installer above. To try a code change on Apple silicon, open a shell at the repository root with Xcode and the macOS SDK installed:

```sh
scratch="$(mktemp -d /private/tmp/ElephantoContributor.XXXXXX)"
xcodebuild -project Elephanto.xcodeproj -scheme Elephanto -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$scratch/DerivedData" \
  -jobs 1 ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO build
```

This produces an unsigned local build in a separate DerivedData directory. Test with synthetic files and disposable destinations, not live backups, credentials, or active schedules. This repository does not include the publisher’s internal QA suite or release-signing tools.

## Contribute and report issues

- For a bug or feature suggestion, use [GitHub Issues](https://github.com/elephantoapp/ElephantoApp/issues). Include your macOS and Elephanto versions, and redact private paths and filenames.
- To propose a code change, read [CONTRIBUTING.md](CONTRIBUTING.md) and explain in your pull request what you tested and what you didn’t.
- For a security concern, follow [SECURITY.md](SECURITY.md) and report it privately.

## License

Elephanto is source-visible under the [Elephanto license](LICENSE). The license permits private builds and modifications as described there; it does not grant permission to redistribute or sell the app or modified builds.
