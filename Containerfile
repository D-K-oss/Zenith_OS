successfully downloaded text file (SHA: ae6ca89bb2bd1b7f0f22e557782b7f9c28b94d42)successfully downloaded text file (SHA: 0987b8b8e13f10e08bf379e3028d1a9a25067114)# Allow build scripts to be referenced without being copied into the final image
FROM scratch AS ctx
COPY build_files /
COPY branding /branding

# Base Image
FROM quay.io/fedora/fedora-bootc:44
## Other possible base images include:
# FROM ghcr.io/ublue-os/bazzite:latest
# FROM ghcr.io/ublue-os/bluefin-nvidia:stable
#
# ... and so on, here are more base images
# Universal Blue Images: https://github.com/orgs/ublue-os/packages
# Fedora base image: quay.io/fedora/fedora-bootc:44  <-- in use
# CentOS base images: quay.io/centos-bootc/centos-bootc:stream10

RUN sed -i '/^NAME=/d;/^PRETTY_NAME=/d;/^ID=/d;/^VARIANT_ID=/d' /usr/lib/os-release

RUN echo '' >> /usr/lib/os-release && \
    echo 'NAME="Zenith OS"' >> /usr/lib/os-release && \
    echo 'PRETTY_NAME="Zenith OS"' >> /usr/lib/os-release && \
    echo 'ID=fedora' >> /usr/lib/os-release && \
    echo 'VARIANT_ID=bootc' >> /usr/lib/os-release

RUN ln -sf ../usr/lib/os-release /etc/os-release

### [IM]MUTABLE /opt
## Some bootable images, like Fedora, have /opt symlinked to /var/opt, in order to
## make it mutable/writable for users. However, some packages write files to this directory,
## thus its contents might be wiped out when bootc deploys an image, making it troublesome for
## some packages. Eg, google-chrome, docker-desktop.
##
## Uncomment the following line if one desires to make /opt immutable and be able to be used
## by the package manager.

# RUN rm /opt && mkdir /opt

### MODIFICATIONS
## make modifications desired in your image and install packages by modifying the build.sh script
## the following RUN directive does all the things required to run "build.sh" as recommended.

# No Homebrew layer here: the ublue brew image ships /etc/profile.d/brew.sh and
# expects a linuxbrew user with /home/linuxbrew/.linuxbrew, neither of which
# exists on a plain fedora-bootc base, so every login shell printed
#   /etc/profile.d/brew.sh: line 6: .../bin/brew: Permission denied
# It also pulled in an extra image layer for nothing.
#
# build.sh is run through an explicit interpreter: it is committed with mode
# 100644 (the git blob is not executable), and executing it directly would
# fail the whole build with "permission denied" / buildah exit 126.
# expects a linuxbrew user with /home/linuxbrew/.linuxbrew, neither of which
# exists on a plain fedora-bootc base, so every login shell printed
#   /etc/profile.d/brew.sh: line 6: .../bin/brew: Permission denied
# It also pulled in an extra image layer for nothing.

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache \
    --mount=type=cache,dst=/var/log \
    --mount=type=tmpfs,dst=/tmp \
    /usr/bin/bash /ctx/build.sh

### KERNEL ARGUMENTS
## bootc owns the bootloader entries, so `splash` has to be declared here instead of
## in /etc/default/grub - editing grub defaults has no effect on a bootc image and is
## exactly why the Plymouth theme was never showing up at boot.
COPY kargs.d/ /usr/lib/bootc/kargs.d/

### LINTING
## Verify final image and contents are correct.
RUN bootc container lint
