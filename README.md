# rtl8852be-suspend-fix

A workaround for the Realtek RTL8852BE WiFi controller failing to recover after system suspend on certain laptops, particularly Intel Meteor Lake systems.

## Problem

After resume from suspend, the WiFi card stops working until the system is fully rebooted. The card may eventually disappear from the PCI bus entirely.

The kernel log (`dmesg`) shows errors such as:

```
rtw89_8852be 0000:02:00.0: failed to write DBI register, addr=0xB48
rtw89_8852be 0000:02:00.0: failed to read PCI cap, ret=134
rtw89_8852be 0000:02:00.0: xtal si not ready(W): offset=90 val=10 mask=10
rtw89_8852be 0000:02:00.0: mac preinit fail, ret: -110
```

If the issue persists, `lspci` may stop listing the device altogether until the next reboot.

## Affected hardware

Confirmed on:

- ASUS Vivobook S 14 (Intel Core Ultra, Meteor Lake) with RTL8852BE
- HP Laptop 15-fd2xxx with RTL8852BE-VT-CG+

The workaround should apply to any system using the Realtek RTL8852BE (PCI ID `10ec:b852`) that exhibits the symptoms above.

## How it works

The bug is caused by the platform firmware not handling the PCIe link transition out of the **D3cold** power state during system resume. D3cold is the deepest sleep state, in which the device is fully powered off; if the firmware does not bring the link back up correctly, the driver fails to re-initialize the card.

This script disables D3cold for the WiFi device by writing `0` to its `d3cold_allowed` sysfs attribute. The device then uses **D3hot** during suspend instead, which keeps enough of the link alive for proper recovery.

Persistence is handled via `systemd-tmpfiles`, which re-applies the sysfs write on every boot.

### Why this approach over alternatives

| Approach | Battery impact | Effectiveness |
|---|---|---|
| `pcie_aspm=off` kernel cmdline | Disables ASPM on **all** PCIe devices | Works, but high cost |
| `disable_aspm_l1` driver module options | Often insufficient — applied too late in boot | Unreliable on this hardware |
| **`d3cold_allowed=0` (this script)** | Affects only the WiFi device | Reliable |

ASPM and runtime power management on other PCIe devices (NVMe, etc.) are not affected by this fix.

## Requirements

- Linux kernel 5.5 or later (when `d3cold_allowed` became writable via sysfs)
- systemd
- fish shell (only required to run the installer; the installed configuration uses systemd-tmpfiles)
- root privileges

## Installation

```sh
git clone https://github.com/lucas-brt/rtl8852be-suspend-fix.git
cd rtl8852be-suspend-fix
sudo fish rtl8852be-suspend-fix.fish
```

The installer is idempotent and safe to re-run.

## Verification

After running the installer, reboot and check the sysfs attribute:

```sh
cat /sys/bus/pci/devices/0000:02:00.0/d3cold_allowed
```

Expected output: `0`

(The PCI address may differ on your system; substitute the address of your RTL8852BE as reported by `lspci -D`.)

Then test suspend/resume:

```sh
systemctl suspend
```

After resuming, the WiFi should reconnect normally.

## Uninstall

```sh
sudo rm /etc/tmpfiles.d/rtl8852be-d3cold.conf
sudo reboot
```

## Troubleshooting

**The script reports "RTL8852BE not detected on PCI bus"**

Verify the hardware is actually present and recognized by the kernel:

```sh
lspci -nn | grep -i RTL8852
```

If nothing is returned, the card may have already dropped off the bus due to a previous failed resume. A full reboot will bring it back.

**The script reports validation failure**

The `systemd-tmpfiles --create` command did not actually write the value. Check that `systemd-tmpfiles-setup.service` is enabled:

```sh
systemctl is-enabled systemd-tmpfiles-setup.service
```

**WiFi still fails after suspend, even after installing this fix**

The `d3cold_allowed=0` workaround does not cover every failure mode. If symptoms persist, additional measures may be needed, in escalating order:

1. Combine this fix with the rtw89 module options:
   ```sh
   echo 'options rtw89_pci  disable_clkreq=y disable_aspm_l1=y disable_aspm_l1ss=y
   options rtw89_core disable_ps_mode=y' | sudo tee /etc/modprobe.d/rtw89.conf
   ```
2. As a last resort, add `pcie_aspm=off` to the kernel command line. This disables ASPM globally and has a measurable battery cost; only use if nothing else works.

## Long-term outlook

A proper upstream fix is expected to land in the rtw89 driver as a DMI-based quirk that auto-disables D3cold for affected platforms. The historical pattern with rtw89 (e.g. the `8852c` power sequence refinement that landed in kernel 6.10, the firmware retry logic added in 6.5/6.8) suggests this will eventually be resolved without user intervention. Until then, this workaround applies.

If you have an affected machine, consider reporting your DMI signature on the upstream bug to help the maintainers add your platform to the quirk list:

```sh
sudo dmidecode -s system-product-name
sudo dmidecode -s system-version
sudo dmidecode -s baseboard-product-name
sudo dmidecode -s baseboard-version
```

## References

- [Ubuntu Launchpad bug #2127051](https://bugs.launchpad.net/ubuntu/+source/linux-hwe-6.14/+bug/2127051) — primary tracking bug for this issue
- [Linux PCI documentation](https://www.kernel.org/doc/html/latest/PCI/pci.html)
- [systemd-tmpfiles man page](https://www.freedesktop.org/software/systemd/man/tmpfiles.d.html)

## License

MIT — see [LICENSE](LICENSE).
