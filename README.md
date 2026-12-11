# Debian airgapped installer

Script for including desired packages in Debian .iso installer and autoinstalling them on target host

### Arguments
```
--input       [REQUIRED] path to Debian installer .iso file to modify
--packages    names of apt packages to include ([REQUIRED] unless --udebs is used)
--mirror      custom network mirror to download apt packages from (if none, defaults to http://deb.debian.org/debian)
--keep-files  keep the working directory and print its path after creating modified Debian installer .iso
--output      path to save modified Debian installer .iso file (if none, defaults to same directory as --input with -modified suffix)
--manifest    write <output>.manifest next to the ISO with added packages, versions and SHA256
--udebs       add local .udeb files (space separated)
--no-auto-install  do not mark packages as required (they will be available in the ISO repository, but not installed automatically)
--working-dir  parent directory for temporary files; a unique subdirectory is created inside it (default: system temp directory)
--arch         target architecture; defaults to the architecture from the ISO Release file
-q, --quiet    only warnings and errors; suppress progress
-v, --verbose  stream output from external tools
    --debug    verbose plus shell tracing (set -x)
```

By default the script prints its own progress, captures external tool output and shows it only if a command fails. `--verbose` streams that output; `--debug` also enables `set -x`. Errors and warnings are never suppressed. `--quiet` cannot be combined with `--verbose`/`--debug`.

With `--manifest`, the script writes `<output>.manifest` next to the resulting ISO. The file contains the input and output paths, Debian release, architecture, the udebs and packages actually added to the ISO (including dependencies) with their versions, and the SHA256 checksum of the output image.

`--udebs` accepts local `.udeb` files only, space separated (like `--packages`). The script reads `Package`, `Version`, `Architecture`, `Installer-Target-Packages`, `Installer-Requires-EFI` and `Installer-Target-Architectures` from each udeb. Target `.deb` packages declared in `Installer-Target-Packages` are downloaded and indexed automatically, but are not marked as `required`. Installer-side udeb `Depends`/`Pre-Depends` are not validated here; use `d-i-modules/tools/add-udebs-to-iso.sh --check-only` when you need that check. The modules still install their target packages via `apt-install`, so the target apt must see the ISO (DVD-1 or a local repository). To load the modules automatically, add `d-i anna/choose_modules string netcfg-lag esp-raid` (or your module names) to the preseed.

