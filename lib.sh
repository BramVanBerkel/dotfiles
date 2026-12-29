#!/bin/bash
# Implementation of each step of the Fedora setup.
# Sourced by install.sh and install-nvidia.sh; defines functions only.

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

# install.sh or install-nvidia.sh, whichever is running.
SCRIPT_NAME="$(basename "$0")"

LOG_FILE="$HOME/.local/state/dotfiles/${SCRIPT_NAME%.sh}-$(date +%Y%m%d-%H%M%S).log"

# Copies all output into LOG_FILE, and prints a summary of where the run
# stopped if a command fails. Output goes through a pipe, so dnf and flatpak
# print plain lines instead of progress bars.
start_log() {
    mkdir -p "$(dirname "$LOG_FILE")"
    exec > >(tee -a "$LOG_FILE") 2>&1
    LOG_PID=$!
    echo "Logging to $LOG_FILE"

    # Needs `set -E` in the calling script, or failures inside functions skip the trap.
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
    echo "Fix the cause and run ./$SCRIPT_NAME again - it's safe to re-run."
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

# Used by install-nvidia.sh, which runs after install.sh and a reboot. The
# driver is a kernel module built for one specific kernel, so it has to be
# installed while the kernel that boots next is already the running one.

NVIDIA_PACKAGES=(
    akmod-nvidia
    xorg-x11-drv-nvidia
    xorg-x11-drv-nvidia-cuda
)

# The same arguments the driver package adds when it is first installed.
NOUVEAU_BLACKLIST="rd.driver.blacklist=nouveau,nova_core modprobe.blacklist=nouveau,nova_core"

AKMODS_PRIVATE_KEY=/etc/pki/akmods/private/private_key.priv
AKMODS_PUBLIC_KEY=/etc/pki/akmods/certs/public_key.der

GPU_POWER_LIMIT=200
MOK_ENROLL_PENDING=false

# Set around the part where a failure would leave nouveau blacklisted without
# a working NVIDIA driver to replace it. See on_nvidia_exit.
NVIDIA_INSTALL_STARTED=false
NVIDIA_INSTALL_FINISHED=false

nvidia_stop() {
    printf '\n\033[1;31mNVIDIA install stopped\033[0m\n'
    printf '  %s\n' "$@"
    exit 1
}

# Prints the PCI device ID of each NVIDIA GPU, e.g. 2786.
nvidia_gpu_ids() {
    lspci -n -d 10de: | awk '$2 ~ /^03/ { split($3, id, ":"); print id[2] }'
}

# The current driver only supports GTX 16 / RTX 20 and newer, whose device IDs
# start at 1e02. Everything older (GTX 10 series and down) is below that and
# needs a legacy driver; with this one it would have no display driver.
check_nvidia_gpu() {
    echo ""
    echo "Checking the GPU..."

    local ids id
    ids="$(nvidia_gpu_ids)"
    [ -n "$ids" ] || nvidia_stop "No NVIDIA GPU found."

    for id in $ids; do
        if (( 16#$id >= 16#1e00 )); then
            echo "  Found a supported NVIDIA GPU (10de:$id)"
            return 0
        fi
    done

    nvidia_stop \
        "This GPU (10de:${ids//$'\n'/, 10de:}) is too old for the current NVIDIA driver." \
        "It needs one of the legacy drivers: https://rpmfusion.org/Howto/NVIDIA"
}

check_nvidia_kernel() {
    echo ""
    echo "Checking the kernel..."

    local running next
    running="$(uname -r)"
    next="$(sudo grubby --default-kernel)"
    next="${next##*/vmlinuz-}"

    if [ "$running" != "$next" ]; then
        nvidia_stop \
            "You're running kernel $running, but the next boot uses $next." \
            "Reboot first, then run ./install-nvidia.sh again."
    fi
    echo "  Running $running, which is also the next one to boot"
}

check_rpmfusion() {
    rpm -q rpmfusion-nonfree-release &>/dev/null \
        || nvidia_stop "RPM Fusion isn't enabled. Run ./install.sh first."
}

prompt_gpu_power_limit() {
    local gpu_choice
    echo ""
    read -rp "GPU power limit in watts? [200] " gpu_choice
    GPU_POWER_LIMIT=${gpu_choice:-200}
    [[ "$GPU_POWER_LIMIT" =~ ^[0-9]+$ ]] \
        || nvidia_stop "'$GPU_POWER_LIMIT' isn't a whole number of watts."
}

# Installed before the driver, and for exactly the running kernel. Otherwise
# dnf resolves akmods' dependency to the newest headers in the repo, and pulls
# in a newer kernel along with them.
install_nvidia_build_tools() {
    local kver
    kver="$(uname -r)"

    echo ""
    echo "Installing kernel headers and build tools..."
    if ! rpm -q "kernel-devel-matched-$kver" &>/dev/null \
        && ! sudo dnf install -y "kernel-devel-matched-$kver"; then
        nvidia_stop \
            "Couldn't install the headers for kernel $kver." \
            "Fedora drops them once a newer kernel is out. If that's the cause, run" \
            "'sudo dnf upgrade --refresh', reboot, and run ./install-nvidia.sh again."
    fi
    install_dnf_packages akmods mokutil
}

secure_boot_enabled() {
    grep -q "SecureBoot enabled" <<<"$(mokutil --sb-state 2>/dev/null)"
}

# Creates the key that signs the module, and has Secure Boot trust it.
#
# This has to happen before the driver is installed: installing it starts a
# build straight away, and a build without a key silently skips signing.
# Secure Boot then refuses to load the module.
setup_nvidia_signing_key() {
    echo ""
    echo "Setting up the module signing key..."

    if sudo test -s "$AKMODS_PRIVATE_KEY" && sudo test -s "$AKMODS_PUBLIC_KEY"; then
        echo "  Signing key already exists"
    else
        sudo kmodgenca -a
    fi

    if ! secure_boot_enabled; then
        echo "  Secure Boot is off, so the key doesn't need enrolling"
        return 0
    fi

    # Goes by the text: the exit code is 0 for more than one of these states.
    local state
    state="$(sudo mokutil --test-key "$AKMODS_PUBLIC_KEY" 2>&1)" || true
    case "$state" in
        *"is already enrolled"*)
            echo "  Key already enrolled for Secure Boot"
            ;;
        *"already in the enrollment request"*)
            echo "  Key is already waiting to be enrolled at the next reboot"
            MOK_ENROLL_PENDING=true
            ;;
        *"is not enrolled"*)
            echo "  Secure Boot is on, so it has to trust this key."
            echo "  Pick a one-time password. You type it once more after the reboot, on a"
            echo "  QWERTY keyboard layout, so keep it simple."
            # Straight to the terminal: through the log pipe the password
            # prompts would only show up after mokutil is done.
            # shellcheck disable=SC2024  # the terminal is ours, no root needed to open it
            sudo mokutil --import "$AKMODS_PUBLIC_KEY" </dev/tty >/dev/tty 2>&1
            MOK_ENROLL_PENDING=true
            ;;
        *)
            nvidia_stop "Couldn't tell whether the signing key is enrolled:" "$state"
            ;;
    esac
}

