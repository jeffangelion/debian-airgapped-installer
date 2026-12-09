#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
set -euo pipefail
export LC_ALL=C

# Sources:
# https://wiki.debian.org/DebianInstaller/Modify/CD
# https://wiki.debian.org/RepackBootableISO

# bsdtar -- libarchive-tools
# xorriso -- xorriso

verbosity=1
quiet_requested=0
verbose_requested=0

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  color_yellow=$'\033[0;33m'
  color_green=$'\033[0;32m'
  color_reset=$'\033[0m'
else
  color_yellow=''
  color_green=''
  color_reset=''
fi

if [[ -t 2 && -z "${NO_COLOR:-}" ]]; then
  color_warn=$'\033[0;33m'
  color_warn_reset=$'\033[0m'
else
  color_warn=''
  color_warn_reset=''
fi

function info {
  if (( verbosity >= 1 )); then
    printf '%s%s%s\n' "$color_yellow" "$*" "$color_reset"
  fi
}

function success {
  if (( verbosity >= 1 )); then
    printf '%s%s%s\n' "$color_green" "$*" "$color_reset"
  fi
}

function warn {
  printf '%sWARNING: %s%s\n' "$color_warn" "$*" "$color_warn_reset" >&2
}

function die {
  printf 'Error: %s\n' "$*" >&2
  exit 2
}

function default_output_iso {
  case "$1" in
  *.iso)
    printf '%s-modified.iso\n' "${1%.iso}"
    ;;
  *.ISO)
    printf '%s-modified.iso\n' "${1%.ISO}"
    ;;
  *)
    printf '%s-modified.iso\n' "$1"
    ;;
  esac
}

function run {
  local out="$working_dir/cmd.out"
  local err="$working_dir/cmd.err"
  local status=0

  : >"$out"
  : >"$err"

  if (( verbosity >= 2 )); then
    printf '+ %s\n' "$*" >&2
    "$@" || status=$?
  elif (( verbosity == 1 )); then
    "$@" >"$out" 2>"$err" || status=$?
  else
    "$@" >"$out" 2>"$err" || status=$?
  fi

  if (( status != 0 )); then
    printf '\nCommand failed (%d): %s\n' "$status" "$*" >&2
    if (( verbosity < 2 )); then
      [[ -s "$out" ]] && cat "$out" >&2
      [[ -s "$err" ]] && cat "$err" >&2
    fi
  fi

  return "$status"
}

