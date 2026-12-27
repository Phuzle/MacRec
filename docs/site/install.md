---
title: Install MacRec
description: Install MacRec with Homebrew, give it the permissions it needs, check ffmpeg, and update or remove it.
---

<!-- check against 0.2 build -->

MacRec needs macOS 15 (Sequoia) or later, on Apple silicon or Intel.

## Homebrew

```bash
brew install --cask phuzle/tap/macrec
```

The cask also installs ffmpeg, which MacRec uses to process recordings. Then open MacRec from Applications. Its icon appears in the menu bar, and the first time it opens the Welcome page in your browser.

> [!NOTE]
> Releases are signed with MacRec's own certificate but are not notarized by Apple. The cask removes the quarantine flag, so macOS opens the app without a warning. See [Unsigned builds](troubleshooting.md#macos-says-the-app-cant-be-opened) if you install it another way.

## Permissions

macOS asks before an app can see your screen or hear your microphone. The Welcome page walks you through each one and shows when it is granted.

| Permission | Needed for | Required |
| --- | --- | --- |
| Screen & System Audio Recording | The video and the system-audio track | Yes |
| Microphone | Your voice | Yes |
| Camera | The camera bubble | Only if you use it |

To grant one by hand, open **System Settings › Privacy & Security**, pick the permission, and turn on MacRec.

> [!IMPORTANT]
> macOS applies Screen & System Audio Recording only after MacRec restarts. If you switched it on and recording still fails, quit MacRec from its menu and open it again.

Global shortcuts don't need the Accessibility permission.

## ffmpeg

MacRec looks for ffmpeg in `/opt/homebrew/bin`, `/usr/local/bin` and `/usr/bin`. Recording works without it, but processing doesn't: the recording stays in the library as **Recorded**, with the error "ffmpeg not found".

```bash
brew install ffmpeg
```

Settings › About shows the ffmpeg path and version that MacRec found. <!-- check against 0.2 build -->

## Update

```bash
brew upgrade --cask macrec
```

Every release is signed with the same certificate, so macOS keeps your permissions across updates. If it asks again anyway, see [Permissions after an update](troubleshooting.md#permissions-after-an-update).

## Remove

```bash
brew uninstall --cask macrec
```

This removes the app. Your recordings in `~/Movies/MacRec` stay. To also remove the library list, settings and saved upload keys:

```bash
brew uninstall --zap --cask macrec
```

`--zap` deletes `~/Library/Application Support/MacRec` and MacRec's preferences. It does not delete your recordings or anything you uploaded.
