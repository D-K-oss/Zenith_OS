#!/bin/bash

set -euo pipefail

# ---------------------------------------------------------------------------
# Zenith OS — image build script
#
# Runs inside the container build. The whole rootfs is still writable here;
# /usr only becomes read-only once the image is deployed on a machine.
#
# Ordering matters in a few places and is called out in the comments:
#   * plymouth-set-default-theme has to be available before dracut runs
#   * the plymouth theme has to be on disk before dracut runs
#   * dracut has to run last, so the theme ends up inside the initramfs
# ---------------------------------------------------------------------------

FEDORA_VERSION="$(rpm -E %fedora)"

# dnf writes its progress and its error text to the same stream, and the build
# log is capped at 4096 characters by the annotation, so a failing transaction
# has been cut off in the middle of the download every time. Run it into a file
# and print only the tail when it fails.
dnf_run() {
    local log
    log="$(mktemp /tmp/dnf-XXXXXX.log)"
    if ! dnf "$@" >"${log}" 2>&1; then
        echo "--- dnf FAILED: dnf $* ---"
        tail -60 "${log}"
        rm -f "${log}"
        exit 1
    fi
    rm -f "${log}"
}

# --- DNF tuning: fewer, faster and lighter transactions --------------------
sed -i '/^\[main\]/a max_parallel_downloads=10' /etc/dnf/dnf.conf
sed -i '/^\[main\]/a install_weak_deps=False' /etc/dnf/dnf.conf

# --- Third party repositories (must exist before the packages that live in them)
# avengemedia/danklinux carries the DMS runtime stack (quickshell, dgop,
# matugen, danksearch) and the dms-greeter greeter; avengemedia/dms carries
# DankMaterialShell itself. dms-greeter only lives in the danklinux repo.
curl --silent --show-error --output-dir "/etc/yum.repos.d/" \
    --remote-name "https://copr.fedorainfracloud.org/coprs/avengemedia/danklinux/repo/fedora-${FEDORA_VERSION}/avengemedia-danklinux-fedora-${FEDORA_VERSION}.repo"

curl --silent --show-error --output-dir "/etc/yum.repos.d/" \
    --remote-name "https://copr.fedorainfracloud.org/coprs/avengemedia/dms/repo/fedora-${FEDORA_VERSION}/avengemedia-dms-fedora-${FEDORA_VERSION}.repo"

# --- System apps ------------------------------------------------------------
# One transaction, one layer. plymouth-scripts is what ships
# plymouth-set-default-theme, which dracut's plymouth module needs to decide
# which theme to bake into the initramfs; without it dracut silently skips
# plymouth altogether.
dnf_run -q -y install \
    fastfetch \
    dolphin kitty mpv gnome-terminal gnome-system-monitor \
    niri swaybg \
    plymouth plymouth-plugin-script plymouth-scripts plymouth-theme-spinner \
    dconf fontconfig dejavu-sans-fonts \
    cpio zstd \
    flatpak flatpak-session-helper \
    xdg-desktop-portal xdg-desktop-portal-gtk

# --- Dank Linux shell (COPR) ------------------------------------------------
# dms and dms-greeter both have a rich dependency on
# "(quickshell or quickshell-git)", so either variant satisfies them.
# --allowerasing is kept from the original recipe so the transaction stays
# solvable when the two quickshell variants replace each other.
# dgop/matugen/danksearch/acl are only Suggests of dms/dms-greeter, and
# install_weak_deps=False is on, so they are installed explicitly.
dnf_run -q -y install --allowerasing \
    quickshell \
    dgop matugen danksearch \
    dms dms-cli dms-greeter \
    greetd acl

glib-compile-schemas /usr/share/glib-2.0/schemas

# --- Greetd + DMS greeter ---------------------------------------------------
mkdir -p /etc/greetd/
cat > /etc/greetd/config.toml << 'EOF'
[terminal]
vt = 2
[default_session]
user = "greeter"
command = "dms-greeter --command niri"
EOF

rm -f /etc/systemd/system/display-manager.service
ln -s /usr/lib/systemd/system/greetd.service /etc/systemd/system/display-manager.service
systemctl enable --force greetd.service

