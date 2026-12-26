#!/usr/bin/env bash
# Build a CachyOS kernel with the PSR+VRR test patch applied.
#
# Takes CachyOS's own linux-cachyos PKGBUILD for the requested kernel version,
# adds the patch from this directory, renames the package to
# linux-cachyos-psrvrr so it installs next to the stock kernel, and runs
# makepkg. Nothing is installed; the pacman command is printed at the end.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
patch_file=$here/0001-drm-i915-psr-allow-PSR-with-VRR-enabled.patch
suffix=psrvrr
workdir=${WORKDIR:-$here/build}
repo_url=https://github.com/CachyOS/linux-cachyos

usage() {
    cat <<USAGE
Usage: ${0##*/} [--prepare-only] [VERSION] [-- MAKEPKG_ARGS...]

VERSION   "running" (default): the CachyOS kernel currently booted
          "latest": whatever CachyOS currently ships
          or an explicit version-release such as 7.3.9-1

--prepare-only   write the patched PKGBUILD and stop before makepkg

Extra arguments after "--" go to makepkg, e.g. "-- --skippgpcheck".
The build tree lives in \$WORKDIR (default: $here/build).
USAGE
}

die() { echo "error: $*" >&2; exit 1; }

prepare_only=no
version=running
extra=()
while (($#)); do
    case $1 in
        -h|--help) usage; exit 0 ;;
        --prepare-only) prepare_only=yes ;;
        --) shift; extra=("$@"); break ;;
        -*) usage >&2; exit 1 ;;
        *) version=$1 ;;
    esac
    shift
done

if [[ $version == running ]]; then
    [[ $(uname -r) =~ ^([0-9]+\.[0-9]+\.[0-9]+)-([0-9]+)-cachyos ]] ||
        die "$(uname -r) is not a CachyOS release kernel; pass a version such as 7.3.9-1 or 'latest'"
    version=${BASH_REMATCH[1]}-${BASH_REMATCH[2]}
fi

# Version-release of the linux-cachyos PKGBUILD at commit $1.
pkgbuild_version() {
    git -C "$repo" show "$1:linux-cachyos/PKGBUILD" 2>/dev/null | awk -F= '
        /^_major=/ && !major { major = $2 }
        /^_minor=/ && !minor_seen { minor = $2; minor_seen = 1 }
        /^pkgrel=/ && !rel { rel = $2 }
        END { print major "." minor "-" rel }'
}

repo=$workdir/linux-cachyos
mkdir -p "$workdir"
if [[ -d $repo/.git ]]; then
    git -C "$repo" fetch -q origin
else
    git clone -q "$repo_url" "$repo"
fi

commit=
if [[ $version == latest ]]; then
    commit=$(git -C "$repo" rev-parse origin/HEAD)
    version=$(pkgbuild_version "$commit")
else
    # Newest commit whose PKGBUILD carries exactly this version-release.
    for c in $(git -C "$repo" log origin/HEAD --format=%H -n 500 -- linux-cachyos/PKGBUILD); do
        if [[ $(pkgbuild_version "$c") == "$version" ]]; then
            commit=$c
            break
        fi
    done
    [[ -n $commit ]] || die "no linux-cachyos PKGBUILD found for $version; try 'latest'"
fi
echo "==> linux-cachyos $version (commit ${commit:0:12})"

# Reset tracked files only, so downloaded sources from an earlier run are kept.
git -C "$repo" checkout -q -f --detach "$commit"
cd "$repo/linux-cachyos"
cp "$patch_file" .

sed -i -E "s/^([[:space:]]*_pkgsuffix=cachyos(-lto|-gcc)?)$/\1-$suffix/" PKGBUILD
sums=$(grep -oE '^(b2|sha256|sha512)sums' PKGBUILD | head -n1) ||
    die "no checksum array found in PKGBUILD"
cat >> PKGBUILD <<PKGBUILD_TAIL

# Added by ${0##*/}: PSR+VRR test patch, applied by prepare() with the others.
source+=("${patch_file##*/}")
$sums+=('SKIP')
PKGBUILD_TAIL

grep -q "^[[:space:]]*_pkgsuffix=cachyos.*-$suffix\$" PKGBUILD ||
    die "could not rename the package; the PKGBUILD layout has changed"
grep -q '\[\[ \$src = \*\.patch \]\]' PKGBUILD ||
    die "this PKGBUILD does not apply patches from its source array; the layout has changed"

echo "==> patched PKGBUILD written to $PWD"
if [[ $prepare_only == yes ]]; then
    exit 0
fi

command -v makepkg >/dev/null || die "makepkg not found; this needs an Arch-based system"

info=$(makepkg --printsrcinfo)
grep -q "^pkgbase = linux-cachyos.*-$suffix\$" <<<"$info" || die "unexpected pkgbase in generated PKGBUILD"

# The source tarball is PGP-signed; fail now rather than after the download.
if [[ ! " ${extra[*]} " == *" --skippgpcheck "* ]]; then
    missing=()
    while read -r key; do
        gpg --list-keys "$key" >/dev/null 2>&1 || missing+=("$key")
    done < <(sed -n 's/^[[:space:]]*validpgpkeys = //p' <<<"$info")
    if ((${#missing[@]})); then
        echo "The kernel source is signed with keys missing from your keyring. Import them with:" >&2
        echo "  gpg --recv-keys ${missing[*]}" >&2
        echo "or skip the signature check (checksums still apply): ${0##*/} $version -- --skippgpcheck" >&2
        exit 1
    fi
fi

makepkg --syncdeps "${extra[@]}"

# Record what was built (update-kernel.sh installs from this list).
pkgs=()
while read -r pkg; do
    [[ -f $pkg ]] && pkgs+=("$pkg")
done < <(makepkg --packagelist)
((${#pkgs[@]})) || die "makepkg finished but produced no package files"
printf '%s\n' "${pkgs[@]}" > "$workdir/packages.list"

echo
echo "==> Built. Install next to your current kernel with:"
echo "  sudo pacman -U ${pkgs[*]}"