install_nvidia_driver() {
    NVIDIA_INSTALL_STARTED=true
    install_dnf_packages "${NVIDIA_PACKAGES[@]}"
}

nvidia_module_exists() {
    modinfo -k "$1" -n nvidia &>/dev/null
}

nvidia_module_signed() {
    [ -n "$(modinfo -k "$1" -F signer nvidia 2>/dev/null)" ]
}

# Installing the driver starts a build in the background. akmods takes a lock,
# so running it here waits for that build, or does it if it hadn't started.
# It exits with 0 even when a build fails, hence the checks on the module.
build_nvidia_module() {
    local kver
    kver="$(uname -r)"

    echo ""
    echo "Building the NVIDIA module for $kver (takes a few minutes)..."
    sudo akmods --force --akmod nvidia --kernels "$kver"

    if nvidia_module_exists "$kver" && ! nvidia_module_signed "$kver"; then
        echo "  The module isn't signed (built before there was a key), rebuilding..."
        sudo akmods --rebuild --akmod nvidia --kernels "$kver"
    fi

    nvidia_module_exists "$kver" \
        || nvidia_stop "The module wasn't built. See the logs in /var/cache/akmods/nvidia/."
    nvidia_module_signed "$kver" \
        || nvidia_stop "The module was built but isn't signed. See the logs in /var/cache/akmods/nvidia/."
    echo "  Module $(modinfo -k "$kver" -F version nvidia) is built and signed"
}