# --- Shell / compositor defaults for every new user ------------------------
mkdir -p /etc/niri/
cp -f /ctx/dot_config/niri/config.kdl /etc/niri/config.kdl

mkdir -p /etc/skel/.config/systemd/user/graphical-session.target.wants
ln -sf /usr/lib/systemd/user/dms.service /etc/skel/.config/systemd/user/graphical-session.target.wants/dms.service

mkdir -p /etc/skel/.config/niri/
cp -f /ctx/dot_config/niri/config.kdl /etc/skel/.config/niri/config.kdl

mkdir -p /etc/skel/.config/kitty/
cp -rf /ctx/dot_config/kitty/. /etc/skel/.config/kitty/

# --- Flatpak ----------------------------------------------------------------
# Register the remote *system wide*: without --system the remote lands in the
# build user's home and the installed system has no configured remote at all.
# `flatpak remotes` is checked right after so a broken setup fails the build
# instead of shipping an image without Flatpak support.
flatpak remote-add --system --if-not-exists flathub \
    "https://dl.flathub.org/repo/flathub.flatpakrepo"
flatpak remotes --system | grep -q '^flathub'

# ---- BRANDING: SETUP ----
mkdir -p /etc/fastfetch
mkdir -p /usr/share/backgrounds/zenith
mkdir -p /usr/share/pixmaps
mkdir -p /usr/share/plymouth/themes/spinner
mkdir -p /usr/share/quickshell/dms-greeter/assets

cp -f /ctx/branding/logo.png /usr/share/plymouth/themes/spinner/watermark.png
cp -f /ctx/branding/logo.png /usr/share/pixmaps/zenith-logo.png
cp -f /ctx/branding/bootlogo_zenith.svg /usr/share/pixmaps/zenith-logo.svg

# ---- GREETER LOGO ----
# dms-greeter embeds its own copy of the DMS QML tree (dist/...) inside the
# binary and, per its README, the unpacked cache under /var/cache/dms-greeter
# is "verified against the binary on every start, so editing the unpacked
# files has no effect". Replacing the assets under /usr/share/quickshell
# therefore fixes the shell but NOT the greeter: the greeter keeps showing the
# Dank penguin from its own embedded dist/assets/danklogonormal.svg.
#
# That file is stored uncompressed in the binary, so it can be replaced in
# place. The replacement must be exactly the same length as the slot, because
# the whole embedded blob is one contiguous region of the executable and
# shifting the offsets would corrupt everything after it.
#
# The slot is filled with a small PNG (Qt's QImageReader sniffs the format from
# the contents, not from the .svg name) rendered on a canvas with the original
# SVG's aspect ratio, so the greeter's fixed Image geometry is still filled.
#
# WHICH SVG IS THE LOGO. The binary carries several SVGs that all start with
# the same XML declaration (a 100x20 "bank-note" icon, a 100x100 icon, ...), so
# "the first anchor in the file" is NOT the logo: taking it gave a 2201 byte
# slot, and taking the first </svg> in the file gave a negative one. The logo
# is identified by CONTENT instead: dms ships assets/danklogonormal.svg on
# disk and the greeter embeds a byte-identical copy of it, so the on-disk file
# is matched against the binary. That is also why this section runs BEFORE the
# DMS logo replacement below: it needs the pristine on-disk copy as the probe.
shopt -s nullglob globstar
greeter_bin=/usr/bin/dms-greeter
if [ ! -f "${greeter_bin}" ]; then
    echo "ERROR: ${greeter_bin} not found - the greeter would keep the default logo." >&2
    exit 1
fi

greeter_logo=/ctx/branding/greeter-logo.png
greeter_logo_len="$(stat -c '%s' "${greeter_logo}")"

# Pristine on-disk copy of the greeter's own logo asset, shipped by dms.
greeter_src=""
for candidate in /usr/share/quickshell/**/danklogonormal.svg; do
    if [ -f "${candidate}" ]; then
        greeter_src="${candidate}"
        break
    fi
done

greeter_anchor='<?xml version="1.0" encoding="UTF-8" standalone="no"?>'

mapfile -t greeter_starts < <(grep -aboF "${greeter_anchor}" "${greeter_bin}" | cut -d: -f1)
mapfile -t greeter_ends < <(grep -aboF '</svg>' "${greeter_bin}" | cut -d: -f1)

