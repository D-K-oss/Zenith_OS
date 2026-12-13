<img width="1376" height="768" alt="zenith_OS" src="https://github.com/user-attachments/assets/3fda76db-dd83-4a03-90b7-718a6321c7be" />

# 🌌 Zenith OS [![Build container image](https://github.com/D-K-oss/Zenith_OS/actions/workflows/build.yml/badge.svg)](https://github.com/D-K-oss/Zenith_OS/actions/workflows/build.yml)

Zenith OS is an immutable, containerized operating system built on **Fedora Bootc**
(`quay.io/fedora/fedora-bootc`). It is engineered to deliver maximum stability, atomic
system updates, and a fully themed dark desktop experience out of the box.

Thanks to the underlying `bootc` architecture, the entire operating system is managed,
built, and distributed just like a standard OCI container image, making customization
and deployment incredibly straightforward.

---

## 🚀 Key Features

* **Immutable Core:** A transactional system powered by `fedora-bootc`. System updates
  are strictly atomic: they either succeed completely or automatically roll back on failure.
* **Fedora Bootc base:** Built directly on `quay.io/fedora/fedora-bootc`, no third party
  base image or private registry to depend on.
* **Plymouth boot splash:** The `hexagon` theme is applied *and* baked into the
  initramfs, and `splash` is declared through `/usr/lib/bootc/kargs.d/` so it actually
  reaches the kernel command line.
* **Flatpak ready:** Flatpak plus a system wide Flathub remote, registered with
  `--system` so it is available to every user.
* **Themed dark desktop:** Dark wallpaper set (`default-dark`, `default-light`,
  `default-classic`) with `prefer-dark` defaults shipped via a system wide dconf
  database, plus the Dank (DMS) shell on `niri`.
* **Optimized image:** Single DNF transactions, no weak dependencies, trimmed timers,
  cleaned caches.
* **Automated CI/CD:** Fully automated installation media and disk image generation
  powered by GitHub Actions.

---

## 🛠️ Repository Structure

* `Containerfile`: The blueprint of the operating system. Defines the base image,
  metadata overrides, kernel arguments and custom tweaks.
* `kargs.d/`: `bootc`-managed kernel arguments (TOML). This — **not** `/etc/default/grub`
  — is how a bootc image asks for `splash`.
* `build_files/`: Everything that gets baked into the image:
    * `build.sh`: the main build script (packages, branding, plymouth, dconf, dracut).
    * `branding/`, `hexagon/`: Plymouth theme, logos, ASCII art.
    * `dconf/`: system wide defaults (dark theme, wallpapers, terminal of choice).
    * `dot_config/`: per-user defaults shipped into `/etc/skel` (`niri`, `kitty`).
* `branding/`: Source assets for the wallpaper set and fastfetch config.
* `.github/workflows/`: CI/CD automation:
    * `build.yml`: compiles and publishes the OS container image to GHCR.
    * `build-disk.yml`: converts the container image into deployable bare-metal and
      virtual disk formats using `bootc-image-builder`.
* `disk_config/`: Partitioning and filesystem layout configurations:
    * `disk.toml`: QCOW2 virtual disk image.
    * `iso.toml`: Anaconda installer ISO.
* `recipe.yml`: Reference/legacy configuration kept for documentation purposes; the
  image itself is built from the `Containerfile`.

---

## 📦 Generated Artifacts

The build workflow automatically produces two distinct types of artifacts, which can be
downloaded as a `.zip` file from the **Actions** tab of your GitHub repository:

### 1. QCOW2 Image (`qcow2-image`)
A pre-installed, bootable virtual disk image.
* **Best for:** High-performance Type-1 and Type-2 virtualization environments like
  QEMU/KVM (`virt-manager`), Proxmox, or GNOME Boxes.
* **How to use:** Create a new virtual machine, select "Import existing disk image",
  and point it directly to this file.

### 2. Anaconda ISO (`anaconda-iso-image`)
A traditional bootable installer featuring the graphical Fedora Anaconda wizard.
* **Best for:** Bare-metal installations on physical hardware or traditional hypervisors
  (VirtualBox, VMware).
* **How to use:** Flash the ISO onto a USB drive using **Ventoy** (highly recommended
  for bootc deployments) or **Rufus** (written in DD Image mode), then boot your target
  machine from the USB drive.

---

## 🏗️ How to Trigger Disk Generation

The workflows are automated to trigger on specific file modifications, but they can also
be launched on-demand.

To manually trigger a new image build:
1. Navigate to the **Actions** tab of your GitHub repository.
2. Select the **Build disk images** workflow from the left sidebar.
3. Click the **Run workflow** dropdown menu on the right.
4. Select your target platform architecture (`amd64` for standard desktop/server
   hardware) and click the green **Run workflow** button.

---

## 👤 Credits and Technologies
* Powered by [Fedora Bootc](https://github.com/containers/bootc)
* Base image: [quay.io/fedora/fedora-bootc](https://quay.io/repository/fedora/fedora-bootc)
* Plymouth `hexagon` theme by [Aditya Shakya (@adi1090x)](https://github.com/adi1090x)
* Desktop shell: [DankMaterialShell](https://github.com/AvengeMedia/dankmaterialshell) on [niri](https://github.com/YaLTeR/niri)
