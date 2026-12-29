#!/bin/bash
# Implementation of each step of the Fedora setup.
# Sourced by install.sh; defines functions only.

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- Helpers ---

# Symlink a file from the repo, backing up anything real that is in the way.
link_config() {
    local src="$1" dest="$2"

    mkdir -p "$(dirname "$dest")"

    if [ -e "$dest" ] && [ ! -L "$dest" ]; then
        echo "  Backing up existing $dest to ${dest}.bak"
        mv "$dest" "${dest}.bak"
    fi

    ln -sf "$src" "$dest"
    echo "  Linked $dest -> $src"
}

# --- sudo ---

# Asks for the sudo password once, up front, and keeps it fresh in the
# background. Otherwise a long stretch without sudo (Flatpaks, AppImages) lets
# it expire, and the next sudo stops the run at a password prompt.
start_sudo_keepalive() {
    sudo -v
    (
        while kill -0 "$$" 2>/dev/null; do
            sudo -n -v || exit 0
            sleep 60
        done
    ) >/dev/null 2>&1 &
    SUDO_KEEPALIVE_PID=$!
}

stop_sudo_keepalive() {
    [ -n "${SUDO_KEEPALIVE_PID:-}" ] || return 0
    kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
}

# --- Log and failure summary ---

LOG_FILE="$HOME/.local/state/dotfiles/install-$(date +%Y%m%d-%H%M%S).log"

# Copies all output into LOG_FILE, and prints a summary of where the run
# stopped if a command fails. Output goes through a pipe, so dnf and flatpak
# print plain lines instead of progress bars.
start_log() {
    mkdir -p "$(dirname "$LOG_FILE")"
    exec > >(tee -a "$LOG_FILE") 2>&1
    LOG_PID=$!
    echo "Logging to $LOG_FILE"

    # Needs `set -E` in install.sh, or failures inside functions skip the trap.
    trap 'report_failure "$?" "$BASH_COMMAND" "${BASH_SOURCE[0]}" "$LINENO" "${FUNCNAME[0]:-}"' ERR
}

report_failure() {
    local status="$1" command="$2" file="$3" line="$4" func="$5"

    # A failing $(...) fires the trap inside its subshell and again in the
    # script itself; report only the second one, so it shows up once.
    [ "$BASH_SUBSHELL" -eq 0 ] || return 0

    local where
    where="$(basename "$file") line $line"
    [ -n "$func" ] && where="$func ($where)"

    printf '\n\033[1;31mInstall stopped\033[0m\n'
    echo "  Step:      $where"
    echo "  Command:   $command"
    echo "  Exit code: $status"
    echo "  Log:       $LOG_FILE"
    echo ""
    echo "Fix the cause and run ./install.sh again - it's safe to re-run."
}

# Closes the pipe to tee and gives it a moment to write its last lines, so
# they don't land after your shell prompt. Gives up after two seconds in case
# something started by the script still holds the pipe open.
finish_log() {
    [ -n "${LOG_PID:-}" ] || return 0
    exec >&- 2>&-
    local i
    for i in {1..20}; do
        kill -0 "$LOG_PID" 2>/dev/null || return 0
        sleep 0.1
    done
}

on_exit() {
    stop_sudo_keepalive
    finish_log
}

# --- Hostname ---

setup_hostname() {
    echo ""
    echo "Setting hostname..."
    if [ "$(hostnamectl --static)" != "fedora" ]; then
        sudo hostnamectl set-hostname fedora
        echo "  Hostname set to fedora"
    else
        echo "  Hostname already set"
    fi
}

# --- sudo password feedback ---

# Shows a * for each character typed at sudo's password prompt, like Ubuntu.
# The file goes through visudo first: a sudoers file with a syntax error
# makes sudo refuse to run at all, which would lock you out of fixing it.
setup_sudo_pwfeedback() {
    echo ""
    echo "Enabling sudo password feedback..."

    local dest=/etc/sudoers.d/pwfeedback
    # /etc/sudoers.d isn't readable without root, so check through sudo.
    if sudo grep -qx 'Defaults pwfeedback' "$dest" 2>/dev/null; then
        echo "  sudo password feedback already enabled"
        return 0
    fi

    local tmp
    tmp="$(mktemp)"
    echo 'Defaults pwfeedback' > "$tmp"
    # Checked explicitly rather than left to set -e, so the step also stops
    # when it is run on its own, outside install.sh.
    if ! sudo visudo -cqf "$tmp" || ! sudo install -m 0440 -o root -g root "$tmp" "$dest"; then
        rm -f "$tmp"
        echo "  Could not install $dest"
        return 1
    fi
    rm -f "$tmp"
    echo "  sudo now shows * while you type your password"
}

