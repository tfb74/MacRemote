# MacRemote

Control your Mac from an iPad, iPhone or Windows PC – in the same Wi-Fi or over the internet, end-to-end encrypted, without a server of its own.

- **MacRemote Host** (macOS menu bar app): shares the Mac's screen and takes mouse, keyboard, clipboard and files. Every new device must be paired on the Mac, with an authenticator code and a number confirmed on both screens.
- **MacRemote for iPad and iPhone** (iOS/iPadOS).
- **MacRemote for Windows** (Windows 10/11, installer or portable).

How it works:
- Picture and input travel directly between the devices via WebRTC (DTLS-SRTP).
- In the same network the devices find each other via Bonjour.
- Over the internet they exchange connection data through the app's public CloudKit database, encrypted with the keys from pairing (see [docs/PROTOCOL.md](docs/PROTOCOL.md)).
- MacRemote does not let anyone control a Mac that was not paired on that Mac. It does not hide itself: the Mac shows when a session is running and keeps a security log.

## Download

Windows builds (setup and portable ZIP) are on the [Releases](https://github.com/tfb74/MacRemote/releases) page. The Mac and iOS apps are distributed through Apple (Developer ID / App Store).

## Build

See [CLAUDE.md](CLAUDE.md) for the Mac and iOS apps and [docs/WINDOWS.md](docs/WINDOWS.md) for Windows. Windows release builds are made by GitHub Actions ([.github/workflows/windows-release.yml](.github/workflows/windows-release.yml)).

## Code signing policy

Free code signing provided by [SignPath.io](https://about.signpath.io), certificate by [SignPath Foundation](https://signpath.org).

- Signed are only the Windows files built from this repository by the GitHub Actions workflow above: `MacRemote.exe` and the MacRemote setup.
- Committers and reviewers: [Felix Baumann](https://github.com/tfb74)
- Approvers: [Felix Baumann](https://github.com/tfb74)

Every signing request is approved by hand.

### Privacy

This program will not transfer any information to other networked systems unless specifically requested by the user or the person installing or operating it.

Connections go to the Mac the user paired with, to Apple iCloud (CloudKit) for connection setup over the internet, and to public STUN servers. Details are in the [privacy policy](Packages/MacRemoteKit/Sources/MacRemoteKit/Resources/en.lproj/Privacy.md), which the app also shows before first use.

## License

[MIT](LICENSE), for everything in this repository including the icons. The license does not cover the name: please publish changed versions under a name of your own.
