#!/bin/bash
# Installs the NVIDIA driver. Run this after install.sh and a reboot, so the
# driver is built for the updated kernel.
#
# -E lets the ERR trap (see start_log) catch failures inside functions too.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

trap on_nvidia_exit EXIT
start_sudo_keepalive
start_log

echo "Installing the NVIDIA driver"

# --- Checks ---
# Nothing is changed until these pass.
check_nvidia_gpu
check_nvidia_kernel
check_rpmfusion

# --- Questions and signing key ---
prompt_gpu_power_limit
install_nvidia_build_tools
setup_nvidia_signing_key

echo ""
echo "That's everything that needs you - the rest runs unattended."

# --- Driver ---
install_nvidia_driver
build_nvidia_module
setup_gpu_power_limit
switch_to_nvidia

print_mok_instructions
prompt_reboot