if [ "${#greeter_starts[@]}" -eq 0 ]; then
    echo "ERROR: no ${greeter_anchor} found in ${greeter_bin} -" >&2
    echo "       the greeter would keep the default logo. The dms-greeter" >&2
    echo "       package probably changed its embedded asset." >&2
    exit 1
fi

# Candidates: for every anchor the slot is the SVG that starts there, so its
# terminator is the first </svg> at or after that anchor.
greeter_slot_start=""
greeter_slot_len=0
greeter_how=""
greeter_candidates=""

for start in "${greeter_starts[@]}"; do
    end=""
    for e in "${greeter_ends[@]}"; do
        if [ "${e}" -ge "${start}" ]; then
            end="${e}"
            break
        fi
    done
    [ -n "${end}" ] || continue
    len=$(( end + 6 - start ))
    [ "${len}" -gt 0 ] || continue
    greeter_candidates+="  anchor ${start} -> ${len} B slot"$'\n'

    # Byte-identical prefix: this anchor is the asset that ships on disk.
    if [ -n "${greeter_src}" ]; then
        probe_len=256
        [ "$(stat -c '%s' "${greeter_src}")" -ge "${probe_len}" ] \
            || probe_len="$(stat -c '%s' "${greeter_src}")"
        head -c "${probe_len}" "${greeter_src}" >/tmp/greeter-probe.bin
        dd if="${greeter_bin}" bs=1 skip="${start}" count="${probe_len}" \
            of=/tmp/greeter-slot-head.bin 2>/dev/null
        if cmp -s /tmp/greeter-slot-head.bin /tmp/greeter-probe.bin; then
            greeter_slot_start="${start}"
            greeter_slot_len="${len}"
            greeter_how="content match against ${greeter_src}"
            break
        fi
    fi
done
rm -f /tmp/greeter-probe.bin /tmp/greeter-slot-head.bin

# Fallback, when there is no pristine on-disk asset to match against: the
# greeter's logo is by far the largest SVG the package embeds (everything else
# is an icon of a few KB), so take the largest anchored slot and say so.
if [ -z "${greeter_slot_start}" ]; then
    for start in "${greeter_starts[@]}"; do
        end=""
        for e in "${greeter_ends[@]}"; do
            if [ "${e}" -ge "${start}" ]; then
                end="${e}"
                break
            fi
        done
        [ -n "${end}" ] || continue
        len=$(( end + 6 - start ))
        [ "${len}" -gt 0 ] || continue
        if [ "${len}" -gt "${greeter_slot_len}" ]; then
            greeter_slot_start="${start}"
            greeter_slot_len="${len}"
            greeter_how="largest embedded SVG (no on-disk original matched)"
        fi
    done
fi

if [ -z "${greeter_slot_start}" ]; then
    echo "ERROR: could not locate the embedded greeter logo in ${greeter_bin}." >&2
    echo "       The dms-greeter package probably changed its embedded asset." >&2
    exit 1
fi

if [ "${greeter_logo_len}" -gt "${greeter_slot_len}" ]; then
    echo "ERROR: greeter logo (${greeter_logo_len} B) does not fit the" >&2
    echo "       ${greeter_slot_len} B slot embedded in dms-greeter" >&2
    echo "       (found by ${greeter_how})." >&2
    echo "       logo:     ${greeter_logo} (${greeter_logo_len} B)" >&2
    echo "       binary:   $(stat -c '%s bytes, %n' "${greeter_bin}")" >&2
    echo "       package:  $(rpm -q --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}' dms-greeter 2>/dev/null || echo 'not from an rpm')" >&2
    echo "       on-disk:  ${greeter_src:-none found under /usr/share/quickshell}" >&2
    echo "       candidates (anchor -> slot):" >&2
    printf '%s' "${greeter_candidates}" >&2
    exit 1
fi

# Patch in place, keeping the total binary size identical: write the logo at
# the slot start, then zero-fill the remainder of the slot.
size_before="$(stat -c '%s' "${greeter_bin}")"
dd if="${greeter_logo}" of="${greeter_bin}" bs=1 seek="${greeter_slot_start}" conv=notrunc 2>/dev/null
dd if=/dev/zero of="${greeter_bin}" bs=1 \
    seek=$(( greeter_slot_start + greeter_logo_len )) \
    count=$(( greeter_slot_len - greeter_logo_len )) conv=notrunc 2>/dev/null