# --- DNF configuration ---

setup_dnf_conf() {
    echo ""
    echo "Optimizing DNF configuration..."

    if ! grep -q "max_parallel_downloads" /etc/dnf/dnf.conf 2>/dev/null; then
        echo "  Setting max_parallel_downloads=10..."
        echo "max_parallel_downloads=10" | sudo tee -a /etc/dnf/dnf.conf > /dev/null
    else
        echo "  max_parallel_downloads already configured"
    fi

    echo "  Updating system..."
    sudo dnf update --refresh -y

    echo "  Updating firmware..."
    sudo fwupdmgr refresh --force || true
    sudo fwupdmgr update -y || true
}

# --- Repositories ---

COPR_REPOS=(
    "blakegardner/xremap"
)

setup_repos() {
    echo ""
    echo "Setting up repositories..."

    # RPM Fusion (free + nonfree)
    if ! rpm -q rpmfusion-free-release &>/dev/null || ! rpm -q rpmfusion-nonfree-release &>/dev/null; then
        echo "  Enabling RPM Fusion (free + nonfree)..."
        sudo dnf install -y \
            "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm" \
            "https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-$(rpm -E %fedora).noarch.rpm"
    else
        echo "  RPM Fusion already enabled"
    fi

    # Cisco OpenH264
    echo "  Enabling Cisco OpenH264 repo..."
    sudo dnf config-manager setopt fedora-cisco-openh264.enabled=1

    local repo
    for repo in "${COPR_REPOS[@]}"; do
        # dnf5's `copr list` has no --enabled; disabled repos carry a suffix.
        if ! grep -q "/$repo\$" <<<"$(dnf copr list 2>/dev/null)"; then
            echo "  Enabling COPR repo $repo..."
            sudo dnf copr enable -y "$repo"
        else
            echo "  COPR $repo already enabled"
        fi
    done
}

# --- Remove bloat ---

remove_libreoffice() {
    echo ""
    echo "Removing LibreOffice..."
    # Not `rpm -qa | grep -q`: grep exits on the first match, rpm dies of SIGPIPE
    # while still writing, and pipefail turns the match into a failure. The same
    # applies to every `cmd | grep -q` check in these scripts.
    if grep -q libreoffice <<<"$(rpm -qa)"; then
        sudo dnf remove -y "libreoffice*"
    else
        echo "  LibreOffice already removed"
    fi
}

# --- Packages ---

install_codecs() {
    echo ""
    echo "Installing multimedia codecs..."
    if rpm -q ffmpeg-free &>/dev/null; then
        sudo dnf swap ffmpeg-free ffmpeg --allowerasing -y
    else
        echo "  ffmpeg already swapped"
    fi
    # install, not upgrade: dnf only upgrades a group that is already marked
    # installed and errors out otherwise, which would abort the whole script.
    # install works either way, and adds the RPM Fusion codecs that only became
    # available once the repos above were enabled.
    sudo dnf group install multimedia --exclude=PackageKit-gstreamer-plugin -y
}

