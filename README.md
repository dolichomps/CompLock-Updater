# CompLock Updater

Installs the [CompLock](https://deadlockconfig.com/) pack for Deadlock and shows when a mod has an update.

**[Download CompLock.exe](https://github.com/jcStani/CompLock-Updater/releases/latest/download/CompLock.exe)** and run it. There is nothing to install.

![The CompLock Updater window](screenshot.png)

On Linux, use the shell script instead: see [Linux](#linux) below.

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

## Linux

Deadlock runs through Proton on Linux, and the pack goes in the same game folder. `complock.sh` is a shell port of the
app: no window, the same checks, from a terminal. It needs `bash`, `curl`, `jq` and `gzip`.

Install it as `complock`:

```bash
mkdir -p ~/.local/bin
curl -fsSL -o ~/.local/bin/complock https://raw.githubusercontent.com/dolichomps/CompLock-Updater/main/complock.sh
chmod +x ~/.local/bin/complock
```

If your shell then says `complock: command not found`, `~/.local/bin` isn't on your PATH yet. Add it and open a new terminal:

```bash
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
```

Close Deadlock, then:

```bash
complock install
```

That walks through the pack's options (arrow keys and Enter), shows what will change, and installs after you confirm.

| Command | What it does |
|---|---|
| `complock install` | walk through the options, then install |
| `complock install soundcap,hpbars,fov:2.30` | install exactly that selection (the code from the site's Pack Builder link), no questions |
| `complock install --with cloth --without soundcap` | change single options on top of what is installed |
| `complock update` | bring the installed selection up to date |
| `complock status` | show what is installed and what would change; changes nothing |
| `complock options` | list the pack's options and their ids |
| `complock remove` | remove the pack and put the gameinfo.gi from before back |

The game is found through Steam's library list (native, Flatpak and Snap Steam). If it isn't, pass
`--game /path/to/Deadlock` once; it is remembered. After a game update Steam may put its own gameinfo.gi back:
run `complock update` again.

It writes to the same places as the Windows app, with its own settings and log in `~/.local/share/CompLock/`.
Every download is checked (size, CRC-32, SHA-256 prefix, pak header) before anything in the game folder changes.
Other mods in `addons` are never deleted: one under a file name the pack needs is moved to a free number, and a
pak you changed yourself is only replaced if you say so.

What differs from the Windows app:

- Recommended Video Settings are off unless you turn them on in the walkthrough or pass `--video`.
- It does not look inside other paks to find older copies of the pack's mods under other names.
- It does not edit Grimoire's or Deadlock Mod Manager's records.

## Privacy

No account, telemetry or analytics. It only downloads the pack from deadlockconfig.com.

By jcStani. [MIT](LICENSE)