size_after="$(stat -c '%s' "${greeter_bin}")"

if [ "${size_before}" != "${size_after}" ]; then
    echo "ERROR: patching ${greeter_bin} changed its size (${size_before} -> ${size_after})." >&2
    exit 1
fi

# The logo is really in place when the slot now starts with the PNG signature.
# Testing that the anchor disappeared from the whole binary is not enough: the
# binary carries other SVGs with the same XML declaration.
patched_head="$(dd if="${greeter_bin}" bs=1 skip="${greeter_slot_start}" count=8 2>/dev/null \
    | od -An -v -tx1 | tr -d ' \n')"
if [ "${patched_head}" != "89504e470d0a1a0a" ]; then
    echo "ERROR: the embedded greeter logo was not replaced: the slot at" >&2
    echo "       ${greeter_slot_start} starts with ${patched_head}." >&2
    exit 1
fi
echo "patched greeter logo: ${greeter_bin} at offset ${greeter_slot_start} (${greeter_slot_len} B slot, ${greeter_logo_len} B logo, found by ${greeter_how})" >&2

# ---- DANKMATERIALSHELL LOGO ASSETS ----
# DankMaterialShell ships its logo assets inside /usr/share/quickshell/dms
# (DankCommon/assets and Modules/Greetd/assets), NOT in a dms/assets folder -
# writing that old path just created an unused directory, which is why the Dank
# penguin kept showing up. Replace every danklogo* asset the package actually
# ships, wherever it ships it, so the exact path does not matter.
# Use a bash glob rather than find(1): it needs no external binary and matches
# at any depth, so a package update that moves the assets cannot silently
# restore the default logo.
dms_logo_assets=(/usr/share/quickshell/**/danklogo*)

if [ "${#dms_logo_assets[@]}" -eq 0 ]; then
    echo "ERROR: no danklogo* asset found under /usr/share/quickshell -" >&2
    echo "       the DankMaterialShell logo would stay the default. Check that the" >&2
    echo "       dms package is installed and inspect its asset paths." >&2
    exit 1
fi

for f in "${dms_logo_assets[@]}"; do
    cp -f /ctx/branding/bootlogo_zenith.svg "${f}"
    echo "replaced DMS logo asset: ${f}" >&2
done

# Wallpapers: themable set, dark is the default.
cp -f /ctx/branding/wallpaper.png       /usr/share/backgrounds/zenith/default-classic.png
cp -f /ctx/branding/wallpaper-dark.png  /usr/share/backgrounds/zenith/default-dark.png
cp -f /ctx/branding/wallpaper-light.png /usr/share/backgrounds/zenith/default-light.png

cp -f /ctx/branding/ascii-logo.txt /etc/fastfetch/zenith_ascii.txt
cp -f /ctx/branding/config.jsonc   /etc/fastfetch/config.jsonc

# ---- DARK THEME DEFAULTS ----
# System wide dconf database, shipped to every user on first login.
mkdir -p /etc/dconf/db/local.d /etc/dconf/profile
cp -f /ctx/dconf/db/local.d/00-zenith-theme /etc/dconf/db/local.d/00-zenith-theme
cp -f /ctx/dconf/profile/user /etc/dconf/profile/user
dconf update

# ---- PLYMOUTH (boot splash) ----
mkdir -p /usr/share/plymouth/themes/hexagon
cp -rf /ctx/hexagon/. /usr/share/plymouth/themes/hexagon/

mkdir -p /etc/plymouth
cat > /etc/plymouth/plymouthd.conf << 'EOF'
[Daemon]
Theme=hexagon
ShowDelay=0
DeviceTimeout=8
UseSimpledrmNoluks=1
EOF

# Writes the default.plymouth symlink that dracut reads to pick the theme it
# has to include in the initramfs.
plymouth-set-default-theme hexagon

mkdir -p /etc/dracut.conf.d
cat > /etc/dracut.conf.d/10-plymouth.conf << 'EOF'
add_dracutmodules+=" plymouth "
install_items+=" /usr/share/plymouth/themes/hexagon /etc/plymouth/plymouthd.conf "
EOF

