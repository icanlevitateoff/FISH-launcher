# Linux (Arch / CachyOS)

The launcher runs natively on Linux. Fortnite, the embedded backend and every other
Windows program run through **GE-Proton inside the Steam Linux Runtime (sniper)**,
started by [umu-launcher](https://github.com/Open-Wine-Components/umu-launcher),
the same container Steam uses for Proton games.

## Install

1. Install the runtime dependencies:
   ```sh
   sudo pacman -S --needed umu-launcher gtk3 aria2 7zip unrar libnotify xdg-utils zenity
   ```
2. Get `fish-launcher-linux-x64.tar.gz`, either from the **Linux build** GitHub Actions
   run (download the `fish-launcher-linux-x64` artifact and unzip it) or by building it
   yourself with `linux/build.sh`.
3. Install it as a package (recommended):
   ```sh
   cp fish-launcher-linux-x64.tar.gz linux/arch/
   cd linux/arch && makepkg -si
   ```
   or just extract the tarball anywhere and run `fish-launcher/fish-launcher`.

The first launch of a game (or **Settings > Linux (Proton) > Prepare Proton**) takes a
few minutes: umu downloads the Steam Linux Runtime and the latest GE-Proton, then Proton
creates the prefix.

## Where things live

| What | Where |
|---|---|
| Settings, DLLs, backend copy, `launcher.log` | `~/.local/share/fish-launcher` |
| Proton prefix | `~/.local/share/fish-launcher/prefix` (configurable) |
| Proton logs (Developer mode) | `~/.local/share/fish-launcher/logs` |
| GE-Proton | `~/.local/share/Steam/compatibilitytools.d` (managed by umu) |
| Steam Linux Runtime | `~/.local/share/umu` (managed by umu) |
| Downloaded builds (default) | `~/Games/FortniteBuilds/<version>` |

## Settings > Linux (Proton)

- **umu-run**: the umu-launcher executable.
- **Proton**: `GE-Proton` uses the latest GE-Proton release. Put the path of a
  specific GE-Proton build (for example
  `~/.local/share/Steam/compatibilitytools.d/GE-Proton<version>`) to pin a version.
- **Wine prefix**: leave empty for the default.
- **umu GAMEID**: game id passed to umu for protonfixes (`umu-default`).
- **Extra environment**: extra variables for Proton, such as `DXVK_HUD=1 PROTON_USE_WINED3D=1`.
- **XMPP and matchmaker port**: the port the embedded backend uses for XMPP and the
  matchmaker (80 by default). See below.
- **Developer mode**: intentionally verbose logging while we debug the game on Linux.
  It sets `UMU_LOG=debug`, `PROTON_LOG=1` (logs in the folder above),
  `WINEDEBUG=+loaddll,+seh,+process,err+all`, `DXVK_LOG_LEVEL=info`,
  `PRESSURE_VESSEL_VERBOSE=1`, passes `-log` to Fortnite, and makes the Proton broker
  trace every launch and injection. Everything ends up in `launcher.log`.

Proton settings apply the next time Proton starts. The launcher restarts it on its own
when nothing is running.

## Port 80

Linux keeps ports below `net.ipv4.ip_unprivileged_port_start` (1024 by default) for
root, so the embedded backend can't open its XMPP and matchmaker port 80. When that
happens the launcher asks you to either:

- **Create sysctl service** (systemd) or **Create OpenRC service**: writes
  `/etc/sysctl.d/60-fish-launcher.conf` with `net.ipv4.ip_unprivileged_port_start=80`
  through `pkexec` and applies it right away. systemd-sysctl, or OpenRC's `sysctl`
  boot service, applies it on every boot.
- **Change port**: uses another port (8080 by default) instead.

To do it by hand:

```bash
echo 'net.ipv4.ip_unprivileged_port_start=80' | sudo tee /etc/sysctl.d/60-fish-launcher.conf
sudo sysctl -w net.ipv4.ip_unprivileged_port_start=80
```

## How it works

Fortnite needs DLLs injected (auth redirect, console, memory fix, game server) and the
launcher/EAC processes kept suspended. Those are Windows API calls, so the launcher ships
a small helper, `reboot-broker.exe` (source in `linux/broker`), and starts it once with
`umu-run`. The broker connects back to the launcher over a loopback TCP socket and, inside
the prefix, starts processes, relays their output line by line, injects DLLs with
`LoadLibraryW`, and suspends, resumes or kills processes. Every Windows process is a child
of the broker, so they share one container and one wineserver, and they are all killed if
the launcher exits or crashes (job object with kill-on-close).

Paths outside your home folder (for example builds on `/mnt/games`) are exposed to the
container through `PRESSURE_VESSEL_FILESYSTEMS_RW`. If you add such a build while a game is
running, stop the game first so the container can restart with the new path.

## Build from source

```sh
sudo pacman -S --needed clang cmake ninja pkgconf gtk3 mingw-w64-gcc
# plus Flutter stable: https://docs.flutter.dev/get-started/install/linux (or AUR flutter-bin)
linux/build.sh   # -> dist/fish-launcher-linux-x64.tar.gz
```
