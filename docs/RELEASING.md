# Building and packaging SessioX

[English README](../README.md) · [中文 README](../README.zh-CN.md) · [Contributing](../CONTRIBUTING.md) · [Changelog](../CHANGELOG.md)

Use `Resources/Info.plist` as the source of truth for the app version and build number. Packaging is separate from publishing: the commands and workflow here create local or CI artifacts, without creating tags or GitHub Releases.

## Requirements and signing

Build on macOS with a Swift 6 toolchain and the macOS SDK. The app requires macOS 14 or later and uses Swift 5 language mode. Codex and a terminal are needed to exercise real sessions, but packaging does not need access to conversation history.

Current scripts use **ad hoc signing**. They do not use a Developer ID certificate or Apple notarization. A successful `codesign --verify` check validates the local signature; it does not establish an identified publisher, notarization, or Gatekeeper acceptance. Downloaded copies may be blocked by macOS. This project does not provide commands to strip quarantine or bypass system security checks.

## Build an application

Run from the repository root. The existing command builds for the host architecture and writes `dist/SessioX.app`:

```sh
zsh scripts/build-app.sh release
open "dist/SessioX.app"
```

`debug` is also accepted as the configuration. To select an architecture explicitly:

```sh
zsh scripts/build-app.sh release --arch arm64
zsh scripts/build-app.sh release --arch x86_64
```

Explicit architecture builds write `dist/arm64/SessioX.app` or `dist/x86_64/SessioX.app` and use separate SwiftPM scratch directories. Each app contains one architecture; these are not Universal binaries. Cross-compiling a package does not verify its behavior on the target hardware.

The script replaces the output bundle after a successful build and refuses to replace that bundle while its app is running. Quit the corresponding app before rebuilding. See `zsh scripts/build-app.sh --help` for accepted arguments.

Normal builds use the checked-in icon. Regenerate its derived assets only when changing the icon source:

```sh
zsh scripts/build-icon.sh
```

## Create a ZIP

The package script performs a release build for the requested architecture, verifies its signature, and creates a ZIP using macOS `ditto`:

```sh
zsh scripts/package-app.sh arm64
zsh scripts/package-app.sh x86_64
```

It reads the version from `Resources/Info.plist` and produces `dist/SessioX-<version>-<arch>.zip` alongside the app under `dist/<arch>/SessioX.app`. Use `zsh scripts/package-app.sh --help` for usage. These files are generated artifacts and do not belong in source commits.

If the versioned ZIP already exists, the script stops before building. To intentionally replace an artifact for the same version, pass `--overwrite`:

```sh
zsh scripts/package-app.sh arm64 --overwrite
```

The archive name includes the app version, not the build number. Check both values before replacing a same-version package.

For a manual artifact inspection, for example:

```sh
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
archive="dist/SessioX-$version-arm64.zip"
codesign --verify --deep --strict "dist/arm64/SessioX.app"
lipo -archs "dist/arm64/SessioX.app/Contents/MacOS/CodexSessions"
unzip -t "$archive"
shasum -a 256 "$archive"
```

Check the bundle version/build, expected architecture, included icon, and extracted app before distribution. Re-run checks if the bundle changes after signing. Smoke-test on the intended hardware, and report real CLI/terminal checks separately from synthetic tests. Do not test release packages by deleting or archiving a user's history.

## Manual GitHub Actions artifacts

The [Build Packages workflow](../.github/workflows/build-packages.yml) runs only when manually dispatched. In the repository's Actions tab, select **Build Packages**, choose the source ref, and run it. The matrix packages `arm64` and `x86_64`; completed jobs upload artifacts named **SessioX-arm64** and **SessioX-x86_64**, each containing its versioned ZIP.

Download the artifact for the intended architecture, then extract the versioned app ZIP inside it. The workflow does not publish a release, create a tag, push commits, or add Developer ID signing or notarization. Its artifact output is not evidence that the app has run on both hardware types.

## Before publishing a release

- Read `CFBundleShortVersionString` and `CFBundleVersion` from `Resources/Info.plist`, then keep the release notes and both README versions consistent with them. Do not invent dates for historical versions.
- Prefix the `CFBundleShortVersionString` with `v` for the Git tag. For the current `0.0.1` app version, the release tag is `v0.0.1`; packaging scripts and workflows do not create tags or publish releases.
- Follow the format and synthetic-test checks in [CONTRIBUTING.md](../CONTRIBUTING.md), keeping real-history integrations disabled in CI.
- Inspect the packaged app, signature, archive, and architecture, and record the actual hardware and terminal checks performed.
- State the signing and notarization status and any unverified behavior in release notes. Do not describe diagnostic collection as confirmation that a reported issue is fixed.
- Review source and artifacts for private data. Publishing the repository or a release is a separate, explicit maintainer action.