systemctl enable plymouth-start.service
systemctl enable plymouth-quit.service
systemctl enable plymouth-quit-wait.service

# ---- IMAGE SIZE / BOOT TIME ----
# Timers that only add IO and latency on an immutable desktop image.
systemctl mask dnf-makecache.timer man-db.timer || true

# VirtualBox guest drivers keep the image usable out of the box in VMs.
mkdir -p /etc/dracut.conf.d
echo 'add_drivers+=" vboxvideo "' > /etc/dracut.conf.d/vbox.conf

# ---- ROOT HOME ----
# In a bootc image /root is a symlink to /var/roothome, and /var/roothome is
# created at runtime by systemd-tmpfiles, so it does not exist in the image.
# That leaves /root dangling, and the Anaconda installer crashes at the very
# end of the install with:
#   [Errno 2] No such file or directory: '/mnt/sysroot/root/anaconda-ks.cfg'
# (Anaconda records the kickstart to /root of the installed system). Creating
# the directory here makes the deployed system have a resolvable /root.
mkdir -p /var/roothome
chown root:root /var/roothome
chmod 700 /var/roothome

# /root must not be an ABSOLUTE symlink. An absolute target is resolved by the
# Anaconda installer against its own root rather than the mounted target, so
# opening /mnt/sysroot/root/anaconda-ks.cfg follows the link to /var/roothome
# on the installer's filesystem and fails with Errno 2, even though Anaconda has
# just created /mnt/sysroot/var/roothome itself. Rewrite it as a relative
# symlink, which resolves inside /mnt/sysroot.
if [ -L /root ]; then
    _root_target="$(readlink /root || true)"
    case "${_root_target}" in
        /*)
            rm -f /root
            ln -s "${_root_target#/}" /root
            echo "normalized /root: -> $(readlink /root) (was ${_root_target})" >&2
            ;;
    esac
fi

# Fail loudly rather than shipping another image that breaks the installer.
if [ ! -d /root ]; then
    echo "ERROR: /root does not resolve to a directory - the Anaconda installer" >&2
    echo "       will not be able to write /mnt/sysroot/root/anaconda-ks.cfg" >&2
    exit 1
fi

# ---- INITRAMFS (must run last) ----
# Regenerate the initramfs only after the plymouth theme is in place and the
# default theme is selected, otherwise the splash is baked without our theme.
# /root is a symlink to /var/roothome in bootc images and dracut-install
# follows it, so it has to be a real directory while dracut runs.
ROOT_SYMLINK_TARGET=""
RESTORE_ROOT_SYMLINK=0
if [ -L /root ]; then
    # Remember the original target: it has to be restored unchanged, see below.
    ROOT_SYMLINK_TARGET="$(readlink /root)"
    rm -f /root
    mkdir -p /root
    RESTORE_ROOT_SYMLINK=1
fi

# Diagnostics: dracut discards the stderr of every module it runs, so a
# skipped plymouth module is completely silent. Print the inputs of the
# module's check() so a failure is visible in the build log.
echo "=== Plymouth diagnostics ===" >&2
echo "plymouth-set-default-theme -> $(plymouth-set-default-theme 2>&1)" >&2
echo "plymouth-populate-initrd: $(command -v /usr/libexec/plymouth/plymouth-populate-initrd || echo MISSING)" >&2
echo "plymouthd: $(command -v plymouthd || echo MISSING) / plymouth: $(command -v plymouth || echo MISSING)" >&2
PLYMOUTH_PLUGIN_PATH="$(plymouth --get-splash-plugin-path 2>/dev/null || true)"
echo "plugin path: ${PLYMOUTH_PLUGIN_PATH:-UNKNOWN} / script.so: $(ls "${PLYMOUTH_PLUGIN_PATH:-/usr/lib64/plymouth}/script.so" 2>/dev/null || echo MISSING)" >&2
echo "cpio: $(command -v cpio || echo MISSING) / zstd: $(command -v zstd || echo MISSING)" >&2
echo "dracut plymouth module: $(ls -d /usr/lib/dracut/modules.d/*plymouth* 2>/dev/null || echo NONE)" >&2
ls -l /usr/share/plymouth/themes/hexagon/ >&2 || true

# The output file must be passed explicitly. Without it dracut picks a default
# location from whatever it finds on the system (/boot/initramfs-$kver.img, a
# UKI under /boot/EFI/Linux, ...), which is NOT where bootc reads the initramfs
# from, so the newly built image would simply be ignored.
#
# The theme is passed with --include/--install on the command line rather than
# through install_items in dracut.conf.d: those are the documented equivalents
# and they do not depend on how the config drop-ins get merged.
for kver_dir in /usr/lib/modules/*/; do
    kver="${kver_dir%/}"
    kver="${kver##*/}"
    [ -f "${kver_dir}initramfs.img" ] || continue
    dracut --no-hostonly --kver "${kver}" \
        --include /usr/share/plymouth/themes/hexagon /usr/share/plymouth/themes/hexagon \
        --install /etc/plymouth/plymouthd.conf \
        --force "${kver_dir}initramfs.img"
