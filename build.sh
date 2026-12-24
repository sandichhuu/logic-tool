#!/bin/sh
set -eu

case "$(uname -s)" in
    Linux) system=linux ;;
    Darwin) system=macos ;;
    *) printf '%s\n' "This build script requires Linux or macOS." >&2; exit 2 ;;
esac
case "$(uname -m)" in
    x86_64|amd64) arch=x64 ;;
    arm64|aarch64) arch=arm64 ;;
    *) printf '%s\n' "Unsupported architecture." >&2; exit 2 ;;
esac
target=${1:-${system}_${arch}}
if [ "$#" -gt 1 ] || [ "$target" != "${system}_${arch}" ]; then
    printf 'Usage: sh build.sh [%s]\n' "${system}_${arch}" >&2
    exit 2
fi

root=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
source="$root/logictool/source"
work="$root/temp/build/$target"
output="$root/dist/$target"
compiler=${LDC:-ldc2}
mkdir -p "$work" "$output"
cd "$work"
export TMPDIR="$work"
if [ "$system" = linux ]; then
    set -- -L-lpthread
else
    set --
fi
"$compiler" -betterC -O3 -release -i "$@" -I="$source" -J="$root/skills" -of=logictool "$source/app.d"
cp logictool "$output/logictool"
printf 'Built %s\n' "$output/logictool"