install_dnf_packages() {
    echo ""
    echo "Installing DNF packages..."

    local pkg
    local missing=()
    for pkg in "$@"; do
        if ! rpm -q "$pkg" &>/dev/null; then
            missing+=("$pkg")
        else
            echo "  $pkg already installed"
        fi
    done

    if [ ${#missing[@]} -gt 0 ]; then
        echo "  Installing ${missing[*]}..."
        sudo dnf install -y "${missing[@]}"
    fi
}

# --- NVIDIA ---

# shellcheck disable=SC2034  # consumed by install.sh
NVIDIA_PACKAGES=(
    akmod-nvidia
    xorg-x11-drv-nvidia
    xorg-x11-drv-nvidia-cuda
)

INSTALL_NVIDIA=false
GPU_POWER_LIMIT=200

# Asks whether to install NVIDIA drivers. Sets INSTALL_NVIDIA and
# GPU_POWER_LIMIT; the caller appends NVIDIA_PACKAGES to its own package list.
prompt_nvidia() {
    local nvidia_choice gpu_choice

    read -rp "Install NVIDIA drivers? [y/N] " nvidia_choice
    if [[ "$nvidia_choice" =~ ^[Yy]$ ]]; then
        INSTALL_NVIDIA=true
        read -rp "GPU power limit in watts? [200] " gpu_choice
        GPU_POWER_LIMIT=${gpu_choice:-200}
    fi
}

setup_gpu_power_limit() {
    [[ "$INSTALL_NVIDIA" == true ]] || return 0

    # On the first boot after a kernel update akmods is still building the
    # nvidia kmod when multi-user.target starts, so order after it and load
    # the module explicitly instead of assuming udev already did.
    echo ""
    echo "Setting up GPU power limit service (${GPU_POWER_LIMIT}W)..."
    cat <<EOF | sudo tee /etc/systemd/system/gpu-power-limit.service > /dev/null
[Unit]
Description=GPU power limiter
After=akmods.service nvidia-persistenced.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStartPre=/usr/sbin/modprobe nvidia
ExecStart=/usr/bin/nvidia-smi -pl ${GPU_POWER_LIMIT}

[Install]
WantedBy=multi-user.target
EOF
    sudo systemctl daemon-reload
    sudo systemctl enable gpu-power-limit.service
    echo "  gpu-power-limit.service installed and enabled"
}

# akmods' brp-kmodsign step has been observed to silently no-op on some Fedora
# releases, leaving the built nvidia kmod unsigned. Under Secure Boot that
# module then gets rejected at load time, so re-sign it here with the same MOK
# key akmods already generated (and that the user has separately enrolled).
setup_nvidia_module_signing() {
    [[ "$INSTALL_NVIDIA" == true ]] || return 0

    echo ""
    echo "Verifying NVIDIA kernel module signature..."
    sudo bash -c '
        set -e
        kver="$(uname -r)"
        moddir="/lib/modules/$kver/extra/nvidia"
        priv="/etc/pki/akmods/private/private_key.priv"
        pub="/etc/pki/akmods/certs/public_key.der"
        signfile="/usr/src/kernels/$kver/scripts/sign-file"

        [[ -d "$moddir" && -x "$signfile" && -f "$priv" && -f "$pub" ]] || exit 0

        resigned=false
        for m in nvidia nvidia-drm nvidia-modeset nvidia-uvm nvidia-peermem; do
            f="$moddir/$m.ko.xz"
            [[ -f "$f" ]] || continue
            tmp="$(mktemp -d)"
            unxz -k -c "$f" > "$tmp/$m.ko"
            if [[ "$(tail -c 28 "$tmp/$m.ko")" != "~Module signature appended~" ]]; then
                echo "  Signing $m.ko (akmods built it unsigned)..."
                "$signfile" sha256 "$priv" "$pub" "$tmp/$m.ko"
                xz --compress --check=crc32 --lzma2=dict=1MiB -c "$tmp/$m.ko" > "$f"
                resigned=true
            fi
            rm -rf "$tmp"
        done
        [[ "$resigned" == true ]] && depmod -a
        exit 0
    '
}

# The nvidia packages add rd.driver.blacklist=nouveau to the kernel command
# line, but that alone does not keep nouveau out of an initramfs that was
# already built before the driver was installed - nouveau then still loads
# first at boot and holds the GPU, so nvidia fails with "No such device".
# Rebuilding the initramfs here is what actually excludes it.
setup_nvidia_initramfs() {
    [[ "$INSTALL_NVIDIA" == true ]] || return 0

    echo ""
    echo "Regenerating initramfs so nouveau doesn't load ahead of nvidia..."
    sudo dracut -f
}

# --- Flatpaks ---

setup_flatpak_remote() {
    echo ""
    echo "Setting up Flatpak..."

    echo "  Enabling Flathub..."
    flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
}

install_flatpaks() {
    echo "Installing Flatpaks..."

    local app
    local missing=()
    for app in "$@"; do
        if ! flatpak info "$app" &>/dev/null; then
            missing+=("$app")
        else
            echo "  $app already installed"
        fi
    done

    if [ ${#missing[@]} -gt 0 ]; then
        echo "  Installing ${missing[*]}..."
        flatpak install -y flathub "${missing[@]}"
    fi
}

# --- AppImages ---

install_zen() {
    echo ""
    echo "Installing AppImages..."

    mkdir -p "$HOME/Applications"

    if ! grep -qi zen <<<"$(flatpak run it.mijorus.gearlever --list-installed 2>/dev/null)"; then
        echo "  Installing Zen Browser..."
        local zen_version zen_url zen_file
        zen_version=$(curl -fSs https://api.github.com/repos/zen-browser/desktop/releases/latest | grep -o '"tag_name": *"[^"]*"' | head -1 | cut -d'"' -f4)
        zen_url="https://github.com/zen-browser/desktop/releases/download/${zen_version}/zen-x86_64.AppImage"
        zen_file="$HOME/Applications/zen-x86_64.AppImage"
        curl -fSL -o "$zen_file" "$zen_url"
        chmod +x "$zen_file"
        # --yes skips Gear Lever's confirmation, which would stall the unattended
        # part of the run. With no stdin it can never wait for input either.
        echo "  Integrating Zen with Gear Lever (no output until it's done)..."
        flatpak run it.mijorus.gearlever --integrate "$zen_file" --yes </dev/null
    else
        echo "  Zen Browser already installed"
    fi
}

set_default_browser() {
    echo "  Setting Zen as default browser..."
    local zen_desktop
    # grep fails when nothing matches or the directory is missing; under
    # pipefail that would abort the whole script instead of reaching the
    # "Could not find" branch below.
    zen_desktop=$(grep -rli "name=zen" "$HOME/.local/share/applications/" --include="*.desktop" 2>/dev/null | head -1 | xargs -r basename) || true
    if [ -n "$zen_desktop" ]; then
        xdg-settings set default-web-browser "$zen_desktop" || echo "  Could not set default browser"
    else
        echo "  Could not find Zen desktop file, skipping"
    fi
}

# --- Zed ---

install_zed() {
    echo ""
    echo "Installing Zed editor..."

    if [ ! -d "$HOME/.local/zed.app" ]; then
        curl -f https://zed.dev/install.sh | sh
    else
        echo "  Zed already installed"
    fi
}

# --- Zsh ---

setup_zsh() {
    echo ""
    echo "Setting up Zsh..."

    if [ ! -d "$HOME/.oh-my-zsh" ]; then
        echo "  Installing Oh My Zsh..."
        sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended
    fi

    # shellcheck disable=SC2016  # $HOME is literal text in .zshrc, not expanded here
    if grep -q '^# export PATH=$HOME/bin:$HOME/.local/bin' "$HOME/.zshrc" 2>/dev/null; then
        echo "  Uncommenting PATH export..."
        sed -i 's/^# export PATH=$HOME\/bin:$HOME\/.local\/bin/export PATH=$HOME\/bin:$HOME\/.local\/bin/' "$HOME/.zshrc"
    fi

    if ! grep -q 'alias open="xdg-open"' "$HOME/.zshrc" 2>/dev/null; then
        echo "  Adding open alias..."
        echo 'alias open="xdg-open"' >> "$HOME/.zshrc"
    fi

    if ! grep -q 'alias pbcopy="wl-copy"' "$HOME/.zshrc" 2>/dev/null; then
        echo "  Adding pbcopy/pbpaste aliases..."
        echo 'alias pbcopy="wl-copy"' >> "$HOME/.zshrc"
        echo 'alias pbpaste="wl-paste"' >> "$HOME/.zshrc"
    fi

    # Through sudo, so chsh doesn't ask for your password itself mid-run.
    if [ "$SHELL" != "$(which zsh)" ]; then
        echo "  Setting Zsh as default shell..."
        sudo chsh -s "$(which zsh)" "$USER"
    fi
}

# --- xremap ---

# The xremap-gnome package owns the `xremap` alternatives symlink, so the config
# and unit below just call `xremap`. It also ships the uinput udev rule itself,
# so only the group and module need setting up here.
setup_xremap() {
    echo ""
    echo "Setting up xremap config..."
    link_config "$DOTFILES_DIR/xremap/config.yml" "$HOME/.config/xremap/config.yml"

    echo ""
    echo "Setting up xremap permissions..."

    if ! grep -q '\binput\b' <<<"$(groups "$USER")"; then
        echo "  Adding $USER to input group..."
        sudo gpasswd -a "$USER" input
    else
        echo "  $USER already in input group"
    fi

    if [ ! -f /etc/modules-load.d/uinput.conf ] || ! grep -q '^uinput$' /etc/modules-load.d/uinput.conf; then
        echo "  Configuring uinput module to load at boot..."
        echo uinput | sudo tee /etc/modules-load.d/uinput.conf > /dev/null
    else
        echo "  uinput module already configured"
    fi

    echo ""
    echo "Setting up xremap service..."
    link_config "$DOTFILES_DIR/xremap/xremap.service" "$HOME/.config/systemd/user/xremap.service"

    systemctl --user daemon-reload
    systemctl --user enable xremap
    systemctl --user restart xremap
    echo "  xremap service enabled and started"
}

# --- GNOME extensions ---

# Runs before the system update, so it installs pipx itself rather than
# waiting for the main package list.
install_gnome_extensions() {
    echo ""
    echo "Installing GNOME extensions..."

    # A Fedora upgrade replaces the system Python, which leaves pipx's copy of
    # gext pointing at an interpreter that no longer exists: the command is
    # still there but can't run. Reinstalling rebuilds it on the current Python.
    if ! command -v gext &>/dev/null; then
        install_dnf_packages pipx
        echo "  Installing gnome-extensions-cli..."
        pipx install gnome-extensions-cli
    elif ! gext --version &>/dev/null; then
        echo "  Reinstalling gnome-extensions-cli (its Python was removed by an upgrade)..."
        pipx reinstall gnome-extensions-cli
    fi

    local ext
    for ext in "$@"; do
        if ! grep -q "$ext" <<<"$(gnome-extensions list)"; then
            echo "  Installing $ext..."
            gext install "$ext"
        else
            echo "  $ext already installed"
        fi
        gext enable "$ext"
    done

    # gext-installed extensions don't preserve the executable bit on bundled
    # binaries, so ddterm's helper fails with "Permission denied" until we fix it up.
    local ddterm_bin="$HOME/.local/share/gnome-shell/extensions/ddterm@amezin.github.com/bin/com.github.amezin.ddterm"
    if [ -f "$ddterm_bin" ]; then
        chmod +x "$ddterm_bin"
    fi
}

# --- SearchLightNG ---

# Not on extensions.gnome.org, so gext cannot reach it and it stays out of the
# GNOME_EXTENSIONS list: it is published only from the maintainer's own Forgejo.
# Upstream's own installer downloads a branch tarball, which their server answers
# with a 404 (seen 2026-12-29), so this clones the repo and then packs and
# installs it the same way. The --extra-source list comes from their install.sh:
# if the extension fails on a missing file after an update, compare it with that.
SEARCHLIGHTNG_UUID="search-light-ng@salix.host"

install_searchlightng() {
    echo ""
    echo "Installing SearchLightNG..."

    # Nothing updates this extension on its own, and GNOME refuses to load one
    # whose metadata doesn't list the running Shell version. So a Fedora upgrade
    # to a new GNOME breaks the installed copy until it's installed again.
    local metadata="$HOME/.local/share/gnome-shell/extensions/$SEARCHLIGHTNG_UUID/metadata.json"
    local shell_major
    shell_major=$(gnome-shell --version | grep -oE '[0-9]+' | head -1)

    if [ -f "$metadata" ] && grep -q "\"$shell_major\"" "$metadata"; then
        echo "  SearchLightNG already installed"
    else
        local build_dir
        build_dir=$(mktemp -d)
        git clone --quiet --depth 1 https://git.salix.host/salix/searchlightng.git "$build_dir/src"
        gnome-extensions pack --force \
            --extra-source=timer.js \
            --extra-source=style.js \
            --extra-source=keybinding.js \
            --extra-source=monitors.js \
            --extra-source=shortcuts.js \
            --extra-source=preferences \
            --extra-source=effects \
            --extra-source=ui \
            --out-dir="$build_dir" \
            "$build_dir/src"
        gnome-extensions install --force "$build_dir/$SEARCHLIGHTNG_UUID.shell-extension.zip"
        rm -rf "$build_dir"
        echo "  Installed - log out and back in to load it"
    fi

    echo "  Restoring SearchLightNG config..."
    dconf load /org/gnome/shell/extensions/search-light-ng/ < "$DOTFILES_DIR/gnome-extensions/search-light-ng.conf"

    # Wayland only picks up a freshly installed extension after a relogin, so
    # enabling can legitimately fail here; don't take the script down with it.
    if ! gnome-extensions enable "$SEARCHLIGHTNG_UUID" 2>/dev/null; then
        echo "  Could not enable yet - run 'gnome-extensions enable $SEARCHLIGHTNG_UUID' after the next login"
    fi
}

# --- Shutdown timer ---

# ~/.local/bin is on the PATH via the .zshrc export that setup_zsh uncomments.
setup_shutdown_timer() {
    echo ""
    echo "Installing shutdown-timer command..."
    link_config "$DOTFILES_DIR/bin/shutdown-timer" "$HOME/.local/bin/shutdown-timer"
}

# --- Wallpaper ---

# Copies the wallpaper into place; the caller points GNOME at it.
set_wallpaper_file() {
    echo "  Copying wallpaper..."
    cp "$DOTFILES_DIR/wallpaper.jpg" "$HOME/.config/background"
}

# --- Cleanup ---

cleanup() {
    echo ""
    echo "Cleaning up..."
    sudo dnf autoremove -y
    sudo dnf clean all
}

prompt_reboot() {
    echo ""
    echo "Done! Log: $LOG_FILE"

    local reboot_choice
    read -rp "Reboot now? [y/N] " reboot_choice
    if [[ "$reboot_choice" =~ ^[Yy]$ ]]; then
        sudo reboot
    fi
}
