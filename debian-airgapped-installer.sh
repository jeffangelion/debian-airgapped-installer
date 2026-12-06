#!/usr/bin/env bash
# SPDX-Identifier: AGPL-3.0-or-later
set -euo pipefail

# Sources:
# https://wiki.debian.org/DebianInstaller/Modify/CD
# https://wiki.debian.org/RepackBootableISO

# bsdtar -- libarchive-tools
# xorriso -- xorriso

function usage {
  printf "Usage: %s --input path/to/iso --packages \"package1 package2 .. packageN\" [ARGUMENTS]\n" "$(basename "$0")"
  echo "Arguments:"
  echo "--input       [REQUIRED] path to Debian installer .iso file to modify"
  echo "--packages    [REQUIRED] names of apt packages to include"
  echo "--mirror      custom network mirror to download apt packages from (if none, defaults to http://deb.debian.org/debian)"
  echo "--keep-files  keep the working directory and print its path after creating modified Debian installer .iso"
  echo "--output      path to save modified Debian installer .iso file (if none, defaults to same directory as --input with -modified suffix)"
  echo "--no-auto-install  do not mark packages as required (available in ISO repository, but not installed automatically)"
  echo "--working-dir  parent directory for temporary files (default: system temp directory)"
  exit 0
}

function cleanup {
  local status=$?
  trap - EXIT INT TERM

  if [[ -n "${working_dir:-}" && "$working_dir" != "/" ]]; then
    if (( keep_files )); then
      printf '\033[0;33mWorking directory kept: %s\033[0m\n' "$working_dir"
    else
      chmod -R u+w -- "$working_dir" 2>/dev/null || true
      rm -rf -- "$working_dir"
    fi
  fi

  exit "$status"
}

function apt_wrapper {
  read -ra apt_options <<< "$1"
  apt "${apt_options[@]}" \
  -o pkgCacheGen::Essential=none \
  -o Dir::Etc::sourcelist="$apt_cache_dir"/sources.list \
  -o Dir::Cache::archives="$apt_cache_dir" \
  -o Dir::Cache="$apt_cache_dir" &>/dev/null
}

input_iso=""
debian_mirror=""
needed_packages=""
output_iso=""
keep_files=0
auto_install=1
work_dir_base=""

