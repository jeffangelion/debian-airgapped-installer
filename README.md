# Debian airgapped installer

Script for including desired packages in Debian .iso installer and autoinstalling them on target host

### Arguments
```
--input       [REQUIRED] path to Debian installer .iso file to modify
--packages    [REQUIRED] names of apt packages to include
--mirror      custom network mirror to download apt packages from (if none, defaults to http://deb.debian.org/debian)
--keep-files  keep the working directory and print its path after creating modified Debian installer .iso
--output      path to save modified Debian installer .iso file (if none, defaults to same directory as --input with -modified suffix)
--no-auto-install  do not mark packages as required (they will be available in the ISO repository, but not installed automatically)
--working-dir  parent directory for temporary files; a unique subdirectory is created inside it (default: system temp directory)
--arch         target architecture; defaults to the architecture from the ISO Release file
-q, --quiet    only warnings and errors; suppress progress
-v, --verbose  stream output from external tools
    --debug    verbose plus shell tracing (set -x)
```

By default the script prints its own progress, captures external tool output and shows it only if a command fails. `--verbose` streams that output; `--debug` also enables `set -x`. Errors and warnings are never suppressed. `--quiet` cannot be combined with `--verbose`/`--debug`.

### Requirements
+ [bsdtar](https://packages.debian.org/sid/libarchive-tools)
+ [xorriso](https://packages.debian.org/sid/xorriso)
+ [Debian .iso](http://get.debian.org/images/)

The build host APT state is not modified: package lists, status, preferences and cache are kept in the working directory. Package dependencies are resolved against a synthetic status generated from the ISO's own index, so packages installed on the build host do not affect the result.

Use a mirror that matches the ISO release. A newer mirror may pull newer dependencies than the ISO base system provides.

### Recommendations
+ consider using netinstall .iso since it's more lightweight
+ consider using [debootstrap](https://wiki.debian.org/Debootstrap) for giving APT on your Debian buildhost (and yourself) much less headache (also allows building on non-Debian hosts)

### Usage example
```shell
root@debian:/# ./debian-airgapped-installer.sh --input debian-12.12.0-amd64-netinst.iso --packages "ifenslave bridge-utils vlan openssh-server"
Extracting MBR from debian-12.12.0-amd64-netinst.iso
Extracting files from debian-12.12.0-amd64-netinst.iso to /tmp/tmp.jIH9hnNu2K/iso-content
Debian release: bookworm
Creating temp APT cache directory: /tmp/tmp.jIH9hnNu2K/apt-cache
Populating APT cache
Downloading custom package: ifenslave
Downloading custom package: bridge-utils
Downloading custom package: vlan
Downloading custom package: openssh-server
Repopulating APT cache
Creating pool directory for custom packages: /tmp/tmp.jIH9hnNu2K/iso-content/pool/main/custom
Moving custom packages to pool
Generating override file: /tmp/tmp.jIH9hnNu2K/indices/override
Generating config-deb: /tmp/tmp.jIH9hnNu2K/config-deb
Generating Packages.gz file
Calculating new checksums
NOTE: "File system loop detected" is not an error
find: File system loop detected; '/tmp/tmp.jIH9hnNu2K/iso-content/debian' is part of the same file system loop as '/tmp/tmp.jIH9hnNu2K/iso-content'.
Creating modified ISO: debian-12.12.0-amd64-netinst-modified.iso
Modified ISO successfully created: debian-12.12.0-amd64-netinst-modified.iso
root@debian:/#
```

### Interlude: how and why?
A wise man once said:
> How am I supposed to set up a bonding interface while accessing network mirror to download ifenslave requires bonding interface?

An other wise man replied:
> Yeah, you're right, we need to do something with it

So, here am I, none of two above, cracking this task by slapping together publically available knowledge

Now, once and for all, you CAN install Debian with all required packages on airgapped (permanently or temporarily) systems

### Too hardcore, eh?
Normally, you wouldn't need such solution, there are other (more fitting) options:
+ [Fully Automatic Installation](https://fai-project.org/FAIme/): Consider using it if you DO NOT need tweaking your disk configuration precisely, since it's fully unattended (thus the name)
+ [live-build](https://live-team.pages.debian.net/live-manual/html/live-manual/index.en.html): Consider using it if you need create your custom live environment (without any installation)

### Thanks
+ Thousands of people and organisations — for disabling [Debian PopCon](https://popcon.debian.org/) and/or installing Debian on Internet-disabled systems
+ Debian team — for not including packages for advanced network management (i.e. ifenslave, vlan, bridge-utils) even on DVD-1 based on popularity contest telemetry
+ My colleagues — for asking right question
+ My boss — for giving (indirect) motivation

### Sources:
+ https://wiki.debian.org/DebianInstaller/Modify/CD
+ https://wiki.debian.org/RepackBootableISO
+ https://wiki.debian.org/FtpMaster/Override