### Requirements
+ [bsdtar](https://packages.debian.org/sid/libarchive-tools)
+ [xorriso](https://packages.debian.org/sid/xorriso)
+ [apt-utils](https://packages.debian.org/sid/apt-utils) (`apt-ftparchive`)
+ [Debian .iso](http://get.debian.org/images/)
+ root access, network access to a Debian mirror (or a local mirror) and free disk space for the ISO, the working tree and downloaded packages

The build host APT state is not modified: package lists, status, preferences and cache are kept in the working directory. Package dependencies are resolved against a synthetic status generated from the ISO's own index, so packages installed on the build host do not affect the result.

Use a mirror that matches the ISO release. A newer mirror may pull newer dependencies than the ISO base system provides.

### Recommendations
+ consider using netinstall .iso since it's more lightweight
+ consider using [debootstrap](https://wiki.debian.org/Debootstrap) for giving APT on your Debian buildhost (and yourself) much less headache (also allows building on non-Debian hosts)

### Building in a clean environment

The script needs a Debian userland (`apt`, `apt-ftparchive`, `bsdtar`, `xorriso`). On non-Debian hosts use a debootstrap chroot or a Debian container.

```shell
sudo apt-get install -y debootstrap
export CHROOT=/var/tmp/debian-airgapped-test/bookworm
sudo debootstrap --arch=amd64 --variant=minbase \
  --include=libarchive-tools,xorriso,apt-utils,ca-certificates \
  bookworm "$CHROOT" http://deb.debian.org/debian

sudo mkdir -p "$CHROOT/build/repo" "$CHROOT/build/iso" "$CHROOT/build/work"
sudo mount --bind "$PWD" "$CHROOT/build/repo"
sudo mount --bind "$(dirname "$ISO")" "$CHROOT/build/iso"
sudo mount -t proc proc "$CHROOT/proc"
sudo mount --rbind /dev "$CHROOT/dev"
sudo mount --rbind /sys "$CHROOT/sys"

sudo chroot "$CHROOT" /bin/bash -lc '
  cd /build/repo
  ./debian-airgapped-installer.sh \
    --input /build/iso/debian-12.12.0-amd64-netinst.iso \
    --output /build/work/modified.iso \
    --packages "ifenslave bridge-utils vlan openssh-server" \
    --working-dir /build/work
'
```

Use the `debootstrap` release matching the ISO codename (`bookworm` for Debian 12, `trixie` for Debian 13). On Rocky Linux, run the same commands inside a Debian container (`podman run --rm -it -v ... debian:bookworm bash`) instead of installing Debian tools on the host.

### Verification

```shell
# verify the checksums inside the modified ISO
(cd mount-point && md5sum -c md5sum.txt)

# verify that all dependencies are available without network access
apt-get install --simulate --no-download <package>

# boot test in a VM without network
qemu-system-x86_64 -m 2048 -cdrom modified.iso -boot d -net none
```

### Limitations
+ The modified ISO is unsigned; stale `Release.gpg`/`InRelease` files are removed.
+ `--mirror` must match the ISO release.
+ `amd64` with the BIOS+EFI layout is the primary tested target; other architectures use the detected `binary-<arch>` index and EFI-only boot layout when the ISO provides it.


### Usage example
```shell
root@debian:/# ./debian-airgapped-installer.sh --input debian-12.12.0-amd64-netinst.iso --packages "ifenslave bridge-utils vlan openssh-server"
Extracting files from debian-12.12.0-amd64-netinst.iso to /tmp/tmp.jIH9hnNu2K/iso-content
Debian release: bookworm
Target architecture: amd64
Creating temp APT cache directory: /tmp/tmp.jIH9hnNu2K/apt-cache
Populating APT cache
Downloading custom packages: ifenslave bridge-utils vlan openssh-server
Creating pool directory for custom packages: /tmp/tmp.jIH9hnNu2K/iso-content/pool/main/custom
Moving custom packages to pool
Generating override file: /tmp/tmp.jIH9hnNu2K/indices/override
Generating config-deb: /tmp/tmp.jIH9hnNu2K/config-deb
Generating Packages.gz file
Calculating new checksums
Generating md5sum.txt
Extracting MBR from debian-12.12.0-amd64-netinst.iso
Creating modified ISO: debian-12.12.0-amd64-netinst-modified.iso
Modified ISO successfully created: debian-12.12.0-amd64-netinst-modified.iso
root@debian:/#
```

### Interlude: how and why?
A wise man once said:
> How am I supposed to set up a bonding interface while accessing network mirror to download ifenslave requires bonding interface?

Another wise man replied:
> Yeah, you're right, we need to do something with it

So, here am I, neither of the two above, cracking this task by slapping together publicly available knowledge

Now, once and for all, you CAN install Debian with all required packages on airgapped (permanently or temporarily) systems

### Too hardcore, eh?
Normally, you wouldn't need such solution, there are other (more fitting) options:
+ [Fully Automatic Installation](https://fai-project.org/FAIme/): Consider using it if you DO NOT need tweaking your disk configuration precisely, since it's fully unattended (thus the name)
+ [live-build](https://live-team.pages.debian.net/live-manual/html/live-manual/index.en.html): Consider using it if you need to create your custom live environment (without any installation)

### Thanks
+ Thousands of people and organisations — for disabling [Debian PopCon](https://popcon.debian.org/) and/or installing Debian on Internet-disabled systems
+ Debian team — for not including packages for advanced network management (i.e. ifenslave, vlan, bridge-utils) even on DVD-1 based on popularity contest telemetry
+ My colleagues — for asking the right question
+ My boss — for giving (indirect) motivation

### Sources:
+ https://wiki.debian.org/DebianInstaller/Modify/CD
+ https://wiki.debian.org/RepackBootableISO
+ https://wiki.debian.org/FtpMaster/Override
