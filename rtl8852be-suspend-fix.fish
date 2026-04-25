#!/usr/bin/env fish

# =============================================================================
# rtl8852be-suspend-fix.fish
#
# Workaround for the Realtek RTL8852BE WiFi controller failing to recover
# after system suspend on certain laptop platforms (notably Intel Meteor Lake
# systems such as the ASUS Vivobook S 14).
#
# SYMPTOM
#   After resume from suspend, rtw89_8852be logs errors such as:
#       failed to write DBI register, addr=0xB48
#       failed to read PCI cap, ret=134
#       xtal si not ready(W): offset=90 val=10 mask=10
#       mac preinit fail, ret: -110
#   The card eventually disappears from the PCI bus entirely and only
#   returns after a full reboot.
#
# ROOT CAUSE
#   BIOS/firmware on affected platforms does not handle the PCIe link
#   transition out of the D3cold power state correctly during resume.
#
# WORKAROUND
#   Disable D3cold for this device by writing 0 to its d3cold_allowed
#   sysfs attribute. The device will use D3hot during suspend instead, from
#   which it can recover. ASPM and runtime power management on other PCIe
#   devices are not affected, so battery impact is minimal.
#
# PERSISTENCE
#   Implemented via systemd-tmpfiles, which applies the sysfs write on every
#   boot. An earlier udev-rule based approach was found to be unreliable
#   on some kernels due to attribute write timing.
#
# REFERENCES
#   - https://bugs.launchpad.net/ubuntu/+source/linux-hwe-6.14/+bug/2127051
#   - https://www.kernel.org/doc/html/latest/PCI/pci.html
#
# USAGE
#   sudo fish rtl8852be-suspend-fix.fish
#
# UNINSTALL
#   sudo rm /etc/tmpfiles.d/rtl8852be-d3cold.conf
#   sudo reboot
#
# =============================================================================

# ---- Output formatting -----------------------------------------------------

set -g C_RED    (set_color red)
set -g C_GREEN  (set_color green)
set -g C_YELLOW (set_color yellow)
set -g C_BLUE   (set_color cyan)
set -g C_BOLD   (set_color --bold)
set -g C_RESET  (set_color normal)

function info;  echo $C_BLUE"[INFO]"$C_RESET" $argv"; end
function ok;    echo $C_GREEN"[ OK ]"$C_RESET" $argv"; end
function warn;  echo $C_YELLOW"[WARN]"$C_RESET" $argv"; end
function fail;  echo $C_RED"[FAIL]"$C_RESET" $argv"; end

# ---- Pre-flight checks -----------------------------------------------------

if test (id -u) -ne 0
    fail "Must be run as root."
    fail "Usage: sudo fish "(status filename)
    exit 1
end

set -l PCI_ADDR (lspci -D 2>/dev/null | grep -i "RTL8852BE" | awk '{print $1}')
if test -z "$PCI_ADDR"
    fail "RTL8852BE not detected on PCI bus."
    fail "Verify hardware: lspci -nn | grep -i RTL8852"
    exit 1
end

set -l D3COLD_PATH "/sys/bus/pci/devices/$PCI_ADDR/d3cold_allowed"

if not test -f "$D3COLD_PATH"
    fail "Sysfs attribute not found: $D3COLD_PATH"
    fail "Kernel may be too old (<5.5) or device path differs on this system."
    exit 1
end

info "Detected RTL8852BE at PCI address $PCI_ADDR"
info "Target sysfs attribute: $D3COLD_PATH"

# ---- Step 1: Remove any prior workaround installed by earlier attempts -----

set -l LEGACY_UDEV /etc/udev/rules.d/80-rtw89-d3cold.rules
if test -f $LEGACY_UDEV
    rm $LEGACY_UDEV
    udevadm control --reload-rules
    ok "Removed legacy udev rule: $LEGACY_UDEV"
end

# ---- Step 2: Apply to the running kernel -----------------------------------

echo 0 > "$D3COLD_PATH"
set -l RUNTIME_VAL (cat "$D3COLD_PATH")
if test "$RUNTIME_VAL" != "0"
    fail "Could not write to $D3COLD_PATH (current value: $RUNTIME_VAL)"
    exit 1
end
ok "Applied d3cold_allowed=0 to running kernel"

# ---- Step 3: Install systemd-tmpfiles configuration for persistence --------

set -l TMPFILES_CONF /etc/tmpfiles.d/rtl8852be-d3cold.conf

echo "# RTL8852BE suspend/resume workaround.
# Disables D3cold on the WiFi controller to allow recovery after resume.
# Reference: https://bugs.launchpad.net/ubuntu/+source/linux-hwe-6.14/+bug/2127051
#
# Format: TYPE  PATH  MODE  USER  GROUP  AGE  ARGUMENT
# Type 'w' writes ARGUMENT to PATH if PATH exists.
w $D3COLD_PATH - - - - 0
" > $TMPFILES_CONF

if test $status -ne 0
    fail "Could not write $TMPFILES_CONF"
    exit 1
end
ok "Installed $TMPFILES_CONF"

# ---- Step 4: Validate the configuration ------------------------------------
# Reset the attribute to its default and re-apply via systemd-tmpfiles to
# verify the configuration actually performs the write.

echo 1 > "$D3COLD_PATH"
systemd-tmpfiles --create $TMPFILES_CONF
set -l VERIFY_VAL (cat "$D3COLD_PATH")

if test "$VERIFY_VAL" = "0"
    ok "Validation passed: systemd-tmpfiles applies the configuration correctly"
else
    fail "Validation failed: d3cold_allowed=$VERIFY_VAL (expected 0)"
    fail "Investigate manually before rebooting."
    echo 0 > "$D3COLD_PATH"  # restore working state for current session
    exit 1
end

if not systemctl is-enabled --quiet systemd-tmpfiles-setup.service
    warn "systemd-tmpfiles-setup.service is not enabled"
    warn "The configuration may not apply automatically at boot."
end

# ---- Summary ---------------------------------------------------------------

echo ""
ok "Installation complete."
echo ""
echo $C_BOLD"Post-install verification (after reboot):"$C_RESET
echo "    cat $D3COLD_PATH"
echo "    # Expected: 0"
echo ""
echo $C_BOLD"Uninstall:"$C_RESET
echo "    sudo rm $TMPFILES_CONF"
echo "    sudo reboot"
