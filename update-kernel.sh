#!/usr/bin/env bash
# Bring linux-cachyos-psrvrr up to the version of the installed linux-cachyos.
#
# Run it after "pacman -Syu". If the stock kernel is newer than the patched
# one, it asks, builds the patched kernel and installs it with "sudo pacman -U".
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
suffix=psrvrr
workdir=${WORKDIR:-$here/build}
list=$workdir/packages.list
hook=${DESTDIR:-}/etc/pacman.d/hooks/zz-$suffix-kernel.hook   # DESTDIR: for testing

usage() {
    cat <<USAGE
Usage: ${0##*/} [-y] [-- MAKEPKG_ARGS...]
       sudo ${0##*/} --hook | --unhook

  -y        build and install without asking
  --hook    make pacman print a reminder when linux-cachyos is updated
  --unhook  remove that reminder

Arguments after "--" go to makepkg, e.g. "-- --skippgpcheck". CachyOS's
PKGBUILD options are environment variables, e.g. _processor_opt=GENERIC_V3.
USAGE
}

die() { echo "error: $*" >&2; exit 1; }

pkg_version() { pacman -Q "$1" 2>/dev/null | awk '{print $2}'; }

# True if packages.list names existing package files of version $1.
built_for() {
    [[ -s $list ]] || return 1
    local pkg
    while read -r pkg; do
        [[ -f $pkg && ${pkg##*/} == linux-cachyos*-"$suffix"*-"$1"-* ]] || return 1
    done < "$list"
}

assume_yes=no
extra=()
while (($#)); do
    case $1 in
        -h|--help) usage; exit 0 ;;
        -y) assume_yes=yes ;;
        --hook)
            ((EUID == 0)) || die "run with sudo"
            [[ $here != *$'\n'* ]] || die "the path to this directory must not contain a newline"
            install -d "${hook%/*}"
            cat > "$hook" <<HOOK
[Trigger]
Operation = Install
Operation = Upgrade
Type = Package
Target = linux-cachyos

[Action]
Description = linux-cachyos changed. To rebuild linux-cachyos-$suffix run: $here/${0##*/}
When = PostTransaction
Exec = /usr/bin/true
HOOK
            echo "Installed $hook"
            exit 0 ;;
        --unhook)
            ((EUID == 0)) || die "run with sudo"
            rm -f "$hook"
            echo "Removed $hook"
            exit 0 ;;
        --) shift; extra=("$@"); break ;;
        *) usage >&2; exit 1 ;;
    esac
    shift
done

((EUID != 0)) || die "run as your normal user; sudo is only used for the install step"

want=$(pkg_version linux-cachyos)
[[ -n $want ]] || die "linux-cachyos is not installed; it is needed as the version to follow"
have=$(pkg_version "linux-cachyos-$suffix") || true

if [[ $want == "$have" ]]; then
    echo "linux-cachyos-$suffix $have is up to date."
    exit 0
fi

echo "linux-cachyos is $want, linux-cachyos-$suffix is ${have:-not installed}."
if [[ $assume_yes != yes ]]; then
    read -r -p "Build and install linux-cachyos-$suffix $want now? [y/N] " answer
    [[ $answer == [yY]* ]] || exit 0
fi

if built_for "$want"; then
    echo "Already built; installing."
else
    "$here/build-kernel.sh" "$want" -- --clean "${extra[@]}"
fi

mapfile -t pkgs < "$list"
if ! sudo pacman -U "${pkgs[@]}"; then
    die "install failed; run this script again to retry without rebuilding"
fi

# Drop packages and source tarballs left over from earlier versions.
dir=$workdir/linux-cachyos/linux-cachyos
for old in "$dir"/linux-cachyos*-"$suffix"-*.pkg.tar.* "$dir"/cachyos-*.tar.gz*; do
    [[ -f $old ]] || continue
    grep -qxF "$old" "$list" && continue
    [[ ${old##*/} == cachyos-"$want".tar.gz* ]] && continue
    rm -f "$old"
done
