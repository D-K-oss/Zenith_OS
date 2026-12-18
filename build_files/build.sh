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
# DMS itself (the dms package with its units/desktop files and dms-cli, the
# binary that embeds the shell UI). duxlabs/dux-repo carries dux-qt-runtime,
# which provides libdux-qt-runtime.so.0: dms 2.2.0 requires
# "(dux-qt-runtime or dux-qt-runtime-git)" and both the greeter and the shell
# load that library through qtruntime. Without the repo the package
# transaction is unsolvable; without the library they die at start with
#   runtime unavailable: exit status 127: load libdux-qt-runtime.so.0:
#   libdux-qt-runtime.so.0: cannot open shared object file
# dux-qt-runtime also obsoletes the older dux-qt-base from danklinux.
curl --silent --show-error --output-dir "/etc/yum.repos.d/" \
    --remote-name "https://copr.fedorainfracloud.org/coprs/avengemedia/danklinux/repo/fedora-${FEDORA_VERSION}/avengemedia-danklinux-fedora-${FEDORA_VERSION}.repo"

curl --silent --show-error --output-dir "/etc/yum.repos.d/" \
    --remote-name "https://copr.fedorainfracloud.org/coprs/avengemedia/dms/repo/fedora-${FEDORA_VERSION}/avengemedia-dms-fedora-${FEDORA_VERSION}.repo"

curl --silent --show-error --output-dir "/etc/yum.repos.d/" \
    --remote-name "https://copr.fedorainfracloud.org/coprs/duxlabs/dux-repo/repo/fedora-${FEDORA_VERSION}/duxlabs-dux-repo-fedora-${FEDORA_VERSION}.repo"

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
# "(quickshell or quickshell-git)", so either variant satisfies them. dms
# 2.2.0 also requires "(dux-qt-runtime or dux-qt-runtime-git)"; install
# dux-qt-runtime explicitly so libdux-qt-runtime.so.0 is on disk.
# --allowerasing is kept from the original recipe so the transaction stays
# solvable when the quickshell variants replace each other and when
# dux-qt-runtime replaces the older dux-qt-base (obsoletes).
# dgop/matugen/danksearch/acl are only Suggests of dms/dms-greeter, and
# install_weak_deps=False is on, so they are installed explicitly.
dnf_run -q -y install --allowerasing \
    quickshell \
    dgop matugen danksearch \
    dux-qt-runtime \
    dms dms-cli dms-greeter \
    greetd acl

# Fail loudly if the Qt runtime both dms-greeter and dms dlopen is missing:
# without it there is no login screen and no desktop shell.
qt_runtime_lib=/usr/lib64/libdux-qt-runtime.so.0
if [ ! -e "${qt_runtime_lib}" ]; then
    echo "ERROR: ${qt_runtime_lib} missing - dux-qt-runtime was not installed." >&2
    ls -la /usr/lib64/libdux-qt* >&2 || true
    exit 1
fi
ldconfig
if ! grep -F -- 'libdux-qt-runtime.so.0 ' <<< "$(ldconfig -p)" >/dev/null; then
    echo "ERROR: ldconfig does not resolve libdux-qt-runtime.so.0." >&2
    ldconfig -p | grep -F 'libdux-qt' >&2 || true
    exit 1
fi
echo "Qt runtime: ${qt_runtime_lib} present, ldconfig resolves libdux-qt-runtime.so.0" >&2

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
# WHICH LOGO. The Dux penguin is drawn from bezier cubics hardcoded in
# DCommon/Widgets/DLogoShape.js, which MaterialShapes.js exposes as the
# "dankLogo" shape and the Material wallpaper generator draws on the greeter's
# default backdrop. Replacing that file with our own cubics is what actually
# changes the logo, so the logo is swapped at its source:
# /ctx/branding/greeter-logo.js, generated from
# build_files/branding/bootlogo_zenith.svg. The tree also ships
# assets/danklogonormal.svg (another DMS penguin mark, unreferenced by its QML
# today); it is replaced with the same Zenith SVG so no penguin asset remains.
greeter_bin=/usr/bin/dms-greeter
if [ ! -x "${greeter_bin}" ]; then
    echo "ERROR: ${greeter_bin} not found - the greeter would keep the default logo." >&2
    exit 1
