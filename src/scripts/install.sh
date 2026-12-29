#!/bin/sh
# Installs Kissly (https://kissly.dev) on Linux:
#
#     curl -fsSL https://kissly.dev/install | sh
#
# It does this, in this order:
#   1. Looks whether Kissly runs on this machine, and stops if it does not.
#   2. Downloads one program, about 12 MB, from Kissly's releases on GitHub,
#      and compares its SHA-256 with the one written below.
#   3. Puts it in place as ~/.local/bin/kissly, where an older one may be.
#   4. Says what is still missing: that folder on your PATH, or Node.js.
#
# It needs no sudo, changes no other file, and sends nothing about you.
#
# Another folder, or another version:
#     curl -fsSL https://kissly.dev/install | KISSLY_DIR=/opt/bin sh
#     curl -fsSL https://kissly.dev/install | KISSLY_VERSION=0.1.0 sh
#
# To remove Kissly, delete that program and the folder ~/.cache/kissly.

{ # The shell reads up to the last line before it runs any: half of this does nothing.
set -u

# Written here when a release is made (src/scripts/release.zig).
version_here=@VERSION@
sha256_x86_64=@SHA256_X86_64@
sha256_aarch64=@SHA256_AARCH64@

releases=https://github.com/hireAlanAyala/kissly/releases
guide=https://github.com/hireAlanAyala/kissly/blob/main/docs/guide/build-dev-deploy.md

# A name to search for, what is wrong, why, and what to do.
refuse() {
    printf 'error[%s]: %s\n  = saved: nothing was changed\n' "$1" "$2" >&2
    printf '  = why: %s\n  = help: %s\n' "$3" "$4" >&2
    exit 1
}

has() { command -v "$1" >/dev/null 2>&1; }

# From an address, into a file.
download() {
    if has curl; then
        if [ -t 2 ]; then show=-#; else show=-sS; fi
        curl --proto '=https' -fL "$show" -o "$2" "$1"
    else
        wget -qO "$2" "$1"
    fi
}

# 1. The machine.

system=$(uname -s)
case $system in
Linux) ;;
Darwin) refuse system_other "Kissly runs on Linux, and this is a Mac" \
    "its server is built on what Linux alone has (io_uring)" \
    "use a Linux virtual machine, and type this there: $guide#on-windows-or-a-mac" ;;
MINGW* | MSYS* | CYGWIN*) refuse system_other "Kissly runs on Linux, and this is Windows" \
    "its server is built on what Linux alone has (io_uring)" \
    "use WSL 2, and type this in its terminal: $guide#on-windows-or-a-mac" ;;
*) refuse system_other "Kissly runs on Linux, and this is $system" \
    "its server is built on what Linux alone has (io_uring)" "use a machine with Linux" ;;
esac

machine=$(uname -m)
case $machine in
x86_64 | amd64)
    processor=x86_64 sha256=$sha256_x86_64 features='avx2 bmi2 fma movbe aes'
    newer="a PC of 2015 or later has it. A virtual machine has it when it is given its"
    newer="$newer host's processor"
    ;;
aarch64 | arm64)
    processor=aarch64 sha256=$sha256_aarch64 features=aes
    newer="use another machine. A Raspberry Pi 5 has it, and a Raspberry Pi 4 does not"
    ;;
*) refuse processor_other "there is no Kissly for this processor, $machine" \
    "it is made for x86_64 and aarch64" "use a machine with one of the two" ;;
esac
if [ "$(getconf LONG_BIT 2>/dev/null)" = 32 ]; then
    refuse processor_other "this Linux is a 32-bit one" "Kissly is a 64-bit program" \
        "install the 64-bit edition of your system"
fi
for feature in $features; do
    [ -r /proc/cpuinfo ] || break
    grep -qw "$feature" /proc/cpuinfo || refuse processor_old \
        "this processor lacks an instruction set that Kissly uses, $feature" \
        "the program would stop with \"illegal instruction\"" "$newer"
done

# "ldd (Ubuntu GLIBC 2.35-0ubuntu3) 2.35", or "musl libc (x86_64)".
libc=$(ldd --version 2>&1 | sed -n 1p)
case $libc in
*musl*) refuse libc_other "this Linux has the C library musl, as Alpine does" \
    "Kissly needs the other one, glibc, 2.28 or later" "use Ubuntu, Debian or Fedora" ;;