[[ $# -eq 0 ]] && usage

while [[ $# -gt 0 ]]; do
  case $1 in
  --input)
  shift # past argument
  input_iso=$1
  shift # past value
  ;;
  --mirror)
  shift # past argument
  debian_mirror=$1
  shift # past value
  ;;
  --packages)
  shift # past argument
  needed_packages=$1
  shift # past value
  ;;
  --output)
  shift # past argument
  output_iso=$1
  shift # past value
  ;;
  --keep-files)
  shift # past argument
  keep_files=1
  ;;
  --no-auto-install)
  shift # past argument
  auto_install=0
  ;;
  --working-dir)
  shift # past argument
  if [[ $# -eq 0 || -z "$1" ]]; then
    printf 'Error: --working-dir requires a path\n' >&2
    exit 2
  fi
  work_dir_base=$1
  shift # past value
  ;;
  *)
  usage
  ;;
  esac
done

[[ -z "$needed_packages" ]] && echo "No custom packages, exiting..." && exit 0

# Variables
mirror_url="${debian_mirror:-http://deb.debian.org/debian}"
mirror_components='main'
iso_label=$(xorriso -indev "$input_iso" 2>&1 | grep 'Volume id' | awk -F\' '{print $2}')
working_dir=""
if [[ -n "$work_dir_base" ]]; then
  if [[ -e "$work_dir_base" && ! -d "$work_dir_base" ]]; then
    printf 'Error: --working-dir is not a directory: %s\n' "$work_dir_base" >&2
    exit 2
  fi
  mkdir -p -- "$work_dir_base"
  work_dir_base=$(realpath -e -- "$work_dir_base")
  working_dir=$(mktemp -d -- "$work_dir_base/debian-airgapped-installer.XXXXXXXX")
else
  working_dir=$(mktemp -d)
fi
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
new_files="$working_dir"/iso-content
apt_cache_dir="$working_dir"/apt-cache
config_deb="$working_dir"/config-deb
indices_dir="$working_dir"/indices
output_iso="${output_iso:-${input_iso::-4}-modified.iso}"
mbr_template="$working_dir"/isohdpfx.bin

# Split needed_packages string by whitespaces with 'read -a' and here-string (<<<)
read -ra needed_packages <<< "$needed_packages"

# Extract MBR template file to disk
printf '\033[0;33mExtracting MBR from %s\033[0m\n' "$input_iso"
dd if="$input_iso" bs=432 count=1 of="$mbr_template" &>/dev/null

# Extract input_iso files to new_files
# TODO: better cleanup before extracting
printf '\033[0;33mExtracting files from %s to %s\033[0m\n' "$input_iso" "$new_files"
mkdir -p "$new_files"
rm -rf "${new_files:?}"/* &>/dev/null || true
bsdtar -C "$new_files" -xf "$input_iso" &>/dev/null

# Get Debian release codename
debian_release=$(grep -e './dists/[a-z]*/Release' "$new_files"/md5sum.txt | awk -F/ '{print $3}')
printf '\033[0;33mDebian release: %s\033[0m\n' "$debian_release"

# Make new_files content writable
chmod -R +w "$new_files"

# Create APT cache directory
printf '\033[0;33mCreating temp APT cache directory: %s\033[0m\n' "$apt_cache_dir"
mkdir -p "$apt_cache_dir"
rm "${apt_cache_dir:?}"/* &>/dev/null || true

# Create custom APT sources.list for needed_packages
# TODO: add DEB882 support
cat >"$apt_cache_dir"/sources.list << EOF
deb $mirror_url $debian_release $mirror_components
EOF

# Populate APT cache
printf '\033[0;33mPopulating APT cache\033[0m\n'
apt_wrapper "update"

# Download needed_packages
for i in "${needed_packages[@]}"; do
  printf '\033[0;33mDownloading custom package: %s\033[0m\n' "$i"
  apt_wrapper "install --download-only --reinstall -y $i"
done

# Repopulate APT cache after 'poisoning' it
printf '\033[0;33mRepopulating APT cache\033[0m\n'
apt update &>/dev/null

# Create folder for needed_packages
# TODO: place needed_packages to same paths as in network mirror?
printf '\033[0;33mCreating pool directory for custom packages: %s\033[0m\n' "$new_files"/pool/main/custom
mkdir -p "$new_files"/pool/main/custom

# Move needed_packages to new_files
printf '\033[0;33mMoving custom packages to pool\033[0m\n'
mv "$apt_cache_dir"/*.deb "$new_files"/pool/main/custom

# Generate override
# By setting package priority to 'required', it will be installed by default
# More: https://wiki.debian.org/FtpMaster/Override
printf '\033[0;33mGenerating override file: %s\033[0m\n' "$indices_dir"/override
mkdir -p "$indices_dir"
rm -rf "${indices_dir:?}"/*
: >"$indices_dir"/override
if (( auto_install )); then
  for i in "${needed_packages[@]}"; do
    printf '%s required admin\n' "$i" >>"$indices_dir"/override
  done
fi

# Generate config-deb
printf '\033[0;33mGenerating config-deb: %s\033[0m\n' "$config_deb"
cat >"$config_deb" << EOF
Dir {
  ArchiveDir "$new_files";
  OverrideDir "$indices_dir";
  CacheDir "$indices_dir";
};
TreeDefault {
  Directory "pool/";
};
BinDirectory "pool/main" {
  Packages "dists/$debian_release/main/binary-amd64/Packages";
  BinOverride "override";
};
Default {
  Packages {
    Extensions ".deb";
  };
};
EOF

# Generate Packages.gz file
printf '\033[0;33mGenerating Packages.gz file\033[0m\n'
apt-ftparchive generate "$config_deb" &>/dev/null

# Generate Release file
printf '\033[0;33mCalculating new checksums\033[0m\n'
sed -i '/MD5Sum:/,$d' "$new_files"/dists/"$debian_release"/Release
apt-ftparchive release "$new_files"/dists/"$debian_release" >> "$new_files"/dists/"$debian_release"/Release
printf '\033[0;33mGenerating md5sum.txt\033[0m\n'
(
  cd "$new_files" || exit 1
  find . -type f \
    ! -name 'md5sum.txt' \
    ! -path './isolinux/*' \
    -print0 |
    sort -z |
    xargs -0 md5sum
) > "$new_files"/md5sum.txt

# Make new_files content read-only
chmod -R -w "$new_files"

# Create the new ISO image
printf '\033[0;33mCreating modified ISO: %s\033[0m\n' "$output_iso"
xorriso -as mkisofs \
  -r -V "$iso_label" \
  -o "$output_iso" \
  -J -joliet-long -cache-inodes \
  -isohybrid-mbr "$mbr_template" \
  -b isolinux/isolinux.bin \
  -c isolinux/boot.cat \
  -boot-load-size 4 -boot-info-table -no-emul-boot \
  -eltorito-alt-boot \
  -e boot/grub/efi.img \
  -no-emul-boot -isohybrid-gpt-basdat -isohybrid-apm-hfsplus \
  "$new_files" &>/dev/null

printf '\033[0;32mModified ISO successfully created: %s\033[0m\n' "$output_iso"

exit 0