fi

greeter_ui=/usr/share/quickshell/dms-greeter
greeter_logo=/ctx/branding/greeter-logo.js

# Materialize the embedded UI without launching a session: the shell dir is
# resolved - and the tree unpacked - before the launcher starts the compositor
# or probes the UI runtime, so an empty PATH stops it right there, with the
# tree already on disk and nothing started.
greeter_extract=/tmp/dms-greeter-ui
rm -rf "${greeter_extract}"
mkdir -p "${greeter_extract}"
if ! PATH=/nonexistent "${greeter_bin}" --command niri --cache-dir "${greeter_extract}" >/dev/null 2>&1; then
    echo "greeter UI materialization exited non-zero (expected: no compositor in that PATH)" >&2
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
if [ ! -f "${greeter_versions[0]}/assets/danklogonormal.svg" ]; then
    echo "ERROR: ${greeter_versions[0]} carries no assets/danklogonormal.svg -" >&2
    echo "       the dms-greeter package moved its logo assets." >&2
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
cp -f /ctx/branding/bootlogo_zenith.svg "${greeter_ui}/assets/danklogonormal.svg"
echo "greeter UI: ${greeter_versions[0]} -> ${greeter_ui}, ${greeter_logo} replaces the Dux logo cubics and bootlogo_zenith.svg replaces assets/danklogonormal.svg" >&2

# ---- DMS DESKTOP UI: materialize the embedded tree and brand it -----------
# DMS 2.2.0 no longer ships its QML tree in /usr/share/quickshell/dms. The dms
# package holds only units, desktop entries and the app icon; dms-cli installs
# /usr/bin/dms, a Go binary that embeds the whole shell. At runtime the CLI
# unpacks the embedded tree read-only under $XDG_RUNTIME_DIR/dms-shell/<key>
# and shellfs verifies it by content hash (or .dankrev), so branding a runtime
# cache copy would be wiped or re-extracted on the next start. shellapp's
# documented override is -c / DMS_SHELL_DIR: a UI directory containing
# shell.qml that is used instead of the embedded UI.
#
# So materialize the embedded tree once here, brand it, install it at
# /usr/share/quickshell/dms, and point dms.service at it with DMS_SHELL_DIR.
#
# Extraction without launching a session: dms refuses euid 0 on the run path,
# so run it as nobody through setpriv. `dms run` resolves the UI and unpacks
# the embedded tree in PreRunE (ResolveConfig) before the backend or any UI is
# started. With DMS_SHELL_DIR cleared it extracts the embedded tree into
# $XDG_RUNTIME_DIR/dms-shell/<key>. The backend's IPC socket is
# $XDG_RUNTIME_DIR/dms-<pid>.sock; a deliberately long XDG_RUNTIME_DIR pushes
# that path past the 108-byte sockaddr_un limit, so the run fails right after
# extraction instead of launching the UI. PATH points at a nonexistent
# directory and WAYLAND_DISPLAY is unset for the same reason.
dms_bin=/usr/bin/dms
dms_ui=/usr/share/quickshell/dms
dms_logo=/ctx/branding/greeter-logo.js

if [ ! -x "${dms_bin}" ]; then
    echo "ERROR: ${dms_bin} not found - cannot materialize the DMS desktop UI." >&2
    exit 1
fi
if [ ! -x /usr/bin/setpriv ]; then
    echo "ERROR: /usr/bin/setpriv not found - cannot unpack the DMS desktop UI as an unprivileged user." >&2
    exit 1
fi

