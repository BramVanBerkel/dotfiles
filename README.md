# Dotfiles

Fedora Workstation (GNOME) setup script: `./install.sh`

To install without cloning first:

```sh
bash <(curl -fsSL https://raw.githubusercontent.com/BramVanBerkel/dotfiles/main/bootstrap.sh)
```

This clones the repo to `~/Documents/dotfiles` (set `DOTFILES_DIR` to pick another
place) and runs `install.sh` from there. The clone has to stay: configs are symlinked
into it. If the clone already exists, it is updated instead.

### NVIDIA

If the PC has an NVIDIA GPU, reboot after `install.sh` and then run
`./install-nvidia.sh` from the clone. It is a separate step because the driver is built
for one specific kernel: after the reboot, that's the updated one.

- It needs a GTX 16 / RTX 20 or newer. Older cards need a legacy driver, so it stops.
- With Secure Boot on, it asks for a one-time password. The next reboot shows a blue
  screen: choose **Enroll MOK** and type that password (QWERTY layout).
- If it fails partway, it un-blacklists nouveau so the next boot still has a desktop.
  It's safe to re-run.

### How it works

Both scripts source `lib.sh`, which holds the implementation of each step.

Everything in `install.sh` that needs you comes first: the GNOME extension install
popups. After "the rest runs unattended" it only asks again at the very end,
about rebooting.

All output is also saved to `~/.local/state/dotfiles/<script>-<date>-<time>.log`. If a
command fails, the script stops and prints which step, line and command failed.

## Checklist

### System
- [ ] Hostname set to `fedora`
- [ ] sudo shows `*` while typing the password (`Defaults pwfeedback` in `/etc/sudoers.d/pwfeedback`)
- [ ] DNF `max_parallel_downloads=10` configured
- [ ] System packages updated (`dnf upgrade`)
- [ ] Firmware updated (`fwupdmgr`)

### Repositories
- [ ] RPM Fusion (free + nonfree) enabled
- [ ] Cisco OpenH264 repo enabled
- [ ] COPR `blakegardner/xremap` enabled

### Packages
- [ ] LibreOffice removed
- [ ] GNOME System Monitor removed (replaced by Resources)
- [ ] Multimedia codecs installed (ffmpeg, GStreamer plugins)
- [ ] `pipx` installed (for `gext`)
- [ ] `steam` installed
- [ ] `wl-clipboard` installed
- [ ] `zsh` installed

### NVIDIA (optional, `install-nvidia.sh`)
- [ ] Running the kernel that boots next, with matching `kernel-devel`
- [ ] Module signing key created, and enrolled if Secure Boot is on (`mokutil --test-key /etc/pki/akmods/certs/public_key.der`)
- [ ] `akmod-nvidia` installed
- [ ] `xorg-x11-drv-nvidia` installed
- [ ] `xorg-x11-drv-nvidia-cuda` installed
- [ ] Module built and signed (`modinfo -F signer nvidia`)
- [ ] nouveau blacklisted and left out of the initramfs
- [ ] GPU power limit service installed and enabled (`systemctl status gpu-power-limit.service`)

### Flatpaks
- [ ] Flathub remote enabled
- [ ] Bolt Launcher (`com.adamcake.Bolt`)
- [ ] Bitwarden (`com.bitwarden.desktop`)
- [ ] Spotify (`com.spotify.Client`)
- [ ] Gear Lever (`it.mijorus.gearlever`)
- [ ] Resources (`net.nokyan.Resources`)
- [ ] Extension Manager (`com.mattjakeman.ExtensionManager`)
- [ ] GPU Screen Recorder (`com.dec05eba.gpu_screen_recorder`)

### Apps
- [ ] Zen Browser installed and integrated via Gear Lever
- [ ] Zen set as default browser
- [ ] Zed editor installed (`~/.local/zed.app`)
- [ ] `shutdown-timer` linked into `~/.local/bin` (`shutdown-timer [minutes|status|cancel]`, default 40 min)

### Zsh
- [ ] Oh My Zsh installed (`~/.oh-my-zsh`)
- [ ] `PATH` export uncommented in `.zshrc`
- [ ] `alias open="xdg-open"` added to `.zshrc`
- [ ] `pbcopy`/`pbpaste` aliases added to `.zshrc`
- [ ] Zsh set as default shell

### xremap
- [ ] `xremap-gnome` installed
- [ ] Config symlinked to `~/.config/xremap/config.yml`
- [ ] User added to `input` group
- [ ] `uinput` module configured to load at boot
- [ ] `xremap.service` symlinked to `~/.config/systemd/user/`
- [ ] xremap service enabled and running (`systemctl --user status xremap`)

The uinput udev rule ships with the xremap package (`/usr/lib/udev/rules.d/00-xremap-input.rules`),
so the script doesn't write one.

### Extensions
- [ ] `gnome-extensions-cli` (`gext`) installed via pipx
- [ ] Dash to Panel installed and enabled
- [ ] AppIndicator Support installed and enabled
- [ ] ddterm installed and enabled
- [ ] xremap extension installed and enabled
- [ ] Bluetooth Battery Meter installed and enabled
- [ ] Background logo extension disabled
- [ ] Dash to Panel config restored
- [ ] ddterm config restored (⌘\` toggles it, ⌘T new tab, ⌘←/⌘→ switch tabs)
- [ ] Bluetooth Battery Meter config restored (Logitech mouse shows its battery % in the panel)
- [ ] SearchLightNG installed and enabled (`search-light-ng@salix.host`)
- [ ] SearchLightNG config restored (launcher on Ctrl+Space, i.e. ⌘+Space)

SearchLightNG replaces the unmaintained Search Light, which crashed the GNOME 50
session. It isn't on extensions.gnome.org, so it is built from a
clone of <https://git.salix.host/salix/searchlightng> rather than through `gext`.

### Settings
- [ ] Minimize and maximize buttons enabled
- [ ] Mouse speed set to -0.23, acceleration disabled
- [ ] Clock shows seconds
- [ ] Dark mode enabled
- [ ] Window switcher shortcut set to Ctrl+Tab
- [ ] macOS screenshot shortcuts (⌘ = Ctrl): ⌘+Shift+3 full screen, ⌘+Shift+4 screenshot tool, ⌘+Shift+5 screen recording; GNOME defaults kept
- [ ] Ptyxis (default terminal) opens a new tab with ⌘T
- [ ] Taskbar pinned apps set
- [ ] Locale/formats set to Dutch (`nl_NL.UTF-8`)
- [ ] Wallpaper set