done

if [ "${RESTORE_ROOT_SYMLINK}" = "1" ]; then
    rm -rf /root
    # The symlink target MUST stay whatever the base image used. An absolute
    # "/var/roothome" is resolved by the Anaconda installer against its own
    # root instead of the mounted target, and the install dies with
    #   [Errno 2] No such file or directory: '/mnt/sysroot/root/anaconda-ks.cfg'
    # even though Anaconda has just created /mnt/sysroot/var/roothome itself.
    ln -s "${ROOT_SYMLINK_TARGET:-var/roothome}" /root
fi

# Fail the build loudly if the theme did not make it into the initramfs: a
# missing theme here is exactly the "origami logo still shows up" symptom.
# lsinitrd cannot read the bootc image (it calls zstd on the uncompressed
# early-cpio prefix), so locate the compressed archive by its magic bytes and
# decompress that instead.
#
# NOTE ON GREP: never pipe into 'grep -q' here. grep -q exits at the first
# match, the writer takes SIGPIPE, and with 'set -o pipefail' the pipeline
# reports 141 - a match that happens early reports as "not found". Feed the
# listing through a here-string instead: there is no writer to be killed.
initrd_has() {
    grep -q -- "$1" <<< "${listing}"
}

for initrd in /usr/lib/modules/*/initramfs.img; do
    [ -e "${initrd}" ] || continue
    offset="$(grep -abo $'\x28\xb5\x2f\xfd' "${initrd}" | head -1 | cut -d: -f1)"
    [ -n "${offset}" ] || { echo "ERROR: no compressed initramfs in ${initrd}" >&2; exit 1; }
    listing="$(dd if="${initrd}" bs=1 skip="${offset}" 2>/dev/null \
        | zstd -dc 2>/dev/null | cpio -it 2>/dev/null)"

    echo "=== initramfs contents check: ${initrd} ===" >&2
    echo "entries listed: $(wc -l <<< "${listing}")" >&2
    ply_entries="$(grep -i 'plymouth' <<< "${listing}" || true)"
    echo "entries matching plymouth: $(wc -l <<< "${ply_entries}")" >&2
    printf '%s\n' "${ply_entries}" | head -40 >&2 || true
    echo "---" >&2
    lib_entries="$(grep 'libply' <<< "${listing}" || true)"
    echo "entries matching libply: $(wc -l <<< "${lib_entries}")" >&2
    printf '%s\n' "${lib_entries}" | head -20 >&2 || true
    echo "---" >&2

    if ! initrd_has 'usr/share/plymouth/themes/hexagon'; then
        echo "ERROR: Plymouth theme 'hexagon' is missing from ${initrd}" >&2
        exit 1
    fi

    # The theme alone is not enough: plymouthd needs the script plugin, a
    # renderer and its own shared libraries to draw it. Report without failing
    # the build, so the facts are in the log even when everything is fine.
    for f in 'plymouth/script.so' 'plymouth/renderers/' 'plymouthd' 'libply'; do
        initrd_has "${f}" \
            || echo "WARNING: ${f} not found in ${initrd} - the splash may fall back to the text theme" >&2
    done
done

# ---- Enable podman socket ----
systemctl enable podman.socket

# ---- Clean up DNF cache to reduce image size ----
dnf5 -y clean all
rm -rf /run/dnf /run/selinux-policy /var/lib/dnf