dms_extract=/tmp/zenith-dms-ui
# Length matters: $XDG_RUNTIME_DIR + "/dms-<pid>.sock" must exceed the
# 108-byte sun_path limit so the backend socket bind fails right after the
# embedded UI has been extracted.
dms_runtime="${dms_extract}/runtime/dms-runtime-dir-deliberately-long-enough-to-exceed-the-unix-socket-path-limit"
rm -rf "${dms_extract}"
mkdir -p "${dms_extract}/home" "${dms_extract}/cache" \
    "${dms_extract}/config" "${dms_extract}/data" \
    "${dms_extract}/state" "${dms_runtime}"
chown -R 65534:65534 "${dms_extract}"
chmod 0700 "${dms_runtime}"
dms_extract_log="${dms_extract}/dms-extract.log"

if ! env -u DMS_SHELL_DIR -u WAYLAND_DISPLAY \
    HOME="${dms_extract}/home" \
    XDG_RUNTIME_DIR="${dms_runtime}" \
    XDG_CACHE_HOME="${dms_extract}/cache" \
    XDG_CONFIG_HOME="${dms_extract}/config" \
    XDG_DATA_HOME="${dms_extract}/data" \
    XDG_STATE_HOME="${dms_extract}/state" \
    PATH=/nonexistent \
    /usr/bin/timeout 30s /usr/bin/setpriv --reuid=65534 --regid=65534 --clear-groups \
    "${dms_bin}" run --session </dev/null >"${dms_extract_log}" 2>&1; then
    echo "DMS desktop UI materialization exited non-zero (expected: the deliberately long IPC socket path cannot bind)" >&2
fi

