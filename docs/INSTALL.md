# Installing FileGuard (beta)

FileGuard is a beta. It runs on **macOS 15 or later on Apple silicon** (M1 or newer). Intel Macs are not supported.

> **This build is not notarized.** It is signed ad-hoc, not with an Apple Developer ID. macOS will therefore warn you the first time you open it. The steps below use the supported route in System Settings. Only install a FileGuard build you received from the project's GitHub page or directly from the developer, and check its checksum.

## 1. Check the download (recommended)

Each release comes with a `SHA256SUMS` file. In Terminal, in the folder that contains the download:

```bash
shasum -a 256 -c SHA256SUMS
```

Each line should end in `OK`.

## 2. Install

**From the DMG:**
1. Open `FileGuard-<version>.dmg`.
2. Drag **FileGuard** onto **Applications**.
3. Eject the disk image.

**From the ZIP:**
1. Double-click the ZIP to unpack it.
2. Move **FileGuard.app** to your **Applications** folder.

## 3. Open it the first time

1. Double-click **FileGuard** in Applications.

   macOS says it can't verify the developer ("Apple could not verify 'FileGuard' is free of malware…"). Click **Done**. This is expected for a build that isn't notarized.
2. Open **System Settings › Privacy & Security** and scroll to **Security**.

   You'll see *"FileGuard" was blocked to protect your Mac*. Click **Open Anyway**, then confirm with your password or Touch ID.
3. FileGuard opens. You only need to do this once per installed version.

> On macOS 15 and later, Control-click › Open no longer bypasses this check for un-notarized apps; use **Open Anyway** as above.

## 4. First run

- The welcome screen explains what FileGuard records. Click **Choose a Folder…** and pick a folder you care about, such as a project or coursework folder. Avoid your whole home folder.
- FileGuard lives in the **menu bar** (shield icon). Closing the window doesn't stop monitoring; **Quit FileGuard** in the menu does.
- **Optional settings** (FileGuard › Settings):
  - open at login (General);
  - alerts (Alerts);
  - per-folder versions (Versions, off by default).

**Permissions FileGuard asks for:**
- **Folder access.** You grant it by choosing a folder in the standard Open panel. FileGuard has no Full Disk Access and doesn't need it.
- **Notifications.** Asked the first time there is something to alert you about, or when you click **Allow Notifications** in Settings › Alerts.

## Try it without your own files

Demo mode shows simulated, clearly labelled activity and touches no real folder:

```bash
open -n /Applications/FileGuard.app --args --demo
```

## Update

Quit FileGuard (menu bar › Quit), replace the app in Applications with the new version, and open it again. Your history and settings are kept: they live in FileGuard's own container, not in the app. A new un-notarized version may need **Open Anyway** again.

## Uninstall

1. Quit FileGuard (menu bar › Quit). If you turned on **Open at login**, turn it off first in Settings › General, or later in System Settings › General › Login Items.
2. Move **FileGuard.app** from Applications to the Trash.
3. To remove all recorded history, versions and settings, delete FileGuard's container folder in Finder (Go › Go to Folder…):

   ```
   ~/Library/Containers/io.github.sanjay7978.fileguard
   ```

   This deletes only FileGuard's own data. Your monitored folders and files are never touched.

## Build from source instead

You need the Xcode Command Line Tools (`xcode-select --install`). Then:

```bash
git clone https://github.com/sanjay7978/FileGuard.git
cd FileGuard
scripts/test.sh          # optional: runs the test suite
scripts/build-app.sh     # → build/FileGuard.app (signed ad-hoc on your Mac)
open build/FileGuard.app
```

A build you make yourself doesn't carry the download quarantine flag, so it opens without the steps in section 3.

## Troubleshooting

- **"FileGuard is damaged and can't be opened."** The download was altered or incomplete. Delete it, download again and check the checksum. Don't try to work around this message.
- **A folder shows "Unavailable".** The folder was moved, deleted or its drive was disconnected, or access was lost. Reconnect the drive, or use Folders › Choose Again…
- **Report a problem:** GitHub Issues (beta templates). For security issues, use the private route in [SECURITY.md](../SECURITY.md).
