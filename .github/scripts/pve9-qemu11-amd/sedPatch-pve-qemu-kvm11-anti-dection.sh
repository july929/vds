#!/usr/bin/env bash

# Merged AMD source-patching script for Proxmox VE 9 / pve-qemu-kvm 11.1.3-4
# (QEMU 11.1.3). This script only patches an existing QEMU source tree; it does
# not clone, build or package anything.
#
# It combines:
#   1. the QEMU source-patch section from qemupatch-amd.sh; and
#   2. the additional anti-detection sed list from
#      pve-anti-detection-amd-main/pve9-qemu11-amd/sedPatch-pve-qemu-kvm11-anti-dection.sh.
#
# VirtIO PCI IDs are intentionally kept STOCK: vendor/subvendor 0x1af4 and
# VIRTIO_10_BASE 0x1040 (GPU 0x1050). This lets the standard Windows drivers
# viogpudo, vioscsi, viostor and netkvm bind. Do not enable the old VirtIO ID
# spoof when using those drivers.
#
# fw_cfg signature camouflage still comes from qemupatch-amd.sh and uses the
# random `fwcfg` value in vars.sh. Use the matching OVMF built by
# ovmfpatch-pve9.sh. If an existing vars.sh is available next to this script,
# in the invocation directory, or in /opt/AMD-anti, it is reused. You can also
# point VARS_FILE=/path/to/vars.sh explicitly. A fresh vars.sh is created only
# when none is found; in that case you must rebuild OVMF with the printed fwcfg.
#
# rtl8125.c is embedded below, so no external source files are required.
# Host artifacts (smbios.bin / MISC.aml / ACPI .dat) are NOT generated here.
#
# Usage (as root, on a fresh QEMU source tree):
#   cd /path/to/pve-qemu/qemu
#   cp /path/to/this/script .
#   sudo bash sedPatch-pve-qemu-kvm11-anti-dection-amd.sh
# Or from any directory:
#   sudo bash sedPatch-pve-qemu-kvm11-anti-dection-amd.sh /path/to/pve-qemu/qemu
#
# Requirements: bash, GNU sed, dmidecode, hexdump, shuf.
# Host extraction uses /sys/firmware/dmi and /sys/firmware/acpi/tables.
#
# NOTE: If your build wrapper copies its own hw/smbios/smbios.c or smbios.h
# AFTER this script, it will overwrite the CPU/SMBIOS changes from qemupatch.
# Do not copy those overlay files when using this merged script.
# The reference AMD project's build script also checks out pve-qemu 11.1.1-1;
# this patch targets the 11.1.3-4 baseline used by qemupatch-amd.sh.

if [ "$EUID" != 0 ]; then
    command -v faillock >/dev/null 2>&1 && faillock --reset
    sudo -E "$0" "$@"
    exit $?
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
default_qemu_root="$(pwd)"
if [[ ! -f "${default_qemu_root}/target/i386/cpu.c" && -f "${SCRIPT_DIR}/target/i386/cpu.c" ]]; then
    default_qemu_root="$SCRIPT_DIR"
fi
QEMU_ROOT="${1:-${QEMU_SRC:-$default_qemu_root}}"
if [[ ! -d "$QEMU_ROOT" ]]; then
    echo "ERROR: QEMU source directory not found: $QEMU_ROOT" >&2
    exit 1
fi
QEMU_SRC="$(cd "$QEMU_ROOT" && pwd)" || exit 1
INVOCATION_DIR="$(pwd)"
cd "$SCRIPT_DIR" || exit 1

for need in target/i386/cpu.c hw/smbios/smbios.c include/hw/pci/pci.h hw/net/meson.build; do
    if [[ ! -f "${QEMU_SRC}/${need}" ]]; then
        echo "ERROR: ${QEMU_SRC} does not look like a QEMU source tree (missing ${need})" >&2
        exit 1
    fi
done

# Refuse to re-run on an already patched tree. These seds are not idempotent.
if grep -q 'g_type4_family' "${QEMU_SRC}/hw/smbios/smbios.c"; then
    echo "ERROR: ${QEMU_SRC} already contains the qemupatch SMBIOS changes." >&2
    echo "       Use a fresh QEMU source tree; this script does not undo/reapply patches." >&2
    exit 1
fi

for cmd in sed dmidecode hexdump shuf; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "ERROR: required command '$cmd' is missing" >&2
        exit 1
    fi
done

# Preserve compatibility with the OVMF that was built from the same vars.sh as
# qemupatch. Prefer an explicit VARS_FILE, then a vars.sh beside this script or
# in the invocation directory, then the usual qemupatch working directories.
for vars_candidate in \
    "${VARS_FILE:-}" \
    "${SCRIPT_DIR}/vars.sh" \
    "${INVOCATION_DIR}/vars.sh" \
    "${QEMU_SRC}/vars.sh" \
    "/opt/AMD-anti/vars.sh" \
    "/opt/pve-anti/vars.sh"; do
    if [[ -n "$vars_candidate" && -f "$vars_candidate" ]] && grep -q '^fwcfg=' "$vars_candidate"; then
        if [[ "$vars_candidate" != "${SCRIPT_DIR}/vars.sh" ]]; then
            cp -f "$vars_candidate" "${SCRIPT_DIR}/vars.sh" || {
                echo "ERROR: could not copy existing vars.sh from $vars_candidate" >&2
                exit 1
            }
        fi
        echo "Using existing fw_cfg settings from: $vars_candidate"
        break
    fi
done

# lspci -nn

lpc_1022="790E"         # FCH LPC Bridge
smbus_1022="790B"       # FCH SMBus Controller
hdaudio_1022="1637"     # Renoir HD Audio Controller
hdaname_1022="Renoir HD Audio Controller"
sata_1022="7901"        # FCH SATA Controller [AHCI mode]
rootport_1022="1448"    # Renoir Device 24: Function 0
xhci_1022="7914"        # FCH USB XHCI Controller
hostbridge_1022="1630"  # Renoir/Cezanne Root Complex
pcibridge_1022="1633"   # Renoir PCIe GPP Bridge

# Kept only so vars.sh still records both edk2bridge values.
pcibridge_8086="1901"   # 6th-10th Gen Core Processor PCIe Controller (x16)


acpi_tables=(
  "DBG2"                      "DBGP"
  "DMAR"                      "FIDT"
  "FPDT"                      "LPIT"
  "MCFG"                      "WSMT"
  "IVRS"                      "VFCT"
  "WDRT"                      "WPBT"
)

default_vendors=(
  "Acer"                      "ASRock"
  "ASUS"                      "BIOSTAR"
  "COLORFUL"                  "FUJITSU"
  "GIGABYTE"                  "INTEL"
  "Lenovo"                    "MAXSUN"
)

default_models=(
  "Acer SSD SA100 240GB"      "CT240BX500SSD1"
  "EMTCE X150 240GB"          "KINGSTON SA400S37240G"
  "Lexar SSD NQ100 240GB"     "MSI S270 240GB"
  "Patriot Burst Elite 240GB" "SanDisk SSD PLUS 240GB"
)

ide_cd_models=(
  "HL-DT-ST BD-RE BH16NS40"   "HL-DT-ST BD-RE WH16NS60"
  "HL-DT-ST DVDRAM GH22NS50"  "HL-DT-ST DVDRAM GH24NSC0"
  "Pioneer BDR-209DBK"        "Pioneer BDR-212DBK"
  "Pioneer DVR-221LBK"        "Pioneer DVR-S21WBK"
  "Samsung SE-208GB"          "Samsung SE-506BB"
  "Samsung SH-224FB"          "Samsung SH-B123L"
  "Sony BWU-500S"             "Sony DRU-870S"
  "Sony NEC Optiarc AD-5280S" "Sony NEC Optiarc AD-7261S"
  "Lite-On iHAS124-14"        "Lite-On iHAS324-17"
  "Lite-On eBAU108"           "Lite-On eTAU108"
)

ide_cfata_models=(
  "PNY Elite-X microSD"             "PNY Premier-X microSD"
  "Samsung EVO Plus microSDXC"      "Samsung PRO Plus microSDXC"
  "SanDisk Extreme microSDXC UHS-I" "SanDisk Ultra microSDXC UHS-I"
)

# AMD Ryzen CPU table, taken from 9.pve_smbios_generator_amd.sh.
# Fields: brand|CPUID family|CPUID model|stepping|base MHz|max MHz|SMBIOS family|socket|SMBIOS upgrade|QEMU model.
# CPUID family/model/stepping and clocks are per SKU. SMBIOS Processor Family uses
# 0x6B ("AMD Zen Processor Family"), not the CPUID family byte (23/25/26).
# QEMU mapping by Ryzen generation: 1000/2000 -> EPYC (Zen 1),
# 3000/4000 -> EPYC-Rome (Zen 2), 5000 -> EPYC-Milan (Zen 3),
# 7000/8000 -> EPYC-Genoa (Zen 4), 9000 -> EPYC-Turin (Zen 5).
amd_cpu_table=(
  "AMD Ryzen 3 1200 4-Core Processor|23|1|1|3100|3400|6B|AM4|31|EPYC"
  "AMD Ryzen 3 1300X 4-Core Processor|23|1|1|3500|3700|6B|AM4|31|EPYC"
  "AMD Ryzen 5 1400 4-Core Processor|23|1|1|3200|3400|6B|AM4|31|EPYC"
  "AMD Ryzen 5 1500X 4-Core Processor|23|1|1|3500|3700|6B|AM4|31|EPYC"
  "AMD Ryzen 5 1600 6-Core Processor|23|1|1|3200|3600|6B|AM4|31|EPYC"
  "AMD Ryzen 5 1600X 6-Core Processor|23|1|1|3600|4000|6B|AM4|31|EPYC"
  "AMD Ryzen 7 1700 8-Core Processor|23|1|1|3000|3700|6B|AM4|31|EPYC"
  "AMD Ryzen 7 1700X 8-Core Processor|23|1|1|3400|3800|6B|AM4|31|EPYC"
  "AMD Ryzen 7 1800X 8-Core Processor|23|1|1|3600|4000|6B|AM4|31|EPYC"
  "AMD Ryzen 5 2600 6-Core Processor|23|8|2|3400|3900|6B|AM4|31|EPYC"
  "AMD Ryzen 5 2600X 6-Core Processor|23|8|2|3600|4200|6B|AM4|31|EPYC"
  "AMD Ryzen 7 2700 8-Core Processor|23|8|2|3200|4100|6B|AM4|31|EPYC"
  "AMD Ryzen 7 2700X 8-Core Processor|23|8|2|3700|4300|6B|AM4|31|EPYC"
  "AMD Ryzen 3 3100 4-Core Processor|23|113|0|3600|3600|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 3 3300X 4-Core Processor|23|113|0|3800|4300|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 5 3500 6-Core Processor|23|113|0|3600|4100|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 5 3500X 6-Core Processor|23|113|0|3600|4100|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 5 3600 6-Core Processor|23|113|0|3600|4200|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 5 3600X 6-Core Processor|23|113|0|3800|4400|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 5 3600XT 6-Core Processor|23|113|0|3800|4600|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 7 3700X 8-Core Processor|23|113|0|3600|4400|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 7 3800X 8-Core Processor|23|113|0|3900|4500|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 7 3800XT 8-Core Processor|23|113|0|3900|4700|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 9 3900X 12-Core Processor|23|113|0|3800|4600|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 9 3900XT 12-Core Processor|23|113|0|3800|4700|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 9 3950X 16-Core Processor|23|113|0|3500|4700|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 3 4300G 4-Core Processor|23|96|1|3800|4000|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 5 4600G 6-Core Processor|23|96|1|3700|4200|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 7 4700G 8-Core Processor|23|96|1|3600|4400|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 9 4900H 8-Core Processor|23|96|1|3300|4400|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 5 4500U 6-Core Processor|23|96|1|2300|4000|6B|AM4|31|EPYC-Rome"
  "AMD Ryzen 5 5600 6-Core Processor|25|33|0|3500|4400|6B|AM4|31|EPYC-Milan"
  "AMD Ryzen 5 5600X 6-Core Processor|25|33|0|3700|4600|6B|AM4|31|EPYC-Milan"
  "AMD Ryzen 7 5700X 8-Core Processor|25|33|0|3400|4600|6B|AM4|31|EPYC-Milan"
  "AMD Ryzen 7 5800 8-Core Processor|25|33|0|3400|4700|6B|AM4|31|EPYC-Milan"
  "AMD Ryzen 7 5800X 8-Core Processor|25|33|0|3800|4700|6B|AM4|31|EPYC-Milan"
  "AMD Ryzen 7 5800X3D 8-Core Processor|25|33|0|3400|4500|6B|AM4|31|EPYC-Milan"
  "AMD Ryzen 9 5900X 12-Core Processor|25|33|0|3700|4800|6B|AM4|31|EPYC-Milan"
  "AMD Ryzen 9 5950X 16-Core Processor|25|33|0|3400|4900|6B|AM4|31|EPYC-Milan"
  "AMD Ryzen 5 7600 6-Core Processor|25|97|2|3800|5100|6B|AM5|49|EPYC-Genoa"
  "AMD Ryzen 5 7600X 6-Core Processor|25|97|2|4700|5300|6B|AM5|49|EPYC-Genoa"
  "AMD Ryzen 7 7700 8-Core Processor|25|97|2|3600|5300|6B|AM5|49|EPYC-Genoa"
  "AMD Ryzen 7 7700X 8-Core Processor|25|97|2|4500|5400|6B|AM5|49|EPYC-Genoa"
  "AMD Ryzen 9 7900 12-Core Processor|25|97|2|3700|5400|6B|AM5|49|EPYC-Genoa"
  "AMD Ryzen 9 7900X 12-Core Processor|25|97|2|4700|5600|6B|AM5|49|EPYC-Genoa"
  "AMD Ryzen 9 7950X 16-Core Processor|25|97|2|4500|5700|6B|AM5|49|EPYC-Genoa"
  "AMD Ryzen 5 7500F 6-Core Processor|25|97|2|3700|5000|6B|AM5|49|EPYC-Genoa"
  "AMD Ryzen 7 7800X3D 8-Core Processor|25|97|2|4200|5000|6B|AM5|49|EPYC-Genoa"
  "AMD Ryzen 3 8300G 4-Core Processor|25|117|0|3400|4800|6B|AM5|49|EPYC-Genoa"
  "AMD Ryzen 5 8500G 6-Core Processor|25|117|0|3400|5000|6B|AM5|49|EPYC-Genoa"
  "AMD Ryzen 5 8600G 6-Core Processor|25|117|0|4300|5000|6B|AM5|49|EPYC-Genoa"
  "AMD Ryzen 7 8700G 8-Core Processor|25|117|0|4200|5100|6B|AM5|49|EPYC-Genoa"
  "AMD Ryzen 5 9600X 6-Core Processor|26|68|0|3900|5400|6B|AM5|49|EPYC-Turin"
  "AMD Ryzen 7 9700X 8-Core Processor|26|68|0|3800|5500|6B|AM5|49|EPYC-Turin"
  "AMD Ryzen 9 9900X 12-Core Processor|26|68|0|4400|5600|6B|AM5|49|EPYC-Turin"
  "AMD Ryzen 9 9950X 16-Core Processor|26|68|0|4300|5700|6B|AM5|49|EPYC-Turin"
)