function usage {
  cat <<EOF
Usage: $(basename "$0") --input path/to/iso --packages "package1 package2 .. packageN" [ARGUMENTS]
Arguments:
--input       [REQUIRED] path to Debian installer .iso file to modify
--packages    [REQUIRED] names of apt packages to include
--mirror      custom network mirror to download apt packages from (if none, defaults to http://deb.debian.org/debian)
--keep-files  keep the working directory and print its path after creating modified Debian installer .iso
--output      path to save modified Debian installer .iso file (if none, defaults to same directory as --input with -modified suffix)
--no-auto-install  do not mark packages as required (available in ISO repository, but not installed automatically)
--working-dir  parent directory for temporary files (default: system temp directory)
--arch        target architecture (default: detected from ISO)
-q, --quiet   only warnings and errors; suppress progress
-v, --verbose stream output from external tools
    --debug   verbose plus shell tracing (set -x)
EOF
}

function cleanup {
  local status=$?
  trap - EXIT INT TERM

  if [[ -n "${working_dir:-}" && "$working_dir" != "/" ]]; then
    if (( keep_files )); then
      warn "Working directory kept: $working_dir"
    else
      chmod -R u+w -- "$working_dir" 2>/dev/null || true
      rm -rf -- "$working_dir"
    fi
  fi

  exit "$status"
}

function apt_wrapper {
  run apt-get \
  -o pkgCacheGen::Essential=none \
  -o Dir::Etc::sourcelist="$apt_cache_dir"/sources.list \
  -o Dir::Etc::sourceparts="$apt_cache_dir"/empty.d \
  -o Dir::Etc::preferences="/dev/null" \
  -o Dir::Etc::preferencesparts="$apt_cache_dir"/empty.d \
  -o Dir::State::lists="$apt_cache_dir"/lists \
  -o Dir::State::status="$apt_cache_dir"/status \
  -o Dir::State::extended_states="$apt_cache_dir"/extended_states \
  -o Dir::Cache="$apt_cache_dir"/cache \
  -o Dir::Cache::archives="$apt_cache_dir"/archives \
  "$@"
}

function extract_packages_index {
  local base=$1
  local out="$apt_cache_dir/iso-Packages"
  local candidate

  for candidate in "$base"/Packages "$base"/Packages.gz "$base"/Packages.xz "$base"/Packages.bz2 "$base"/Packages.zst "$base"/Packages.lz4; do
    [[ -f "$candidate" ]] || continue
    case "$candidate" in
    *.gz)
      gzip -dc "$candidate" >"$out"
      ;;
    *.xz)
      command -v xz >/dev/null || die "required tool not found: xz"
      xz -dc "$candidate" >"$out"
      ;;
    *.bz2)
      command -v bzip2 >/dev/null || die "required tool not found: bzip2"
      bzip2 -dc "$candidate" >"$out"
      ;;
    *.zst)
      command -v zstd >/dev/null || die "required tool not found: zstd"
      zstd -dc "$candidate" >"$out"
      ;;
    *.lz4)
      command -v lz4 >/dev/null || die "required tool not found: lz4"
      lz4 -dc "$candidate" >"$out"
      ;;
    *)
      cat "$candidate" >"$out"
      ;;
    esac
    printf '%s\n' "$out"
    return 0
  done

  die "no Packages index found in $base"
}

function generate_iso_status {
  local packages_file=$1
  local available_file="$apt_cache_dir/available-debs"

  find "$new_files/pool" -type f -name '*.deb' -printf 'pool/%P\n' | sort >"$available_file"

  awk -v available_file="$available_file" '
    BEGIN {
      while ((getline line < available_file) > 0) {
        available[line] = 1
      }
      close(available_file)
    }
    function flush() {
      if (pkg != "" && ver != "" && arch != "" && fname in available) {
        print "Package: " pkg
        print "Status: install ok installed"
        print "Architecture: " arch
        print "Version: " ver
        if (multi != "") print "Multi-Arch: " multi
        if (essential != "") print "Essential: " essential
        print ""
      }
      pkg = ""; ver = ""; arch = ""; multi = ""; essential = ""; fname = ""
    }
    /^Package: /      { pkg = $2 }
    /^Version: /      { ver = $2 }
    /^Architecture: / { arch = $2 }
    /^Multi-Arch: /   { multi = $2 }
    /^Essential: /    { essential = $2 }
    /^Filename: /     { fname = $2 }
    /^$/              { flush() }
    END               { flush() }
  ' "$packages_file" >"$apt_cache_dir/status"

  [[ -s "$apt_cache_dir/status" ]] || {
    printf 'Error: generated empty dpkg status from %s\n' "$packages_file" >&2
    exit 2
  }

  awk -v RS='' -F'\n' '
    {
      pkg = ""; ver = ""; arch = ""
      for (i = 1; i <= NF; i++) {
        if ($i ~ /^Package: /) pkg = substr($i, 10)
        else if ($i ~ /^Version: /) ver = substr($i, 10)
        else if ($i ~ /^Architecture: /) arch = substr($i, 15)
      }
      if (pkg != "" && ver != "" && arch != "") {
        print pkg " " ver " " arch
      }
    }
  ' "$apt_cache_dir/status" >"$apt_cache_dir/available-packages"
}

input_iso=""
debian_mirror=""
needed_packages=""
output_iso=""
keep_files=0
auto_install=1
work_dir_base=""
target_arch=""

