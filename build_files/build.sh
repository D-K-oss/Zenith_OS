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
command = "dms-greeter --command niri -c /usr/share/quickshell/dms-greeter"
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

cp -f /ctx/branding/logo.png /usr/share/plymouth/themes/spinner/watermark.png
cp -f /ctx/branding/logo.png /usr/share/pixmaps/zenith-logo.png
cp -f /ctx/branding/bootlogo_zenith.svg /usr/share/pixmaps/zenith-logo.svg

# ---- GREETER LOGO ----
# dms-greeter is a single Go binary that carries the greeter UI (the DMS QML
# tree) inside itself: on every start it unpacks it under
# /var/cache/dms-greeter/.cache/dms-greeter-shell/<key> and verifies it against
# the binary. shellfs re-extracts as soon as the content hash of that directory
# differs (this tree ships no .dankrev revision file, so the hash check is the
# one that runs): editing the unpacked tree, or the embedded copy inside the
# binary, therefore has no effect at all. The greeter documents exactly one
# supported override instead: -c/--shell-dir (env DMS_GREETER_SHELL_DIR), a
# whole UI config dir used in place of the embedded one. That is what greetd is
# pointed at above.
#
# So the UI is materialized here once, kept in /usr/share where it is stable,
# and branded. It is re-materialized from the package this very build installs,
# so it can never drift behind an update of dms-greeter.
#
# WHICH LOGO. The greeter renders no logo file: assets/danklogonormal.svg is
# referenced by nothing in its QML (the only mention is a comment). The Dux mark
# is drawn from bezier cubics hardcoded in DCommon/Widgets/DLogoShape.js, which
# MaterialShapes.js exposes as the "dankLogo" shape and the Material wallpaper
# generator draws on the greeter's default backdrop - that is the penguin.
# Replacing that file with our own cubics is what actually changes the logo, so
# the logo is swapped at its source: /ctx/branding/greeter-logo.js, generated
# from build_files/branding/bootlogo_zenith.svg.
greeter_bin=/usr/bin/dms-greeter
if [ ! -x "${greeter_bin}" ]; then
    echo "ERROR: ${greeter_bin} not found - the greeter would keep the default logo." >&2
    exit 1
fi

greeter_ui=/usr/share/quickshell/dms-greeter
greeter_logo=/ctx/branding/greeter-logo.js

# Materialize the embedded UI without launching a session: the shell dir is
# resolved - and the tree unpacked - before the greeter goes looking for
# quickshell, so an empty PATH stops it right there, with the tree already on
# disk and nothing started.
greeter_extract=/tmp/dms-greeter-ui
rm -rf "${greeter_extract}"
mkdir -p "${greeter_extract}"
if ! PATH=/nonexistent "${greeter_bin}" --command niri --cache-dir "${greeter_extract}" >/dev/null 2>&1; then
    echo "greeter UI materialization exited non-zero (expected: quickshell is not in that PATH)" >&2
fi

shopt -s nullglob
greeter_versions=("${greeter_extract}"/.cache/dms-greeter-shell/*)
shopt -u nullglob

if [ "${#greeter_versions[@]}" -ne 1 ] || [ ! -f "${greeter_versions[0]}/shell.qml" ]; then
    echo "ERROR: could not materialize the greeter UI out of ${greeter_bin} -" >&2
    ls -la "${greeter_extract}/.cache/dms-greeter-shell/" >&2 || true
    echo "       the greeter would keep the default logo." >&2
    exit 1
fi
if [ ! -f "${greeter_versions[0]}/DCommon/Widgets/DLogoShape.js" ]; then
    echo "ERROR: ${greeter_versions[0]} carries no DCommon/Widgets/DLogoShape.js -" >&2
    echo "       the dms-greeter package moved its logo data." >&2
    exit 1
fi

rm -rf "${greeter_ui}"
mkdir -p "${greeter_ui}"
cp -a "${greeter_versions[0]}/." "${greeter_ui}/"
# The extraction is read-only (0555 dirs, 0444 files); our copy must be writable.
chmod -R u+w "${greeter_ui}"
rm -rf "${greeter_extract}"

if [ ! -f "${greeter_logo}" ]; then
    echo "ERROR: ${greeter_logo} missing - the greeter would keep the default logo." >&2
    exit 1
fi
cp -f "${greeter_logo}" "${greeter_ui}/DCommon/Widgets/DLogoShape.js"
echo "greeter UI: ${greeter_versions[0]} -> ${greeter_ui}, ${greeter_logo} replaces the Dux logo cubics" >&2

# ---- DANKMATERIALSHELL LOGO ASSETS ----
# DankMaterialShell ships its logo assets inside /usr/share/quickshell/dms
# (DankCommon/assets and Modules/Greetd/assets), NOT in a dms/assets folder -
# writing that old path just created an unused directory, which is why the Dank
# penguin kept showing up. Replace every danklogo* asset the package actually
# ships, wherever it ships it, so the exact path does not matter.
# Use a bash glob rather than find(1): it needs no external binary and matches
# at any depth, so a package update that moves the assets cannot silently
# restore the default logo.
shopt -s nullglob globstar
# The greeter UI materialized above has its own logo (cubics, not these
# files), so it is left out of this loop.
dms_logo_assets=(/usr/share/quickshell/**/danklogo*)

if [ "${#dms_logo_assets[@]}" -eq 0 ]; then
    echo "ERROR: no danklogo* asset found under /usr/share/quickshell -" >&2
    echo "       the DankMaterialShell logo would stay the default. Check that the" >&2
    echo "       dms package is installed and inspect its asset paths." >&2
    exit 1
fi

