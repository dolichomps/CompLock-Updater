# CompLock Updater

Installs the [CompLock](https://deadlockconfig.com/) pack for Deadlock and shows when a mod has an update.

**[Download CompLock.exe](https://github.com/jcStani/CompLock-Updater/releases/latest/download/CompLock.exe)** and run it. There is nothing to install.

![The CompLock Updater window](screenshot.png)

## What it changes

| Where | What |
|---|---|
| `game\citadel\addons\` | the pack's files |
| `game\citadel\gameinfo.gi` | the pack's gameinfo.gi (your old one is kept) |
| `video.txt` | only with Recommended Video Settings on (your old one is kept) |
| `%LOCALAPPDATA%\CompLock\` | its own settings and log |

It never touches game binaries or game memory, never asks for administrator rights, and never runs in the background.
Every download is checked before anything in the game folder changes.

## Windows warning

The exe is not signed, so Windows SmartScreen warns the first time it runs (More info, then Run anyway), and Windows Defender or other antivirus scanners may occasionally flag or quarantine it as a false positive.

You can verify a release binary's GitHub Actions build provenance:

```powershell
gh attestation verify CompLock.exe -R jcStani/CompLock-Updater
```

Or build `CompLock.exe` locally from source using the C# compiler built into Windows (.NET Framework 4.x, nothing to install):

```powershell
powershell -ExecutionPolicy Bypass -File build.ps1
```

## Privacy

No account, telemetry or analytics. It only downloads the pack from deadlockconfig.com.

By jcStani. [MIT](LICENSE)
