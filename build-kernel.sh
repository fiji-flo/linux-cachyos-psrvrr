#!/usr/bin/env bash
# Build a CachyOS kernel with the PSR+VRR test patch applied.
#
# Takes CachyOS's own linux-cachyos PKGBUILD for the requested kernel version,
# adds the patch from this directory, renames the package to
# linux-cachyos-psrvrr so it installs next to the stock kernel, and runs
# makepkg. Nothing is installed; the pacman command is printed at the end.
#
# The kernel source comes from a shallow git clone and is built in a tree that
# is kept between runs, so a later version only downloads and recompiles what
# changed. "-- --cleanbuild" throws the tree away and builds from scratch.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
patch_file=$here/0001-drm-i915-psr-allow-PSR-with-VRR-enabled.patch
suffix=psrvrr
workdir=${WORKDIR:-$here/build}
repo_url=https://github.com/CachyOS/linux-cachyos
source_url=https://github.com/CachyOS/linux
gitdir=$workdir/linux.git

usage() {
    cat <<USAGE
Usage: ${0##*/} [--prepare-only] [VERSION] [-- MAKEPKG_ARGS...]

VERSION   "running" (default): the CachyOS kernel currently booted
          "latest": whatever CachyOS currently ships
          or an explicit version-release such as 7.4.0-6

--prepare-only   write the patched PKGBUILD and stop before makepkg

Extra arguments after "--" go to makepkg, e.g. "-- --skippgpcheck", or
"-- --cleanbuild" to rebuild from scratch instead of incrementally.
Everything lives in \$WORKDIR (default: $here/build).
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
        die "$(uname -r) is not a CachyOS release kernel; pass a version such as 7.4.0-6 or 'latest'"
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

# Reset tracked files only, so packages from an earlier run are kept.
git -C "$repo" checkout -q -f --detach "$commit"
cd "$repo/linux-cachyos"
cp "$patch_file" .

# Evaluate the PKGBUILD the way makepkg would and run a snippet against it.
pkgbuild_eval() {
    bash -c 'error() { :; }; . ./PKGBUILD >/dev/null 2>&1; '"$1"
}

# The kernel source tag and the signing keys, as named by CachyOS's PKGBUILD.
# The tag is not always the package release: 7.4.0-6 builds tag cachyos-7.4.0-5.
tag=$(pkgbuild_eval 'printf %s "$_srcname"')
[[ $tag == cachyos-* ]] || die "cannot read the source tag from the PKGBUILD; its layout has changed"
valid_keys=$(pkgbuild_eval 'printf "%s\n" "${validpgpkeys[@]}"')

sed -i -E "s/^([[:space:]]*_pkgsuffix=cachyos(-lto|-gcc)?)$/\1-$suffix/" PKGBUILD
sums=$(grep -oE '^(b2|sha256|sha512)sums' PKGBUILD | head -n1) ||
    die "no checksum array found in PKGBUILD"
{
    echo
    echo "# ---- Added by ${0##*/} ----"
    echo
    echo "# PSR+VRR test patch, applied by prepare() with the others."
    echo "source+=(\"${patch_file##*/}\")"
    echo "$sums+=('SKIP')"
    echo
    printf '_psrvrr_gitdir=%q\n' "$gitdir"
    echo "declare -n _psrvrr_sums=$sums"
    cat <<'PKGBUILD_TAIL'

# Build in a git checkout that is kept between builds, instead of unpacking
# the release tarball: only what changed is downloaded and recompiled.
_psrvrr_sources=()
_psrvrr_checksums=()
for _psrvrr_i in "${!source[@]}"; do
    case ${source[_psrvrr_i]} in
        */"$_srcname".tar.gz | */"$_srcname".tar.gz.asc) continue ;;
    esac
    _psrvrr_sources+=("${source[_psrvrr_i]}")
    _psrvrr_checksums+=("${_psrvrr_sums[_psrvrr_i]}")
done
source=("${_psrvrr_sources[@]}")
_psrvrr_sums=("${_psrvrr_checksums[@]}")
unset -n _psrvrr_sums
unset _psrvrr_sources _psrvrr_checksums _psrvrr_i

eval "_psrvrr_upstream_$(declare -f prepare)"
prepare() {
    # The tree has a fixed name so that paths recorded by the build stay valid
    # from one kernel version to the next; the versioned name is a link to it.
    local tree=$srcdir/linux link=$srcdir/$_srcname
    if [[ -e $link && ! -L $link ]]; then
        error "$link is left over from a tarball build; delete it and run again."
        exit 1
    fi
    mkdir -p "$tree"
    git --git-dir="$_psrvrr_gitdir" --work-tree="$tree" \
        checkout -q -f --detach "refs/tags/$_srcname"
    # Remove files added by patches last time; ignored build output stays.
    git --git-dir="$_psrvrr_gitdir" --work-tree="$tree" clean -q -fd
    find "$srcdir" -maxdepth 1 -type l -lname linux -delete
    ln -s linux "$link"
    _psrvrr_upstream_prepare
}
PKGBUILD_TAIL
} >> PKGBUILD

grep -q "^[[:space:]]*_pkgsuffix=cachyos.*-$suffix\$" PKGBUILD ||
    die "could not rename the package; the PKGBUILD layout has changed"
grep -q '\[\[ \$src = \*\.patch \]\]' PKGBUILD ||
    die "this PKGBUILD does not apply patches from its source array; the layout has changed"
check=$(pkgbuild_eval 'printf "%s\n" "${source[@]}"; declare -F _psrvrr_upstream_prepare')
grep -q 'tar\.gz' <<<"$check" &&
    die "could not drop the source tarball from the PKGBUILD; its layout has changed"
grep -qx '_psrvrr_upstream_prepare' <<<"$check" ||
    die "could not wrap prepare() in the PKGBUILD; its layout has changed"

echo "==> patched PKGBUILD written to $PWD"
if [[ $prepare_only == yes ]]; then
    exit 0
fi

command -v makepkg >/dev/null || die "makepkg not found; this needs an Arch-based system"

info=$(makepkg --printsrcinfo)
grep -q "^pkgbase = linux-cachyos.*-$suffix\$" <<<"$info" || die "unexpected pkgbase in generated PKGBUILD"

# Kernel source: a shallow git repository holding only the tag being built.
# Moving to a new tag downloads just the objects that changed.
kgit() { git --git-dir="$gitdir" "$@"; }
if [[ ! -d $gitdir ]]; then
    git init -q --bare "$gitdir"
    kgit remote add origin "$source_url"
fi
if ! kgit rev-parse -q --verify "refs/tags/$tag^{commit}" >/dev/null; then
    echo "==> fetching kernel source $tag"
    kgit fetch --depth 1 origin "+refs/tags/$tag:refs/tags/$tag"
    for old in $(kgit tag -l 'cachyos-*'); do
        [[ $old == "$tag" ]] || kgit tag -d "$old" >/dev/null
    done
    kgit gc --auto -q
fi

# Release tags are PGP-signed. Accept only a signature from a key that
# CachyOS's PKGBUILD lists, as makepkg did for the release tarball.
if [[ " ${extra[*]} " != *" --skippgpcheck "* ]]; then
    signers=$(kgit verify-tag --raw "refs/tags/$tag" 2>&1 |
        awk '$1 == "[GNUPG:]" && $2 == "VALIDSIG" { print $3; print $NF }') || true
    verified=no
    while read -r key; do
        [[ -n $key ]] && grep -qxF "$key" <<<"$signers" && verified=yes
    done <<<"$valid_keys"
    if [[ $verified != yes ]]; then
        echo "The tag $tag has no valid signature from a key listed in CachyOS's PKGBUILD." >&2
        echo "If the keys are just missing from your keyring, import them with:" >&2
        echo "  gpg --recv-keys $(tr '\n' ' ' <<<"$valid_keys")" >&2
        echo "or skip the signature check: ${0##*/} $version -- --skippgpcheck" >&2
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
