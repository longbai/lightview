# LightView

<img src="Resources/AppIcon/LightView-master.png" alt="LightView application icon" width="128">

**Free · Lightweight · High performance · Ad-free · Open source**

[Download on the Mac App Store](https://apps.apple.com/app/id6806554156) · [Download the notarized DMG](https://github.com/longbai/lightview/releases/latest)

<img src="docs/store-assets/01-LightView-en-US.jpg" alt="LightView showing a photo and its compact viewing toolbar" width="720">

LightView is a native Mac image viewer built with Swift and AppKit. Open a picture from Finder, flip through its folder with the arrow keys, and check EXIF without leaving the image. Your pictures stay on your Mac.

- View WebP, HEIC, SVG, and more, with playback for animated GIF, APNG, and WebP.
- Use the **◉ LIVE** switch on motion photos to enable or disable playback.
- Zoom, rotate, and browse folders with a compact toolbar and keyboard shortcuts.
- No ads, accounts, tracking, or uploads. The project is [MIT-licensed](LICENSE).

The current Direct release is signed with Apple Developer ID and notarized for public distribution. It builds and runs on the current Apple silicon test Mac; Intel Catalina and Apple silicon Big Sur remain explicit real-system release gates.

## Highlights

- Native multiwindow viewer with drag and drop, Open Recent, and non-recursive folder navigation. Finder and the Open dialog can group selected images across folders into one temporary queue. The collapsible thumbnail strip loads only visible previews and can find an image by filename.
- Fit, fill, actual size, pointer-anchored zoom, pan, rotate, flip, and full screen. Fit to Window is capped at 100% by default; Settings can allow upscaling. The live window title shows folder position, filename, zoom, displayed/original dimensions, file size, format, and animation frame count when applicable.
- Structured EXIF display for ImageIO formats, including HEIC: press **E** for a translucent canvas overlay, or **Command-I** for the live File & Image / EXIF panel, with buttons to copy the filename, dimensions, or EXIF. Images without meaningful EXIF never show an empty overlay.
- Static ImageIO formats, safe NanoSVG-based SVG rendering, static/animated WebP fallback through decoder-only libwebp, plus GIF and APNG playback.
- Forward and reverse slideshows with configurable timing and optional folder wrapping. Damaged images show an inline error during browsing; slideshows skip them and list skipped files when playback ends.
- Typed AppKit preferences for appearance, background, folder order, wrapping, preload, zoom, slideshow interval, energy saving, window resize, and welcome-guide visibility.
- Two configurations from the same source: unsandboxed Direct and sandboxed App Store.
- Original LightView app icon supplied through a Catalina-compatible macOS Asset Catalog, with 16–1024 px representations.
- No telemetry, accounts, ads, image upload, network image loading, or in-app updater.

The native welcome window is the feature/shortcut overview. It can be reopened from **Help → LightView Guide** and disabled for new empty windows in Settings.

## Compatibility and formats

Release artifacts are Universal 2 but deliberately use different slice minimums:

| CPU | Declared minimum | Verification state |
|---|---|---|
| Intel x86_64 | macOS 10.15 Catalina | Binary verified; real Catalina launch pending |
| Apple silicon arm64 | macOS 11 Big Sur | Binary verified; real Big Sur launch pending |
| Apple M1 | macOS 26.6.2 | Direct and App Store local startup smoke passed |

ImageIO handles formats supported by the running macOS, including JPEG, PNG, GIF, TIFF, BMP, ICO, JPEG 2000, HEIF/HEIC, and supported RAW types. SVG uses the bundled lightweight parser and never executes scripts or external resources. WebP first tries ImageIO, then falls back to bundled decoder-only libwebp; static and animated WebP therefore work across the supported OS range. AVIF is native-only and requires a macOS version whose ImageIO accepts the file (the application policy requires macOS 13 or later); no AV1 decoder is bundled.

See [compatibility-matrix.md](docs/compatibility-matrix.md) for the distinction between binary evidence and real-system evidence.

## Motion photos

The **◉ LIVE** switch appears in the upper left when LightView finds a playable clip. Playback is on by default. Each motion photo plays once when opened in the active window. Hold the mouse button for 0.3 seconds to replay, then release to return to the still.

Turn the switch off to stop playback and view subsequent photos as stills. Turning it back on plays the current clip once. LightView remembers this choice across windows and restarts. GIF, APNG and animated WebP playback are unaffected.

- **Apple Live Photos** require an accessible, same-name MOV beside the original HEIC/HEIF or JPEG. Both files must retain matching Apple content identifiers.
- **Huawei motion photos** can contain an appended MP4 in a JPEG or a second video container in a HEIC/HEIF with a `LIVE_` trailer. LightView checks the final 64 MiB and removes the temporary clip when you switch photos or close the window.

Missing, mismatched, or unsupported clips leave the still usable.

## Opening from Finder

LightView appears in **Open With** for JPEG, PNG, GIF, HEIC, HEIF and WebP. To make it the default for a format, select one of those files in Finder, choose **Get Info → Open with → LightView**, and click **Change All**.

**Command-O** replaces the current viewer. Opening a file that's already visible brings its viewer forward. For a separate viewer, use **Command-N** first. Double-click an image to zoom around the pointer; double-click again to fit the whole image. Right-click for zoom, information, Finder, and file-copy actions.

## Fixed shortcuts

| Action | Shortcut |
|---|---|
| Open / new / close | Command-O / Command-N / Command-W |
| Previous / next | Left / Right Arrow |
| First / last | Command-Left / Command-Right |
| Zoom in / out | Plus / Minus |
| Fit / fill / actual size | F / Shift-F / 1 |
| Show or hide EXIF overlay | E |
| Rotate left / right | Shift-Left / Shift-Right |
| Flip horizontal / vertical | H / V |
| Full screen | Control-Command-F |
| Play or pause animation | Space |
| Start or stop slideshow | Return |
| File information | Command-I |
| Reload current image | Command-R |
| Refresh folder and keep the current image | Shift-Command-R |
| Show or hide thumbnails | Command-T |
| Jump to filename | Command-F |

Escape closes a viewer outside full screen. Mouse dragging or scrolling pans; trackpad pinch zooms around the interaction point. Shortcuts are intentionally not customizable. Copy Current File places a file reference on the clipboard for apps that accept files. LightView does not rename or delete source files.

## Direct and App Store behavior

`Release-Direct` uses ordinary file access and has no App Sandbox entitlement. `Release-AppStore` is sandboxed with user-selected read-only access and app-scoped bookmarks. The selected image opens before the folder scan finishes. When broader permission is needed, choose **Browse This Folder…** in the viewer or press an arrow key. You can retry after cancelling. Both channels have the same viewing feature code and are alternatives, not side-by-side editions.

Local artifacts default to ad hoc signing with Hardened Runtime for verification. GitHub Direct arm64 and x86_64 DMGs, together with the applications they contain, are signed with Developer ID, notarized by Apple, and carry stapled tickets. App Store distribution still requires the correct distribution profile and store validation.

## Build and test

Requirements: macOS, Xcode with the macOS 10.15 SDK compatibility needed by the current project, Git submodules, and standard command-line build tools.

```bash
git submodule update --init --recursive
./scripts/build-universal.sh Release-Direct
./scripts/build-universal.sh Release-AppStore
./scripts/verify-compatibility.sh build/releases/Release-Direct/LightView.app Release-Direct
./scripts/verify-compatibility.sh build/releases/Release-AppStore/LightView.app Release-AppStore
xcodebuild -project LightView.xcodeproj -scheme LightView -configuration Debug test \
  -only-testing:LightViewTests CODE_SIGNING_ALLOWED=NO
```

For a Developer ID build, set `LIGHTVIEW_CODE_SIGN_IDENTITY` to the full certificate name. The build script then requests a secure timestamp automatically; ad hoc builds continue to use no timestamp.

The build script compiles the x86_64/10.15 and arm64/11.0 slices separately, verifies identical resource payloads, merges compatible Mach-O files, signs nested code and the application, and validates the result. See [release-checklist.md](docs/release-checklist.md) for outstanding UI-automation, sanitizer, App Store signing, and old-system gates.

## GitHub release

The release script builds separate Intel and Apple silicon DMGs, signs and notarizes both applications and disk images, creates the version tag, and publishes the assets through GitHub CLI. GitHub generates the source ZIP and TAR.GZ automatically from that tag.

```bash
./scripts/release-github.sh 1.0.5
```

It reads the version from `Resources/Info.plist` and refuses a mismatched argument, dirty working tree, or existing tag. No credentials are stored in the repository. By default it uses the `LightView-Notary` notarytool Keychain profile and the first valid Developer ID Application identity. These can be overridden locally:

Create or restore the local notarization profile without putting the App-specific password on the command line:

```bash
cp .env.notary.example .env.notary
chmod 600 .env.notary
# Fill LIGHTVIEW_APP_SPECIFIC_PASSWORD in .env.notary, then run:
./scripts/setup-notary-profile.sh
```

`.env.notary` is ignored by Git. The setup script passes its password to the system credential prompt through a private pipe, stores the resulting profile in the login Keychain, clears the shell variable, and validates the profile with `notarytool history`.

```bash
LIGHTVIEW_NOTARY_PROFILE=LightView-Notary \
LIGHTVIEW_NOTARY_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db" \
LIGHTVIEW_CODE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
LIGHTVIEW_GITHUB_REPOSITORY=longbai/lightview \
./scripts/release-github.sh 1.0.5
```

For Mac App Store distribution, archive with the `Release-AppStore` configuration and upload using the checked-in export options. Xcode Automatic Signing supplies the App Store distribution identity and profile from the configured developer account; no credentials are stored in the project.

```bash
xcodebuild -project LightView.xcodeproj -scheme LightView \
  -configuration Release-AppStore \
  -archivePath build/app-store/LightView.xcarchive \
  -destination 'generic/platform=macOS' \
  CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM=9EZX6J8NSC \
  CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES \
  -allowProvisioningUpdates archive

xcodebuild -exportArchive \
  -archivePath build/app-store/LightView.xcarchive \
  -exportOptionsPlist Config/AppStoreExportOptions.plist \
  -allowProvisioningUpdates
```

## Measured resource use

On an Apple M1 MacBook Pro with 16 GB RAM and macOS 26.6.2, all four applications opened the same 2,153,248-byte 12000×8000 JPEG in three alternating cold-start rounds. Each round settled for five seconds and recorded five main-process RSS samples. Descendant-process RSS was zero in this accepted corpus.

| Application | `.app` logical | Main Mach-O | Median RSS | Relative RSS |
|---|---:|---:|---:|---:|
| LightView 0.1.0 | 4.23 MiB | 3.15 MiB universal | 149.20 MiB | 1.00× |
| Tovi 2.0.4 | 5.11 MiB | 0.87 MiB x86_64 | 408.62 MiB | 2.74× |
| qView 7.1 | 116.41 MiB | 3.19 MiB universal | 519.72 MiB | 3.48× |
| SimpView | 1.91 MiB | 1.10 MiB arm64 | 795.83 MiB | 5.33× |

Tovi was highly state-sensitive (roughly 33–409 MiB across the three runs). Existing global WebKit process RSS did not change during those runs, so no helper increment was added; that does not establish zero WebKit cost. RSS includes shared pages and is not private footprint. Full methodology, ranges, hashes, identities, raw TSVs, and the superseded launch method are in [benchmark-results.md](benchmark-results.md) and [the accepted benchmark summary](benchmarks/results/2026-08-28/summary.md). Re-run with `./scripts/benchmark-suite.sh`; individual runs use `./scripts/benchmark-app.sh APP FIXTURE LABEL OUTPUT_TSV`.

After the EXIF, HEIC, title, and application-icon changes, the final Direct binary was rechecked alone for three rounds (15 samples): median 137.45 MiB, mean 130.99 MiB, range 105.59–159.58 MiB, with no descendants. Its current logical bundle size is 7.01 MiB and its universal main Mach-O is 3.31 MiB; most bundle growth comes from the 2.50 MiB compiled icon asset catalog. This is a final-binary regression check, not a replacement for the alternating four-application comparison. The raw samples are in `raw/final-lightview-exif-icon.tsv` beside the accepted corpus.

## Architecture and scope

`AppCoordinator` owns application-wide menus and services. Each `ViewerWindowController` owns an independent `ViewingSession`; the session coordinates a cancellable `ImageLoadPipeline`, `FolderCatalog`, playback controllers, and the layer-backed `ImageCanvasView`. Decoder, cache, viewport geometry, access, and playback boundaries are independently tested. This naming and structure were designed for LightView and do not follow SimpView's architecture.

Product behavior is specified in [requirements.md](docs/requirements.md), and implementation boundaries and tests are in [technical-spec.md](docs/technical-spec.md).

## Privacy and licenses

LightView processes local files on the device. It has no network entitlement in the App Store configuration and no product code for telemetry, analytics, advertising, accounts, uploads, or remote images. SVG scripts, foreign objects, and external resources are rejected.

LightView includes modified NanoSVG source and decoder-only libwebp components. Their notices are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and the pinned upstream source trees under `Vendor/`. qView, Tovi, and SimpView are comparison subjects only; no source or assets from them are included.