for f in "${dms_logo_assets[@]}"; do
    case "${f}" in
        /usr/share/quickshell/dms-greeter/*) continue ;;
    esac
    cp -f /ctx/branding/bootlogo_zenith.svg "${f}"
    echo "replaced DMS logo asset: ${f}" >&2
done
# ---- DMS WALLPAPER LOGO ----
# Same trap as the greeter, on the shell side: the Material wallpaper is not an
# image file, it is painted live by DCommon/Widgets/DMaterialWallpaper.qml, which
# draws its "dankLogo" layer from the bezier cubics in
# DCommon/Widgets/DLogoShape.js. The assets replaced above are what the
# launcher, the notifications and the search actually read from disk, so they
# matter, but the wallpaper (and every other Material shape that reuses
# "dankLogo") comes from that JS. Same cubics as the greeter, so the mark is
# identical in both places. The shell reads the file at start, so a restart of
# DMS (or a re-login) is enough: the wallpaper is repainted, not cached.
dms_logo_shape=/usr/share/quickshell/dms/DCommon/Widgets/DLogoShape.js
if [ ! -f "${dms_logo_shape}" ]; then
    echo "ERROR: ${dms_logo_shape} not found - the DMS wallpaper would keep" >&2
    echo "       painting the Dux penguin from its own cubics. The dms package" >&2
    echo "       moved that file; find the new path and update this section." >&2
    exit 1
fi
cp -f /ctx/branding/greeter-logo.js "${dms_logo_shape}"
echo "replaced DMS wallpaper logo cubics: ${dms_logo_shape}" >&2
# ---- SHELL UI: run the Dux shell from the branded tree --------------------
# The dms CLI embeds its own copy of the shell and unpacks it at runtime into a
# cache dir (shellfs, keyed by a .dankrev inside the tree). The packaged tree in
# /usr/share/quickshell/dms - the one this build brands - is used only when the
# shell is pointed at it: shellembed.go says "Customization goes through -c /
# DMS_SHELL_DIR instead of editing the extraction", and the CLI root command
# registers -c/--config as "Path to a UI config dir (containing shell.qml) to
# use instead of the embedded UI (env: DMS_SHELL_DIR)". The greeter is already
# pointed at its own tree with -c by the greetd command; the desktop shell is
# not, which is why its logo never changed. Point every start path at the
# branded tree: a drop-in on the packaged user unit, the niri autostart, and a
# config-path symlink for anything that resolves the shell by name.
mkdir -p /usr/lib/systemd/user/dms.service.d
cat > /usr/lib/systemd/user/dms.service.d/10-zenith-shell-dir.conf << 'EOF'
[Service]
Environment=DMS_SHELL_DIR=/usr/share/quickshell/dms
EOF

mkdir -p /etc/xdg/quickshell
ln -sfn /usr/share/quickshell/dms /etc/xdg/quickshell/dms
echo "shell UI: DMS_SHELL_DIR and /etc/xdg/quickshell/dms -> /usr/share/quickshell/dms" >&2
mkdir -p /usr/lib/tmpfiles.d
cat > /usr/lib/tmpfiles.d/zenith-greeter-runtime.conf << 'EOF'
# Wipe the greeter's runtime cache at boot.
#
# The greeter unpacks both its UI and the Qt runtime it dlopens
# (libdux-qt-runtime.so.0, libdux-qt-base.so.0) under $HOME/.cache, and $HOME
# for the greeter is /var/cache/dms-greeter. Nothing in the image ships those
# libraries: they are unpacked from the binaries at every start. shellfs trusts
# an extraction as soon as its .dankrev matches, without re-reading the
# content, so a partial or foreign extraction there survives every boot and the
# greeter dies at start with
#   runtime unavailable: exit status 127: load libdux-qt-runtime.so.0: ...
# which is a dead end: no session, no shell, only a VT.
#
# Wiping the whole cache (not just one subdir: the runtime and the UI live in
# different ones) costs one unpack of a few MB at the next start and makes this
# self-healing. The per-user slots under /var/cache/dms-greeter/users/ are left
# alone: dms-greeter sync recreates them from the user's ~/.config/dms.
R     /var/cache/dms-greeter/.cache -    -     -    -
EOF
echo "greeter cache wiped at boot: /var/cache/dms-greeter/.cache" >&2
# ---- SHELL UI: run the Dux shell from the branded tree --------------------
# The dms CLI embeds its own copy of the shell and unpacks it at runtime into a
# cache dir (shellfs, keyed by a .dankrev inside the tree). The packaged tree in
# /usr/share/quickshell/dms - the one this build brands - is used only when the
# shell is pointed at it: shellembed.go says "Customization goes through -c /
# DMS_SHELL_DIR instead of editing the extraction", and the CLI root command
# registers -c/--config as "Path to a UI config dir (containing shell.qml) to
# use instead of the embedded UI (env: DMS_SHELL_DIR)". The greeter is already
# pointed at its own tree with -c by the greetd command; the desktop shell is
# not, which is why its logo never changed. Point every start path at the
# branded tree: a drop-in on the packaged user unit, the niri autostart, and a
# config-path symlink for anything that resolves the shell by name.
mkdir -p /usr/lib/systemd/user/dms.service.d
cat > /usr/lib/systemd/user/dms.service.d/10-zenith-shell-dir.conf << 'EOF'
[Service]
Environment=DMS_SHELL_DIR=/usr/share/quickshell/dms
EOF

mkdir -p /etc/xdg/quickshell
ln -sfn /usr/share/quickshell/dms /etc/xdg/quickshell/dms
echo "shell UI: DMS_SHELL_DIR and /etc/xdg/quickshell/dms -> /usr/share/quickshell/dms" >&2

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