setup_gpu_power_limit() {
    # On the first boot after a kernel update akmods is still building the
    # nvidia kmod when multi-user.target starts, so order after it and load
    # the module explicitly instead of assuming udev already did.
    echo ""
    echo "Setting up GPU power limit service (${GPU_POWER_LIMIT}W)..."
    cat <<UNIT | sudo tee /etc/systemd/system/gpu-power-limit.service > /dev/null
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
UNIT
    sudo systemctl daemon-reload
    sudo systemctl enable gpu-power-limit.service
    echo "  gpu-power-limit.service installed and enabled"
}

# Makes the next boot use nvidia instead of nouveau. If nouveau loads first it
# holds the GPU, and nvidia fails with "No such device".
#
# If nvidia turns out not to load at boot, the driver package's own
# nvidia-fallback.service (started by its udev rule) loads nouveau after all.
switch_to_nvidia() {
    local kver next
    kver="$(uname -r)"

    echo ""
    echo "Switching the next boot from nouveau to nvidia..."

    # In case one of the installs above brought in a newer kernel after all.
    next="$(sudo grubby --default-kernel)"
    next="${next##*/vmlinuz-}"
    [ "$next" = "$kver" ] || nvidia_stop \
        "A newer kernel ($next) was installed along the way." \
        "Reboot, then run ./install-nvidia.sh again."

    # The package only adds these on its first install, so they are missing
    # when an earlier run failed and removed them. Removed first, so they
    # never end up on the command line twice.
    sudo grubby --update-kernel=ALL --remove-args="nomodeset $NOUVEAU_BLACKLIST"
    sudo grubby --update-kernel=ALL --args="$NOUVEAU_BLACKLIST"

    # nouveau is running right now, so dracut would include it by default.
    echo "  Rebuilding the initramfs without nouveau..."
    sudo dracut -f --omit-drivers "nouveau nova_core" --kver "$kver"

    NVIDIA_INSTALL_FINISHED=true
}

# Exit trap of install-nvidia.sh. Installing the driver package blacklists
# nouveau right away, so if anything fails after that, undo it: otherwise the
# next boot could have no display driver at all.
on_nvidia_exit() {
    if [ "$NVIDIA_INSTALL_STARTED" = true ] && [ "$NVIDIA_INSTALL_FINISHED" != true ]; then
        echo ""
        echo "Allowing nouveau again, so the next boot still has a display driver..."
        sudo grubby --update-kernel=ALL --remove-args="$NOUVEAU_BLACKLIST" \
            || echo "  That failed. Before rebooting, remove these kernel arguments: $NOUVEAU_BLACKLIST"
    fi
    on_exit
}

print_mok_instructions() {
    [ "$MOK_ENROLL_PENDING" = true ] || return 0

    echo ""
    echo "At the next reboot a blue 'MOK management' screen appears. It only shows once:"
    echo "  1. Press a key, then choose 'Enroll MOK' > 'Continue' > 'Yes'"
    echo "  2. Type the password you just picked (QWERTY layout)"
    echo "  3. Choose 'Reboot'"
    echo "If you miss it, the NVIDIA driver won't load. Run ./install-nvidia.sh again then."
}

# Printed at the end of install.sh.
print_nvidia_next_step() {
    [ -n "$(nvidia_gpu_ids)" ] || return 0
    ! rpm -q akmod-nvidia &>/dev/null || return 0

    echo ""
    echo "This PC has an NVIDIA GPU. To install its driver, reboot first and then run:"
    echo "  $DOTFILES_DIR/install-nvidia.sh"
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