# Select one random AMD Ryzen SKU for a QEMU EPYC generation.
select_amd_cpu() {
  local target="$1" row brand family model stepping base max smbios socket upgrade qemu
  local matches=()
  for row in "${amd_cpu_table[@]}"; do
    IFS='|' read -r brand family model stepping base max smbios socket upgrade qemu <<< "$row"
    if [[ "$qemu" == "$target" ]]; then
      matches+=("$row")
    fi
  done
  if [[ ${#matches[@]} -eq 0 ]]; then
    echo "ERROR: no AMD Ryzen CPU for QEMU model $target" >&2
    exit 1
  fi
  printf '%s\n' "${matches[RANDOM % ${#matches[@]}]}"
}

get_random_element() {
  local array=("$@")
  echo "${array[RANDOM % ${#array[@]}]}"
}

new_ide_cd_model=$(get_random_element "${ide_cd_models[@]}")
new_ide_cfata_model=$(get_random_element "${ide_cfata_models[@]}")
new_default_model=$(get_random_element "${default_models[@]}")
##for dev in /dev/nvme0n1 /dev/nvme1n1 /dev/sda /dev/sdb; do
##  if [[ -b "$dev" ]]; then
##    new_default_model=$(lsblk -dno MODEL "$dev")
##    break
##  fi
##done

get_random_string() { head /dev/urandom | tr -dc 'A-Z'    | head -c "$1"; }
get_random_serial() { head /dev/urandom | tr -dc 'A-Z0-9' | head -c "$1"; }
get_random_dec()    { head /dev/urandom | tr -dc '0-9'    | head -c "$1"; }
get_random_hex()    { head /dev/urandom | tr -dc '0-9A-F' | head -c "$1"; }

get_new_string() {
  local random_string=""
  local vowel_count=-1
  while [ $vowel_count -ne $2 ]
  do
    random_string="$(get_random_string 100)"
    new_string=$(echo $random_string | sed -E 's/(.)\1+/\1/g' | head -c $1)
    vowel_count=$(echo $new_string | grep -io '[aeiou]' | wc -l)
  done
  prefix=$(echo $new_string | head -c 1)
  suffix=$(echo $new_string | tail -c ${#new_string} | tr '[A-Z]' '[a-z]')
}

get_new_string_57() {
  get_new_string "$(shuf -i 5-7 -n 1)" "$(shuf -i 1-4 -n 1)"
##  new_string=$(get_random_element "${default_vendors[@]}")
##  prefix=$(echo $new_string | head -c 1)
##  suffix=$(echo $new_string | tail -c ${#new_string})
}
get_new_string_4() {
  get_new_string 4 "$(shuf -i 1-3 -n 1)"
}

get_type_4_data() {
  local data=$(sudo hexdump -v -e '1/1 "%02X" ' "/sys/firmware/dmi/entries/4-0/raw")
  t4_processor_family="${data:12:2}"
  t4_voltage="${data:34:2}"
  t4_external_clock="${data:38:2}${data:36:2}"
  t4_max_speed="${data:42:2}${data:40:2}"
  t4_current_speed="${data:46:2}${data:44:2}"
  t4_processor_upgrade="${data:50:2}"
  t4_processor_characteristics="${data:78:2}${data:76:2}"
}

if [[ ! -f vars.sh ]]; then
  echo -e "$(pwd)/\e[1mvars.sh\e[0m does not exist, storing..."
  device=$(( ($(date +"%-d") + $(date +"%-m"))*100 + $(date +"%-d") * $(date +"%-m") ))
  xhci=$((   49152 - device - ((RANDOM%768)+256) ))
  virtio=$(( 49152 + device                      ))
  cpu=$((    16384          + ((RANDOM%1024)*16) ))
  get_new_string_4
  fwcfg="$new_string"
  echo "device=\"$device\""                  >  vars.sh
  echo "xhci=\"$xhci\""                      >> vars.sh
  echo "virtio=\"$virtio\""                  >> vars.sh
  echo "cpu=\"$cpu\""                        >> vars.sh
  echo "fwcfg=\"$fwcfg\""                    >> vars.sh
  echo "edk2bridge_1022=\"$pcibridge_1022\"" >> vars.sh
  echo "edk2bridge_8086=\"$pcibridge_8086\"" >> vars.sh
else
  echo -e "$(pwd)/\e[1mvars.sh\e[0m found."
  source vars.sh
  echo "device=\"$device\""                  >  vars.sh
  echo "xhci=\"$xhci\""                      >> vars.sh
  echo "virtio=\"$virtio\""                  >> vars.sh
  echo "cpu=\"$cpu\""                        >> vars.sh
  echo "fwcfg=\"$fwcfg\""                    >> vars.sh
  echo "edk2bridge_1022=\"$pcibridge_1022\"" >> vars.sh
  echo "edk2bridge_8086=\"$pcibridge_8086\"" >> vars.sh
fi

              file_vhdx_c="${QEMU_SRC}/block/vhdx.c"
             file_vvfat_c="${QEMU_SRC}/block/vvfat.c"
           file_msmouse_c="${QEMU_SRC}/chardev/msmouse.c"
          file_wctablet_c="${QEMU_SRC}/chardev/wctablet.c"
      file_vhostusergpu_c="${QEMU_SRC}/contrib/vhost-user-gpu/vhost-user-gpu.c"
          file_amlbuild_c="${QEMU_SRC}/hw/acpi/aml-build.c"
         file_acpi_core_c="${QEMU_SRC}/hw/acpi/core.c"
          file_acpi_cpu_c="${QEMU_SRC}/hw/acpi/cpu.c"
         file_pcibridge_c="${QEMU_SRC}/hw/acpi/pci-bridge.c"
             file_pcihp_c="${QEMU_SRC}/hw/acpi/pcihp.c"
          file_hdacodec_c="${QEMU_SRC}/hw/audio/hda-codec.c"
    file_hdacodeccommon_h="${QEMU_SRC}/hw/audio/hda-codec-common.h"
          file_intelhda_c="${QEMU_SRC}/hw/audio/intel-hda.c"
              file_escc_c="${QEMU_SRC}/hw/char/escc.c"
#        file_serialpci_c="${QEMU_SRC}/hw/char/serial-pci.c"
      file_edidgenerate_c="${QEMU_SRC}/hw/display/edid-generate.c"
         file_acpibuild_c="${QEMU_SRC}/hw/i386/acpi-build.c"
        file_i386_fwcfg_c="${QEMU_SRC}/hw/i386/fw_cfg.c"
         file_multiboot_c="${QEMU_SRC}/hw/i386/multiboot.c"
                file_pc_c="${QEMU_SRC}/hw/i386/pc.c"
#           file_pcpiix_c="${QEMU_SRC}/hw/i386/pc_piix.c"
             file_pcq35_c="${QEMU_SRC}/hw/i386/pc_q35.c"
             file_vapic_c="${QEMU_SRC}/hw/i386/vapic.c"
         file_smbusich9_c="${QEMU_SRC}/hw/i2c/smbus_ich9.c"
             file_atapi_c="${QEMU_SRC}/hw/ide/atapi.c"
          file_ide_core_c="${QEMU_SRC}/hw/ide/core.c"
               file_ich_c="${QEMU_SRC}/hw/ide/ich.c"
            file_adbkbd_c="${QEMU_SRC}/hw/input/adb-kbd.c"
          file_adbmouse_c="${QEMU_SRC}/hw/input/adb-mouse.c"
#          file_ads7846_c="${QEMU_SRC}/hw/input/ads7846.c"
               file_hid_c="${QEMU_SRC}/hw/input/hid.c"
               file_ps2_c="${QEMU_SRC}/hw/input/ps2.c"
#          file_tsc2005_c="${QEMU_SRC}/hw/input/tsc2005.c"
#          file_tsc210x_c="${QEMU_SRC}/hw/input/tsc210x.c"
    file_virtioinputhid_c="${QEMU_SRC}/hw/input/virtio-input-hid.c"
              file_piix_c="${QEMU_SRC}/hw/isa/piix.c"
           file_lpcich9_c="${QEMU_SRC}/hw/isa/lpc_ich9.c"
        file_ivshmempci_c="${QEMU_SRC}/hw/misc/ivshmem-pci.c"
        file_pvpanicisa_c="${QEMU_SRC}/hw/misc/pvpanic-isa.c"
        file_e1000xregs_h="${QEMU_SRC}/hw/net/e1000x_regs.h"
             file_Kconfig="${QEMU_SRC}/hw/net/Kconfig"
          file_mesonbuild="${QEMU_SRC}/hw/net/meson.build"
              file_ctrl_c="${QEMU_SRC}/hw/nvme/ctrl.c"
       file_nvram_fwcfg_c="${QEMU_SRC}/hw/nvram/fw_cfg.c"
         file_fwcfgacpi_c="${QEMU_SRC}/hw/nvram/fw_cfg-acpi.c"
               file_pci_c="${QEMU_SRC}/hw/pci/pci.c"
              file_gpex_c="${QEMU_SRC}/hw/pci-host/gpex.c"
         file_mptconfig_c="${QEMU_SRC}/hw/scsi/mptconfig.c"
           file_scsibus_c="${QEMU_SRC}/hw/scsi/scsi-bus.c"
          file_scsidisk_c="${QEMU_SRC}/hw/scsi/scsi-disk.c"
        file_spaprvscsi_c="${QEMU_SRC}/hw/scsi/spapr_vscsi.c"
file_smbios="${QEMU_SRC}/hw/smbios/smbios.c"
                file_lu_c="${QEMU_SRC}/hw/ufs/lu.c"
          file_devaudio_c="${QEMU_SRC}/hw/usb/dev-audio.c"
            file_devhid_c="${QEMU_SRC}/hw/usb/dev-hid.c"
            file_devhub_c="${QEMU_SRC}/hw/usb/dev-hub.c"
            file_devmtp_c="${QEMU_SRC}/hw/usb/dev-mtp.c"
        file_devnetwork_c="${QEMU_SRC}/hw/usb/dev-network.c"
         file_devserial_c="${QEMU_SRC}/hw/usb/dev-serial.c"
file_devsmartcardreader_c="${QEMU_SRC}/hw/usb/dev-smartcard-reader.c"
        file_devstorage_c="${QEMU_SRC}/hw/usb/dev-storage.c"
            file_devuas_c="${QEMU_SRC}/hw/usb/dev-uas.c"
          file_devwacom_c="${QEMU_SRC}/hw/usb/dev-wacom.c"
#          file_hcduhci_c="${QEMU_SRC}/hw/usb/hcd-uhci.c"
#       file_hcdehcipci_c="${QEMU_SRC}/hw/usb/hcd-ehci-pci.c"
               file_u2f_c="${QEMU_SRC}/hw/usb/u2f.c"
       file_u2femulated_c="${QEMU_SRC}/hw/usb/u2f-emulated.c"
       file_u2fpassthru_c="${QEMU_SRC}/hw/usb/u2f-passthru.c"
          file_amlbuild_h="${QEMU_SRC}/include/hw/acpi/aml-build.h"
         file_pchotplug_h="${QEMU_SRC}/include/hw/acpi/pc-hotplug.h"
            file_smbios_h="${QEMU_SRC}/include/hw/firmware/smbios.h"
          file_topology_h="${QEMU_SRC}/include/hw/i386/topology.h" #
               file_x86_h="${QEMU_SRC}/include/hw/i386/x86.h"
               file_pci_h="${QEMU_SRC}/include/hw/pci/pci.h"
            file_pciids_h="${QEMU_SRC}/include/hw/pci/pci_ids.h"
              file_ich9_h="${QEMU_SRC}/include/hw/southbridge/ich9.h"
         file_qemufwcfg_h="${QEMU_SRC}/include/standard-headers/linux/qemu_fw_cfg.h"
         file_optionrom_h="${QEMU_SRC}/pc-bios/optionrom/optionrom.h"
#       file_configvgaqxl="${QEMU_SRC}/roms/config.vga-qxl"
            file_makefile="${QEMU_SRC}/roms/Makefile"
               file_cpu_c="${QEMU_SRC}/target/i386/cpu.c"
               file_cpu_h="${QEMU_SRC}/target/i386/cpu.h"
               file_kvm_c="${QEMU_SRC}/target/i386/kvm/kvm.c"
            file_kvmcpu_c="${QEMU_SRC}/target/i386/kvm/kvm-cpu.c"

# Emit the new RTL8125 source because it is not present in the upstream tree.
cat > "$QEMU_SRC/hw/net/rtl8125.c" <<'__RTL8125_SOURCE_EOF__'
/*
 * QEMU RTL8125 (2.5GbE Realtek NIC) emulation
 *
 * Emulates an RTL8125B (XID 0x641, RTL_GIGA_MAC_VER_63) or RTL8125A
 * (XID 0x609, RTL_GIGA_MAC_VER_61) well enough for the Linux r8169
 * driver (+ realtek PHY driver) to probe, link up and pass traffic,
 * including TSO/checksum offload via the net_tx_pkt infrastructure.
 * Register layout reverse-engineered from the Linux r8169 driver
 * sources.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "qemu/osdep.h"
#include "qemu/log.h"
#include "qemu/module.h"
#include "hw/pci/pci.h"
#include "hw/pci/pci_device.h"
#include "hw/pci/msi.h"
#include "hw/pci/pcie.h"
#include "hw/core/qdev-properties.h"
#include "migration/vmstate.h"
#include "system/system.h"
#include "net/net.h"
#include "net/eth.h"
#include "qom/object.h"
#include "net_tx_pkt.h"

#define TYPE_RTL8125 "rtl8125"
OBJECT_DECLARE_TYPE(RTL8125State, RTL8125Class, RTL8125)

#define RTL8125_MMIO_SIZE   0x10000

#define RTL8125A_XID        0x609   /* -> RTL_GIGA_MAC_VER_61 */
#define RTL8125B_XID        0x641   /* -> RTL_GIGA_MAC_VER_63 */

/* MMIO registers */
#define REG_MAC0            0x00
#define REG_MAR0            0x08
#define REG_COUNTER_LOW     0x10
#define REG_COUNTER_HIGH    0x14
#define REG_TXDESC_LOW      0x20
#define REG_TXDESC_HIGH     0x24
#define REG_INT_CFG0        0x34
#define REG_CHIPCMD         0x37
#define REG_INTRMASK_8125   0x38
#define REG_INTRSTATUS_8125 0x3c
#define REG_TXCONFIG        0x40
#define REG_RXCONFIG        0x44
#define REG_CFG9346         0x50
#define REG_PHYAR           0x60
#define REG_CSIDR           0x64
#define REG_CSIAR           0x68
#define REG_PHYSTATUS       0x6c
#define REG_ERIDR           0x70
#define REG_ERIAR           0x74
#define REG_EPHYAR          0x80
#define REG_TXPOLL_8125     0x90
#define REG_OCPDR           0xb0
#define REG_GPHY_OCP        0xb8
#define REG_MCU             0xd3
#define REG_INTRMITIGATE    0xe2
#define REG_RXDESC_LOW      0xe4
#define REG_RXDESC_HIGH     0xe8
#define REG_MAC0_BKP        0x19e0
#define REG_SW_TAIL_PTR0    0x2800
#define REG_HW_CLO_PTR0     0x2802

/* ChipCmd bits */
#define CMD_STOP_REQ        0x80
#define CMD_RESET           0x10
#define CMD_RX_ENB          0x08
#define CMD_TX_ENB          0x04

/*
 * Interrupt status bits. With INT_CFG0 bit 0 clear the chip uses the
 * legacy layout (mainline r8169); with it set, the "ISR v2" layout used
 * by Realtek's vendor and Windows drivers.
 */
#define INT_SYSERR          0x8000
#define INT_TIMEOUT         0x4000  /* HW-timer / interrupt-moderation interrupt */
#define INT_LINKCHG         0x0020
#define INT_RXOVERFLOW      0x0010
#define INT_TXERR           0x0008
#define INT_TXOK            0x0004
#define INT_RXERR           0x0002
#define INT_RXOK            0x0001

#define INT_V2_ROK_Q0       (1u << 0)
#define INT_V2_TOK_Q0       (1u << 16)
#define INT_V2_LINKCHG      (1u << 21)

/* RxConfig bits */
#define RX_ACCEPT_ERR       0x20
#define RX_ACCEPT_RUNT      0x10
#define RX_ACCEPT_BROADCAST 0x08
#define RX_ACCEPT_MULTICAST 0x04
#define RX_ACCEPT_MYPHYS    0x02
#define RX_ACCEPT_ALLPHYS   0x01
#define RX_ACCEPT_MASK      0x3f

/* MCU (0xd3) bits */
#define MCU_NOW_IS_OOB      0x80
#define MCU_RXTX_EMPTY      0x30
#define MCU_LINK_LIST_RDY   0x02

/* Descriptor bits */
#define DESC_OWN            0x80000000
#define DESC_RING_END       0x40000000
#define DESC_FIRST_FRAG     0x20000000
#define DESC_LAST_FRAG      0x10000000

/* RX descriptor V3 (32-byte) bits, selected by RxConfig bit 24 */
#define RXCFG_DESC_V3       (1u << 24)
#define DESC_V3_FIRST_FRAG  (1u << 25)
#define DESC_V3_LAST_FRAG   (1u << 24)

/* TX opts2 bits (csum v2) */
#define TX2_IPV4_CS         (1u << 29)
#define TX2_TCP_CS          (1u << 30)
#define TX2_UDP_CS          (1u << 31)
#define TX2_VLAN_TAG        (1u << 17)
#define TX2_MSS_SHIFT       18
#define TX2_MSS_MASK        0x7ff

/* TX opts1 bits (csum/GSO v2) */
#define TX1_GTSENV4         (1u << 26)
#define TX1_GTSENV6         (1u << 25)

#define OCP_FLAG            0x80000000

/* PHY OCP register addresses (clause-22 regs map at 0xa400 + reg * 2) */
#define PHY_OCP_STD_BASE    0xa400
#define PHY_OCP_BMCR        0xa400
#define PHY_OCP_BMSR        0xa402
#define PHY_OCP_PHYSID1     0xa404
#define PHY_OCP_PHYSID2     0xa406
#define PHY_OCP_ADVERTISE   0xa408
#define PHY_OCP_LPA         0xa40a
#define PHY_OCP_CTRL1000    0xa412
#define PHY_OCP_STAT1000    0xa414
#define PHY_OCP_MMD_DATA    0xa41c
#define PHY_OCP_ESTATUS     0xa41e
#define PHY_OCP_PHYSR       0xa434
#define PHY_OCP_AN_10GBT_CTRL 0xa5d4
#define PHY_OCP_AN_10GBT_STAT 0xa5d6
#define PHY_OCP_PMA_SPEED   0xa616

#define BMCR_RESET          0x8000
#define BMCR_SPEED100       0x2000
#define BMCR_ANENABLE       0x1000
#define BMCR_PDOWN          0x0800
#define BMCR_ANRESTART      0x0200
#define BMCR_FULLDPLX       0x0100
#define BMCR_SPEED1000      0x0040

#define BMSR_LSTATUS        0x0004
#define BMSR_ANEGCOMPLETE   0x0020

/* ADVERTISE (0xa408) bits */
#define ADV_100FULL         0x0100
#define ADV_100HALF         0x0080
#define ADV_10FULL          0x0040

/* CTRL1000 (0xa412) / AN_10GBT_CTRL (0xa5d4) bits */
#define ADV_1000FULL        0x0200
#define ADV_2500FULL        0x0080

/* PHY ID: matches "Realtek Internal NBASE-T PHY" (RTL8125 internal) */
#define RTL8125_PHYID1      0x001c
#define RTL8125_PHYID2      0xc840

/* upper bound per doorbell, matches the 16-bit tail-pointer space */
#define TX_BUDGET_LIMIT     65536
#define DESC_SIZE           16
#define RTL8125_MAX_TX_FRAGS 64

struct RTL8125Class {
    PCIDeviceClass parent_class;

    uint32_t xid;
};

struct RTL8125State {
    PCIDevice parent_obj;

    NICState *nic;
    NICConf conf;
    MemoryRegion mmio;

    uint8_t regs[256];
    uint8_t mac_bkp[6];

    uint16_t phy_ocp[0x8000];
    uint16_t mac_ocp[0x8000];
    uint16_t phy_page[0x10000];  /* PHY-OCP paged regs (0xa436 addr / 0xa438 data) */
    uint16_t phy_page_sel;       /* current 0xa436 latch */

    uint16_t ephy[0x80];
    uint32_t eri[0x400];
    uint32_t csi[0x400];

    uint32_t intr_status;
    uint32_t intr_mask;
    bool intr_level;

    uint32_t gphy_latch;
    uint32_t ephy_latch;
    uint32_t eriar_latch;
    uint32_t csiar_latch;
    uint32_t phyar_latch;
    uint32_t eridr;
    uint32_t csidr;
    uint32_t mac_ocp_last;

    uint32_t tx_idx;
    uint32_t rx_idx;
    uint16_t tx_tail;
    uint16_t tx_clo;

    struct NetTxPkt *tx_pkt;
    uint32_t tx_first_opts1;
    uint32_t tx_first_opts2;
    bool tx_in_packet;
    bool tx_skip;
};

/* ------------------------------------------------------------------ */
/* Interrupts                                                          */

static void rtl8125_update_irq(RTL8125State *s)
{
    PCIDevice *d = PCI_DEVICE(s);
    bool level = (s->intr_status & s->intr_mask) != 0;

    if (msi_enabled(d)) {
        /*
         * Fire MSI whenever an unmasked interrupt is pending, not only on the
         * 0->1 edge. MSI is a one-shot message, so an edge-only model coalesces
         * back-to-back events (e.g. several RX completions) into a single
         * message; the driver services the first and never gets re-interrupted
         * for the rest -> it misses later RX frames (the 2015 NDIS driver lost
         * the DHCP ACK this way and fell back to APIPA). update_irq is only
         * called on a raise or on guest ISR/IMR writes, so this stays one
         * message per event, not a storm.
         */
        if (level) {
            msi_notify(d, 0);
        }
    } else {
        pci_set_irq(d, level);
    }
    s->intr_level = level;
}

static void rtl8125_set_intr(RTL8125State *s, uint32_t bits)
{
    s->intr_status |= bits;
    rtl8125_update_irq(s);
}

static bool rtl8125_isr_v2(RTL8125State *s)
{
    return s->regs[REG_INT_CFG0] & 0x1;
}

static void rtl8125_intr_rx(RTL8125State *s, bool overflow)
{
    if (rtl8125_isr_v2(s)) {
        rtl8125_set_intr(s, INT_V2_ROK_Q0);
    } else {
        /*
         * Also raise the TimeOut (timer) interrupt. With interrupt moderation
         * the NDIS driver (rt640x64.sys) masks ROK and takes RX/TX completions
         * via the HW-timer interrupt (bit14); firing it on activity emulates the
         * coalescing timer so the driver actually services the ring.
         */
        rtl8125_set_intr(s, (overflow ? INT_RXOVERFLOW : INT_RXOK) | INT_TIMEOUT);
    }
}

static void rtl8125_intr_tx(RTL8125State *s)
{
    if (rtl8125_isr_v2(s)) {
        rtl8125_set_intr(s, INT_V2_TOK_Q0);
    } else {
        rtl8125_set_intr(s, INT_TXOK | INT_TIMEOUT);
    }
}

static void rtl8125_intr_link(RTL8125State *s)
{
    rtl8125_set_intr(s, rtl8125_isr_v2(s) ? INT_V2_LINKCHG : INT_LINKCHG);
}

/* ------------------------------------------------------------------ */
/* PHY (GPHY OCP space)                                                */

static void rtl8125_phy_reset(RTL8125State *s)
{
    memset(s->phy_ocp, 0, sizeof(s->phy_ocp));
    memset(s->phy_page, 0, sizeof(s->phy_page));
    s->phy_page_sel = 0;
    s->phy_ocp[PHY_OCP_BMCR >> 1] = 0x1040;     /* aneg enable, full dup */
    s->phy_ocp[PHY_OCP_ADVERTISE >> 1] = 0x05e1;
    s->phy_ocp[PHY_OCP_CTRL1000 >> 1] = 0x0200;
}

static bool rtl8125_link_up(RTL8125State *s)
{
    return !qemu_get_queue(s->nic)->link_down &&
           !(s->phy_ocp[PHY_OCP_BMCR >> 1] & BMCR_PDOWN);
}

/*
 * Resolve speed (in Mbps) and duplex the way a real PHY would: from the
 * forced BMCR setting, or from the guest's advertisement (the emulated
 * link partner advertises everything, so the guest's highest mode wins).
 */
static uint32_t rtl8125_link_speed(RTL8125State *s, bool *full_duplex)
{
    uint16_t bmcr = s->phy_ocp[PHY_OCP_BMCR >> 1];
    uint16_t adv = s->phy_ocp[PHY_OCP_ADVERTISE >> 1];

    if (!(bmcr & BMCR_ANENABLE)) {
        *full_duplex = bmcr & BMCR_FULLDPLX;
        if (bmcr & BMCR_SPEED1000) {
            return 1000;
        }
        return (bmcr & BMCR_SPEED100) ? 100 : 10;
    }

    if (s->phy_ocp[PHY_OCP_AN_10GBT_CTRL >> 1] & ADV_2500FULL) {
        *full_duplex = true;
        return 2500;
    }
    if (s->phy_ocp[PHY_OCP_CTRL1000 >> 1] & ADV_1000FULL) {
        *full_duplex = true;
        return 1000;
    }
    if (adv & (ADV_100FULL | ADV_100HALF)) {
        *full_duplex = adv & ADV_100FULL;
        return 100;
    }
    *full_duplex = adv & ADV_10FULL;
    return 10;
}

static uint16_t rtl8125_phy_ocp_read(RTL8125State *s, uint16_t reg)
{
    bool up = rtl8125_link_up(s);
    bool fdx;
    uint32_t speed;
    uint16_t val;

    switch (reg) {
    case PHY_OCP_BMCR:
        return s->phy_ocp[reg >> 1] & ~(BMCR_RESET | BMCR_ANRESTART);
    case PHY_OCP_BMSR:
        /* 100/10 capable, extended status, aneg capable */
        val = 0x7800 | 0x0100 | 0x0008;
        if (up) {
            val |= BMSR_LSTATUS | BMSR_ANEGCOMPLETE;
        }
        return val;
    case PHY_OCP_PHYSID1:
        return RTL8125_PHYID1;
    case PHY_OCP_PHYSID2:
        return RTL8125_PHYID2;
    case PHY_OCP_LPA:
        /* aneg ack | pause | 100F/100H/10F/10H | csma */
        return up ? 0xc5e1 : 0x0001;
    case PHY_OCP_STAT1000:
        /* master, local+remote rx ok, LP 1000FULL */
        return up ? 0x7800 : 0;
    case PHY_OCP_ESTATUS:
        /* 1000T full/half */
        return 0x3000;
    case PHY_OCP_PHYSR:
        if (!up) {
            return 0;
        }
        speed = rtl8125_link_speed(s, &fdx);
        val = fdx ? 0x0008 : 0;
        switch (speed) {
        case 2500:
            val |= 0x0210 | 0x0800;     /* 2.5G, master */
            break;
        case 1000:
            val |= 0x0020 | 0x0800;     /* 1G, master */
            break;
        case 100:
            val |= 0x0010;
            break;
        default:
            break;
        }
        return val;
    case PHY_OCP_AN_10GBT_STAT:
        /* link partner 2.5G capable */
        return up ? 0x0020 : 0;
    case PHY_OCP_PMA_SPEED:
        /* 2.5G able; checked by realtek PHY driver matching */
        return 0x2000 | 0x0060;
    case PHY_OCP_MMD_DATA:
        /*
         * Internal PHYs return 0 on MMD reads over C22; the realtek PHY
         * driver relies on this to identify the internal NBASE-T PHY.
         */
        return 0;
    case 0xa438:
        /* PHY-OCP paged data window: return the register latched by 0xa436. */
        return s->phy_page[s->phy_page_sel];
    default:
        return s->phy_ocp[reg >> 1];
    }
}

static void rtl8125_phy_ocp_write(RTL8125State *s, uint16_t reg, uint16_t val)
{
    if (reg == PHY_OCP_BMCR) {
        bool was_up = rtl8125_link_up(s);

        if (val & BMCR_RESET) {
            val = (val | BMCR_ANENABLE) & ~BMCR_PDOWN;
        }
        val &= ~(BMCR_RESET | BMCR_ANRESTART);
        s->phy_ocp[reg >> 1] = val;

        /* renegotiation or power state change: notify the MAC */
        if (rtl8125_link_up(s) != was_up || (val & BMCR_ANENABLE)) {
            rtl8125_intr_link(s);
        }
        if (rtl8125_link_up(s) && !was_up) {
            qemu_flush_queued_packets(qemu_get_queue(s->nic));
        }
        return;
    }
    /*
     * PHY-OCP 0xb87a bit0 is write-1-to-clear / self-clearing on real hardware.
     * The Realtek driver's V4 ESD self-test (RtTestPhyOcpRegV4) writes it set
     * and then re-reads expecting 0; if the bit persists, the test reports a PHY
     * fault and the driver issues a full HW reset. Persisting it produced a
     * periodic SOFT-RESET loop that made the WHQL driver laggy/unusable. Drop
     * bit0 on write so the read-back is 0 and the ESD test passes.
     */
    if (reg == 0xb87a) {
        val &= ~0x1u;
    }
    /*
     * PHY MCU patch-request handshake. The driver's set_phy_mcu_patch_request
     * AND clear_phy_mcu_patch_request (rt640x64.sys @0x140020d.. / 0x140029.. )
     * both write 0xb820 bit4 (set vs clear) and then poll 0xb800 for bit6 == 1
     * (`and $0x40,%bx; jne exit`). So the MCU acks EITHER request edge by raising
     * 0xb800 bit6 -- it is NOT a mirror of bit4. Raise bit6 on any 0xb820 write;
     * it is cleared only on PHY reset. (Mirroring bit4 made the clear poll spin
     * 1000x and reset the adapter mid PHY-ramcode load.)
     */
    if (reg == 0xb820) {
        s->phy_ocp[0xb800 >> 1] |= 0x0040;
    }
    /*
     * PHY-OCP paged indirect access: 0xa436 latches a register address, 0xa438
     * is the data window into it. The driver streams PHY MCU ramcode as
     * {0xa436=addr, 0xa438=data} pairs and reads/stamps the ramcode version at
     * slot 0x801e the same way. Model it as a side array so the version readback
     * is self-consistent (driver stamps after load -> matches -> skips reload).
     */
    if (reg == 0xa436) {
        s->phy_page_sel = val;
        s->phy_ocp[reg >> 1] = val;
        return;
    }
    if (reg == 0xa438) {
        s->phy_page[s->phy_page_sel] = val;
        s->phy_ocp[reg >> 1] = val;
        return;
    }
    s->phy_ocp[reg >> 1] = val;
}

/* ------------------------------------------------------------------ */
/* TX path                                                             */

static void rtl8125_tx_pkt_reset(RTL8125State *s)
{
    if (s->tx_pkt) {
        net_tx_pkt_reset(s->tx_pkt, net_tx_pkt_unmap_frag_pci, PCI_DEVICE(s));
    }
    s->tx_in_packet = false;
    s->tx_skip = false;
}

static void rtl8125_xmit_packet(RTL8125State *s)
{
    struct NetTxPkt *pkt = s->tx_pkt;
    uint32_t opts1 = s->tx_first_opts1;
    uint32_t opts2 = s->tx_first_opts2;
    bool tso = opts1 & (TX1_GTSENV4 | TX1_GTSENV6);
    bool l4_csum = opts2 & (TX2_TCP_CS | TX2_UDP_CS);

    if (!rtl8125_link_up(s)) {
        return;
    }

    if (!net_tx_pkt_parse(pkt)) {
        return;
    }

    if (opts2 & TX2_VLAN_TAG) {
        net_tx_pkt_setup_vlan_header_ex(pkt, bswap16(opts2 & 0xffff),
                                        ETH_P_VLAN);
    }

    if (tso) {
        uint16_t mss = (opts2 >> TX2_MSS_SHIFT) & TX2_MSS_MASK;

        if (!net_tx_pkt_build_vheader(pkt, true, true, mss)) {
            return;
        }
        net_tx_pkt_update_ip_checksums(pkt);
    } else if (l4_csum) {
        if (!net_tx_pkt_build_vheader(pkt, false, true, 0)) {
            return;
        }
        net_tx_pkt_update_ip_hdr_checksum(pkt);
    } else if (opts2 & TX2_IPV4_CS) {
        net_tx_pkt_update_ip_hdr_checksum(pkt);
    }

    net_tx_pkt_send(pkt, qemu_get_queue(s->nic));
}

/*
 * Two doorbell models share this engine:
 *  - legacy (mainline r8169): write BIT(0) to TxPoll (0x90), hardware
 *    consumes descriptors while the OWN bit is set
 *  - tail pointer (vendor/Windows drivers): write a free-running 16-bit
 *    descriptor count to SW_TAIL_PTR0 (0x2800); hardware reports its own
 *    free-running completion count via HW_CLO_PTR0 (0x2802)
 */
static void rtl8125_process_tx(RTL8125State *s, bool tail_mode)
{
    PCIDevice *d = PCI_DEVICE(s);
    uint64_t base;
    uint32_t stride;
    int budget;

    if (!(s->regs[REG_CHIPCMD] & CMD_TX_ENB)) {
        return;
    }

    base = ldq_le_p(&s->regs[REG_TXDESC_LOW]);
    if (!base) {
        return;
    }

    /*
     * MAC OCP 0xeb58 bit 0 selects the "new" 32-byte TX descriptor
     * layout (same fields, padded). Mainline r8169 clears it, Realtek's
     * vendor and Windows drivers set it.
     */
    stride = (s->mac_ocp[0xeb58 >> 1] & 0x1) ? 32 : DESC_SIZE;

    for (budget = 0; budget < TX_BUDGET_LIMIT; budget++) {
        uint64_t daddr = base + (uint64_t)s->tx_idx * stride;
        uint8_t desc[DESC_SIZE];
        uint32_t opts1, opts2, flen;
        uint64_t bufaddr;

        if (tail_mode && s->tx_clo == s->tx_tail) {
            break;
        }

        pci_dma_read(d, daddr, desc, DESC_SIZE);
        opts1 = ldl_le_p(desc);
        opts2 = ldl_le_p(desc + 4);
        bufaddr = ldq_le_p(desc + 8);

        if (!(opts1 & DESC_OWN)) {
            if (tail_mode) {
                qemu_log_mask(LOG_GUEST_ERROR,
                              "rtl8125: tx tail 0x%x ahead of last owned "
                              "descriptor (clo 0x%x)\n", s->tx_tail,
                              s->tx_clo);
            }
            break;
        }

        flen = opts1 & 0xffff;

        if (opts1 & DESC_FIRST_FRAG) {
            rtl8125_tx_pkt_reset(s);
            s->tx_in_packet = true;
            s->tx_first_opts1 = opts1;
            s->tx_first_opts2 = opts2;
        }

        if (s->tx_in_packet && !s->tx_skip && flen &&
            !net_tx_pkt_add_raw_fragment_pci(s->tx_pkt, d, bufaddr, flen)) {
            s->tx_skip = true;
        }

        /* hand the descriptor back to the driver */
        stl_le_p(desc, opts1 & ~DESC_OWN);
        pci_dma_write(d, daddr, desc, 4);

        s->tx_clo++;

        /* the ring wraps only at the descriptor carrying RingEnd */
        if (opts1 & DESC_RING_END) {
            s->tx_idx = 0;
        } else {
            s->tx_idx++;
        }

        if (opts1 & DESC_LAST_FRAG) {
            if (s->tx_in_packet && !s->tx_skip) {
                rtl8125_xmit_packet(s);
            }
            rtl8125_tx_pkt_reset(s);
            rtl8125_intr_tx(s);
        }
    }
}

/* ------------------------------------------------------------------ */
/* RX path                                                             */

static bool rtl8125_rx_filter(RTL8125State *s, const uint8_t *buf)
{
    uint32_t rxcfg = ldl_le_p(&s->regs[REG_RXCONFIG]);
    static const uint8_t bcast[6] = { 0xff, 0xff, 0xff, 0xff, 0xff, 0xff };

    if (rxcfg & RX_ACCEPT_ALLPHYS) {
        return true;
    }
    if (!memcmp(buf, bcast, 6)) {
        return rxcfg & RX_ACCEPT_BROADCAST;
    }
    if (buf[0] & 1) {
        /*
         * The driver programs a 64-bit multicast hash in MAR0, but its
         * layout depends on the CRC endianness and a swab32 of the two
         * words that is awkward to mirror exactly. Accept any multicast
         * when AcceptMulticast is set and let the guest stack re-filter;
         * over-delivery is harmless and never wrongly drops wanted frames.
         */
        return rxcfg & RX_ACCEPT_MULTICAST;
    }
    return (rxcfg & RX_ACCEPT_MYPHYS) &&
           !memcmp(buf, &s->regs[REG_MAC0], 6);
}

static bool rtl8125_can_receive(NetClientState *nc)
{
    RTL8125State *s = qemu_get_nic_opaque(nc);

    return rtl8125_link_up(s) &&
           (s->regs[REG_CHIPCMD] & CMD_RX_ENB) &&
           (ldl_le_p(&s->regs[REG_RXCONFIG]) & RX_ACCEPT_MASK);
}

static ssize_t rtl8125_receive(NetClientState *nc, const uint8_t *buf,
                               size_t size)
{
    RTL8125State *s = qemu_get_nic_opaque(nc);
    PCIDevice *d = PCI_DEVICE(s);
    uint8_t desc[32];
    uint32_t opts1, bufsize, status, stride, opts1_off, addr_off, len_mask;
    uint64_t base, daddr, bufaddr;
    bool v3;
    static const uint8_t fcs_pad[4];

    if (!rtl8125_can_receive(nc)) {
        return -1;
    }
    if (size < 14 || !rtl8125_rx_filter(s, buf)) {
        return size;
    }

    base = ldq_le_p(&s->regs[REG_RXDESC_LOW]);
    if (!base) {
        return size;
    }

    /*
     * RxConfig bit 24 selects the 32-byte V3 descriptor layout used by
     * Realtek's vendor and Windows drivers: buffer address at offset 16,
     * opts2/opts1 at offsets 24/28, FS/LS at bits 25/24, 15-bit length.
     */
    v3 = ldl_le_p(&s->regs[REG_RXCONFIG]) & RXCFG_DESC_V3;
    stride = v3 ? 32 : DESC_SIZE;
    opts1_off = v3 ? 28 : 0;
    addr_off = v3 ? 16 : 8;
    len_mask = v3 ? 0x7fff : 0x3fff;

    daddr = base + (uint64_t)s->rx_idx * stride;
    pci_dma_read(d, daddr, desc, stride);
    opts1 = ldl_le_p(desc + opts1_off);
    bufaddr = ldq_le_p(desc + addr_off);

    if (!(opts1 & DESC_OWN)) {
        /* no free descriptor: drop like real hardware */
        rtl8125_intr_rx(s, true);
        return size;
    }

    bufsize = opts1 & len_mask;
    if (size + 4 > bufsize) {
        return size;
    }

    pci_dma_write(d, bufaddr, buf, size);
    pci_dma_write(d, bufaddr + size, fcs_pad, 4);

    status = (size + 4) & len_mask;
    status |= opts1 & DESC_RING_END;
    if (v3) {
        status |= DESC_V3_FIRST_FRAG | DESC_V3_LAST_FRAG;

        /* clear RSS hash and header-split info */
        memset(desc + 8, 0, 8);
        pci_dma_write(d, daddr + 8, desc + 8, 8);
    } else {
        status |= DESC_FIRST_FRAG | DESC_LAST_FRAG;
    }

    stl_le_p(desc, 0);
    pci_dma_write(d, daddr + (v3 ? 24 : 4), desc, 4);  /* opts2 = 0 */
    stl_le_p(desc, status);
    pci_dma_write(d, daddr + opts1_off, desc, 4);

    if (opts1 & DESC_RING_END) {
        s->rx_idx = 0;
    } else {
        s->rx_idx++;
    }

    rtl8125_intr_rx(s, false);

    return size;
}

/* ------------------------------------------------------------------ */
/* Tally counters                                                      */

static void rtl8125_dump_counters(RTL8125State *s)
{
    PCIDevice *d = PCI_DEVICE(s);
    uint32_t lo = ldl_le_p(&s->regs[REG_COUNTER_LOW]);
    uint32_t hi = ldl_le_p(&s->regs[REG_COUNTER_HIGH]);
    uint64_t addr = ((uint64_t)hi << 32) | (lo & ~0xfull);
    uint8_t counters[192];

    if (!addr) {
        return;
    }
    memset(counters, 0, sizeof(counters));
    pci_dma_write(d, addr, counters, sizeof(counters));
}

/* ------------------------------------------------------------------ */
/* Soft reset                                                          */

static void rtl8125_soft_reset(RTL8125State *s)
{
    s->tx_idx = 0;
    s->rx_idx = 0;
    s->tx_tail = 0;
    s->tx_clo = 0;
    rtl8125_tx_pkt_reset(s);
    s->intr_status = 0;
    rtl8125_update_irq(s);
}

/* ------------------------------------------------------------------ */
/* MMIO                                                                */

static uint64_t rtl8125_mmio_read(void *opaque, hwaddr addr, unsigned size)
{
    RTL8125State *s = opaque;

    switch (addr) {
    case REG_CHIPCMD:
        return s->regs[REG_CHIPCMD] & ~(CMD_RESET | CMD_STOP_REQ);
    case REG_INTRMASK_8125 ... REG_INTRMASK_8125 + 3:
        return s->intr_mask >> ((addr - REG_INTRMASK_8125) * 8);
    case REG_INTRSTATUS_8125 ... REG_INTRSTATUS_8125 + 3:
        return s->intr_status >> ((addr - REG_INTRSTATUS_8125) * 8);
    case REG_PHYAR:
        return s->phyar_latch;
    case REG_CSIDR:
        return s->csidr;
    case REG_CSIAR:
        return s->csiar_latch;
    case REG_PHYSTATUS: {
        bool fdx;
        uint32_t speed, v = 0;

        if (!rtl8125_link_up(s)) {
            return 0;
        }
        speed = rtl8125_link_speed(s, &fdx);
        v = 0x02;                       /* LinkStatus */
        if (speed == 2500) {
            v |= 0x400;                 /* _2500bpsF (PHYstatus bit10) */
        } else if (speed >= 1000) {
            v |= 0x10;                  /* _1000bpsF */
        } else if (speed == 100) {
            v |= 0x08;                  /* _100bps */
        } else {
            v |= 0x04;                  /* _10bps */
        }
        if (fdx) {
            v |= 0x01;                  /* FullDup */
        }
        return v;
    }
    case REG_ERIDR:
        return s->eridr;
    case REG_ERIAR:
        return s->eriar_latch;
    case REG_EPHYAR:
        return s->ephy_latch;
    case REG_OCPDR:
        return s->mac_ocp[(s->mac_ocp_last >> 1) & 0x7fff];
    case REG_GPHY_OCP:
        return s->gphy_latch;
    case REG_MCU:
        return (s->regs[REG_MCU] | MCU_RXTX_EMPTY | MCU_LINK_LIST_RDY);
    case REG_INTRMITIGATE:
        /*
         * On RTL8125B+ the driver polls bits 0x0103 here to confirm the
         * tx/rx FIFOs have drained (rtl_rxtx_empty_cond_2).
         */
        return lduw_le_p(&s->regs[REG_INTRMITIGATE]) | 0x0103;
    case REG_MAC0 ... REG_MAC0 + 5: {
        uint64_t val = 0;
        memcpy(&val, &s->regs[addr], size);
        return le64_to_cpu(val);
    }
    default:
        break;
    }

    if (addr + size <= sizeof(s->regs)) {
        uint64_t val = 0;
        memcpy(&val, &s->regs[addr], size);
        return le64_to_cpu(val);
    }

    if (addr == REG_SW_TAIL_PTR0) {
        return s->tx_tail;
    }
    if (addr == REG_HW_CLO_PTR0) {
        return s->tx_clo;
    }

    if (addr >= REG_MAC0_BKP && addr <= REG_MAC0_BKP + 5) {
        uint8_t tmp[16] = {};
        memcpy(tmp, s->mac_bkp, 6);
        uint64_t val = 0;
        memcpy(&val, tmp + (addr - REG_MAC0_BKP), size);
        return le64_to_cpu(val);
    }

    qemu_log_mask(LOG_UNIMP,
                  "rtl8125: unhandled read  addr 0x%04" HWADDR_PRIx
                  " size %u\n", addr, size);

    return 0;
}

static void rtl8125_write_reg_bytes(RTL8125State *s, hwaddr addr,
                                    uint64_t val, unsigned size)
{
    uint64_t le = cpu_to_le64(val);

    if (addr + size <= sizeof(s->regs)) {
        memcpy(&s->regs[addr], &le, size);
    }
}

static void rtl8125_mmio_write(void *opaque, hwaddr addr, uint64_t val,
                               unsigned size)
{
    RTL8125State *s = opaque;
    uint16_t reg;

    switch (addr) {
    case REG_MAC0 ... REG_MAC0 + 5: {
        /*
         * On real RTL8125 the IDR (MAC) registers are only writable while the
         * config registers are unlocked via CFG9346 (0x50) == 0xC0; otherwise
         * the write is dropped by hardware. The Win10 default driver
         * (rt640x64.sys) pokes IDR0=0 while locked, which must NOT clobber the
         * power-on MAC -- applying it gave a zero-OUI MAC and APIPA.
         */
        bool unlocked = (s->regs[REG_CFG9346] & 0xc0) == 0xc0;
        if (unlocked) {
            rtl8125_write_reg_bytes(s, addr, val, size);
            memcpy(s->mac_bkp, &s->regs[REG_MAC0], 6);
        }
        return;
    }
    case REG_COUNTER_LOW:
        rtl8125_write_reg_bytes(s, addr, val, size);
        if (val & 0x8) {
            rtl8125_dump_counters(s);
        }
        /* dump/reset complete instantly */
        s->regs[REG_COUNTER_LOW] &= ~0x9;
        return;
    case REG_TXDESC_LOW:
    case REG_TXDESC_HIGH:
        rtl8125_write_reg_bytes(s, addr, val, size);
        s->tx_idx = 0;
        s->tx_tail = 0;
        s->tx_clo = 0;
        return;
    case REG_RXDESC_LOW:
    case REG_RXDESC_HIGH:
        rtl8125_write_reg_bytes(s, addr, val, size);
        s->rx_idx = 0;
        qemu_flush_queued_packets(qemu_get_queue(s->nic));
        return;
    case REG_CHIPCMD:
        if (val & CMD_RESET) {
            rtl8125_soft_reset(s);
        }
        s->regs[REG_CHIPCMD] = val & (CMD_RX_ENB | CMD_TX_ENB);
        if (val & CMD_RX_ENB) {
            qemu_flush_queued_packets(qemu_get_queue(s->nic));
        }
        return;
    case REG_INTRMASK_8125 ... REG_INTRMASK_8125 + 3: {
        /* Byte-accurate so 16-bit half writes (the NDIS driver writes IMR/ISR in
         * 16-bit halves) update the right bits instead of clobbering the rest. */
        uint32_t shift = (addr - REG_INTRMASK_8125) * 8;
        uint32_t wmask = (size >= 4) ? 0xffffffffu
                                     : (((1u << (size * 8)) - 1) << shift);
        s->intr_mask = (s->intr_mask & ~wmask) | ((uint32_t)(val << shift) & wmask);
        rtl8125_update_irq(s);
        return;
    }
    case REG_INTRSTATUS_8125 ... REG_INTRSTATUS_8125 + 3: {
        uint32_t shift = (addr - REG_INTRSTATUS_8125) * 8;
        uint32_t clr = (uint32_t)(val << shift);
        s->intr_status &= ~clr;
        rtl8125_update_irq(s);
        return;
    }
    case REG_TXCONFIG:
        if (size == 4) {
            uint32_t old = ldl_le_p(&s->regs[REG_TXCONFIG]);
            uint32_t keep = 0xfcf00000;
            stl_le_p(&s->regs[REG_TXCONFIG],
                     (old & keep) | ((uint32_t)val & ~keep));
        }
        return;
    case REG_RXCONFIG:
        rtl8125_write_reg_bytes(s, addr, val, size);
        qemu_log_mask(LOG_UNIMP, "rtl8125: RxConfig <= 0x%08x (desc %s)\n",
                      ldl_le_p(&s->regs[REG_RXCONFIG]),
                      (ldl_le_p(&s->regs[REG_RXCONFIG]) & RXCFG_DESC_V3) ?
                      "V3" : "V1");
        qemu_flush_queued_packets(qemu_get_queue(s->nic));
        return;
    case REG_PHYAR:
        reg = (val >> 16) & 0x1f;
        if (val & OCP_FLAG) {
            rtl8125_phy_ocp_write(s, PHY_OCP_STD_BASE + reg * 2,
                                  val & 0xffff);
            s->phyar_latch = 0;
        } else {
            s->phyar_latch = OCP_FLAG |
                rtl8125_phy_ocp_read(s, PHY_OCP_STD_BASE + reg * 2);
        }
        return;
    case REG_CSIDR:
        s->csidr = val;
        return;
    case REG_CSIAR: {
        uint32_t idx = (val & 0xfff) >> 2;
        if (val & OCP_FLAG) {
            uint32_t be = (val >> 12) & 0xf;
            uint32_t cur = s->csi[idx];
            uint32_t mask = 0;
            for (int i = 0; i < 4; i++) {
                if (be & (1 << i)) {
                    mask |= 0xffu << (i * 8);
                }
            }
            s->csi[idx] = (cur & ~mask) | (s->csidr & mask);
            s->csiar_latch = 0;
        } else {
            s->csidr = s->csi[idx];
            s->csiar_latch = OCP_FLAG;
        }
        return;
    }
    case REG_ERIDR:
        s->eridr = val;
        return;
    case REG_ERIAR: {
        uint32_t idx = (val & 0xfff) >> 2;
        if (val & OCP_FLAG) {
            uint32_t be = (val >> 12) & 0xf;
            uint32_t cur = s->eri[idx];
            uint32_t mask = 0;
            for (int i = 0; i < 4; i++) {
                if (be & (1 << i)) {
                    mask |= 0xffu << (i * 8);
                }
            }
            s->eri[idx] = (cur & ~mask) | (s->eridr & mask);
            s->eriar_latch = 0;
        } else {
            s->eridr = s->eri[idx];
            s->eriar_latch = OCP_FLAG;
        }
        return;
    }
    case REG_EPHYAR:
        reg = (val >> 16) & 0x7f;
        if (val & OCP_FLAG) {
            s->ephy[reg] = val & 0xffff;
            s->ephy_latch = 0;
        } else {
            s->ephy_latch = OCP_FLAG | s->ephy[reg];
        }
        return;
    case REG_TXPOLL_8125:
        if (val & ~0x1ull) {
            qemu_log_mask(LOG_UNIMP,
                          "rtl8125: doorbell with unknown queue bits 0x%"
                          PRIx64 "\n", val);
        }
        if (val & 0x1) {
            rtl8125_process_tx(s, false);
        }
        return;
    case REG_SW_TAIL_PTR0:
        s->tx_tail = val;
        rtl8125_process_tx(s, true);
        return;
    case REG_OCPDR:
        reg = ((val >> 16) & 0x7fff) << 1;
        if (val & OCP_FLAG) {
            s->mac_ocp[reg >> 1] = val & 0xffff;
        } else {
            s->mac_ocp_last = reg;
        }
        return;
    case REG_GPHY_OCP:
        reg = ((val >> 16) & 0x7fff) << 1;
        if (val & OCP_FLAG) {
            rtl8125_phy_ocp_write(s, reg, val & 0xffff);
            s->gphy_latch = 0;
        } else {
            s->gphy_latch = OCP_FLAG | rtl8125_phy_ocp_read(s, reg);
        }
        return;
    default:
        break;
    }

    if (addr + size > sizeof(s->regs)) {
        qemu_log_mask(LOG_UNIMP,
                      "rtl8125: unhandled write addr 0x%04" HWADDR_PRIx
                      " size %u val 0x%" PRIx64 "\n", addr, size, val);
    }

    rtl8125_write_reg_bytes(s, addr, val, size);
}

static const MemoryRegionOps rtl8125_mmio_ops = {
    .read = rtl8125_mmio_read,
    .write = rtl8125_mmio_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
    .valid = {
        .min_access_size = 1,
        .max_access_size = 4,
    },
    .impl = {
        .min_access_size = 1,
        .max_access_size = 4,
    },
};

/* ------------------------------------------------------------------ */
/* Device lifecycle                                                    */

static void rtl8125_reset(DeviceState *dev)
{
    RTL8125State *s = RTL8125(dev);
    RTL8125Class *rc = RTL8125_GET_CLASS(s);

    memset(s->regs, 0, sizeof(s->regs));
    memset(s->mac_ocp, 0, sizeof(s->mac_ocp));
    memset(s->ephy, 0, sizeof(s->ephy));
    memset(s->eri, 0, sizeof(s->eri));
    memset(s->csi, 0, sizeof(s->csi));
    rtl8125_phy_reset(s);

    s->intr_status = 0;
    s->intr_mask = 0;
    s->intr_level = false;
    s->gphy_latch = 0;
    s->ephy_latch = 0;
    s->eriar_latch = 0;
    s->csiar_latch = 0;
    s->phyar_latch = 0;
    s->eridr = 0;
    s->csidr = 0;
    s->mac_ocp_last = 0;
    s->tx_idx = 0;
    s->rx_idx = 0;
    s->tx_tail = 0;
    s->tx_clo = 0;
    rtl8125_tx_pkt_reset(s);

    stl_le_p(&s->regs[REG_TXCONFIG], rc->xid << 20);

    memcpy(&s->regs[REG_MAC0], s->conf.macaddr.a, 6);
    memcpy(s->mac_bkp, s->conf.macaddr.a, 6);
}

static void rtl8125_set_link_status(NetClientState *nc)
{
    RTL8125State *s = qemu_get_nic_opaque(nc);

    rtl8125_intr_link(s);
    if (rtl8125_link_up(s)) {
        qemu_flush_queued_packets(qemu_get_queue(s->nic));
    }
}

static NetClientInfo net_rtl8125_info = {
    .type = NET_CLIENT_DRIVER_NIC,
    .size = sizeof(NICState),
    .can_receive = rtl8125_can_receive,
    .receive = rtl8125_receive,
    .link_status_changed = rtl8125_set_link_status,
};

static void rtl8125_realize(PCIDevice *pci_dev, Error **errp)
{
    RTL8125State *s = RTL8125(pci_dev);
    DeviceState *dev = DEVICE(pci_dev);
    int ret;

    pci_dev->config[PCI_INTERRUPT_PIN] = 1;

    memory_region_init_io(&s->mmio, OBJECT(s), &rtl8125_mmio_ops, s,
                          "rtl8125-mmio", RTL8125_MMIO_SIZE);
    pci_register_bar(pci_dev, 2,
                     PCI_BASE_ADDRESS_SPACE_MEMORY |
                     PCI_BASE_ADDRESS_MEM_TYPE_64,
                     &s->mmio);

    ret = msi_init(pci_dev, 0x50, 1, true, false, NULL);
    assert(!ret || ret == -ENOTSUP);

    if (pci_is_express(pci_dev) &&
        pci_bus_is_express(pci_get_bus(pci_dev))) {
        pcie_endpoint_cap_init(pci_dev, 0x70);
    }

    qemu_macaddr_default_if_unset(&s->conf.macaddr);

    s->nic = qemu_new_nic(&net_rtl8125_info, &s->conf,
                          object_get_typename(OBJECT(pci_dev)), dev->id,
                          &dev->mem_reentrancy_guard, s);
    qemu_format_nic_info_str(qemu_get_queue(s->nic), s->conf.macaddr.a);

    net_tx_pkt_init(&s->tx_pkt, RTL8125_MAX_TX_FRAGS);
}

static void rtl8125_exit(PCIDevice *pci_dev)
{
    RTL8125State *s = RTL8125(pci_dev);

    rtl8125_tx_pkt_reset(s);
    net_tx_pkt_uninit(s->tx_pkt);
    s->tx_pkt = NULL;
    qemu_del_nic(s->nic);
}

static const VMStateDescription vmstate_rtl8125 = {
    .name = "rtl8125",
    .version_id = 2,
    .minimum_version_id = 2,
    .fields = (const VMStateField[]) {
        VMSTATE_PCI_DEVICE(parent_obj, RTL8125State),
        VMSTATE_UINT8_ARRAY(regs, RTL8125State, 256),
        VMSTATE_UINT8_ARRAY(mac_bkp, RTL8125State, 6),
        VMSTATE_UINT16_ARRAY(phy_ocp, RTL8125State, 0x8000),
        VMSTATE_UINT16_ARRAY(mac_ocp, RTL8125State, 0x8000),
        VMSTATE_UINT16_ARRAY(ephy, RTL8125State, 0x80),
        VMSTATE_UINT32_ARRAY(eri, RTL8125State, 0x400),
        VMSTATE_UINT32_ARRAY(csi, RTL8125State, 0x400),
        VMSTATE_UINT32(intr_status, RTL8125State),
        VMSTATE_UINT32(intr_mask, RTL8125State),
        VMSTATE_BOOL(intr_level, RTL8125State),
        VMSTATE_UINT32(gphy_latch, RTL8125State),
        VMSTATE_UINT32(ephy_latch, RTL8125State),
        VMSTATE_UINT32(eriar_latch, RTL8125State),
        VMSTATE_UINT32(csiar_latch, RTL8125State),
        VMSTATE_UINT32(phyar_latch, RTL8125State),
        VMSTATE_UINT32(eridr, RTL8125State),
        VMSTATE_UINT32(csidr, RTL8125State),
        VMSTATE_UINT32(mac_ocp_last, RTL8125State),
        VMSTATE_UINT32(tx_idx, RTL8125State),
        VMSTATE_UINT32(rx_idx, RTL8125State),
        VMSTATE_UINT16(tx_tail, RTL8125State),
        VMSTATE_UINT16(tx_clo, RTL8125State),
        VMSTATE_END_OF_LIST()
    }
};

static const Property rtl8125_properties[] = {
    DEFINE_NIC_PROPERTIES(RTL8125State, conf),
};

static void rtl8125_instance_init(Object *obj)
{
    RTL8125State *s = RTL8125(obj);

    device_add_bootindex_property(obj, &s->conf.bootindex,
                                  "bootindex", "/ethernet-phy@0",
                                  DEVICE(obj));
    PCI_DEVICE(obj)->cap_present |= QEMU_PCI_CAP_EXPRESS;
}

typedef struct RTL8125ChipInfo {
    const char *desc;
    uint32_t xid;
    uint8_t revision;
} RTL8125ChipInfo;

static const RTL8125ChipInfo rtl8125b_chip_info = {
    .desc = "Realtek RTL8125B 2.5GbE Controller",
    .xid = RTL8125B_XID,
    .revision = 0x05,
};

static const RTL8125ChipInfo rtl8125a_chip_info = {
    .desc = "Realtek RTL8125A 2.5GbE Controller",
    .xid = RTL8125A_XID,
    .revision = 0x01,
};

static void rtl8125_chip_class_init(ObjectClass *klass, const void *data)
{
    DeviceClass *dc = DEVICE_CLASS(klass);
    PCIDeviceClass *k = PCI_DEVICE_CLASS(klass);
    RTL8125Class *rc = RTL8125_CLASS(klass);
    const RTL8125ChipInfo *info = data;

    k->revision = info->revision;
    rc->xid = info->xid;
    dc->desc = info->desc;
}

static void rtl8125_class_init(ObjectClass *klass, const void *data)
{
    DeviceClass *dc = DEVICE_CLASS(klass);
    PCIDeviceClass *k = PCI_DEVICE_CLASS(klass);

    k->realize = rtl8125_realize;
    k->exit = rtl8125_exit;
    k->vendor_id = PCI_VENDOR_ID_REALTEK;
    k->device_id = 0x8125;
    k->subsystem_vendor_id = PCI_VENDOR_ID_REALTEK;
    k->subsystem_id = 0x8125;
    k->class_id = PCI_CLASS_NETWORK_ETHERNET;
    device_class_set_legacy_reset(dc, rtl8125_reset);
    dc->vmsd = &vmstate_rtl8125;
    device_class_set_props(dc, rtl8125_properties);
    set_bit(DEVICE_CATEGORY_NETWORK, dc->categories);

    rtl8125_chip_class_init(klass, data);
}

static const TypeInfo rtl8125_infos[] = {
    {
        .name          = TYPE_RTL8125,
        .parent        = TYPE_PCI_DEVICE,
        .instance_size = sizeof(RTL8125State),
        .class_size    = sizeof(RTL8125Class),
        .class_init    = rtl8125_class_init,
        .class_data    = &rtl8125b_chip_info,
        .instance_init = rtl8125_instance_init,
        .interfaces = (const InterfaceInfo[]) {
            { INTERFACE_PCIE_DEVICE },
            { INTERFACE_CONVENTIONAL_PCI_DEVICE },
            { },
        },
    },
    {
        .name          = "rtl8125a",
        .parent        = TYPE_RTL8125,
        .class_init    = rtl8125_chip_class_init,
        .class_data    = &rtl8125a_chip_info,
    },
};

DEFINE_TYPES(rtl8125_infos)
__RTL8125_SOURCE_EOF__
if [[ -e "$QEMU_SRC/.git" ]]; then
  git -C "$QEMU_SRC" add -f hw/net/rtl8125.c || { echo "ERROR: could not stage hw/net/rtl8125.c" >&2; exit 1; }
fi

echo "  $file_vhdx_c"
get_new_string_4
echo "QEMU v                                            -> $new_string v"
sed -i "$file_vhdx_c" -Ee "s/QEMU v/$new_string v/"

echo "  $file_vvfat_c"
get_new_string 6 3
echo "QEMU VVFAT                                        -> $new_string FAT"
sed -i "$file_vvfat_c" -Ee "s/QEMU VVFAT/$new_string FAT/"

echo "  $file_msmouse_c"
echo "QEMU Microsoft Mouse                              -> Microsoft Mouse"
sed -i "$file_msmouse_c" -Ee "s/QEMU Microsoft Mouse/Microsoft Mouse/"

echo "  $file_wctablet_c"
echo "QEMU Wacom Pen Tablet                             -> Wacom Pen Tablet"
sed -i "$file_wctablet_c" -Ee "s/QEMU Wacom Pen Tablet/Wacom Pen Tablet/"

IFS=':'
cpu_name=( $(cat /proc/cpuinfo | grep 'model name' | uniq) )
cpu_name="${cpu_name[1]}"
unset IFS

echo "  $file_vhostusergpu_c"
echo "QEMU vhost-user-gpu                               -> AMD Radeon(TM) Graphics"
sed -i "$file_vhostusergpu_c" -Ee "s/QEMU vhost-user-gpu/AMD Radeon(TM) Graphics/"

echo "  $file_amlbuild_c"
chassis_type=$(sudo dmidecode --string chassis-type)
#chassis_type="Desktop"
if [[ "$chassis_type" == "Desktop" ]]; then
  pm_type="1"
else
  pm_type="2"
fi
sed -i "$file_amlbuild_c" -e  's/build_append_int_noprefix(tbl, 0 \/\* Unspecified \*\//build_append_int_noprefix(tbl, '"$pm_type"' \/\* '"$chassis_type"' \*\//'
echo "    if (f->rev <= 4) {"
echo "        v v v v v v v v v v v v v v v v v v v v v v v v v v"
echo "        build_append_int_noprefix(tbl, 0, 1); /* Reserved */"
##sed -i "$file_amlbuild_c" -Ee "/    if \(f->rev <= 4\) \{/a\        build_append_int_noprefix(tbl, 0, 24); /* Reserved */"
get_new_string_57
echo "\"QEMU\"                                            -> \"$prefix$suffix\""
sed -i "$file_amlbuild_c" -Ee "s/\"QEMU\"/\"$prefix$suffix\"/"

get_le_hex() {
  local offset=$1
  local len=$2
  local hex=""
  for (( i=offset+len-1; i>=offset; i-- )); do
    hex+="${bytes[$i]}"
  done
  echo "$hex"
}

get_dsdt_data() {
  local hex_data=$(sudo hexdump -v -n 36 -e '1/1 "%02X "' "/sys/firmware/acpi/tables/DSDT")
  bytes=($hex_data)

  get_ascii() {
    local offset=$1
    local len=$2
    local str=""
    for (( i=offset; i<offset+len; i++ )); do
      local char
      printf -v char "\x${bytes[$i]}"
      str+="$char"
    done
    echo "$str"
  }

  dsdt_sig=$(get_ascii 0 4 "${bytes[@]}")
  dsdt_len=$(get_le_hex 4 4)
  dsdt_rev="${bytes[8]}"
  dsdt_sum="${bytes[9]}"
  dsdt_oem_id=$(get_ascii 10 6)
  dsdt_oem_table=$(get_ascii 16 8)
  dsdt_oem_rev=$(get_le_hex 24 4)
  dsdt_asl_id=$(get_ascii 28 4)
  dsdt_asl_rev=$(get_le_hex 32 4)
}

get_dsdt_data

echo "  $file_acpi_core_c"
echo "\"QEMU\0\0\0\0\1\0\"                                -> \"$dsdt_sig\0\0\0\0\" \"\x$dsdt_rev\" \"\0\""
sed -i "$file_acpi_core_c" -Ee "s/\"QEMU\\\\0\\\\0\\\\0\\\\0\\\\1\\\\0\"/\"$dsdt_sig\\\\0\\\\0\\\\0\\\\0\" \"\\\\x$dsdt_rev\" \"\\\\0\"            /"
echo "\"QEMUQEQEMUQEMU\1\0\0\0\"                          -> \"$dsdt_oem_id$dsdt_oem_table\" \"\x${dsdt_oem_rev:6:2}\" \"\x${dsdt_oem_rev:4:2}\" \"\x${dsdt_oem_rev:2:2}\" \"\x${dsdt_oem_rev:0:2}\""
sed -i "$file_acpi_core_c" -Ee "s/\"QEMUQEQEMUQEMU\\\\1\\\\0\\\\0\\\\0\"/\"$dsdt_oem_id$dsdt_oem_table\" \"\\\\x${dsdt_oem_rev:6:2}\" \"\\\\x${dsdt_oem_rev:4:2}\" \"\\\\x${dsdt_oem_rev:2:2}\" \"\\\\x${dsdt_oem_rev:0:2}\"/"
echo "\"QEMU\1\0\0\0\"                                    -> \"$dsdt_asl_id\" \"\x${dsdt_asl_rev:6:2}\" \"\x${dsdt_asl_rev:4:2}\" \"\x${dsdt_asl_rev:2:2}\" \"\x${dsdt_asl_rev:0:2}\""
sed -i "$file_acpi_core_c" -Ee "s/\"QEMU\\\\1\\\\0\\\\0\\\\0\"/\"$dsdt_asl_id\" \"\\\\x${dsdt_asl_rev:6:2}\" \"\\\\x${dsdt_asl_rev:4:2}\" \"\\\\x${dsdt_asl_rev:2:2}\" \"\\\\x${dsdt_asl_rev:0:2}\"/"
echo "case 0: /* soft power off */                      -> case 7: /* soft power off */"
echo "qemu_system_suspend_request();                    -> warn_report(\"qemu_system_suspend_request\");"
sed -i "$file_acpi_core_c" -Ee "s/case 0: \/\* soft power off \*\//case 7: \/* soft power off *\//"
sed -i "$file_acpi_core_c" -Ee "s/qemu_system_suspend_request\(\);/warn_report(\"qemu_system_suspend_request\");\n\
            \/\/qemu_system_suspend_request();/"
echo "            if (sus_typ == ar->pm1.cnt.s4_val) { /* S4 request */"
echo "            v v v v v v v v v v v v v v v v v v v v v v v v v v v"
echo "                warn_report("qapi_event_send_suspend_disk");"
sed -i "$file_acpi_core_c" -e  '/            if (sus_typ == ar->pm1.cnt.s4_val) { \/\* S4 request \*\//{n;N;d;}'
sed -i "$file_acpi_core_c" -Ee "/            if \(sus_typ == ar->pm1.cnt.s4_val\) \{ \/\* S4 request \*\//a\                warn_report(\"qapi_event_send_suspend_disk\");\n\
                \/\/qapi_event_send_suspend_disk();\n\
                \/\/qemu_system_shutdown_request(SHUTDOWN_CAUSE_GUEST_SHUTDOWN);"

echo "  $file_acpi_cpu_c"
get_new_string_57
echo "CPU Hotplug resources                             -> CPU $prefix$suffix"
sed -i "$file_acpi_cpu_c" -Ee "s/CPU Hotplug resources/CPU $prefix$suffix/"

echo "  $file_pcibridge_c"
get_new_string_4
edsm=$new_string
echo "\"EDSM                                             -> \"${edsm}"
sed -i "$file_pcibridge_c" -Ee "s/\"EDSM/\"${edsm}/"

echo "  $file_pcihp_c"
get_new_string_4
echo "PHPR                                              -> $new_string"
echo "aml_string(\"PNP0A06\")));                          -> aml_string(\"PNP0C02\")));"
sed -i "$file_pcihp_c" -Ee "s/PHPR/$new_string/"
sed -i "$file_pcihp_c" -Ee "s/aml_string\(\"PNP0A06\"\)\)\);/aml_string(\"PNP0C02\")));/"
get_new_string_57
echo "aml_string(\"PCI Hotplug resources\")));            -> aml_string(\"PCI $prefix$suffix\")));"
sed -i "$file_pcihp_c" -Ee "s/aml_string\(\"PCI Hotplug resources\"\)\)\);/aml_string(\"PCI $prefix$suffix\")));/"
sed -i "$file_pcihp_c" -e  '/        \/\* add _EJ0 to make slot hotpluggable/{n;N;N;N;N;d;}'
sed -i "$file_pcihp_c" -Ee "/        \/\* add _EJ0 to make slot hotpluggable/a\        method = aml_method(\"_RMV\", 0, AML_NOTSERIALIZED);\n\
        aml_append(method, aml_return(aml_int(0)));\n\
        aml_append(dev, method);"
path=$(head /dev/urandom | tr -dc 'AEIOU' | head -c 1)$(head /dev/urandom | tr -dc 'B-DF-HJ-NP-RTV-Z' | head -c 1)
echo "S%.02X                                            -> $path%.02X"
#sed -i "$file_pcihp_c" -Ee "s/S%.02X/$path%.02X/"
  sed -i "$file_pcihp_c" -Ee "/bool build_append_notification_callback\(Aml \*parent_scope, const PCIBus \*bus\)/istatic void get_pci_name(char *cstr, int devfn)\n\
{\n\
    int slot = PCI_SLOT(devfn);\n\
    int func = PCI_FUNC(devfn);\n\
    switch (slot) {\n\
        case 20:\n\
            if (func == 0) sprintf(cstr, \"SBUS\");\n\
            else if (func == 3) sprintf(cstr, \"LPCB\");\n\
            else sprintf(cstr, \"$path%.02X\", devfn);\n\
            break;\n\
        case 27:\n\
            if (func == 0) sprintf(cstr, \"AZAL\");\n\
            else sprintf(cstr, \"$path%.02X\", devfn);\n\
            break;\n\
        case 29:\n\
            sprintf(cstr, \"EHC%X\", func);\n\
            break;\n\
        case 31:\n\
            if (func == 2) sprintf(cstr, \"SAT%X\", func);\n\
            else sprintf(cstr, \"$path%.02X\", devfn);\n\
            break;\n\
        default:\n\
            sprintf(cstr, \"$path%.02X\", devfn);\n\
            break;\n\
    }\n}\n"
sed -i "$file_pcihp_c" -Ee "/    QLIST_FOREACH\(sec, &bus->child, sibling\) \{/{n;d;}"
sed -i "$file_pcihp_c" -Ee "/    QLIST_FOREACH\(sec, &bus->child, sibling\) \{/a\        char pci_name[5] = {0};\n\
        get_pci_name(pci_name, sec->parent_dev->devfn);\n\
        Aml *br_scope = aml_scope(\"%s\", pci_name);"
sed -i "$file_pcihp_c" -Ee "s/        aml_append\(method, aml_name\(\"\^S%.02X.PCNT\", sec->parent_dev->devfn\)\);/        char pci_name[5] = {0};\n\
        get_pci_name(pci_name, sec->parent_dev->devfn);\n\
        aml_append(method, aml_name(\"^%s.PCNT\", pci_name));/"
sed -i "$file_pcihp_c" -Ee "s/    aml_append\(if_ctx, aml_notify\(aml_name\(\"S%.02X\", devfn\), aml_arg\(1\)\)\);/    char pci_name[5] = {0};\n\
    get_pci_name(pci_name, devfn);\n\
    aml_append(if_ctx, aml_notify(aml_name(\"%s\", pci_name), aml_arg(1)));/"
sed -i "$file_pcihp_c" -Ee "/        if \(bus->devices\[devfn\]\) \{/i\        char pci_name[5] = {0};\n\
        get_pci_name(pci_name, devfn);"
sed -i "$file_pcihp_c" -Ee "/        if \(bus->devices\[devfn\]\) \{/{ n; s/            dev = aml_scope\(\"S%.02X\", devfn\);/            dev = aml_scope(\"%s\", pci_name);/ }"
sed -i "$file_pcihp_c" -Ee "/        if \(bus->devices\[devfn\]\) \{/{ n;n;n; s/            dev = aml_device\(\"S%.02X\", devfn\);/            dev = aml_device(\"%s\", pci_name);/ }"
sed -i "$file_pcihp_c" -Ee "s/        dev = aml_device\(\"S%.02X\", devfn\);/        char pci_name[5] = {0};\n\
        get_pci_name(pci_name, devfn);\n\
        dev = aml_device(\"%s\", pci_name);/"
echo "\"EDSM                                             -> \"${edsm}"
sed -i "$file_pcihp_c" -Ee "s/\"EDSM/\"${edsm}/"

echo "  $file_hdacodec_c"
echo "0x1af4                                            -> 0x10EC"
sed -i "$file_hdacodec_c" -Ee "s/0x1af4/0x10EC/"

echo "  $file_hdacodeccommon_h"
echo "((QEMU_HDA_ID_VENDOR << 16) | 0x22)               -> ((QEMU_HDA_ID_VENDOR << 16) | 0x1220)  // Realtek ALC1220 CODEC"
sed -i "$file_hdacodeccommon_h" -Ee "s/\(\(QEMU_HDA_ID_VENDOR << 16\) \| 0x22\)/((QEMU_HDA_ID_VENDOR << 16) | 0x1220)  \/\/ Realtek ALC1220 CODEC/"

echo "  $file_intelhda_c"
echo "PCI_VENDOR_ID_INTEL;                              -> 0x1022;"
echo "0x293e;                                           -> 0x1637;  // Renoir HD Audio Controller"
echo "Intel HD Audio Controller (ich9)                  -> Renoir HD Audio Controller"
sed -i "$file_intelhda_c" -Ee "s/PCI_VENDOR_ID_INTEL;/0x1022;/"
sed -i "$file_intelhda_c" -Ee "s/0x293e;/0x$hdaudio_1022;/"
sed -i "$file_intelhda_c" -Ee "s/Intel HD Audio Controller \(ich9\)/$hdaname_1022/"

echo "  $file_escc_c"
echo "QEMU Sun Mouse                                    -> Sun Mouse"
sed -i "$file_escc_c" -Ee "s/QEMU Sun Mouse/Sun Mouse/"

#echo "  $file_serialpci_c"

echo "  $file_edidgenerate_c"
get_new_string 3 0
echo "RHT                                               -> $new_string"
sed -i "$file_edidgenerate_c" -Ee "s/RHT/$new_string/"
get_new_string_57
word=$(get_random_hex 4)
week=$(shuf -i 1-52 -n 1)
year=$(shuf -i 15-35 -n 1)
echo "QEMU Monitor                                      -> $prefix$suffix"
#echo "prefx = 1280                                      -> prefx = 1024"
#echo "prefy = 800                                       -> prefy = 768"
echo "0x1234                                            -> 0x$word"
echo "edid[16] = 42                                     -> edid[16] = $week"
echo "edid[17] = 2014 - 1990                            -> edid[17] = $year"
sed -i "$file_edidgenerate_c" -Ee "s/QEMU Monitor/$prefix$suffix/"
#sed -i "$file_edidgenerate_c" -Ee "s/prefx = 1280/prefx = 1024/"
#sed -i "$file_edidgenerate_c" -Ee "s/prefy = 800/prefy = 768/"
sed -i "$file_edidgenerate_c" -Ee "s/0x1234/0x$word/"
sed -i "$file_edidgenerate_c" -Ee "s/edid\[16\] = 42/edid\[16\] = $week/"
sed -i "$file_edidgenerate_c" -Ee "s/edid\[17\] = 2014 - 1990/edid\[17\] = $year/"

get_fadt_data() {
  local hex_data=$(sudo hexdump -v -n 100 -e '1/1 "%02X "' "/sys/firmware/acpi/tables/FACP")
  bytes=($hex_data)

  fadt_plvl2_lat=$(get_le_hex 96 2)
  fadt_plvl3_lat=$(get_le_hex 98 2)
}

get_fadt_data

echo "  $file_acpibuild_c"
echo ".rev = 3,                                         -> .rev = 4,"
echo ".plvl2_lat = 0xfff                                -> .plvl2_lat = 0x$fadt_plvl2_lat"
echo ".plvl3_lat = 0xfff                                -> .plvl3_lat = 0x$fadt_plvl3_lat"
sed -i "$file_acpibuild_c" -Ee "s/.rev = 3,/.rev = 4,/"
sed -i "$file_acpibuild_c" -Ee "s/.plvl2_lat = 0xfff/.plvl2_lat = 0x$fadt_plvl2_lat/"
sed -i "$file_acpibuild_c" -Ee "s/.plvl3_lat = 0xfff/.plvl3_lat = 0x$fadt_plvl3_lat/"
echo "static void build_timr_aml(Aml *table)"
echo "^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "static void build_hpet_aml(Aml *table)"
sed -i "$file_acpibuild_c" -Ee "/static void build_hpet_aml\(Aml \*table\)/istatic void build_timr_aml(Aml *table)\n\
{\n\
    Aml *crs;\n\
    Aml *scope = aml_scope(\"_SB\");\n\
    Aml *dev = aml_device(\"TIMR\");\n\
\n\
    aml_append(dev, aml_name_decl(\"_HID\", aml_eisaid(\"PNP0100\")));\n\
\n\
    crs = aml_resource_template();\n\
    aml_append(crs, aml_io(AML_DECODE16, 0x0040, 0x0040, 0x01, 0x04));\n\
    aml_append(crs, aml_io(AML_DECODE16, 0x0050, 0x0050, 0x10, 0x04));\n\
    aml_append(crs, aml_irq_no_flags(0));\n\
    aml_append(dev, aml_name_decl(\"_CRS\", crs));\n\
\n\
    aml_append(scope, dev);\n\
    aml_append(table, scope);\n\
}\n"
echo "100000000                                         -> 41666666"
sed -i "$file_acpibuild_c" -e  '/    if_ctx = aml_if(aml_lor(aml_equal(period, zero),/{n;d;}'
sed -i "$file_acpibuild_c" -Ee "s/    if_ctx = aml_if\(aml_lor\(aml_equal\(period, zero\),/    if_ctx = aml_if(aml_equal(period, zero));/"
get_new_string 2 0
echo "\"VMBS\"                                            -> \"${new_string}BS\""
echo "\"VMBus\"                                           -> \"${new_string}BUS\""
echo "\"VMBUS\"                                           -> \"${new_string}BUS\""
sed -i "$file_acpibuild_c" -Ee "s/\"VMBS\"/\"${new_string}BS\"/"
sed -i "$file_acpibuild_c" -Ee "s/\"VMBus\"/\"${new_string}BUS\"/"
sed -i "$file_acpibuild_c" -Ee "s/\"VMBUS\"/\"${new_string}BUS\"/"
sed -i "$file_acpibuild_c" -e  '/static void build_dbg_aml(Aml \*table)/{N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;d;}'
echo "uint32_t irqs[] = {5, 10, 11};                    -> uint32_t irqs[] = {3, 5, 9};"
sed -i "$file_acpibuild_c" -Ee "s/uint32_t irqs\[\] = \{5, 10, 11\};/uint32_t irqs[] = {3, 5, 9};/"
get_new_string 3 0
prt=$new_string
get_new_string 3 0
lnk=$new_string
get_new_string 3 0
gsi=$new_string
echo "PRTP\", build_q35_routing_table(\"LNK               -> ${prt}P\", build_q35_routing_table(\"${lnk}"
echo "PRTA\", build_q35_routing_table(\"GSI               -> ${prt}A\", build_q35_routing_table(\"${gsi}"
echo "aml_return(aml_name(\"PRT                          -> aml_return(aml_name(\"${prt}"
sed -i "$file_acpibuild_c" -Ee "s/PRTP\", build_q35_routing_table\(\"LNK/${prt}P\", build_q35_routing_table(\"${lnk}/"
sed -i "$file_acpibuild_c" -Ee "s/PRTA\", build_q35_routing_table\(\"GSI/${prt}A\", build_q35_routing_table(\"${gsi}/"
sed -i "$file_acpibuild_c" -Ee "s/aml_return\(aml_name\(\"PRT/aml_return(aml_name(\"${prt}/g"
echo "LNKD\", \"LNKA\", \"LNKB\", \"LNKC                      -> ${lnk}D\", \"${lnk}A\", \"${lnk}B\", \"${lnk}C"
sed -i "$file_acpibuild_c" -Ee "s/LNKD\", \"LNKA\", \"LNKB\", \"LNKC/${lnk}D\", \"${lnk}A\", \"${lnk}B\", \"${lnk}C/"
get_new_string 4 0
iqst=$new_string
get_new_string 4 0
iqcr=$new_string
get_new_string 3 0
prr=$prr
echo "\"IQST                                              -> \"${iqst}"
echo "\"IQCR                                              -> \"${iqcr}"
echo "\"PRRI                                              -> \"${prr}I"
echo "\"PRR0                                              -> \"${prr}0"
sed -i "$file_acpibuild_c" -Ee "s/\"IQST/\"${iqst}/g"
sed -i "$file_acpibuild_c" -Ee "s/\"IQCR/\"${iqcr}/g"
sed -i "$file_acpibuild_c" -Ee "s/\"PRRI/\"${prr}I/g"
sed -i "$file_acpibuild_c" -Ee "s/\"PRR0/\"${prr}0/g"
echo "build_link_dev(\"LNK                               -> build_link_dev(\"${lnk}"
echo "build_gsi_link_dev(\"GSI                           -> build_gsi_link_dev(\"${gsi}"
echo "DRAC                                              -> MEMC"
sed -i "$file_acpibuild_c" -Ee "s/build_link_dev\(\"LNK/build_link_dev(\"${lnk}/g"
sed -i "$file_acpibuild_c" -Ee "s/build_gsi_link_dev\(\"GSI/build_gsi_link_dev(\"${gsi}/g"
sed -i "$file_acpibuild_c" -Ee "s/DRAC/MEMC/"
sed -i "$file_acpibuild_c" -e  '/build_dbg_aml(dsdt);/{d;}'
echo "aml_string(\"SMI resources\")));                    -> aml_int(1)));"
sed -i "$file_acpibuild_c" -Ee "s/aml_string\(\"SMI resources\"\)\)\);/aml_int(1)));/"
echo "    build_timr_aml(dsdt);"
echo "    ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "    if (misc->has_hpet) {"
sed -i "$file_acpibuild_c" -Ee "/    if \(misc->has_hpet\) \{/i\    build_timr_aml(dsdt);\n"
sed -i "$file_acpibuild_c" -e  '/ACPI0006/{d;}'
echo "aml_string(\"PNP0A06\")));                          -> aml_string(\"PNP0C02\")));"
echo "aml_string(\"GPE0 resources\")));                   -> aml_int(2)));"
sed -i "$file_acpibuild_c" -Ee "s/aml_string\(\"PNP0A06\"\)\)\);/aml_string(\"PNP0C02\")));/"
sed -i "$file_acpibuild_c" -Ee "s/aml_string\(\"GPE0 resources\"\)\)\);/aml_int(2)));/"
sed -i "$file_acpibuild_c" -e  '/create fw_cfg node, unconditionally/{n;N;N;N;N;d;}'
sed -i "$file_acpibuild_c" -e  '/Windows ACPI Emulated Devices Table/{n;n;n;n;n;n;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;N;d;}'
sed -i "$file_acpibuild_c" -e  '/x86ms->oem_id, x86ms->oem_table_id, &pcms->cxl_devices_state);/{n;n;N;N;d;}'
  echo "for (i = 0; i < 0x18; i++) {                      -> for (i = 0; i < 0x14; i++) {"
  sed -i "$file_acpibuild_c" -Ee "s/for \(i = 0; i < 0x18; i\+\+\) \{/for (i = 0; i < 0x14; i++) {/"
  echo "            append_q35_prt_entry(pkg, i, name);"
  echo "            v v v v v v v v v v v v v v v v v v"
  echo "    }"
  echo "    name[3] = 'A';"
  echo "    append_q35_prt_entry(pkg, 0x14, name);"
  echo "    for (i = 0x15; i < 0x18; i++) {"
  echo "        name[3] = 'E' + (i & 0x3);"
  echo "        append_q35_prt_entry(pkg, i, name);"
  sed -i "$file_acpibuild_c" -Ee "/            append_q35_prt_entry\(pkg, i, name\);/a\    }\n\
\n\
    name[3] = 'A';\n\
    append_q35_prt_entry(pkg, 0x14, name);\n\
\n\
    for (i = 0x15; i < 0x18; i++) {\n\
        name[3] = 'E' + (i & 0x3);\n\
        append_q35_prt_entry(pkg, i, name);"
echo "aml_int(0)); /* PM1a_CNT.SLP_TYP */               -> aml_int(7)); /* PM1a_CNT.SLP_TYP */"
sed -i "$file_acpibuild_c" -Ee "s/aml_int\(0\)\); \/\* PM1a_CNT.SLP_TYP \*\//aml_int(7)); \/* PM1a_CNT.SLP_TYP *\//"

echo "  $file_i386_fwcfg_c"
get_new_string_57
echo "\"QEMU\"                                            -> \"$prefix$suffix\""
sed -i "$file_i386_fwcfg_c" -Ee "s/\"QEMU\"/\"$prefix$suffix\"/"
get_new_string_4
fwcf=$new_string
echo "\"FWCF\"                                            -> \"$fwcf\""
echo "\"QEMU0002\"                                        -> \"UEFI0002\""
sed -i "$file_i386_fwcfg_c" -Ee "s/\"FWCF\"/\"$fwcf\"/"
sed -i "$file_i386_fwcfg_c" -Ee "s/\"QEMU0002\"/\"UEFI0002\"/"

echo "  $file_multiboot_c"
echo "\"qemu\"                                            -> \"Windows Boot Manager\""
sed -i "$file_multiboot_c" -Ee "s/\"qemu\"/\"Windows Boot Manager\"/"

# Do NOT disable pcms->sata_enabled on q35: PVE attaches IDE disks/CD-ROMs
# to the built-in ICH9 AHCI controller buses (ide.0/ide.1). Setting it
# false makes PVE fail with "Bus 'ide.1' not found". PVE still adds its
# own ahci device for SATA disks, so SATA keeps working either way.
echo "  $file_pc_c"
echo "pcms->smbus_enabled = true;                       -> pcms->smbus_enabled = false;"
echo "pcms->i8042_enabled = true;                       -> pcms->i8042_enabled = false;"
##sed -i "$file_pc_c" -Ee "s/pcms->smbus_enabled = true;/pcms->smbus_enabled = false;/"
##sed -i "$file_pc_c" -Ee "s/pcms->i8042_enabled = true;/pcms->i8042_enabled = false;/"

#echo "  $file_pcpiix_c"

echo "  $file_pcq35_c"
echo "Standard PC (Q35 + ICH9, 2009)                    -> ${cpu_name:1}"
sed -i "$file_pcq35_c" -Ee "s/Standard PC \(Q35 \+ ICH9, 2009\)/${cpu_name:1}/"
echo "    pc_q35_machine_options(m);"
echo "    v v v v v v v v v v v v v v v v v v v v"
echo "    m->smbios_memory_device_size = 8 * GiB;"
sed -i "$file_pcq35_c" -Ee "/    pc_q35_machine_options\(m\);/a\    m->smbios_memory_device_size = 8 * GiB;"
echo "smbios_memory_device_size = 16                    -> smbios_memory_device_size = 8"
sed -i "$file_pcq35_c" -Ee "s/smbios_memory_device_size = 16/smbios_memory_device_size = 8/"

# KVM vapic filename is intentionally left unchanged: pve-qemu-kvm already
# ships /usr/share/kvm/kvmvapic.bin. Renaming it would require adding an extra
# file to the PVE package, which this script does not do.

echo "  $file_smbusich9_c"
echo "PCI_VENDOR_ID_INTEL;                              -> 0x1022;"
echo "PCI_DEVICE_ID_INTEL_ICH9_6;                       -> 0x790B;  // FCH SMBus Controller"
sed -i "$file_smbusich9_c" -Ee "s/PCI_VENDOR_ID_INTEL;/0x1022;/"
sed -i "$file_smbusich9_c" -Ee "s/PCI_DEVICE_ID_INTEL_ICH9_6;/0x$smbus_1022;/"
get_new_string_57
echo "ICH9 SMBUS Bridge                                 -> $prefix$suffix SMBus"
sed -i "$file_smbusich9_c" -Ee "s/ICH9 SMBUS Bridge/$prefix$suffix SMBus/"

echo "  $file_atapi_c"
get_new_string_4
echo "\"QEMU\"                                            -> \"$new_string\""
sed -i "$file_atapi_c" -Ee "s/\"QEMU\"/\"$new_string\"/"
get_new_string_4
echo "QEMU DVD-ROM                                      -> $new_string DVD-ROM"
sed -i "$file_atapi_c" -Ee "s/QEMU DVD-ROM/$new_string DVD-ROM/"

echo "  $file_ide_core_c"
get_new_string_4
echo "\"QM%05d\"                                          -> \"${new_string}%05d\""
echo "QEMU DVD-ROM                                      -> $new_ide_cd_model"
echo "QEMU MICRODRIVE                                   -> $new_ide_cfata_model"
echo "QEMU HARDDISK                                     -> $new_default_model"
sed -i "$file_ide_core_c" -Ee "s/\"QM%05d\"/\"${new_string}%05d\"/"
sed -i "$file_ide_core_c" -Ee "s/QEMU DVD-ROM/$new_ide_cd_model/"
sed -i "$file_ide_core_c" -Ee "s/QEMU MICRODRIVE/$new_ide_cfata_model/"
sed -i "$file_ide_core_c" -Ee "s/QEMU HARDDISK/$new_default_model/"

echo "  $file_ich_c"
echo "PCI_VENDOR_ID_INTEL;                              -> 0x1022;"
echo "PCI_DEVICE_ID_INTEL_82801IR;                      -> 0x7901;  // FCH SATA Controller [AHCI mode]"
sed -i "$file_ich_c" -Ee "s/PCI_VENDOR_ID_INTEL;/0x1022;/"
sed -i "$file_ich_c" -Ee "s/PCI_DEVICE_ID_INTEL_82801IR;/0x$sata_1022;/"

echo "  $file_adbkbd_c"
get_new_string_57
echo "QEMU ADB Keyboard                                 -> $prefix$suffix ADB Keyboard"
sed -i "$file_adbkbd_c" -Ee "s/QEMU ADB Keyboard/$prefix$suffix ADB Keyboard/"

echo "  $file_adbmouse_c"
get_new_string_57
echo "QEMU ADB Mouse                                    -> $prefix$suffix ADB Mouse"
sed -i "$file_adbmouse_c" -Ee "s/QEMU ADB Mouse/$prefix$suffix ADB Mouse/"

#echo "  $file_ads7846_c"
#get_new_string_57
#echo "QEMU ADS7846-driven Touchscreen                  -> $prefix$suffix ADS7846-driven Touchscreen"

echo "  $file_hid_c"
get_new_string_57
echo "QEMU HID Keyboard                                 -> $prefix$suffix HID Keyboard"
echo "QEMU HID Mouse                                    -> $prefix$suffix HID Mouse"
echo "QEMU HID Tablet                                   -> $prefix$suffix HID Tablet"
sed -i "$file_hid_c" -Ee "s/QEMU HID Keyboard/$prefix$suffix HID Keyboard/"
sed -i "$file_hid_c" -Ee "s/QEMU HID Mouse/$prefix$suffix HID Mouse/"
sed -i "$file_hid_c" -Ee "s/QEMU HID Tablet/$prefix$suffix HID Tablet/"

echo "  $file_ps2_c"
get_new_string_57
echo "QEMU PS/2 Keyboard                                -> $prefix$suffix PS/2 Keyboard"
echo "QEMU PS/2 Mouse                                   -> $prefix$suffix PS/2 Mouse"
sed -i "$file_ps2_c" -Ee "s/QEMU PS\/2 Keyboard/$prefix$suffix PS\/2 Keyboard/"
sed -i "$file_ps2_c" -Ee "s/QEMU PS\/2 Mouse/$prefix$suffix PS\/2 Mouse/"

#echo "  $file_tsc2005_c"
#get_new_string_57
#echo "QEMU TSC2005-driven Touchscreen                  -> $prefix$suffix TSC2005-driven Touchscreen"

#echo "  $file_tsc210x_c"
#get_new_string_57
#echo "QEMU TSC2102-driven Touchscreen                  -> $prefix$suffix TSC2102-driven Touchscreen"
#echo "QEMU TSC2301-driven Touchscreen                  -> $prefix$suffix TSC2301-driven Touchscreen"

echo "  $file_virtioinputhid_c"
get_new_string_57
echo "QEMU Virtio Keyboard                              -> $prefix$suffix Keyboard"
echo "QEMU Virtio Mouse                                 -> $prefix$suffix Mouse"
echo "QEMU Virtio Tablet                                -> $prefix$suffix Tablet"
echo "QEMU Virtio MultiTouch                            -> $prefix$suffix MultiTouch"
sed -i "$file_virtioinputhid_c" -Ee "s/QEMU Virtio Keyboard/$prefix$suffix Keyboard/"
sed -i "$file_virtioinputhid_c" -Ee "s/QEMU Virtio Mouse/$prefix$suffix Mouse/"
sed -i "$file_virtioinputhid_c" -Ee "s/QEMU Virtio Tablet/$prefix$suffix Tablet/"
sed -i "$file_virtioinputhid_c" -Ee "s/QEMU Virtio MultiTouch/$prefix$suffix MultiTouch/"
echo "0x0627                                            -> 0x045e"
sed -i "$file_virtioinputhid_c" -Ee "s/0x0627/0x045e/"

echo "  $file_piix_c"
echo ".S08.                                             -> .${path}08."
sed -i "$file_piix_c" -Ee "s/.S08./.${path}08./"

echo "  $file_lpcich9_c"
#echo ".SF8.                                             -> .${path}F8."
#sed -i "$file_lpcich9_c" -Ee "s/.SF8./.${path}F8./"
echo ".SF8.                                             -> .LPCB."
echo "ICH9 LPC bridge                                   -> LPC Bridge"
sed -i "$file_lpcich9_c" -Ee "s/.SF8./.LPCB./"
sed -i "$file_lpcich9_c" -Ee "s/ICH9 LPC bridge/LPC Bridge/"
echo "PCI_VENDOR_ID_INTEL;                              -> 0x1022;"
echo "PCI_DEVICE_ID_INTEL_ICH9_8;                       -> 0x790E;  // FCH LPC Bridge"
sed -i "$file_lpcich9_c" -Ee "s/PCI_VENDOR_ID_INTEL;/0x1022;/"
sed -i "$file_lpcich9_c" -Ee "s/PCI_DEVICE_ID_INTEL_ICH9_8;/0x$lpc_1022;/"
echo "        if (slot == 31) ich9_cc_update_ir(lpc->irr[20], pci_get_word(lpc->chip_config + *offset));"
echo "        else"
echo "        ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "        ich9_cc_update_ir(lpc->irr[slot],"
sed -i "$file_lpcich9_c" -Ee "/        ich9_cc_update_ir\(lpc->irr\[slot\],/i\        if (slot == 31) ich9_cc_update_ir(lpc->irr[20], pci_get_word(lpc->chip_config + *offset));\n\
        else"

echo "  $file_ivshmempci_c"
echo "VENDOR_ID_IVSHMEM   PCI_VENDOR_ID_REDHAT_QUMRANET -> VENDOR_ID_IVSHMEM   0x1022"
sed -i "$file_ivshmempci_c" -Ee "s/VENDOR_ID_IVSHMEM   PCI_VENDOR_ID_REDHAT_QUMRANET/VENDOR_ID_IVSHMEM   0x1022/"
echo "DEVICE_ID_IVSHMEM   0x1110                        -> DEVICE_ID_IVSHMEM   0x$device"
sed -i "$file_ivshmempci_c" -Ee "s/DEVICE_ID_IVSHMEM   0x1110/DEVICE_ID_IVSHMEM   0x$device/"

echo "  $file_pvpanicisa_c"
echo "QEMU0001                                          -> UEFI0001"
sed -i "$file_pvpanicisa_c" -Ee "s/QEMU0001/UEFI0001/"

echo "  $file_e1000xregs_h"
echo "0x10D3                                            -> 0x10F6"
sed -i "$file_e1000xregs_h" -Ee "s/0x10D3/0x10F6/"

echo "  $file_Kconfig"
echo "config RTL8125_PCI_EXPRESS"
echo "    bool"
echo "    default y if PCI_DEVICES || PCIE_DEVICES"
echo "    depends on PCI_EXPRESS && MSI_NONBROKEN"
echo "^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "config RTL8139_PCI"
sed -i "$file_Kconfig" -Ee "/config RTL8139_PCI/iconfig RTL8125_PCI_EXPRESS\n\
    bool\n\
    default y if PCI_DEVICES || PCIE_DEVICES\n\
    depends on PCI_EXPRESS && MSI_NONBROKEN\n"

echo "  $file_mesonbuild"
echo "system_ss.add(when: 'CONFIG_RTL8125_PCI_EXPRESS', if_true: files('rtl8125.c', 'net_tx_pkt.c'))"
echo "^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "system_ss.add(when: 'CONFIG_RTL8139_PCI', if_true: files('rtl8139.c'))"
sed -i "$file_mesonbuild" -Ee "/system_ss.add\(when: 'CONFIG_RTL8139_PCI', if_true: files\('rtl8139.c'\)\)/isystem_ss.add(when: 'CONFIG_RTL8125_PCI_EXPRESS', if_true: files('rtl8125.c', 'net_tx_pkt.c'))"

echo "  $file_ctrl_c"
get_new_string_57
echo "QEMU NVMe Ctrl                                    -> $prefix$suffix NVMe Ctrl"
sed -i "$file_ctrl_c" -Ee "s/QEMU NVMe Ctrl/$prefix$suffix NVMe Ctrl/"

echo "  $file_nvram_fwcfg_c"
# fw_cfg signature camouflage. The matching OVMF is built by ovmfpatch-pve9.sh
# and must use the same `fwcfg` value from vars.sh.
signature="41204D2049202020"
echo "0x51454d5520434647ULL                             -> 0x${signature}ULL"
sed -i "$file_nvram_fwcfg_c" -Ee "s/0x51454d5520434647ULL/0x${signature}ULL/"
echo "\"QEMU\"                                            -> \"$fwcfg\""
sed -i "$file_nvram_fwcfg_c" -Ee "s/\"QEMU\"/\"$fwcfg\"/"

echo "  $file_fwcfgacpi_c"
echo "\"FWCF\"                                            -> \"$fwcf\""
echo "\"QEMU0002\"                                        -> \"UEFI0002\""
sed -i "$file_fwcfgacpi_c" -Ee "s/\"FWCF\"/\"$fwcf\"/"
sed -i "$file_fwcfgacpi_c" -Ee "s/\"QEMU0002\"/\"UEFI0002\"/"

echo "  $file_pci_c"
echo "    PCIDeviceClass *pc = PCI_DEVICE_GET_CLASS(pci_dev);"
echo "    v v v v v v v v v v v v v v v v v v v v v v v v v v"
echo "    static int index;"
echo "    if (pc->vendor_id == PCI_VENDOR_ID_REDHAT &&"
echo "        pc->device_id == PCI_DEVICE_ID_REDHAT_PCIE_RP + index)"
echo "        pc->device_id = PCI_DEVICE_ID_REDHAT_PCIE_RP + ++index;"
sed -i "$file_pci_c" -Ee "/    PCIDeviceClass \*pc = PCI_DEVICE_GET_CLASS\(pci_dev\);/a\    static int index;\n\
    if (pc->vendor_id == PCI_VENDOR_ID_REDHAT &&\n\
        pc->device_id == PCI_DEVICE_ID_REDHAT_PCIE_RP + index)\n\
        pc->device_id = PCI_DEVICE_ID_REDHAT_PCIE_RP + ++index;"

echo "  $file_gpex_c"
get_new_string_57
echo "QEMU generic PCIe host bridge                     -> $prefix$suffix PCIe host bridge"
sed -i "$file_gpex_c" -Ee "s/QEMU generic PCIe host bridge/$prefix$suffix PCIe host bridge/"

echo "  $file_mptconfig_c"
get_new_string_4
serial=$(get_random_serial 16)
echo "QEMU MPT Fusion                                   -> $new_string MPT Fusion"
echo "\"QEMU\"                                            -> \"$new_string\""
echo "0000111122223333                                  -> $serial"
sed -i "$file_mptconfig_c" -Ee "s/QEMU MPT Fusion/$new_string MPT Fusion/"
sed -i "$file_mptconfig_c" -Ee "s/\"QEMU\"/\"$new_string\"/"
sed -i "$file_mptconfig_c" -Ee "s/0000111122223333/$serial/"

echo "  $file_scsibus_c"
get_new_string_4
echo "\"QEMU    \"                                        -> \"$new_string    \""
echo "\"QEMU TARGET     \"                                -> \"$new_string TARGET     \""
sed -i "$file_scsibus_c" -Ee "s/\"QEMU    \"/\"$new_string    \"/"
sed -i "$file_scsibus_c" -Ee "s/\"QEMU TARGET     \"/\"$new_string TARGET     \"/"

echo "  $file_scsidisk_c"
get_new_string_4
echo "\"QEMU\"                                            -> \"$new_string\""
echo "\"QEMU HARDDISK\"                                   -> \"$new_string HDD\""
echo "\"QEMU CD-ROM\"                                     -> \"$new_string CD-ROM\""
sed -i "$file_scsidisk_c" -Ee "s/\"QEMU\"/\"$new_string\"/"
sed -i "$file_scsidisk_c" -Ee "s/\"QEMU HARDDISK\"/\"$new_string HDD\"/"
sed -i "$file_scsidisk_c" -Ee "s/\"QEMU CD-ROM\"/\"$new_string CD-ROM\"/"

echo "  $file_spaprvscsi_c"
get_new_string_4
nocaps=$(echo $new_string | tr '[A-Z]' '[a-z]')
echo "\"QEMU EMPTY      \"                                -> \"$new_string EMPTY      \""
echo "\"QEMU    \"                                        -> \"$new_string    \""
echo "\"qemu\"                                            -> \"$nocaps\""
sed -i "$file_spaprvscsi_c" -Ee "s/\"QEMU EMPTY      \"/\"$new_string EMPTY      \"/"
sed -i "$file_spaprvscsi_c" -Ee "s/\"QEMU    \"/\"$new_string    \"/"
sed -i "$file_spaprvscsi_c" -Ee "s/\"qemu\"/\"$nocaps\"/g"

echo "  $file_smbios"
echo "static struct {"
echo "    const char *socket_designation_l1;"
echo "    const char *socket_designation_l2;"
echo "    const char *socket_designation_l3;"
echo "} type7;"
echo "^ ^ ^ ^ ^ ^ ^ ^"
echo "struct type8_instance {"
sed -i "$file_smbios" -Ee "/struct type8_instance \{/istatic struct {\n\
    const char *socket_designation_l1;\n\
    const char *socket_designation_l2;\n\
    const char *socket_designation_l3;\n\
} type7;\n"
echo "static struct {"
echo "    const char *description;"
echo "} type26;"
echo "static struct {"
echo "    const char *description;"
echo "} type27;"
echo "static struct {"
echo "    const char *description;"
echo "} type28;"
echo "^ ^ ^ ^ ^ ^ ^ ^"
echo "static QEnumLookup type41_kind_lookup = {"
sed -i "$file_smbios" -Ee "/static QEnumLookup type41_kind_lookup = \{/istatic struct {\n\
    const char *description;\n\
} type26;\n\
\n\
static struct {\n\
    const char *description;\n\
} type27;\n\
\n\
static struct {\n\
    const char *description;\n\
} type28;\n"
echo "#define T7_BASE 0x700"
echo "#define T8_BASE 0x800"
echo "^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "#define T9_BASE 0x900"
sed -i "$file_smbios" -Ee "/#define T9_BASE 0x900/i#define T7_BASE 0x700\n\
#define T8_BASE 0x800"
echo "#define T20_BASE 0x1400"
echo "#define T26_BASE 0x1A00"
echo "#define T27_BASE 0x1B00"
echo "#define T28_BASE 0x1C00"
echo "^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "#define T32_BASE 0x2000"
sed -i "$file_smbios" -Ee "/#define T32_BASE 0x2000/i#define T20_BASE 0x1400\n\
#define T26_BASE 0x1A00\n\
#define T27_BASE 0x1B00\n\
#define T28_BASE 0x1C00"
echo "uint8_t g_type4_family;"
echo "uint8_t g_type4_upgrade;"
echo "uint16_t g_type4_base_speed;"
echo "uint16_t g_type4_max_speed;"
echo "const char *g_type4_socket;"
echo "^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "static void smbios_build_type_4_table(MachineState *ms, unsigned instance,"
sed -i "$file_smbios" -Ee "/static void smbios_build_type_4_table\(MachineState \*ms, unsigned instance,/iuint8_t g_type4_family;\n\
uint8_t g_type4_upgrade;\n\
uint16_t g_type4_base_speed;\n\
uint16_t g_type4_max_speed;\n\
const char *g_type4_socket;"
echo "    if (instance > 0)"
echo "        snprintf(sock_str, sizeof(sock_str), \"%s%2x\", type4.sock_pfx, instance + 1);"
echo "    else"
echo "        snprintf(sock_str, sizeof(sock_str), \"%s\", type4.sock_pfx);"
echo "    ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "    SMBIOS_TABLE_SET_STR(4, socket_designation_str, sock_str);"
sed -i "$file_smbios" -e  '/type4.sock_pfx, instance);/{d;}'
sed -i "$file_smbios" -Ee "/    SMBIOS_TABLE_SET_STR\(4, socket_designation_str, sock_str\);/i\    if (instance > 0)\n\
        snprintf(sock_str, sizeof(sock_str), \"%s%2x\", type4.sock_pfx, instance + 1);\n\
    else\n\
        snprintf(sock_str, sizeof(sock_str), \"%s\", type4.sock_pfx);"
sed -i "$file_smbios" -Ee "/        snprintf\(sock_str, sizeof\(sock_str\), \"%s\", type4.sock_pfx\);/a\    if (g_type4_socket && g_type4_socket[0] &&\n\
        strcmp(type4.sock_pfx, \"CPU\") == 0) {\n\
        if (instance > 0)\n\
            snprintf(sock_str, sizeof(sock_str), \"%s%2x\", g_type4_socket, instance + 1);\n\
        else\n\
            snprintf(sock_str, sizeof(sock_str), \"%s\", g_type4_socket);\n\
    }"
get_type_4_data
voltage=$(shuf -i 1300-1450 -n 1)
echo "    t->processor_family = 0xfe; /* use Processor Family 2 field */"
echo "    v v v v v v v v v v v v v v v v v v v v v v v v v v v v v v v"
echo "    if (g_type4_family > 0) t->processor_family = g_type4_family;"
sed -i "$file_smbios" -Ee "/    t->processor_family = 0xfe; \/\* use Processor Family 2 field \*\//a\    if (g_type4_family > 0) t->processor_family = g_type4_family;"
echo "t->processor_family = 0xfe;                       -> t->processor_family = 0x$t4_processor_family;"
#echo "t->voltage = 0;                                   -> t->voltage = 0x$t4_voltage;"
echo "t->voltage = 0;                                   -> t->voltage = $((128 + voltage/100));"
echo "t->external_clock = cpu_to_le16(0);               -> t->external_clock = cpu_to_le16(0x$t4_external_clock);"
echo "t->max_speed = cpu_to_le16(type4.max_speed);      -> t->max_speed = cpu_to_le16(0x$t4_max_speed); /* $((0x$t4_max_speed)) MHz */"
echo "current_speed = cpu_to_le16(type4.current_speed); -> current_speed = cpu_to_le16(0x$( printf '%04X' $((0x$t4_current_speed*2/3)) )); /* $((0x$t4_current_speed*2/3)) MHz */"
sed -i "$file_smbios" -Ee "s/t->processor_family = 0xfe;/t->processor_family = 0x$t4_processor_family;/"
#sed -i "$file_smbios" -Ee "s/t->voltage = 0;/t->voltage = 0x$t4_voltage;/"
sed -i "$file_smbios" -Ee "s/t->voltage = 0;/t->voltage = $((128 + voltage/100));/"
sed -i "$file_smbios" -Ee "s/t->external_clock = cpu_to_le16\(0\);/t->external_clock = cpu_to_le16(0x$t4_external_clock);/"
sed -i "$file_smbios" -Ee "s/t->max_speed = cpu_to_le16\(type4.max_speed\);/t->max_speed = cpu_to_le16(0x$t4_max_speed); \/\* $((0x$t4_max_speed)) MHz \*\//"
sed -i "$file_smbios" -Ee "s/current_speed = cpu_to_le16\(type4.current_speed\);/current_speed = cpu_to_le16(0x$( printf '%04X' $((0x$t4_current_speed*2/3)) )); \/\* $((0x$t4_current_speed*2/3)) MHz \*\//"
# The selected AMD CPU model carries its Ryzen base/max clock into SMBIOS.
sed -i "$file_smbios" -Ee "/t->max_speed = cpu_to_le16\(0x$t4_max_speed\);/a\    if (g_type4_max_speed > 0) t->max_speed = cpu_to_le16(g_type4_max_speed);"
sed -i "$file_smbios" -Ee "/t->current_speed = cpu_to_le16\(0x[0-9A-F]+\);/a\    if (g_type4_base_speed > 0) t->current_speed = cpu_to_le16(g_type4_base_speed);"
echo "    t->processor_upgrade = 0x01; /* Other */"
echo "    v v v v v v v v v v v v v v v v v v v v v v v v v v v v v v v v"
echo "    if (g_type4_upgrade > 0) t->processor_upgrade = g_type4_upgrade;"
sed -i "$file_smbios" -Ee "/    t->processor_upgrade = 0x01; \/\* Other \*\//a\    if (g_type4_upgrade > 0) t->processor_upgrade = g_type4_upgrade;"
echo "t->processor_upgrade = 0x01;                      -> t->processor_upgrade = 0x$t4_processor_upgrade;"
echo "l1_cache_handle = cpu_to_le16(0xFFFF)             -> l1_cache_handle = cpu_to_le16(T7_BASE + 1)"
echo "l2_cache_handle = cpu_to_le16(0xFFFF)             -> l2_cache_handle = cpu_to_le16(T7_BASE + 2)"
echo "l3_cache_handle = cpu_to_le16(0xFFFF)             -> l3_cache_handle = cpu_to_le16(T7_BASE + 3)"
echo "t->processor_characteristics = cpu_to_le16(0x02); -> t->processor_characteristics = cpu_to_le16(0x$t4_processor_characteristics);"
echo "family2 = cpu_to_le16(type4.processor_family);    -> family2 = cpu_to_le16(t->processor_family);"
sed -i "$file_smbios" -Ee "s/t->processor_upgrade = 0x01;/t->processor_upgrade = 0x$t4_processor_upgrade;/"
sed -i "$file_smbios" -Ee "s/l1_cache_handle = cpu_to_le16\(0xFFFF\)/l1_cache_handle = cpu_to_le16(T7_BASE + 1)/"
sed -i "$file_smbios" -Ee "s/l2_cache_handle = cpu_to_le16\(0xFFFF\)/l2_cache_handle = cpu_to_le16(T7_BASE + 2)/"
sed -i "$file_smbios" -Ee "s/l3_cache_handle = cpu_to_le16\(0xFFFF\)/l3_cache_handle = cpu_to_le16(T7_BASE + 3)/"
sed -i "$file_smbios" -Ee "s/t->processor_characteristics = cpu_to_le16\(0x02\);/t->processor_characteristics = cpu_to_le16(0x$t4_processor_characteristics);/"
sed -i "$file_smbios" -Ee "s/family2 = cpu_to_le16\(type4.processor_family\);/family2 = cpu_to_le16\(t->processor_family\);/"
echo "    if      (level == 0b000) SMBIOS_TABLE_SET_STR(7, socket_designation, type7.socket_designation_l1);"
echo "    else if (level == 0b001) SMBIOS_TABLE_SET_STR(7, socket_designation, type7.socket_designation_l2);"
echo "    else if (level == 0b010) SMBIOS_TABLE_SET_STR(7, socket_designation, type7.socket_designation_l3);"
echo "    SMBIOS_BUILD_TABLE_POST;"
echo "}"
echo "^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "static void smbios_build_type_8_table(void)"
sed -i "$file_smbios" -Ee "/static void smbios_build_type_8_table\(void\)/istatic void smbios_build_type_7_table(unsigned offset, uint8_t level, uint8_t system_cache_type, uint16_t installed_size, uint32_t installed_size_2)\n\
{\n\
    SMBIOS_BUILD_TABLE_PRE(7, T7_BASE + offset, true); /* required */\n\
    t->cache_configuration = 0b0000000100000000 | level; // 000000 WriteBack(01) Disabled(0) Internal(00) 0 NotSocketed(0) L1(000)\n\
    t->maximum_cache_size = installed_size;\n\
    t->installed_size = installed_size;\n\
    t->supported_sram_type = 0b0000000000100000;         // 0000000000 Synchronous(1) 00000\n\
    t->current_sram_type = 0b0000000000100000;\n\
    t->cache_speed = 0;\n\
    t->error_correction_type = 0x06;                     // Multi-bit ECC\n\
    t->system_cache_type = system_cache_type;\n\
    t->associativity = 0x06;                             // Fully Associative\n\
    t->maximum_cache_size_2 = installed_size_2;\n\
    t->installed_size_2 = installed_size_2;\n\
    if      (level == 0b000) SMBIOS_TABLE_SET_STR(7, socket_designation, type7.socket_designation_l1);\n\
    else if (level == 0b001) SMBIOS_TABLE_SET_STR(7, socket_designation, type7.socket_designation_l2);\n\
    else if (level == 0b010) SMBIOS_TABLE_SET_STR(7, socket_designation, type7.socket_designation_l3);\n\
    SMBIOS_BUILD_TABLE_POST;\n\
}\n"
echo "SMBIOS_BUILD_TABLE_PRE(8, T0_BASE                 -> SMBIOS_BUILD_TABLE_PRE(8, T8_BASE"
echo "t->segment_group_number = 0xff;                   -> t->segment_group_number = cpu_to_le16(0);"
echo "t->bus_number = 0xff;                             -> t->bus_number = 0x00;"
sed -i "$file_smbios" -Ee "s/SMBIOS_BUILD_TABLE_PRE\(8, T0_BASE/SMBIOS_BUILD_TABLE_PRE(8, T8_BASE/"
sed -i "$file_smbios" -Ee "s/t->segment_group_number = 0xff;/t->segment_group_number = cpu_to_le16(0);/"
sed -i "$file_smbios" -Ee "s/t->bus_number = 0xff;/t->bus_number = 0x00;/"
echo "            t->device_number = 0xff;"
echo "            v v v v v v v v v v v v v v v"
echo "            if (t9->current_usage == 0x04)"
echo "                t->device_number = t9->slot_id << 3;"
sed -i "$file_smbios" -Ee "/            t->device_number = 0xff;/a\            if (t9->current_usage == 0x04)\n\
                t->device_number = t9->slot_id << 3;"
echo "uint64_t start, uint64_t size)                    -> uint64_t start, uint64_t size, unsigned dimm_cnt)"
echo "partition_width = 1; /* One device per row */     -> partition_width = dimm_cnt;"
sed -i "$file_smbios" -Ee "s/uint64_t start, uint64_t size\)/uint64_t start, uint64_t size, unsigned dimm_cnt)/"
sed -i "$file_smbios" -Ee "s/partition_width = 1; \/\* One device per row \*\//partition_width = dimm_cnt;/"
rpm=$(shuf -i 1450-1850 -n 1)
temperature=$(shuf -i 350-550 -n 1)
echo "    SMBIOS_BUILD_TABLE_PRE(20, T20_BASE + instance, true); /* required */"
echo "    t->memory_device_handle = cpu_to_le16(T17_BASE + instance);"
echo "    t->memory_array_mapped_address_handle = cpu_to_le16(T19_BASE);"
echo "    SMBIOS_BUILD_TABLE_POST;"
echo "}"
echo "    SMBIOS_TABLE_SET_STR(26, description, type26.description);"
echo "    SMBIOS_BUILD_TABLE_POST;"
echo "}"
echo "    SMBIOS_TABLE_SET_STR(27, description, type27.description);"
echo "    SMBIOS_BUILD_TABLE_POST;"
echo "}"
echo "    SMBIOS_TABLE_SET_STR(28, description, type28.description);"
echo "    SMBIOS_BUILD_TABLE_POST;"
echo "}"
echo "^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "static void smbios_build_type_32_table(void)"
sed -i "$file_smbios" -Ee "/static void smbios_build_type_32_table\(void\)/istatic void smbios_build_type_20_table(unsigned instance, uint64_t size)\n\
{\n\
    uint64_t start, end, start_kb, end_kb;\n\
    SMBIOS_BUILD_TABLE_PRE(20, T20_BASE + instance, true); /* required */\n\
    start = instance * size;\n\
    end = start + size - 1;\n\
    assert(end > start);\n\
    start_kb = start / KiB;\n\
    end_kb = end / KiB;\n\
    if (start_kb < UINT32_MAX && end_kb < UINT32_MAX) {\n\
        t->starting_address = cpu_to_le32(start_kb);\n\
        t->ending_address = cpu_to_le32(end_kb);\n\
        t->extended_starting_address = t->extended_ending_address = cpu_to_le64(0);\n\
    } else {\n\
        t->starting_address = t->ending_address = cpu_to_le32(UINT32_MAX);\n\
        t->extended_starting_address = cpu_to_le64(start);\n\
        t->extended_ending_address = cpu_to_le64(end);\n\
    }\n\
    t->memory_device_handle = cpu_to_le16(T17_BASE + instance);\n\
    t->memory_array_mapped_address_handle = cpu_to_le16(T19_BASE);\n\
    t->partition_row_position = 0xFF; /* Unknown */\n\
    t->interleave_position = 0; /* Not interleaved */\n\
    t->interleaved_data_depth = 0; /* Not interleaved */\n\
    SMBIOS_BUILD_TABLE_POST;\n\
}\n"
sed -i "$file_smbios" -Ee "/static void smbios_build_type_32_table\(void\)/istatic void smbios_build_type_26_table(void)\n\
{\n\
    SMBIOS_BUILD_TABLE_PRE(26, T26_BASE, true); /* required */\n\
    t->location_and_status = 0b01100011; // OK (011) Processor (00011)\n\
    t->maximum_value = 0x8000;           // in millivolts\n\
    t->minimum_value = 0x8000;           // in millivolts\n\
    t->resolution = 10;                  // in 1/10 mV\n\
    t->tolerance = 0x8000;\n\
    t->accuracy = 0x8000;\n\
    t->oem_defined = 0;\n\
    t->nominal_value = $voltage;             // in millivolts\n\
    SMBIOS_TABLE_SET_STR(26, description, type26.description);\n\
    SMBIOS_BUILD_TABLE_POST;\n\
}\n"
sed -i "$file_smbios" -Ee "/static void smbios_build_type_32_table\(void\)/istatic void smbios_build_type_27_table(void)\n\
{\n\
    SMBIOS_BUILD_TABLE_PRE(27, T27_BASE, true); /* required */\n\
    t->temperature_probe_handle = T28_BASE;\n\
    t->device_type_and_status = 0b01100011; // OK (011) Fan (00011)\n\
    t->cooling_unit_group = 0;\n\
    t->oem_defined = 0;\n\
    t->nominal_speed = $rpm;                // in RPM\n\
    SMBIOS_TABLE_SET_STR(27, description, type27.description);\n\
    SMBIOS_BUILD_TABLE_POST;\n\
}\n"
sed -i "$file_smbios" -Ee "/static void smbios_build_type_32_table\(void\)/istatic void smbios_build_type_28_table(void)\n\
{\n\
    SMBIOS_BUILD_TABLE_PRE(28, T28_BASE, true); /* required */\n\
    t->location_and_status = 0b01100011; // OK (011) Processor (00011)\n\
    t->maximum_value = 1270;             // in 1/10 °C\n\
    t->minimum_value = -550;             // in 1/10 °C\n\
    t->resolution = 100;                 // in 1/1000 °C\n\
    t->tolerance = 0x8000;\n\
    t->accuracy = 0x8000;\n\
    t->oem_defined = 0;\n\
    t->nominal_value = $temperature;              // in 1/10 °C\n\
    SMBIOS_TABLE_SET_STR(28, description, type28.description);\n\
    SMBIOS_BUILD_TABLE_POST;\n\
}\n"
echo "char *g_type4_version;"
echo "^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "void smbios_set_defaults(const char *manufacturer, const char *product,"
sed -i "$file_smbios" -Ee "/void smbios_set_defaults\(const char \*manufacturer, const char \*product,/ichar *g_type4_version;"
echo "type4.manufacturer, manufacturer);                -> type4.manufacturer, \"Advanced Micro Devices, Inc.\");"
echo "type4.version, version);                          -> type4.version, g_type4_version);"
sed -i "$file_smbios" -Ee "s/type4.manufacturer, manufacturer\);/type4.manufacturer, \"Advanced Micro Devices, Inc.\");/"
sed -i "$file_smbios" -Ee "s/type4.version, version\);/type4.version, g_type4_version);/"
echo "    SMBIOS_SET_DEFAULT(type7.socket_designation_l1, \"L1 Cache\");"
echo "    SMBIOS_SET_DEFAULT(type7.socket_designation_l2, \"L2 Cache\");"
echo "    SMBIOS_SET_DEFAULT(type7.socket_designation_l3, \"L3 Cache\");"
echo "    ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "    SMBIOS_SET_DEFAULT(type17.loc_pfx, \"DIMM\");"
sed -i "$file_smbios" -Ee "/    SMBIOS_SET_DEFAULT\(type17.loc_pfx, \"DIMM\"\);/i\    SMBIOS_SET_DEFAULT(type7.socket_designation_l1, \"L1 Cache\");\n\
    SMBIOS_SET_DEFAULT(type7.socket_designation_l2, \"L2 Cache\");\n\
    SMBIOS_SET_DEFAULT(type7.socket_designation_l3, \"L3 Cache\");"
echo "    SMBIOS_SET_DEFAULT(type17.bank, \"BANK\");"
echo "    ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "    SMBIOS_SET_DEFAULT(type17.manufacturer, manufacturer);"
sed -i "$file_smbios" -Ee "/    SMBIOS_SET_DEFAULT\(type17.manufacturer, manufacturer\);/i\    SMBIOS_SET_DEFAULT(type17.bank, \"BANK\");"
echo "    SMBIOS_SET_DEFAULT(type17.manufacturer, manufacturer);"
echo "    v v v v v v v v v v v v v v v v v v v v v v v v v"
echo "    SMBIOS_SET_DEFAULT(type26.description, \"VPROBE0\");"
echo "    SMBIOS_SET_DEFAULT(type27.description, \"FAN0\");"
echo "    SMBIOS_SET_DEFAULT(type28.description, \"TPROBE0\");"
sed -i "$file_smbios" -Ee "/    SMBIOS_SET_DEFAULT\(type17.manufacturer, manufacturer\);/a\    SMBIOS_SET_DEFAULT(type26.description, \"VPROBE0\");\n\
    SMBIOS_SET_DEFAULT(type27.description, \"FAN0\");\n\
    SMBIOS_SET_DEFAULT(type28.description, \"TPROBE0\");"
echo "unsigned i, dimm_cnt, offset;                     -> unsigned i, dimm_cnt, slot_cnt, offset;"
sed -i "$file_smbios" -Ee "s/unsigned i, dimm_cnt, offset;/unsigned i, dimm_cnt, slot_cnt, offset;/"
echo "    smbios_build_type_7_table(0, 0b000, 0x03, 0x0080, 0x00000080); // L1 Instruction 128 KiB"
echo "    smbios_build_type_7_table(1, 0b000, 0x04, 0x0080, 0x00000080); // L1 Data        128 KiB"
echo "    smbios_build_type_7_table(2, 0b001, 0x05, 0x3000, 0x00003000); // L2 Unified      12 MiB"
echo "    smbios_build_type_7_table(3, 0b010, 0x05, 0x8400, 0x80000400); // L3 Unified      64 MiB"
echo "    ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "    smbios_build_type_8_table();"
sed -i "$file_smbios" -Ee "/    smbios_build_type_8_table\(\);/i\    smbios_build_type_7_table(0, 0b000, 0x03, 0x0080, 0x00000080); // L1 Instruction 128 KiB\n\
    smbios_build_type_7_table(1, 0b000, 0x04, 0x0080, 0x00000080); // L1 Data        128 KiB\n\
    smbios_build_type_7_table(2, 0b001, 0x05, 0x3000, 0x00003000); // L2 Unified      12 MiB\n\
    smbios_build_type_7_table(3, 0b010, 0x05, 0x8400, 0x80000400); // L3 Unified      64 MiB"
echo "               mc->smbios_memory_device_size;"
echo "    v v v v v v v v v v v v"
echo "    slot_cnt = 4;"
echo "    if (slot_cnt < dimm_cnt)"
echo "        slot_cnt = dimm_cnt;"
sed -i "$file_smbios" -Ee "/               mc->smbios_memory_device_size;/a\    slot_cnt = 4;\n\
    if (slot_cnt < dimm_cnt)\n\
        slot_cnt = dimm_cnt;"
echo "smbios_build_type_16_table(dimm_cnt)              -> smbios_build_type_16_table(slot_cnt)"
sed -i "$file_smbios" -Ee "s/smbios_build_type_16_table\(dimm_cnt\)/smbios_build_type_16_table(slot_cnt)/"
echo "    srand(time(0));"
echo "    ^ ^ ^ ^ ^ ^ ^ ^"
echo "    for (i = 0; i < dimm_cnt; i++) {"
sed -i "$file_smbios" -Ee "/    for \(i = 0; i < dimm_cnt; i\+\+\) \{/i\    srand(time(0));"
echo "    if (slot_cnt > dimm_cnt)"
echo "        for (i = dimm_cnt; i < slot_cnt; i++)"
echo "            smbios_build_type_17_table(i, 0);"
echo "    ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "    for (i = 0; i < mem_array_size; i++) {"
sed -i "$file_smbios" -Ee "/    for \(i = 0; i < mem_array_size; i\+\+\) \{/i\    if (slot_cnt > dimm_cnt)\n\
        for (i = dimm_cnt; i < slot_cnt; i++)\n\
            smbios_build_type_17_table(i, 0);\n"
echo "mem_array[i].length);                             -> mem_array[i].length, dimm_cnt);"
sed -i "$file_smbios" -Ee "s/mem_array\[i\].length\);/mem_array[i].length, dimm_cnt);/"
echo "    for (i = 0; i < dimm_cnt; i++)"
echo "        smbios_build_type_20_table(i, GET_DIMM_SZ);"
echo "    smbios_build_type_26_table();"
echo "    smbios_build_type_27_table();"
echo "    smbios_build_type_28_table();"
echo "    ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "    smbios_build_type_32_table();"
sed -i "$file_smbios" -Ee "/    smbios_build_type_32_table\(\);/i\    for (i = 0; i < dimm_cnt; i++)\n\
        smbios_build_type_20_table(i, GET_DIMM_SZ);\n\n\
    smbios_build_type_26_table();\n\
    smbios_build_type_27_table();\n\
    smbios_build_type_28_table();"
echo "bios_starting_address_segment = cpu_to_le16(0xE800) -> bios_starting_address_segment = cpu_to_le16(0xE000)"
echo "bios_rom_size = 0                                 -> bios_rom_size = 0xFF"
echo "bios_characteristics = cpu_to_le64(0x08)          -> bios_characteristics = cpu_to_le64(0x0040001330099880)"
echo "bios_characteristics_extension_bytes[0] = 0       -> bios_characteristics_extension_bytes[0] = 0x03"
echo "bios_characteristics_extension_bytes[1] = 0x14    -> bios_characteristics_extension_bytes[1] = 0x0D"
echo "feature_flags = 0x01                              -> feature_flags = 0x09"
echo "location = 0x01; /* Other */                      -> location = 0x03; /* Motherboard */"
echo "error_correction = 0x06                           -> error_correction = 0x03"
echo "    char loc_str[128];"
echo "    v v v v v v v v v v"
echo "    char bank_str[128];"
echo "    char serial_str[128];"
sed -i "$file_smbios" -Ee "/    char loc_str\[128\];/a\    char bank_str[128];\n\
    char serial_str[128];"
echo "total_width = cpu_to_le16(0xFFFF);                -> total_width = cpu_to_le16(64); /* 64-bit no ECC */"
echo "data_width = cpu_to_le16(0xFFFF);                 -> data_width = cpu_to_le16(64); /* 64-bit no ECC */"
echo "type17.loc_pfx, instance);                        -> type17.loc_pfx, instance % 2);"
sed -i "$file_smbios" -Ee "s/bios_starting_address_segment = cpu_to_le16\(0xE800\)/bios_starting_address_segment = cpu_to_le16(0xE000)/"
sed -i "$file_smbios" -Ee "s/t->bios_rom_size = 0/t->bios_rom_size = 0xFF/"
sed -i "$file_smbios" -Ee "s/bios_characteristics = cpu_to_le64\(0x08\)/bios_characteristics = cpu_to_le64(0x0040001330099880)/"
sed -i "$file_smbios" -Ee "s/bios_characteristics_extension_bytes\[0\] = 0/bios_characteristics_extension_bytes[0] = 0x03/"
sed -i "$file_smbios" -Ee "s/bios_characteristics_extension_bytes\[1\] = 0x04/bios_characteristics_extension_bytes[1] = 0x0D/"
sed -i "$file_smbios" -Ee "s/feature_flags = 0x01/feature_flags = 0x09/"
sed -i "$file_smbios" -Ee "s/location = 0x01; \/\* Other \*\//location = 0x03; \/* Motherboard *\//"
sed -i "$file_smbios" -Ee "s/error_correction = 0x06/error_correction = 0x03/"
sed -i "$file_smbios" -Ee "s/total_width = cpu_to_le16\(0xFFFF\); \/\* Unknown \*\//total_width = cpu_to_le16\(64\); \/* 64-bit no ECC *\//"
sed -i "$file_smbios" -Ee "s/data_width = cpu_to_le16\(0xFFFF\); \/\* Unknown \*\//data_width = cpu_to_le16\(64\); \/* 64-bit no ECC *\//"
sed -i "$file_smbios" -Ee "s/type17.loc_pfx, instance\);/type17.loc_pfx, instance % 2);/"
echo "    SMBIOS_TABLE_SET_STR(17, device_locator_str, loc_str);"
echo "    v v v v v v v v v v v v v v v v v v v v v v v v v v v v v v v v v v v v v"
echo "    snprintf(bank_str, sizeof(bank_str), \"%s %d\", type17.bank, instance / 2);"
sed -i "$file_smbios" -Ee "/    SMBIOS_TABLE_SET_STR\(17, device_locator_str, loc_str\);/a\    snprintf(bank_str, sizeof(bank_str), \"%s %d\", type17.bank, instance / 2);"
echo "bank_locator_str, type17.bank);                   -> bank_locator_str, bank_str);"
echo "memory_type = 0x07; /* RAM */                     -> memory_type = 0x18; /* DDR3 */"
echo "type_detail = cpu_to_le16(0x02); /* Other */      -> type_detail = cpu_to_le16(0x80); /* Synchronous */"
sed -i "$file_smbios" -Ee "s/bank_locator_str, type17.bank\);/bank_locator_str, bank_str);/"
sed -i "$file_smbios" -Ee "s/memory_type = 0x07; \/\* RAM \*\//memory_type = 0x1A; \/* DDR4 *\//"
sed -i "$file_smbios" -Ee "s/type_detail = cpu_to_le16\(0x02\); \/\* Other \*\//type_detail = cpu_to_le16\(0x80\); \/* Synchronous *\//"
echo "    SMBIOS_TABLE_SET_STR(17, manufacturer_str, type17.manufacturer);"
echo "    v v v v v v v v v v v v v v v v v v v v v v v v v v v v"
##echo "    snprintf(serial_str, 11, \"%s%d\", type17.serial, rand());"
echo "    snprintf(serial_str, 11, \"%s%d\", type17.serial, instance);"
##sed -i "$file_smbios" -Ee "/    SMBIOS_TABLE_SET_STR\(17, manufacturer_str, type17.manufacturer\);/a\    snprintf(serial_str, 11, \"%s%d\", type17.serial, rand());"
sed -i "$file_smbios" -Ee "/    SMBIOS_TABLE_SET_STR\(17, manufacturer_str, type17.manufacturer\);/a\    snprintf(serial_str, 11, \"%s%d\", type17.serial, instance);"
echo "serial_number_str, type17.serial);                -> serial_number_str, serial_str);"
echo "attributes = 0; /* Unknown */                     -> attributes = 0x01; /* Single rank */"
echo "minimum_voltage = cpu_to_le16(0); /* Unknown */   -> minimum_voltage = cpu_to_le16(1200);"
echo "maximum_voltage = cpu_to_le16(0); /* Unknown */   -> maximum_voltage = cpu_to_le16(1350);"
echo "configured_voltage = cpu_to_le16(0);              -> configured_voltage = cpu_to_le16(1200);"
sed -i "$file_smbios" -Ee "s/serial_number_str, type17.serial\);/serial_number_str, serial_str);/"
sed -i "$file_smbios" -Ee "s/attributes = 0; \/\* Unknown \*\//attributes = 0x01; \/* Single rank *\//"
sed -i "$file_smbios" -Ee "s/minimum_voltage = cpu_to_le16\(0\); \/\* Unknown \*\//minimum_voltage = cpu_to_le16\(1200\);/"
sed -i "$file_smbios" -Ee "s/maximum_voltage = cpu_to_le16\(0\); \/\* Unknown \*\//maximum_voltage = cpu_to_le16\(1350\);/"
sed -i "$file_smbios" -Ee "s/configured_voltage = cpu_to_le16\(0\); \/\* Unknown \*\//configured_voltage = cpu_to_le16\(1200\);/"
echo "        t->size = cpu_to_le16(0); /* Not installed */"
echo "        SMBIOS_BUILD_TABLE_POST;"
echo "        return;"
echo "    }"
echo "    ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "    size_mb = QEMU_ALIGN_UP(size, MiB) / MiB;"
sed -i "$file_smbios" -e  '/    SMBIOS_BUILD_TABLE_PRE(17, T17_BASE/{n;n;n;n;N;d;}'
sed -i "$file_smbios" -Ee "/    size_mb = QEMU_ALIGN_UP\(size, MiB\) \/ MiB;/i\    if (size == 0) {\n\
        t->total_width = cpu_to_le16(0xFFFF); /* Unknown */\n\
        t->data_width = cpu_to_le16(0xFFFF); /* Unknown */\n\
        t->size = cpu_to_le16(0); /* Not installed */\n\
        t->form_factor = 0x02; /* Unknown */\n\
        t->device_set = 0; /* Not in a set */\n\
        snprintf(loc_str, sizeof(loc_str), \"%s %d\", type17.loc_pfx, instance % 2);\n\
        SMBIOS_TABLE_SET_STR(17, device_locator_str, loc_str);\n\
        snprintf(bank_str, sizeof(bank_str), \"%s %d\", type17.bank, instance / 2);\n\
        SMBIOS_TABLE_SET_STR(17, bank_locator_str, bank_str);\n\
        t->memory_type = 0x02; /* Unknown */\n\
        t->type_detail = cpu_to_le16(0x04); /* Unknown */\n\
        t->speed = cpu_to_le16(0); /* Unknown */\n\
        t->manufacturer_str = 0;\n\
        t->serial_number_str = 0;\n\
        t->asset_tag_number_str = 0;\n\
        t->part_number_str = 0;\n\
        t->attributes = 0; /* Unknown */\n\
        t->extended_size = cpu_to_le32(0); /* Unknown */\n\
        t->configured_clock_speed = 0; /* Unknown */\n\
        t->minimum_voltage = cpu_to_le16(0); /* Unknown */\n\
        t->maximum_voltage = cpu_to_le16(0); /* Unknown */\n\
        t->configured_voltage = cpu_to_le16(0); /* Unknown */\n\
\n\
        SMBIOS_BUILD_TABLE_POST;\n\
        return;\n\
    }\n\
    t->total_width = cpu_to_le16(64); /* 64-bit no ECC */\n\
    t->data_width = cpu_to_le16(64); /* 64-bit no ECC */"

echo "  $file_lu_c"
get_new_string_4
echo "\"QEMU\"                                            -> \"$new_string\""
echo "\"QEMU UFS\"                                        -> \"$new_string UFS\""
sed -i "$file_lu_c" -Ee "s/\"QEMU\"/\"$new_string\"/"
sed -i "$file_lu_c" -Ee "s/\"QEMU UFS\"/\"$new_string UFS\"/"

echo "  $file_devaudio_c"
get_new_string_57
number=$(get_random_dec 10)
echo "\"QEMU\",                                           -> \"$prefix$suffix\","
echo "\"QEMU USB Audio\"                                  -> \"$prefix$suffix USB Audio\""
echo "\"1\"                                               -> \"$number\""
echo "\"Audio Configuration\"                             -> \"USB Audio Config\""
echo "\"Audio Device\"                                    -> \"USB Audio Control\""
echo "\"Audio Output Pipe\"                               -> \"USB Audio Input Terminal\""
echo "\"Audio Output Volume Control\"                     -> \"USB Audio Feature Unit\""
echo "\"Audio Output Terminal\"                           -> \"USB Audio Output Terminal\""
echo "\"Audio Output - Disabled\"                         -> \"USB Audio Null Stream\""
echo "\"Audio Output - 48 kHz Stereo\"                    -> \"USB Audio Real Stream\""
echo "QEMU USB Audio Interface                          -> $prefix$suffix USB Audio"
sed -i "$file_devaudio_c" -Ee "s/\"QEMU\",/\"$prefix$suffix\",/"
sed -i "$file_devaudio_c" -Ee "s/\"QEMU USB Audio\"/\"$prefix$suffix USB Audio\"/"
sed -i "$file_devaudio_c" -Ee "s/\"1\"/\"$number\"/"
sed -i "$file_devaudio_c" -Ee "s/\"Audio Configuration\"/\"USB Audio Config\"/"
sed -i "$file_devaudio_c" -Ee "s/\"Audio Device\"/\"USB Audio Control\"/"
sed -i "$file_devaudio_c" -Ee "s/\"Audio Output Pipe\"/\"USB Audio Input Terminal\"/"
sed -i "$file_devaudio_c" -Ee "s/\"Audio Output Volume Control\"/\"USB Audio Feature Unit\"/"
sed -i "$file_devaudio_c" -Ee "s/\"Audio Output Terminal\"/\"USB Audio Output Terminal\"/"
sed -i "$file_devaudio_c" -Ee "s/\"Audio Output - Disabled\"/\"USB Audio Null Stream\"/"
sed -i "$file_devaudio_c" -Ee "s/\"Audio Output - 48 kHz Stereo\"/\"USB Audio Real Stream\"/"
sed -i "$file_devaudio_c" -Ee "s/QEMU USB Audio Interface/$prefix$suffix USB Audio/"

echo "  $file_devhid_c"
get_new_string_57
echo "\"QEMU\"                                            -> \"$prefix$suffix\""
echo "_MOUSE]    = \"QEMU USB Mouse\"                     -> _MOUSE]    = \"$prefix$suffix USB Mouse\""
echo "_TABLET]   = \"QEMU USB Tablet\"                    -> _TABLET]   = \"$prefix$suffix USB Tablet\""
echo "_KEYBOARD] = \"QEMU USB Keyboard\"                  -> _KEYBOARD] = \"$prefix$suffix USB Keyboard\""
sed -i "$file_devhid_c" -Ee "s/\"QEMU\"/\"$prefix$suffix\"/"
sed -i "$file_devhid_c" -Ee "s/_MOUSE]    = \"QEMU USB Mouse\"/_MOUSE]    = \"$prefix$suffix USB Mouse\"/"
sed -i "$file_devhid_c" -Ee "s/_TABLET]   = \"QEMU USB Tablet\"/_TABLET]   = \"$prefix$suffix USB Tablet\"/"
sed -i "$file_devhid_c" -Ee "s/_KEYBOARD] = \"QEMU USB Keyboard\"/_KEYBOARD] = \"$prefix$suffix USB Keyboard\"/"
number=$(get_random_dec 10)
echo "\"89126\"                                           -> \"$number\""
sed -i "$file_devhid_c" -Ee "s/\"89126\"/\"$number\"/"
number=$(get_random_dec 10)
echo "\"28754\"                                           -> \"$number\""
sed -i "$file_devhid_c" -Ee "s/\"28754\"/\"$number\"/"
number=$(get_random_dec 10)
echo "\"68284\"                                           -> \"$number\""
sed -i "$file_devhid_c" -Ee "s/\"68284\"/\"$number\"/"
echo "_desc   = \"QEMU USB Tablet\"                       -> _desc   = \"$prefix$suffix USB Tablet\""
echo "_desc   = \"QEMU USB Mouse\"                        -> _desc   = \"$prefix$suffix USB Mouse\""
echo "_desc   = \"QEMU USB Keyboard\"                     -> _desc   = \"$prefix$suffix USB Keyboard\""
sed -i "$file_devhid_c" -Ee "s/_desc   = \"QEMU USB Tablet\"/_desc   = \"$prefix$suffix USB Tablet\"/"
sed -i "$file_devhid_c" -Ee "s/_desc   = \"QEMU USB Mouse\"/_desc   = \"$prefix$suffix USB Mouse\"/"
sed -i "$file_devhid_c" -Ee "s/_desc   = \"QEMU USB Keyboard\"/_desc   = \"$prefix$suffix USB Keyboard\"/"
echo "0x0627                                            -> 0x045e"
sed -i "$file_devhid_c" -Ee "s/0x0627/0x045e/"

echo "  $file_devhub_c"
get_new_string_57
number=$(get_random_dec 10)
echo "\"QEMU\"                                            -> \"$prefix$suffix\""
echo "_PRODUCT]      = \"QEMU USB Hub\"                   -> _PRODUCT]      = \"$prefix$suffix USB Hub\""
echo "\"314159\"                                          -> \"$number\""
echo "_desc   = \"QEMU USB Hub\"                          -> _desc   = \"$prefix$suffix USB Hub\""
sed -i "$file_devhub_c" -Ee "s/\"QEMU\"/\"$prefix$suffix\"/"
sed -i "$file_devhub_c" -Ee "s/_PRODUCT]      = \"QEMU USB Hub\"/_PRODUCT]      = \"$prefix$suffix USB Hub\"/"
sed -i "$file_devhub_c" -Ee "s/\"314159\"/\"$number\"/"
sed -i "$file_devhub_c" -Ee "s/_desc   = \"QEMU USB Hub\"/_desc   = \"$prefix$suffix USB Hub\"/"

echo "  $file_devmtp_c"
get_new_string_57
number=$(get_random_dec 10)
echo "MTP_MANUFACTURER  \"QEMU\"                          -> MTP_MANUFACTURER  \"$prefix$suffix\""
echo "QEMU filesharing                                  -> $prefix$suffix USB MTP"
echo "\"34617\"                                           -> \"$number\""
echo "_desc   = \"QEMU USB MTP\"                          -> _desc   = \"$prefix$suffix USB MTP\""
sed -i "$file_devmtp_c" -Ee "s/MTP_MANUFACTURER  \"QEMU\"/MTP_MANUFACTURER  \"$prefix$suffix\"/"
sed -i "$file_devmtp_c" -Ee "s/QEMU filesharing/$prefix$suffix USB MTP/"
sed -i "$file_devmtp_c" -Ee "s/\"34617\"/\"$number\"/"
sed -i "$file_devmtp_c" -Ee "s/_desc   = \"QEMU USB MTP\"/_desc   = \"$prefix$suffix USB MTP\"/"

echo "  $file_devnetwork_c"
get_new_string_4
word=$(get_random_hex 12)
number=$(get_random_dec 10)
echo "\"QEMU\"                                            -> \"$new_string\""
echo "RNDIS/QEMU USB Network Device                     -> $new_string RNDIS USB Network Adapter"
echo "\"400102030405\"                                    -> \"$word\""
echo "QEMU USB Net Data Interface                       -> USB Net Data"
echo "QEMU USB Net Control Interface                    -> USB Net Control"
echo "QEMU USB Net RNDIS Control Interface              -> USB Net RNDIS Control"
echo "QEMU USB Net CDC                                  -> USB Net CDC"
echo "QEMU USB Net Subset                               -> USB Net Subset"
echo "QEMU USB Net RNDIS                                -> USB Net RNDIS"
echo "\"1\"                                               -> \"$number\""
echo "QEMU USB RNDIS Net                                -> $new_string RNDIS USB Net"
echo "QEMU USB Network Interface                        -> $new_string RNDIS USB Network Adapter"
sed -i "$file_devnetwork_c" -Ee "s/\"QEMU\"/\"$new_string\"/"
sed -i "$file_devnetwork_c" -Ee "s/RNDIS\/QEMU USB Network Device/$new_string RNDIS USB Network Adapter/"
sed -i "$file_devnetwork_c" -Ee "s/\"400102030405\"/\"$word\"/"
sed -i "$file_devnetwork_c" -Ee "s/QEMU USB Net Data Interface/USB Net Data/"
sed -i "$file_devnetwork_c" -Ee "s/QEMU USB Net Control Interface/USB Net Control/"
sed -i "$file_devnetwork_c" -Ee "s/QEMU USB Net RNDIS Control Interface/USB Net RNDIS Control/"
sed -i "$file_devnetwork_c" -Ee "s/QEMU USB Net CDC/USB Net CDC/"
sed -i "$file_devnetwork_c" -Ee "s/QEMU USB Net Subset/USB Net Subset/"
sed -i "$file_devnetwork_c" -Ee "s/QEMU USB Net RNDIS/USB Net RNDIS/"
sed -i "$file_devnetwork_c" -Ee "s/\"1\"/\"$number\"/"
sed -i "$file_devnetwork_c" -Ee "s/QEMU USB RNDIS Net/$new_string RNDIS USB Net/"
sed -i "$file_devnetwork_c" -Ee "s/QEMU USB Network Interface/$new_string RNDIS USB Network Adapter/"

echo "  $file_devserial_c"
get_new_string_57
number=$(get_random_dec 10)
echo "\"QEMU\"                                            -> \"$prefix$suffix\""
echo "_SERIAL]  = \"QEMU USB SERIAL\"                     -> $prefix$suffix USB Serial"
echo "_BRAILLE]  = \"QEMU USB BAUM BRAILLE\"              -> $prefix$suffix USB Braille"
echo "\"1\"                                               -> \"$number\""
echo "_desc   = \"QEMU USB Serial\"                       -> _desc   = \"$prefix$suffix USB Serial\""
echo "_desc   = \"QEMU USB Braille\"                      -> _desc   = \"$prefix$suffix USB Braille\""
sed -i "$file_devserial_c" -Ee "s/\"QEMU\"/\"$prefix$suffix\"/"
sed -i "$file_devserial_c" -Ee "s/_SERIAL\]  = \"QEMU USB SERIAL\"/_SERIAL\]  = \"$prefix$suffix USB Serial\"/"
sed -i "$file_devserial_c" -Ee "s/_BRAILLE\] = \"QEMU USB BAUM BRAILLE\"/_BRAILLE\] = \"$prefix$suffix USB Braille\"/"
sed -i "$file_devserial_c" -Ee "s/\"1\"/\"$number\"/"
sed -i "$file_devserial_c" -Ee "s/_desc   = \"QEMU USB Serial\"/_desc   = \"$prefix$suffix USB Serial\"/"
sed -i "$file_devserial_c" -Ee "s/_desc   = \"QEMU USB Braille\"/_desc   = \"$prefix$suffix USB Braille\"/"

echo "  $file_devsmartcardreader_c"
get_new_string_57
number=$(get_random_dec 10)
echo "_MANUFACTURER]  = \"QEMU\"                          -> _MANUFACTURER]  = \"$prefix$suffix\""
echo "_PRODUCT]       = \"QEMU USB CCID\"                 -> _PRODUCT]       = \"$prefix$suffix USB CCID\""
echo "_SERIALNUMBER]  = \"1\"                             -> _SERIALNUMBER]  = \"$number\""
echo "_desc   = \"QEMU USB CCID\"                         -> _desc   = \"$prefix$suffix USB CCID\""
sed -i "$file_devsmartcardreader_c" -Ee "s/_MANUFACTURER]  = \"QEMU\"/_MANUFACTURER]  = \"$prefix$suffix\"/"
sed -i "$file_devsmartcardreader_c" -Ee "s/_PRODUCT]       = \"QEMU USB CCID\"/_PRODUCT]       = \"$prefix$suffix USB CCID\"/"
sed -i "$file_devsmartcardreader_c" -Ee "s/_SERIALNUMBER]  = \"1\"/_SERIALNUMBER]  = \"$number\"/"
sed -i "$file_devsmartcardreader_c" -Ee "s/_desc   = \"QEMU USB CCID\"/_desc   = \"$prefix$suffix USB CCID\"/"

echo "  $file_devstorage_c"
get_new_string_57
serial=$(get_random_serial 16)
echo "\"QEMU\",                                           -> \"$new_string\","
echo "QEMU USB HARDDRIVE                                -> $new_string USB HDD"
echo "\"1\"                                               -> \"$serial\""
echo "_desc   = \"QEMU USB MSD\"                          -> _desc   = \"$new_string USB HDD\""
sed -i "$file_devstorage_c" -Ee "s/\"QEMU\",/\"$new_string\",/"
sed -i "$file_devstorage_c" -Ee "s/QEMU USB HARDDRIVE/$new_string USB HDD/"
sed -i "$file_devstorage_c" -Ee "s/\"1\"/\"$serial\"/"
sed -i "$file_devstorage_c" -Ee "s/_desc   = \"QEMU USB MSD\"/_desc   = \"$new_string USB HDD\"/"

echo "  $file_devuas_c"
get_new_string_57
number=$(get_random_dec 10)
echo "\"QEMU\",                                           -> \"$prefix$suffix\","
echo "USB Attached SCSI HBA                             -> $prefix$suffix USB Attached SCSI HBA"
echo "\"27842\"                                           -> \"$number\""
sed -i "$file_devuas_c" -Ee "s/\"QEMU\",/\"$prefix$suffix\",/"
sed -i "$file_devuas_c" -Ee "s/USB Attached SCSI HBA/$prefix$suffix USB Attached SCSI HBA/"
sed -i "$file_devuas_c" -Ee "s/\"27842\"/\"$number\"/"

echo "  $file_devwacom_c"
number=$(get_random_dec 10)
echo "\"QEMU\"                                            -> \"Wacom\""
echo "Wacom PenPartner                                  -> Wacom PenPartner Tablet"
echo "\"1\"                                               -> \"$number\""
echo "QEMU PenPartner tablet                            -> Wacom PenPartner Tablet"
echo "_desc   = \"QEMU PenPartner Tablet\"                -> _desc   = \"Wacom PenPartner Tablet\""
echo "desc = \"QEMU PenPartner Tablet\"                   -> desc = \"Wacom PenPartner Tablet\""
sed -i "$file_devwacom_c" -Ee "s/\"QEMU\"/\"Wacom\"/"
sed -i "$file_devwacom_c" -Ee "s/Wacom PenPartner/Wacom PenPartner Tablet/"
sed -i "$file_devwacom_c" -Ee "s/\"1\"/\"$number\"/"
sed -i "$file_devwacom_c" -Ee "s/QEMU PenPartner tablet/Wacom PenPartner Tablet/"
sed -i "$file_devwacom_c" -Ee "s/_desc   = \"QEMU PenPartner Tablet\"/_desc   = \"Wacom PenPartner Tablet\"/"
sed -i "$file_devwacom_c" -Ee "s/desc = \"QEMU PenPartner Tablet\"/desc = \"Wacom PenPartner Tablet\"/"

#echo "  $file_hcduhci_c"

#echo "  $file_hcdehcipci_c"

echo "  $file_u2f_c"
get_new_string_57
number=$(get_random_dec 10)
echo "\"QEMU\",                                           -> \"$prefix$suffix\","
echo "\"U2F USB key\"                                     -> \"$prefix$suffix U2F USB key\""
echo "\"0\"                                               -> \"$number\""
echo "_desc   = \"QEMU U2F USB key\"                      -> _desc   = \"$prefix$suffix U2F USB key\""
echo "desc           = \"QEMU U2F key\"                   -> desc           = \"$prefix$suffix U2F USB key\""
sed -i "$file_u2f_c" -Ee "s/\"QEMU\",/\"$prefix$suffix\",/"
sed -i "$file_u2f_c" -Ee "s/\"U2F USB key\"/\"$prefix$suffix U2F USB key\"/"
sed -i "$file_u2f_c" -Ee "s/\"0\"/\"$number\"/"
sed -i "$file_u2f_c" -Ee "s/_desc   = \"QEMU U2F USB key\"/_desc   = \"$prefix$suffix U2F USB key\"/"
sed -i "$file_u2f_c" -Ee "s/desc           = \"QEMU U2F key\"/desc           = \"$prefix$suffix U2F USB key\"/"

echo "  $file_u2femulated_c"
get_new_string_57
echo "desc = \"QEMU U2F emulated key\"                    -> desc = \"$prefix$suffix U2F emulated key\""
sed -i "$file_u2femulated_c" -Ee "s/desc = \"QEMU U2F emulated key\"/desc = \"$prefix$suffix U2F emulated key\"/"

echo "  $file_u2fpassthru_c"
get_new_string_57
echo "desc = \"QEMU U2F passthrough key\"                 -> desc = \"$prefix$suffix U2F passthrough key\""
sed -i "$file_u2fpassthru_c" -Ee "s/desc = \"QEMU U2F passthrough key\"/desc = \"$prefix$suffix U2F passthrough key\"/"

echo "  $file_amlbuild_h"
echo "APPNAME6 \"BOCHS \"                                 -> APPNAME6 \"$dsdt_oem_id\""
echo "APPNAME8 \"BXPC    \"                               -> APPNAME8 \"$dsdt_oem_table\""
sed -i "$file_amlbuild_h" -Ee "s/APPNAME6 \"BOCHS \"/APPNAME6 \"$dsdt_oem_id\"/"
sed -i "$file_amlbuild_h" -Ee "s/APPNAME8 \"BXPC    \"/APPNAME8 \"$dsdt_oem_table\"/"

echo "  $file_pchotplug_h"
echo "ICH9_CPU_HOTPLUG_IO_BASE 0x0CD8                   -> ICH9_CPU_HOTPLUG_IO_BASE 0x$( printf '%X' $cpu )"
sed -i "$file_pchotplug_h" -Ee "s/ICH9_CPU_HOTPLUG_IO_BASE 0x0CD8/ICH9_CPU_HOTPLUG_IO_BASE 0x$( printf '%X' $cpu )/"

echo "  $file_smbios_h"
echo "/* SMBIOS type 7 - Cache Information */"
echo "struct smbios_type_7 {"
echo "} QEMU_PACKED;"
echo "^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "/* SMBIOS type 8 - Port Connector Information */"
sed -i "$file_smbios_h" -Ee "/\/\* SMBIOS type 8 - Port Connector Information \*\//i/* SMBIOS type 7 - Cache Information */\n\
struct smbios_type_7 {\n\
    struct smbios_structure_header header;\n\
    uint8_t socket_designation;\n\
    uint16_t cache_configuration;\n\
    uint16_t maximum_cache_size;\n\
    uint16_t installed_size;\n\
    uint16_t supported_sram_type;\n\
    uint16_t current_sram_type;\n\
    uint8_t cache_speed;\n\
    uint8_t error_correction_type;\n\
    uint8_t system_cache_type;\n\
    uint8_t associativity;\n\
    uint32_t maximum_cache_size_2;\n\
    uint32_t installed_size_2;\n\
} QEMU_PACKED;\n"
echo "/* SMBIOS type 20 - Memory Device Mapped Address */"
echo "struct smbios_type_20 {"
echo "} QEMU_PACKED;"
echo "/* SMBIOS type 26 - Voltage Probe */"
echo "struct smbios_type_26 {"
echo "} QEMU_PACKED;"
echo "/* SMBIOS type 27 - Cooling Device */"
echo "struct smbios_type_27 {"
echo "} QEMU_PACKED;"
echo "/* SMBIOS type 28 - Temperature Probe */"
echo "struct smbios_type_28 {"
echo "} QEMU_PACKED;"
echo "^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "/* SMBIOS type 32 - System Boot Information */"
sed -i "$file_smbios_h" -Ee "/\/\* SMBIOS type 32 - System Boot Information \*\//i/* SMBIOS type 20 - Memory Device Mapped Address */\n\
struct smbios_type_20 {\n\
    struct smbios_structure_header header;\n\
    uint32_t starting_address;\n\
    uint32_t ending_address;\n\
    uint16_t memory_device_handle;\n\
    uint16_t memory_array_mapped_address_handle;\n\
    uint8_t partition_row_position;\n\
    uint8_t interleave_position;\n\
    uint8_t interleaved_data_depth;\n\
    uint64_t extended_starting_address;\n\
    uint64_t extended_ending_address;\n\
} QEMU_PACKED;\n\
\n\
/* SMBIOS type 26 - Voltage Probe */\n\
struct smbios_type_26 {\n\
    struct smbios_structure_header header;\n\
    uint8_t description;\n\
    uint8_t location_and_status;\n\
    uint16_t maximum_value;\n\
    uint16_t minimum_value;\n\
    uint16_t resolution;\n\
    uint16_t tolerance;\n\
    uint16_t accuracy;\n\
    uint32_t oem_defined;\n\
    uint16_t nominal_value;\n\
} QEMU_PACKED;\n\
\n\
/* SMBIOS type 27 - Cooling Device */\n\
struct smbios_type_27 {\n\
    struct smbios_structure_header header;\n\
    uint16_t temperature_probe_handle;\n\
    uint8_t device_type_and_status;\n\
    uint8_t cooling_unit_group;\n\
    uint32_t oem_defined;\n\
    uint16_t nominal_speed;\n\
    uint8_t description;\n\
} QEMU_PACKED;\n\
\n\
/* SMBIOS type 28 - Temperature Probe */\n\
struct smbios_type_28 {\n\
    struct smbios_structure_header header;\n\
    uint8_t description;\n\
    uint8_t location_and_status;\n\
    uint16_t maximum_value;\n\
    uint16_t minimum_value;\n\
    uint16_t resolution;\n\
    uint16_t tolerance;\n\
    uint16_t accuracy;\n\
    uint32_t oem_defined;\n\
    uint16_t nominal_value;\n\
} QEMU_PACKED;\n"

echo "  $file_x86_h"
echo "((1<<5) | (1<<9) | (1<<10) | (1<<11))             -> (1<<9)"
sed -i "$file_x86_h" -Ee "s/\(\(1<<5\) \| \(1<<9\) \| \(1<<10\) \| \(1<<11\)\)/(1<<9)/"

echo "  $file_pci_h"
  echo "QEMU               0x1234                         -> QEMU               0x1022"
  echo "VMWARE             0x15ad                         -> VMWARE             0x1022"
  echo "REDHAT             0x1b36                         -> REDHAT             0x1022"
  echo "PCIE_RP     0x000c                                -> PCIE_RP     0x1448  // Renoir Device 24: Function 0"
  echo "XHCI        0x000d                                -> XHCI        0x7914  // FCH USB XHCI Controller"
  echo "PCIE_BRIDGE 0x000e                                -> PCIE_BRIDGE 0x1633  // Renoir PCIe GPP Bridge"
  sed -i "$file_pci_h" -Ee "s/QEMU               0x1234/QEMU               0x1022/"
  sed -i "$file_pci_h" -Ee "s/VMWARE             0x15ad/VMWARE             0x1022/"
  sed -i "$file_pci_h" -Ee "s/REDHAT             0x1b36/REDHAT             0x1022/"
  sed -i "$file_pci_h" -Ee "s/PCIE_RP     0x000c/PCIE_RP     0x$rootport_1022/"
  sed -i "$file_pci_h" -Ee "s/XHCI        0x000d/XHCI        0x$( printf '%X' $((xhci)) )/"
  sed -i "$file_pci_h" -Ee "s/PCIE_BRIDGE 0x000e/PCIE_BRIDGE 0x$hostbridge_1022/"
echo "0x1111                                            -> 0x$device"
sed -i "$file_pci_h" -Ee "s/0x1111/0x$device/"

# Standard VirtIO IDs are REQUIRED for viogpudo / vioscsi / viostor.
# Keep vendor/subvendor 0x1af4 and VIRTIO_10_BASE 0x1040. Do not spoof these IDs.
echo "  $file_pci_h"
echo "VirtIO IDs: keeping stock vendor/subvendor 0x1af4 and VIRTIO_10_BASE 0x1040"

echo "  $file_pciids_h"
echo "PCI_DEVICE_ID_INTEL_P35_MCH      0x29c0           -> PCI_DEVICE_ID_INTEL_P35_MCH      0x$pcibridge_1022"
sed -i "$file_pciids_h" -Ee "s/PCI_DEVICE_ID_INTEL_P35_MCH      0x29c0/PCI_DEVICE_ID_INTEL_P35_MCH      0x$pcibridge_1022/"
echo "VMWARE             0x15ad                         -> VMWARE             0x1022"
sed -i "$file_pciids_h" -Ee "s/VMWARE             0x15ad/VMWARE             0x1022/"

echo "  $file_ich9_h"
echo "ICH9_LPC_DEV                            31        -> ICH9_LPC_DEV                            20"
echo "ICH9_LPC_FUNC                           0         -> ICH9_LPC_FUNC                           3"
echo "ICH9_SMB_DEV                            31        -> ICH9_SMB_DEV                            20"
echo "ICH9_SMB_FUNC                           3         -> ICH9_SMB_FUNC                           0"
sed -i "$file_ich9_h" -Ee "s/ICH9_LPC_DEV                            31/ICH9_LPC_DEV                            20/"
sed -i "$file_ich9_h" -Ee "s/ICH9_LPC_FUNC                           0/ICH9_LPC_FUNC                           3/"
sed -i "$file_ich9_h" -Ee "s/ICH9_SMB_DEV                            31/ICH9_SMB_DEV                            20/"
sed -i "$file_ich9_h" -Ee "s/ICH9_SMB_FUNC                           3/ICH9_SMB_FUNC                           0/"
# Move the built-in SATA function to device 20 too. Otherwise device 31 has
# only function 2 and firmware will not scan it (function 0 is absent), so
# the built-in AHCI BARs stay unmapped and PVE IDE devices are invisible.
echo "ICH9_SATA1_DEV                          31 -> ICH9_SATA1_DEV                          20"
echo "ICH9_SATA1_FUNC                         2 -> ICH9_SATA1_FUNC                         1"
sed -i "$file_ich9_h" -Ee "s/ICH9_SATA1_DEV                          31/ICH9_SATA1_DEV                          20/"
sed -i "$file_ich9_h" -Ee "s/ICH9_SATA1_FUNC                         2/ICH9_SATA1_FUNC                         1/"

echo "  $file_qemufwcfg_h"
echo "QEMU0002                                          -> UEFI0002"
echo "0x51454d5520434647ULL                             -> 0x${signature}ULL"
sed -i "$file_qemufwcfg_h" -Ee "s/QEMU0002/UEFI0002/"
sed -i "$file_qemufwcfg_h" -Ee "s/0x51454d5520434647ULL/0x${signature}ULL/"

echo "  $file_optionrom_h"
echo "0x51454d5520434647ULL                             -> 0x${signature}ULL"
sed -i "$file_optionrom_h" -Ee "s/0x51454d5520434647ULL/0x${signature}ULL/"

#echo "  $file_configvgaqxl"
#  echo "CONFIG_VGA_VID=0x1b36                             -> CONFIG_VGA_VID=0x1022"
#  sed -i "$file_configvgaqxl" -Ee "s/CONFIG_VGA_VID=0x1b36/CONFIG_VGA_VID=0x1022/"

echo "  $file_makefile"
echo "808610d3                                          -> 808610F6"
echo "DID := 10d3                                       -> DID := 10F6"
sed -i "$file_makefile" -Ee "s/808610d3/808610F6/"
sed -i "$file_makefile" -Ee "s/DID := 10d3/DID := 10F6/"

echo "  $file_cpu_c"
echo "typedef struct X86CPUDefinition {"
echo "    v v v v v v v v v v"
echo "    uint8_t t4_family;"
echo "    uint8_t t4_upgrade;"
echo "    uint16_t t4_base_speed;"
echo "    uint16_t t4_max_speed;"
echo "    const char *t4_socket;"
sed -i "$file_cpu_c" -Ee "/typedef struct X86CPUDefinition \{/a\    uint8_t t4_family;\n\
    uint8_t t4_upgrade;\n\
    uint16_t t4_base_speed;\n\
    uint16_t t4_max_speed;\n\
    const char *t4_socket;"
echo "extern uint8_t g_type4_family;"
echo "extern uint8_t g_type4_upgrade;"
echo "extern uint16_t g_type4_base_speed;"
echo "extern uint16_t g_type4_max_speed;"
echo "extern char *g_type4_version;"
echo "extern const char *g_type4_socket;"
echo "^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "static void x86_cpu_load_model(X86CPU *cpu, const X86CPUModel *model)"
sed -i "$file_cpu_c" -Ee "/static void x86_cpu_load_model\(X86CPU \*cpu, const X86CPUModel \*model\)/iextern uint8_t g_type4_family;\n\
extern uint8_t g_type4_upgrade;\n\
extern uint16_t g_type4_base_speed;\n\
extern uint16_t g_type4_max_speed;\n\
extern char *g_type4_version;\n\
extern const char *g_type4_socket;"
echo "    g_type4_family = def->t4_family;"
echo "    g_type4_upgrade = def->t4_upgrade;"
echo "    g_type4_base_speed = def->t4_base_speed;"
echo "    g_type4_max_speed = def->t4_max_speed;"
echo "    g_type4_version = malloc(strlen(def->model_id) + 1);"
echo "    strcpy(g_type4_version, def->model_id);"
echo "    g_type4_socket = def->t4_socket;"
echo "    ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "    object_property_set_str(OBJECT(cpu), \"model-id\", def->model_id,"
sed -i "$file_cpu_c" -Ee "/    object_property_set_str\(OBJECT\(cpu\), \"model-id\", def->model_id,/i\    g_type4_family = def->t4_family;\n\
    g_type4_upgrade = def->t4_upgrade;\n\
    g_type4_base_speed = def->t4_base_speed;\n\
    g_type4_max_speed = def->t4_max_speed;\n\
    g_type4_version = malloc(strlen(def->model_id) + 1);\n\
    strcpy(g_type4_version, def->model_id);\n\
    g_type4_socket = def->t4_socket;"
echo "\"QEMU Virtual CPU version \"                       -> \"AMD CPU version \""
echo "\"Common KVM processor\"                            -> \"Common AMD processor\""
echo "\"Common 32-bit KVM processor\"                     -> \"Common 32-bit AMD processor\""
echo "\"QEMU TCG CPU version \"                           -> \"AMD CPU version \""
sed -i "$file_cpu_c" -Ee "s/\"QEMU Virtual CPU version \"/\"AMD CPU version \"/"
sed -i "$file_cpu_c" -Ee "s/\"Common KVM processor\"/\"Common AMD processor\"/"
sed -i "$file_cpu_c" -Ee "s/\"Common 32-bit KVM processor\"/\"Common 32-bit AMD processor\"/"
sed -i "$file_cpu_c" -Ee "s/\"QEMU TCG CPU version \"/\"AMD CPU version \"/"
for amd_qemu_model in EPYC EPYC-Rome EPYC-Milan EPYC-Genoa EPYC-Turin; do
  amd_row="$(select_amd_cpu "$amd_qemu_model")"
  IFS='|' read -r amd_brand amd_family amd_model amd_stepping amd_base amd_max amd_smbios amd_socket amd_upgrade _ <<< "$amd_row"
  echo "        .name = \"${amd_qemu_model}\","
  echo "        $amd_qemu_model -> $amd_brand (family=$amd_family model=$amd_model stepping=$amd_stepping, ${amd_base}/${amd_max} MHz, $amd_socket)"
  sed -i "$file_cpu_c" -E \
    -e "/        \.name = \"${amd_qemu_model}\",/,/^    },$/ s/^        \.family = [0-9]+,/        .family = ${amd_family},/" \
    -e "/        \.name = \"${amd_qemu_model}\",/,/^    },$/ s/^        \.model = [0-9]+,/        .model = ${amd_model},/" \
    -e "/        \.name = \"${amd_qemu_model}\",/,/^    },$/ s/^        \.stepping = [0-9]+,/        .stepping = ${amd_stepping},/" \
    -e "/        \.name = \"${amd_qemu_model}\",$/a\        .t4_family = 0x${amd_smbios},\n        .t4_upgrade = 0x${amd_upgrade},\n        .t4_base_speed = ${amd_base},\n        .t4_max_speed = ${amd_max},\n        .t4_socket = \"${amd_socket}\","
  case "$amd_qemu_model" in
    EPYC)
      sed -i "$file_cpu_c" -Ee "s/AMD EPYC Processor \(with IBPB\)/${amd_brand}/"
      sed -i "$file_cpu_c" -Ee "s/AMD EPYC-v4 Processor/${amd_brand}/"
      sed -i "$file_cpu_c" -Ee "s/AMD EPYC-v5 Processor/${amd_brand}/"
      sed -i "$file_cpu_c" -Ee "s/AMD EPYC Processor/${amd_brand}/"
      ;;
    EPYC-Rome)
      sed -i "$file_cpu_c" -Ee "s/AMD EPYC-Rome Processor/${amd_brand}/"
      ;;
    EPYC-Milan)
      sed -i "$file_cpu_c" -Ee "s/AMD EPYC-Milan Processor/${amd_brand}/"
      ;;
    EPYC-Genoa)
      sed -i "$file_cpu_c" -Ee "s/AMD EPYC-Genoa Processor/${amd_brand}/"
      ;;
    EPYC-Turin)
      sed -i "$file_cpu_c" -Ee "s/AMD EPYC-Turin Processor/${amd_brand}/"
      ;;
  esac
done
echo "        *eax = env->features[FEAT_6_EAX];"
echo "        v v v v v v v v v v v v v v v v v"
echo "        if (kvm_enabled()) {"
echo "            *ebx = kvm_arch_get_supported_cpuid(kvm_state, 6, 0, R_EBX);"
echo "            *ecx = kvm_arch_get_supported_cpuid(kvm_state, 6, 0, R_ECX);"
echo "            *edx = kvm_arch_get_supported_cpuid(kvm_state, 6, 0, R_EDX);"
echo "        } else { *ebx = *ecx = *edx = 0; }"
sed -i "$file_cpu_c" -Ee "/        \*eax = env->features\[FEAT_6_EAX\];/{n;N;N;d;}"
sed -i "$file_cpu_c" -Ee "/        \*eax = env->features\[FEAT_6_EAX\];/a\        if (kvm_enabled()) {\n\
            *ebx = kvm_arch_get_supported_cpuid(kvm_state, 6, 0, R_EBX);\n\
            *ecx = kvm_arch_get_supported_cpuid(kvm_state, 6, 0, R_ECX);\n\
            *edx = kvm_arch_get_supported_cpuid(kvm_state, 6, 0, R_EDX);\n\
        } else { *ebx = *ecx = *edx = 0; }"
echo "    DEFINE_PROP_BOOL(\"kvm-pv-enforce-cpuid\", X86CPU, kvm_pv_enforce_cpuid,"
echo "    v v v v v v v v v v v v"
echo "                     true),"
sed -i "$file_cpu_c" -Ee "/    DEFINE_PROP_BOOL\(\"kvm-pv-enforce-cpuid\", X86CPU, kvm_pv_enforce_cpuid,/{n;d;}"
sed -i "$file_cpu_c" -Ee "/    DEFINE_PROP_BOOL\(\"kvm-pv-enforce-cpuid\", X86CPU, kvm_pv_enforce_cpuid,/a\                     true),"
echo "X86CPU, expose_kvm, true),                        -> X86CPU, expose_kvm, false),"
sed -i "$file_cpu_c" -Ee "s/X86CPU, expose_kvm, true\),/X86CPU, expose_kvm, false),/"
echo "x-hv-max-vps default -1                        -> 2048"
# QEMU reports -1 ("no specific limit") in Hyper-V CPUID leaf 0x40000005 EAX.
# Some VM detectors treat that as a hypervisor indicator; a finite limit avoids it.
sed -i "$file_cpu_c" -Ee "s/DEFINE_PROP_INT32\(\"x-hv-max-vps\", X86CPU, hv_max_vps, -1\)/DEFINE_PROP_INT32(\"x-hv-max-vps\", X86CPU, hv_max_vps, 2048)/"

echo "  $file_cpu_h"
mce_count=$(ls /sys/devices/system/machinecheck/machinecheck0/bank* | wc -l)
echo "MCE_BANKS_DEF   10                                -> MCE_BANKS_DEF   $mce_count"
sed -i "$file_cpu_h" -Ee "s/MCE_BANKS_DEF   10/MCE_BANKS_DEF   $mce_count/"

echo "  $file_kvm_c"
echo "\"Microsoft VS\"                                    -> 0"
sed -i "$file_kvm_c" -Ee "s/\"Microsoft VS\"/\"\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\"/"
echo "\"VS#1\0\0\0\0\0\0\0\0\"                            -> 0"
sed -i "$file_kvm_c" -Ee "s/\"VS#1\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\"/\"\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\"/"
echo "\"XenVMMXenVMM\"                                    -> 0"
sed -i "$file_kvm_c" -Ee "s/\"XenVMMXenVMM\"/\"\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\\\\0\"/"
echo "KVMKVMKVM\0\0\0                                   -> AuthenticAMD"
sed -i "$file_kvm_c" -Ee "s/KVMKVMKVM\\\\0\\\\0\\\\0/AuthenticAMD/"
echo "disable KVM_X86_QUIRK_FIX_HYPERCALL_INSN (hypercall-patching quirk)"
# A mismatched VMCALL/VMMCALL hypercall should raise #UD like on bare metal.
# KVM's quirk tries to patch the guest instruction and can turn the #UD into a
# page fault, which exposes the hypervisor (VMAware KVM_INTERCEPTION).
sed -i "$file_kvm_c" -Ee "/^    first = false;$/i\    if (kvm_check_extension(s, KVM_CAP_DISABLE_QUIRKS2) &\n\
        KVM_X86_QUIRK_FIX_HYPERCALL_INSN) {\n\
        ret = kvm_vm_enable_cap(s, KVM_CAP_DISABLE_QUIRKS2, 0,\n\
                                KVM_X86_QUIRK_FIX_HYPERCALL_INSN);\n\
        if (ret < 0) {\n\
            error_report(\"failed to disable KVM_X86_QUIRK_FIX_HYPERCALL_INSN\");\n\
            return ret;\n\
        }\n\
    }\n"

echo "  $file_kvmcpu_c"
echo "\"kvmclock\", \"on\"                                  -> \"kvmclock\", \"off\""
echo "\"kvm-nopiodelay\", \"on\"                            -> \"kvm-nopiodelay\", \"off\""
echo "\"kvm-asyncpf\", \"on\"                               -> \"kvm-asyncpf\", \"off\""
echo "\"kvm-steal-time\", \"on\"                            -> \"kvm-steal-time\", \"off\""
echo "\"kvm-pv-eoi\", \"on\"                                -> \"kvm-pv-eoi\", \"off\""
echo "\"kvmclock-stable-bit\", \"on\"                       -> \"kvmclock-stable-bit\", \"off\""
sed -i "$file_kvmcpu_c" -Ee "s/\"kvmclock\", \"on\"/\"kvmclock\", \"off\"/"
sed -i "$file_kvmcpu_c" -Ee "s/\"kvm-nopiodelay\", \"on\"/\"kvm-nopiodelay\", \"off\"/"
sed -i "$file_kvmcpu_c" -Ee "s/\"kvm-asyncpf\", \"on\"/\"kvm-asyncpf\", \"off\"/"
sed -i "$file_kvmcpu_c" -Ee "s/\"kvm-steal-time\", \"on\"/\"kvm-steal-time\", \"off\"/"
sed -i "$file_kvmcpu_c" -Ee "s/\"kvm-pv-eoi\", \"on\"/\"kvm-pv-eoi\", \"off\"/"
sed -i "$file_kvmcpu_c" -Ee "s/\"kvmclock-stable-bit\", \"on\"/\"kvmclock-stable-bit\", \"off\"/"


# Use the host's SMT bit width so guest APIC IDs resemble the physical machine.
# However, some AMD hosts (and hosts with SMT disabled) report a CPUID.0x0B SMT
# width of 0. Using that unmodified makes guest APIC IDs collide when the guest
# has threads_per_core > 1 ("kvm: CPU[2] with APIC ID 1 exists"). Never go below
# the width required by the guest topology.
echo "  $file_topology_h"
echo "    uint32_t eax, ebx, ecx, edx;"
echo "    unsigned guest_width = apicid_bitwidth_for_count(topo_info->threads_per_core);"
echo "    asm volatile(\"cpuid\""
echo "    : \"=a\"(eax), \"=b\"(ebx), \"=c\"(ecx), \"=d\"(edx)"
echo "    : \"a\"(0x0B), \"c\"(0x00)"
echo "    : \"memory\""
echo "    );"
echo "    if ((eax & 0x1F) > guest_width) {"
echo "        return eax & 0x1F;"
echo "    }"
echo "    ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^ ^"
echo "    return apicid_bitwidth_for_count(topo_info->threads_per_core);"
  sed -i "$file_topology_h" -Ee "/    return apicid_bitwidth_for_count\(topo_info->threads_per_core\);/i\    uint32_t eax, ebx, ecx, edx;\n\
    unsigned guest_width = apicid_bitwidth_for_count(topo_info->threads_per_core);\n\
    asm volatile(\"cpuid\"\n\
    : \"=a\"(eax), \"=b\"(ebx), \"=c\"(ecx), \"=d\"(edx)\n\
    : \"a\"(0x0B), \"c\"(0x00)\n\
    : \"memory\"\n\
    );\n\
    if ((eax & 0x1F) > guest_width) {\n\
        return eax & 0x1F;\n\
    }"

cd "$QEMU_SRC" || exit 1

brand="${SEDPATCH_BRAND:-ASUS}" #这里修改品牌
echo "开始sed工作"
sed -i 's/QEMU v" QEMU_VERSION/'${brand}' v" QEMU_VERSION/g' block/vhdx.c
sed -i 's/QEMU VVFAT", 10/'${brand}' VVFAT", 10/g' block/vvfat.c
sed -i 's/QEMU Microsoft Mouse/'${brand}' Microsoft Mouse/g' chardev/msmouse.c
sed -i 's/QEMU Wacom Pen Tablet/'${brand}' Wacom Pen Tablet/g' chardev/wctablet.c
sed -i 's/QEMU vhost-user-gpu/'${brand}' vhost-user-gpu/g' contrib/vhost-user-gpu/vhost-user-gpu.c
sed -i 's/desc->oem_id/ACPI_BUILD_APPNAME6/g' hw/acpi/aml-build.c
sed -i 's/desc->oem_table_id/ACPI_BUILD_APPNAME8/g' hw/acpi/aml-build.c
sed -i 's/array, ACPI_BUILD_APPNAME8/array, "PTL "/g' hw/acpi/aml-build.c
sed -i 's/"QEMU/"AMD/g' hw/acpi/aml-build.c

grep "do this once" hw/acpi/vmgenid.c >/dev/null
if [ $? -eq 0 ]; then
	echo "hw/acpi/vmgenid.c 文件只能处理一次！以前已经处理，本次不执行！"
else
	sed -i 's/    Aml \*ssdt/       \/\/FUCK YOU~~~\n       return;\/\/do this once\n    Aml \*ssdt/g' hw/acpi/vmgenid.c
	echo "hw/acpi/vmgenid.c 文件处理完成（第一次处理，只处理一次）"
fi
sed -i 's/"QEMUQEQEMUQEMU/"ASUSASASUSASUS/g' hw/acpi/core.c
sed -i 's/"QEMU/"'${brand}'/g' hw/acpi/core.c
sed -i "s/QEMU 'SBSA Reference' ARM Virtual Machine/"${brand}" 'SBSA Reference' ARM Real Machine/g" hw/arm/sbsa-ref.c
sed -i 's/QEMU Sun Mouse/'${brand}' Sun Mouse/g' hw/char/escc.c
sed -i 's/info->vendor = "RHT"/info->vendor = "DEL"/g' hw/display/edid-generate.c
sed -i 's/QEMU Monitor/'${brand}' Monitor/g' hw/display/edid-generate.c
sed -i 's/uint16_t model_nr = 0x1234;/uint16_t model_nr = 0xA05F;/g' hw/display/edid-generate.c

grep "do this once" hw/i386/acpi-build.c >/dev/null
if [ $? -eq 0 ]; then
	echo "hw/i386/acpi-build.c 文件只能处理一次！以前已经处理，本次不执行！"
else
	sed -i '/static void build_dbg_aml(Aml \*table)/,/ /s/{/{\n     return;\/\/do this once/g' hw/i386/acpi-build.c
	sed -i '/create fw_cfg node/,/}/s/}/}*\//g' hw/i386/acpi-build.c
	sed -i '/create fw_cfg node/,/}/s/{/\/*{/g' hw/i386/acpi-build.c
	echo "hw/i386/acpi-build.c 文件处理完成（第一次处理，只处理一次）"
fi
sed -i 's/"QEMU/"'${brand}'/g' hw/i386/fw_cfg.c
sed -i 's/"QEMU Virtual CPU/"CPU/g' hw/i386/pc.c
sed -i 's/"QEMU/"'${brand}'/g' hw/i386/pc_piix.c
sed -i 's/Standard PC (i440FX + PIIX, 1996)/'${brand}' M4A88TD-Mi440fx/g' hw/i386/pc_piix.c
sed -i 's/"QEMU/"'${brand}'/g' hw/i386/pc_q35.c
sed -i 's/Standard PC (Q35 + ICH9, 2009)/'${brand}' M4A88TD-Mq35/g' hw/i386/pc_q35.c
sed -i 's/mc->name, pcmc->smbios_legacy_mode,/"'${brand}'-PC", pcmc->smbios_legacy_mode,/g' hw/i386/pc_q35.c
sed -i 's/"QEMU/"'${brand}'/g' hw/ide/atapi.c
sed -i 's/"QEMU/"'${brand}'/g' hw/ide/core.c
sed -i 's/qemu_hw_version()/s->drive_serial_str/g' hw/ide/core.c
sed -i 's/0x09, 0x03, 0x00, 0x64, 0x64, 0x01, 0x00/0x09, 0x03, 0x00, 0x64, 0x64, 0x9a, 0x02/g' hw/ide/core.c  #ide sata 通电时间power on hours改为666小时 0x029a
sed -i 's/0x0c, 0x03, 0x00, 0x64, 0x64, 0x00, 0x00/0x0c, 0x03, 0x00, 0x64, 0x64, 0x9a, 0x02/g' hw/ide/core.c  #ide sata 通电次数power cycle count改为666次 0x029a
sed -i 's/"QEMU/"'${brand}'/g' hw/input/adb-kbd.c
sed -i 's/"QEMU/"'${brand}'/g' hw/input/adb-mouse.c
sed -i 's/"QEMU/"'${brand}'/g' hw/input/hid.c
sed -i 's/"QEMU/"'${brand}'/g' hw/input/ps2.c
sed -i 's/"QEMU Virtio/"'${brand}'/g' hw/input/virtio-input-hid.c
sed -i 's/QEMU M68K Virtual Machine/'${brand}' M68K Real Machine/g' hw/m68k/virt.c
sed -i 's/"QEMU/"'${brand}'/g' hw/misc/pvpanic-isa.c
sed -i 's/"QEMU/"'${brand}'/g' hw/nvme/ctrl.c
sed -i 's/0x51454d5520434647ULL/0x51434f4d20434647ULL/g' hw/nvram/fw_cfg.c
sed -i 's/"QEMU/"'${brand}'/g' hw/nvram/fw_cfg-acpi.c
sed -i 's/"QEMU/"'${brand}'/g' hw/pci-host/gpex.c
sed -i 's/"QEMU/"'${brand}'/g' hw/ppc/prep.c
sed -i 's/"QEMU/"'${brand}'/g' hw/ppc/e500plat.c
sed -i 's/qemu-e500/asus-e500/g' hw/ppc/e500plat.c
sed -i 's/"QEMU Virtual/"'${brand}'/g' hw/riscv/virt.c
sed -i 's/"KVM Virtual/"'${brand}'/g' hw/riscv/virt.c
sed -i 's/"QEMU/"'${brand}'/g' hw/riscv/virt.c
sed -i 's/s16s8s16s16s16/s11s4s51s41s91/g' hw/scsi/mptconfig.c
sed -i 's/QEMU MPT Fusion/'${brand}' MPT Fusion/g' hw/scsi/mptconfig.c
sed -i 's/"QEMU"/"'${brand}'"/g' hw/scsi/mptconfig.c
sed -i 's/0000111122223333/1145141919810000/g' hw/scsi/mptconfig.c
sed -i 's/"QEMU/"'${brand}'/g' hw/scsi/scsi-bus.c
sed -i 's/qemu_hw_version()/"666"/g' hw/scsi/scsi-bus.c #scsi bus version 4字符大小
sed -i 's/"QEMU/"'${brand}'/g' hw/scsi/megasas.c
sed -i 's/"QEMU/"'${brand}'/g' hw/scsi/scsi-disk.c
sed -i 's/qemu_hw_version()/"666"/g' hw/scsi/scsi-disk.c #scsi 固件version 5字符大小
sed -i 's/"QEMU/"'${brand}'/g' hw/scsi/spapr_vscsi.c
sed -i 's/"QEMU/"'${brand}'/g' hw/sd/sd.c
sed -i 's/"QEMU/"'${brand}'/g' hw/ufs/lu.c
sed -i 's/"QEMU/"'${brand}'/g' hw/usb/dev-audio.c
sed -i 's/"QEMU/"'Logitech'/g' hw/usb/dev-hid.c
sed -i 's/"QEMU/"'Logitech'/g' hw/usb/dev-hub.c
sed -i 's/314159/114514/g' hw/usb/dev-hub.c
sed -i 's/"QEMU/"'${brand}'/g' hw/usb/dev-mtp.c
sed -i 's/"QEMU/"'${brand}'/g' hw/usb/dev-network.c
sed -i 's/"RNDIS\/QEMU/"RNDIS\/'${brand}'/g' hw/usb/dev-network.c
sed -i 's/400102030405/400114514405/g' hw/usb/dev-network.c
sed -i 's/s->vendorid = 0x1234/s->vendorid = 0x1002/g' hw/usb/dev-network.c
sed -i 's/"QEMU/"'${brand}'/g' hw/usb/dev-serial.c
sed -i 's/"QEMU/"'${brand}'/g' hw/usb/dev-smartcard-reader.c
sed -i 's/"QEMU/"'${brand}'/g' hw/usb/dev-storage.c
sed -i 's/"QEMU/"'${brand}'/g' hw/usb/dev-uas.c
sed -i 's/27842/33121/g' hw/usb/dev-uas.c
sed -i 's/"QEMU/"'${brand}'/g' hw/usb/dev-wacom.c
sed -i 's/"QEMU/"'${brand}'/g' hw/usb/u2f-emulated.c
sed -i 's/"QEMU/"'${brand}'/g' hw/usb/u2f-passthru.c
sed -i 's/"QEMU/"'${brand}'/g' hw/usb/u2f.c
sed -i 's/"BOCHS/"AMD  /g' include/hw/acpi/aml-build.h
sed -i 's/"BXPC/"AMI /g' include/hw/acpi/aml-build.h
sed -i 's/"QEMU0002/"UEFI0002/g' include/standard-headers/linux/qemu_fw_cfg.h
sed -i 's/0x51454d5520434647ULL/0x51434f4d20434647ULL/g' include/standard-headers/linux/qemu_fw_cfg.h
sed -i 's/"QEMU/"'${brand}'/g' migration/migration.c
sed -i 's/"QEMU/"'${brand}'/g' migration/rdma.c
sed -i 's/0x51454d5520434647ULL/0x51434f4d20434647ULL/g' pc-bios/optionrom/optionrom.h
sed -i 's/"QEMU/"'${brand}'/g' pc-bios/s390-ccw/virtio-scsi.h
sed -i 's/"QEMU/"'${brand}'/g' roms/seabios-hppa/src/fw/ssdt-misc.dsl
sed -i 's/KVMKVMKVM\\0\\0\\0/\\1\\0\\0\\0\\0\\0\\0\\0\\0\\0\\0\\0/g' target/i386/kvm/kvm.c
sed -i 's/QEMUQEMUQEMUQEMU/ASUSASUSASUSASUS/g' target/s390x/tcg/misc_helper.c
sed -i 's/"QEMU/"'${brand}'/g' target/s390x/tcg/misc_helper.c
sed -i 's/"KVM/"ATX/g' target/s390x/tcg/misc_helper.c
sed -i 's/t->bios_characteristics_extension_bytes\[1\] = 0x14;/t->bios_characteristics_extension_bytes\[1\] = 0x0F;/g' hw/smbios/smbios.c
sed -i 's/t->voltage = 0;/t->voltage = 0x8B;/g' hw/smbios/smbios.c
sed -i 's/t->external_clock = cpu_to_le16(0);/t->external_clock = cpu_to_le16(100);/g' hw/smbios/smbios.c
sed -i 's/t->l1_cache_handle = cpu_to_le16(0xFFFF);/t->l1_cache_handle = cpu_to_le16(0x0039);/g' hw/smbios/smbios.c
sed -i 's/t->l2_cache_handle = cpu_to_le16(0xFFFF);/t->l2_cache_handle = cpu_to_le16(0x003A);/g' hw/smbios/smbios.c
sed -i 's/t->l3_cache_handle = cpu_to_le16(0xFFFF);/t->l3_cache_handle = cpu_to_le16(0x003B);/g' hw/smbios/smbios.c
sed -i 's/t->processor_family = 0x01;/t->processor_family = 0xC6;/g' hw/smbios/smbios.c
sed -i 's/t->processor_characteristics = cpu_to_le16(0x02);/t->processor_characteristics = cpu_to_le16(0x04);/g' hw/smbios/smbios.c
sed -i 's/t->memory_type = 0x07;/t->memory_type = 0x18;/g' hw/smbios/smbios.c
sed -i 's/t->total_width = cpu_to_le16(0xFFFF);/t->total_width = cpu_to_le16(64);/g' hw/smbios/smbios.c
sed -i 's/t->data_width = cpu_to_le16(0xFFFF);/t->data_width = cpu_to_le16(64);/g' hw/smbios/smbios.c
sed -i 's/t->minimum_voltage = cpu_to_le16(0);/t->minimum_voltage = cpu_to_le16(1350);/g' hw/smbios/smbios.c
sed -i 's/t->maximum_voltage = cpu_to_le16(0);/t->maximum_voltage = cpu_to_le16(1500);/g' hw/smbios/smbios.c
sed -i 's/t->configured_voltage = cpu_to_le16(0);/t->configured_voltage = cpu_to_le16(1350);/g' hw/smbios/smbios.c
sed -i 's/t->location = 0x01;/t->location = 0x03;/g' hw/smbios/smbios.c
sed -i 's/t->error_correction = 0x06;/t->error_correction = 0x03;/g' hw/smbios/smbios.c
sed -i 's/"QEMU TCG CPU version/"TCG CPU version/g' target/i386/cpu.c
sed -i 's/"Microsoft Hv/"AuthenticAMD/g' target/i386/cpu.c  #解决n卡vgpu驱动43问题
#sed -i 's/#define PCI_SUBVENDOR_ID_REDHAT_QUMRANET 0x1af4/#define PCI_SUBVENDOR_ID_REDHAT_QUMRANET 0x1022/g' include/hw/pci/pci.h # 0x1afe 是qemu虚拟机的id，这里为了兼容性只处理SUBVENDOR_ID。如果处理了VENDOR_ID=0x1af4 或者 VENDOR_ID=0x1b36 为其他值会造成一些设备无法使用。
#sed -i 's/#define PCI_VENDOR_ID_REDHAT_QUMRANET    0x1af4/#define PCI_VENDOR_ID_REDHAT_QUMRANET    0x1022/g' include/hw/pci/pci.h #如果处理了VENDOR_ID=0x1af4 或者 VENDOR_ID=0x1b36 为其他值会造成一些设备无法使用。比如scsi virtioNET virtioBlock不认
#sed -i 's/#define PCI_VENDOR_ID_REDHAT             0x1b36/#define PCI_VENDOR_ID_REDHAT             0x1022/g' include/hw/pci/pci.h #如果处理了VENDOR_ID=0x1af4 或者 VENDOR_ID=0x1b36 为其他值会造成一些设备无法使用。比如scsi virtioNET virtioBlock不认
sed -i 's/0x1af4/0x10EC/g' hw/audio/hda-codec.c # Realtek HDA Codec Vendor ID
sed -i 's/0x2668/0x51c8/g' hw/audio/intel-hda.c # Intel 82801IB ICH6 - High Definition Audio
sed -i 's/0x293e/0x51c8/g' hw/audio/intel-hda.c # Intel 82801IB ICH9 - High Definition Audio
sed -i 's/rev = 3/rev = 4/g' hw/i386/acpi-build.c # Most VMs use an older-style FADT of length 244  bytes (revision  3), cutting off before the Sleep Control/Status registers and Hypervisor ID
sed -i 's/fadt.rev = 1/fadt.rev = 4/g' hw/i386/acpi-build.c # Most VMs use an older-style FADT of length 244  bytes (revision  3), cutting off before the Sleep Control/Status registers and Hypervisor ID
sed -i 's/if (f->rev <= 4) {/if (f->rev <= 6) {\n\t\tbuild_append_gas_from_struct(tbl, \&f->sleep_ctl);\n\t\tbuild_append_gas_from_struct(tbl, \&f->sleep_sts);/g' hw/acpi/aml-build.c # # Most VMs use an older-style FADT of length 244  bytes (revision  3), cutting off before the Sleep Control/Status registers and Hypervisor ID
sed -i 's/lat = 0xfff/lat = 0x1fff/g' hw/i386/acpi-build.c  # A value > 100 indicates the system does not support a C2/C3 state
sed -i 's/"WAET"/"WWWT"/g' hw/i386/acpi-build.c # "WAET" is also present as a string inside the WAET table, so there's no need to check for its table signature
sed -i 's/rev = 1/rev = 3/g' hw/i386/acpi-build.c # 全部升级最低为3
sed -i 's/dev = aml_device("PCI0");/aml_append(sb_scope, aml_name_decl("OSYS", aml_int(0x03E8)));\n\tAml *osi = aml_if(aml_equal(aml_call1("_OSI", aml_string("Windows 2012")), aml_int(1)));\n\taml_append(osi, aml_store(aml_int(0x07DC), aml_name("OSYS")));\n\taml_append(sb_scope, osi);\n\tosi = aml_if(aml_equal(aml_call1("_OSI",aml_string("Windows 2013")), aml_int(1)));\n\taml_append(osi, aml_store(aml_int(0x07DD), aml_name("OSYS")));\n\taml_append(sb_scope, osi);\n\taml_append(sb_scope, aml_name_decl("_TZ", aml_int(0x03E8)));\n\taml_append(sb_scope, aml_name_decl("_PTS", aml_int(0x03E8)));\n\tdev = aml_device("PCI0");/g' hw/i386/acpi-build.c # windows 2012 2013 _TZ_ _PTS dsdt
#sed -i 's/0x0627/0x046D/g' hw/input/virtio-input-hid.c # 0x0627=QEMU tablet usb键鼠会有少量问题
#sed -i 's/0x0627/0x046D/g' hw/usb/dev-hid.c # 0x0627=QEMU tablet usb键鼠会有少量问题
#sed -i 's/0x0001/0xC31C/g' hw/input/virtio-input-hid.c # 0x0627=QEMU tablet usb键鼠会有少量问题
#sed -i 's/0x0001/0xC31C/g' hw/usb/dev-hid.c # 0x0627=QEMU tablet usb键鼠会有少量问题
echo "结束sed工作"


echo
echo "QEMU source patch applied to: $QEMU_SRC"
echo "VirtIO IDs remain stock (1af4:1040+, GPU 1af4:1050) for viogpudo/vioscsi/viostor."
echo "fw_cfg uses fwcfg=$fwcfg from ${SCRIPT_DIR}/vars.sh; install the matching OVMF built by ovmfpatch-pve9.sh."
echo "No package was built and no host SMBIOS/ACPI artifacts were generated by this script."
echo "NOTE: do not overwrite hw/smbios/smbios.c or smbios.h with the reference project's static overlay after patching."