*' 2.'[0-9]*)
    minor=${libc##* 2.}
    [ "${minor%%[!0-9]*}" -ge 28 ] || refuse libc_old \
        "this Linux is too old: its C library is glibc 2.${minor%%[!0-9]*}" \
        "Kissly needs glibc 2.28 or later, and so does Node.js 22" \
        "use a newer one, such as Ubuntu 22.04 or Debian 12"
    ;;
esac # Not said by ldd: step 2 runs the program before it is put in place.

for tool in gzip sha256sum; do
    has "$tool" || refuse tool_missing "there is no \`$tool\` on this machine" \
        "the download is unpacked and checked with it" "install it with your system's packages"
done
has curl || has wget || refuse tool_missing "there is no \`curl\` and no \`wget\` on this machine" \
    "Kissly is downloaded with one of them" "install curl with your system's packages"

[ -n "${KISSLY_DIR:-}${HOME:-}" ] || refuse folder_closed "HOME is not set" \
    "Kissly goes into ~/.local/bin" "name a folder: KISSLY_DIR=<folder>, before \`sh\`"
folder=${KISSLY_DIR:-$HOME/.local/bin}
folder=${folder%/}
case $folder in /*) ;; *) folder=$PWD/$folder ;; esac
program=$folder/kissly
[ ! -d "$program" ] || refuse folder_closed "$program is a folder" \
    "the program is to have that name" "move it away, or name another folder: KISSLY_DIR=<folder>"

# Beside the program's place, so that it gets there by one rename.
mkdir -p "$folder" 2>/dev/null
work=$(mktemp -d "$folder/.kissly.XXXXXX" 2>/dev/null) || refuse folder_closed \
    "you cannot write in $folder" "Kissly is put there" \
    "name a folder of your own: KISSLY_DIR=<folder>, before \`sh\`"
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

# 2. The download.

version=${KISSLY_VERSION:-$version_here}
version=${version#v}
file=kissly-$processor-linux.gz
from=$releases/download/v$version
not_downloaded() {
    refuse download_failed "could not download $1" "the line above says it, when there is one" \
        "try again when there is a network. The versions there are: $releases"
}
if [ "$version" != "$version_here" ]; then
    download "$from/SHA256SUMS" "$work/sums" || not_downloaded "$from/SHA256SUMS"
    sha256=$(sed -n "s/  $file\$//p" "$work/sums")
fi
echo "Downloading Kissly $version, about 12 MB, from $from/$file"
download "$from/$file" "$work/kissly.gz" || not_downloaded "$from/$file"

got=$(sha256sum <"$work/kissly.gz")
got=${got%% *}
[ "$got" = "$sha256" ] || refuse download_other "what was downloaded is not Kissly $version" \
    "its SHA-256 is $got, and has to be $sha256" \
    "try again. If it says so again, tell us: ${releases%/releases}/issues"

gzip -dc "$work/kissly.gz" >"$work/kissly" || refuse disk_full \
    "could not unpack Kissly in $folder" "the line above says it" "it needs 45 MB free there"
chmod 755 "$work/kissly"
new=$("$work/kissly" --version) || refuse program_stopped \
    "Kissly was downloaded whole, and does not run on this machine" "the line above says it" \
    "tell us, with your system's name: ${releases%/releases}/issues"

# 3. In its place.

old=
[ ! -x "$program" ] || old=$("$program" --version 2>/dev/null) || old="one that did not run"
mv -f "$work/kissly" "$program" || refuse folder_closed "could not write $program" \
    "the line above says it" "name another folder: KISSLY_DIR=<folder>, before \`sh\`"
case $old in
'') echo "Installed $new as $program" ;;
"$new") echo "$new was there already, as $program" ;;
*) echo "Updated $program: it was $old, and is $new" ;;
esac

# 4. What is still missing.

case ":$PATH:" in
*":$folder:"*)
    first=$(command -v kissly)
    [ "$first" = "$program" ] || printf '\n%s\n' \
        "Typing \`kissly\` starts another one, $first: delete that one."
    ;;
*)
    # shellcheck disable=SC2016 # $PATH is for the person's shell to read.
    line='export PATH="'$folder':$PATH"'
    case ${SHELL:-} in
    */fish) line="fish_add_path $folder" always=$line ;;
    */zsh) always="echo '$line' >> ~/.zshrc" ;;
    */bash) always="echo '$line' >> ~/.bashrc" ;;
    *) always="echo '$line' >> ~/.profile" ;;
    esac
    printf '\n%s\n\n    %s\n' \
        "Your shell does not look in $folder yet. For this terminal, type:" "$line"
    [ "$always" = "$line" ] || printf '\n%s\n\n    %s\n' "And once, for every later one:" "$always"
    ;;
esac

node=$(node --version 2>/dev/null)
major=${node#v}
major=${major%%.*}
case $major in
'' | *[!0-9]*) node="there is none on your PATH" major=0 ;;
*) node="this one is $node" ;;
esac
[ "$major" -ge 22 ] || printf '\n%s\n%s\n' \
    "Kissly needs Node.js 22 or later, and $node." "How to get it: $guide#nodejs"

printf '\n%s\n' "Begin: kissly new --ts myapp"
exit 0
}