if [[ $# -eq 0 ]]; then
  usage >&2
  exit 2
fi

while [[ $# -gt 0 ]]; do
  case $1 in
  -h | --help)
  usage
  exit 0
  ;;
  -q | --quiet)
  quiet_requested=1
  verbosity=0
  shift # past argument
  ;;
  -v | --verbose)
  verbose_requested=1
  verbosity=2
  shift # past argument
  ;;
  --debug)
  verbose_requested=1
  verbosity=3
  shift # past argument
  ;;
  --input)
  [[ $# -ge 2 ]] || die "--input requires a value"
  input_iso=$2
  shift 2 # past argument and value
  ;;
  --mirror)
  [[ $# -ge 2 ]] || die "--mirror requires a value"
  debian_mirror=$2
  shift 2 # past argument and value
  ;;
  --packages)
  [[ $# -ge 2 ]] || die "--packages requires a value"
  needed_packages=$2
  shift 2 # past argument and value
  ;;
  --output)
  [[ $# -ge 2 ]] || die "--output requires a value"
  output_iso=$2
  shift 2 # past argument and value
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
  [[ $# -ge 2 ]] || die "--working-dir requires a path"
  work_dir_base=$2
  shift 2 # past argument and value
  ;;
  --arch)
  [[ $# -ge 2 ]] || die "--arch requires a value"
  target_arch=$2
  shift 2 # past argument and value
  ;;
  *)
  usage >&2
  exit 2
  ;;
  esac
done

if (( quiet_requested && verbose_requested )); then
  die "--quiet cannot be combined with --verbose/--debug"
fi

if (( verbosity >= 3 )); then
  PS4='+ ${BASH_SOURCE}:${LINENO}: '
  set -x
fi

[[ -n "$input_iso" ]] || die "--input is required"
[[ -f "$input_iso" && -r "$input_iso" ]] || die "cannot read input ISO: $input_iso"
[[ -z "$debian_mirror" || "$debian_mirror" != *$'\n'* ]] || die "invalid --mirror value"
[[ -z "$output_iso" || "$output_iso" != *$'\n'* ]] || die "invalid --output value"

read -ra needed_packages <<< "$needed_packages"
(( ${#needed_packages[@]} > 0 )) || die "--packages must not be empty"

for pkg in "${needed_packages[@]}"; do
  [[ "$pkg" != -* && "$pkg" != *[[:space:]]* ]] ||
    die "invalid package name: $pkg"
done

for tool in bsdtar xorriso apt-get apt-ftparchive dpkg-deb dd md5sum find awk sed grep sort xargs gzip realpath mktemp basename dirname cat; do
  command -v "$tool" >/dev/null ||
    die "required tool not found: $tool (apt-utils provides apt-ftparchive)"
done

# Variables
mirror_url="${debian_mirror:-http://deb.debian.org/debian}"
mirror_components='main'
if ! xorriso_output=$(xorriso -indev "$input_iso" 2>&1); then
  printf '%s\n' "$xorriso_output" >&2
  die "cannot read ISO volume label from $input_iso"
fi
iso_label=$(awk -F"'" '/Volume id/ { print $2; exit }' <<<"$xorriso_output")
if [[ -z "$iso_label" ]]; then
  printf '%s\n' "$xorriso_output" >&2
  die "cannot read ISO volume label from $input_iso"
fi
working_dir=""
if [[ -n "$work_dir_base" ]]; then
  if [[ -e "$work_dir_base" && ! -d "$work_dir_base" ]]; then
    die "--working-dir is not a directory: $work_dir_base"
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
mbr_template="$working_dir"/isohdpfx.bin

if [[ -z "$output_iso" ]]; then
  output_iso=$(default_output_iso "$input_iso")
fi

if [[ "$(realpath -m -- "$input_iso")" == "$(realpath -m -- "$output_iso")" ]]; then
  die "--output must differ from --input"
fi
if [[ -d "$output_iso" ]]; then
  die "--output points to a directory: $output_iso"
fi

output_dir=$(dirname -- "$output_iso")
if [[ ! -d "$output_dir" || ! -w "$output_dir" ]]; then
  die "output directory is not writable: $output_dir"
fi

# Extract input_iso files to new_files
# TODO: better cleanup before extracting
info "Extracting files from $input_iso to $new_files"
mkdir -p "$new_files"
rm -rf "${new_files:?}"/* || true
run bsdtar -C "$new_files" -xf "$input_iso"

# Get Debian release codename
mapfile -d '' -t release_files < <(
  find "$new_files/dists" -mindepth 2 -maxdepth 2 -type f -name Release -print0
)
if (( ${#release_files[@]} != 1 )); then
  die "expected exactly one dists/*/Release file, found ${#release_files[@]}"
fi
release_file=${release_files[0]}
debian_release=$(basename -- "$(dirname -- "$release_file")")
info "Debian release: $debian_release"

# Get target architecture
if [[ -z "$target_arch" ]]; then
  target_arch=$(awk '/^Architectures:/ { print $2; exit }' "$release_file")
fi
if [[ -z "$target_arch" ]]; then
  printf 'Error: cannot determine target architecture\n' >&2
  exit 2
fi
if [[ ! -d "$new_files/dists/$debian_release/main/binary-$target_arch" ]]; then
  printf 'Error: no Packages index for architecture %s\n' "$target_arch" >&2
  exit 2
fi
info "Target architecture: $target_arch"

# Make new_files content writable
chmod -R +w "$new_files"

# Create APT cache directory
info "Creating temp APT cache directory: $apt_cache_dir"
mkdir -p "$apt_cache_dir"
rm -rf "${apt_cache_dir:?}"/* || true
mkdir -p "$apt_cache_dir"/{lists,cache,archives,empty.d}
packages_base="$new_files/dists/$debian_release/main/binary-$target_arch"
iso_packages=$(extract_packages_index "$packages_base")
generate_iso_status "$iso_packages"
: >"$apt_cache_dir"/extended_states

# Create custom APT sources.list for needed_packages
# TODO: add DEB882 support
cat >"$apt_cache_dir"/sources.list << EOF
deb $mirror_url $debian_release $mirror_components
EOF

# Populate APT cache
info "Populating APT cache"
apt_wrapper update

# Download needed_packages
info "Downloading custom packages: ${needed_packages[*]}"
apt_wrapper install --download-only -y "${needed_packages[@]}"

# Create folder for needed_packages
# TODO: place needed_packages to same paths as in network mirror?
info "Creating pool directory for custom packages: $new_files/pool/main/custom"
mkdir -p "$new_files"/pool/main/custom

# Move needed_packages to new_files
info "Moving custom packages to pool"
for deb in "$apt_cache_dir"/archives/*.deb; do
  [[ -e "$deb" ]] || continue
  pkg=$(dpkg-deb -f "$deb" Package)
  ver=$(dpkg-deb -f "$deb" Version)
  arch=$(dpkg-deb -f "$deb" Architecture)

  if grep -Fxq "$pkg $ver $arch" "$apt_cache_dir/available-packages"; then
    info "Package already present, skipping: $pkg $ver"
    rm -f -- "$deb"
    continue
  fi

  mv -- "$deb" "$new_files"/pool/main/custom/
done

# Generate override
# By setting package priority to 'required', it will be installed by default
# More: https://wiki.debian.org/FtpMaster/Override
info "Generating override file: $indices_dir/override"
mkdir -p "$indices_dir"
rm -rf "${indices_dir:?}"/*
: >"$indices_dir"/override
if (( auto_install )); then
  for i in "${needed_packages[@]}"; do
    printf '%s required admin\n' "$i" >>"$indices_dir"/override
  done
fi

# Generate config-deb
info "Generating config-deb: $config_deb"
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
  Packages "dists/$debian_release/main/binary-$target_arch/Packages";
  BinOverride "override";
};
Default {
  Packages {
    Extensions ".deb";
  };
};
EOF

# Generate Packages.gz file
info "Generating Packages.gz file"
run apt-ftparchive generate "$config_deb"

# Keep all compressed Packages variants in sync with the regenerated index
packages_dir="$new_files/dists/$debian_release/main/binary-$target_arch"
for variant in "$packages_dir"/Packages.*; do
  [[ -e "$variant" ]] || continue
  case "${variant##*.}" in
  gz)
    gzip -9n -c "$packages_dir/Packages" >"$variant"
    ;;
  xz)
    if command -v xz >/dev/null; then
      xz -9e -c "$packages_dir/Packages" >"$variant"
    else
      rm -f -- "$variant"
    fi
    ;;
  bz2)
    if command -v bzip2 >/dev/null; then
      bzip2 -9 -c "$packages_dir/Packages" >"$variant"
    else
      rm -f -- "$variant"
    fi
    ;;
  zst)
    if command -v zstd >/dev/null; then
      zstd -19 -c "$packages_dir/Packages" >"$variant"
    else
      rm -f -- "$variant"
    fi
    ;;
  lz4)
    if command -v lz4 >/dev/null; then
      lz4 -9 -c "$packages_dir/Packages" >"$variant"
    else
      rm -f -- "$variant"
    fi
    ;;
  lzma)
    if command -v lzma >/dev/null; then
      lzma -9 -c "$packages_dir/Packages" >"$variant"
    else
      rm -f -- "$variant"
    fi
    ;;
  *)
    rm -f -- "$variant"
    ;;
  esac
done
[[ -f "$packages_dir/Packages.gz" ]] ||
  gzip -9n -c "$packages_dir/Packages" >"$packages_dir/Packages.gz"

# Generate Release file
info "Calculating new checksums"
sed -i '/MD5Sum:/,$d' "$new_files"/dists/"$debian_release"/Release
apt-ftparchive release "$new_files"/dists/"$debian_release" >> "$new_files"/dists/"$debian_release"/Release

for sig in Release.gpg InRelease; do
  if [[ -e "$new_files/dists/$debian_release/$sig" ]]; then
    rm -f -- "$new_files/dists/$debian_release/$sig"
    warn "Removed stale $sig; modified ISO is unsigned"
  fi
done

info "Generating md5sum.txt"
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
boot_opts=()

if [[ -f "$new_files/isolinux/isolinux.bin" ]]; then
  info "Extracting MBR from $input_iso"
  dd if="$input_iso" bs=432 count=1 of="$mbr_template" status=none
  boot_opts+=(
    -isohybrid-mbr "$mbr_template"
    -b isolinux/isolinux.bin
    -c isolinux/boot.cat
    -boot-load-size 4 -boot-info-table -no-emul-boot
  )
fi

if [[ -f "$new_files/boot/grub/efi.img" ]]; then
  if (( ${#boot_opts[@]} > 0 )); then
    boot_opts+=(-eltorito-alt-boot)
  fi
  boot_opts+=(
    -e boot/grub/efi.img
    -no-emul-boot -isohybrid-gpt-basdat
  )
  if [[ "$target_arch" == "amd64" ]]; then
    boot_opts+=(-isohybrid-apm-hfsplus)
  fi
fi

if (( ${#boot_opts[@]} == 0 )); then
  printf 'Error: no supported boot images found in ISO\n' >&2
  exit 2
fi

info "Creating modified ISO: $output_iso"
run xorriso -as mkisofs \
  -r -V "$iso_label" \
  -o "$output_iso" \
  -J -joliet-long -cache-inodes \
  "${boot_opts[@]}" \
  "$new_files"

success "Modified ISO successfully created: $output_iso"