shopt -s nullglob
dms_versions=("${dms_runtime}"/dms-shell/*)
shopt -u nullglob

if [ "${#dms_versions[@]}" -ne 1 ] || [ ! -f "${dms_versions[0]}/shell.qml" ]; then
    echo "ERROR: could not materialize the DMS desktop UI out of ${dms_bin} -" >&2
    ls -la "${dms_runtime}/dms-shell/" >&2 || true
    tail -40 "${dms_extract_log}" >&2 || true
    exit 1
fi
dms_extracted_tree="${dms_versions[0]}"
if [ ! -f "${dms_extracted_tree}/DCommon/Widgets/DLogoShape.js" ]; then
    echo "ERROR: ${dms_extracted_tree} carries no DCommon/Widgets/DLogoShape.js -" >&2
    echo "       the DMS shell moved its wallpaper logo cubics." >&2
    exit 1
fi
if [ ! -f "${dms_extracted_tree}/assets/duxlogo.svg" ]; then
    echo "ERROR: ${dms_extracted_tree} carries no assets/duxlogo.svg -" >&2
    echo "       the DMS shell moved its logo asset." >&2
    exit 1
fi
if [ ! -f "${dms_extracted_tree}/matugen/vsix-build/duxlogo.png" ]; then
    echo "ERROR: ${dms_extracted_tree} carries no matugen/vsix-build/duxlogo.png -" >&2
    echo "       the DMS shell moved its matugen extension icon." >&2
    exit 1
fi

rm -rf "${dms_ui}"
mkdir -p "${dms_ui}"
cp -a "${dms_extracted_tree}/." "${dms_ui}/"
# The extraction is owned by uid 65534 and read-only (0555 dirs, 0444 files);
# the installed copy must be writable while branding and owned by root.
chmod -R u+w "${dms_ui}"
chown -R 0:0 "${dms_ui}"
rm -rf "${dms_extract}"

if [ ! -f "${dms_logo}" ]; then
    echo "ERROR: ${dms_logo} missing - the DMS wallpaper would keep the Dux penguin." >&2
    exit 1
fi
# The Material wallpaper and lock screen paint the "dankLogo" layer from the
# bezier cubics in DLogoShape.js; assets/duxlogo.svg is what the launcher,
# notifications, profile preview, greeter preview and process icons read.
cp -f "${dms_logo}" "${dms_ui}/DCommon/Widgets/DLogoShape.js"
cp -f /ctx/branding/bootlogo_zenith.svg "${dms_ui}/assets/duxlogo.svg"
# Source icon of the matugen VS Code theme extension; replace it as well.
cp -f /ctx/branding/logo.png "${dms_ui}/matugen/vsix-build/duxlogo.png"
echo "DMS desktop UI: ${dms_extracted_tree} -> ${dms_ui}" >&2
echo "replaced DMS wallpaper logo cubics: ${dms_ui}/DCommon/Widgets/DLogoShape.js" >&2
echo "replaced DMS logo asset: ${dms_ui}/assets/duxlogo.svg" >&2
echo "replaced DMS matugen extension icon: ${dms_ui}/matugen/vsix-build/duxlogo.png" >&2

# The dms package installs the application icon used by its desktop entries
# (dev.duxlabs.shell.desktop, notepad, dms-open) and the hicolor theme.
dms_app_icon=/usr/share/icons/hicolor/scalable/apps/dev.duxlabs.shell.svg
if [ ! -f "${dms_app_icon}" ]; then
    echo "ERROR: ${dms_app_icon} missing - the DMS app icon would keep the Dux penguin." >&2
    exit 1
fi
cp -f /ctx/branding/bootlogo_zenith.svg "${dms_app_icon}"
echo "replaced DMS app icon: ${dms_app_icon}" >&2

# ---- SHELL UI: run the DMS shell from the branded tree ---------------------
# Point every start path at the branded tree. The packaged user unit
# (dms.service) is started by graphical-session.target; the drop-in hands it
# DMS_SHELL_DIR so shellapp.ResolveConfig uses /usr/share/quickshell/dms and
# never extracts the embedded UI. The /etc/xdg/quickshell/dms symlink covers
# anything resolving the config by the XDG config name instead of an explicit
# path.
mkdir -p /usr/lib/systemd/user/dms.service.d
cat > /usr/lib/systemd/user/dms.service.d/10-zenith-shell-dir.conf << 'EOF'
[Service]
Environment=DMS_SHELL_DIR=/usr/share/quickshell/dms
EOF

mkdir -p /etc/xdg/quickshell
ln -sfn /usr/share/quickshell/dms /etc/xdg/quickshell/dms
echo "shell UI: DMS_SHELL_DIR and /etc/xdg/quickshell/dms -> /usr/share/quickshell/dms" >&2

# ---- Greeter cache: wipe at boot ------------------------------------------
# HOME for the greeter is /var/cache/dms-greeter. dms-greeter unpacks its
# embedded UI under $HOME/.cache/dms-greeter-shell/ there, and shellfs trusts an
# existing extraction as soon as its revision/ownership matches without
# re-reading the content. A partial or foreign extraction survives every boot
# and leaves the greeter with stale or unbranded QML. The Qt runtime itself
# (libdux-qt-runtime.so.0) is now installed from dux-qt-runtime in /usr/lib64,
# but wiping the whole cache still keeps the greeter self-healing and cleans
# out any runtime extraction left from an older image. The per-user slots under
# /var/cache/dms-greeter/users/ are left alone: dms-greeter sync recreates them
# from the user's ~/.config/dms.
mkdir -p /usr/lib/tmpfiles.d
cat > /usr/lib/tmpfiles.d/zenith-greeter-runtime.conf << 'EOF'
# Wipe the greeter's cache at boot so a stale or foreign extraction cannot
# survive. HOME for the greeter is /var/cache/dms-greeter; dms-greeter unpacks
# its embedded UI under .cache there and shellfs trusts a matching extraction
# without re-reading its content. Per-user slots in users/ are left alone.
R     /var/cache/dms-greeter/.cache -    -     -    -
EOF
echo "greeter cache wiped at boot: /var/cache/dms-greeter/.cache" >&2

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
