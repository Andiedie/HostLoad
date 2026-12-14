#!/bin/sh
# Package only the selected commit, never a developer's pre-existing app bundle.
set -eu
cd "$(dirname "$0")/.."
commit=$(git rev-parse --verify HEAD)
if [ -n "$(git status --porcelain --untracked-files=normal)" ]; then
    printf '%s\n' 'Commit or set aside local changes before packaging.' >&2
    exit 1
fi
mkdir -p dist
out="$PWD/dist"
work=$(mktemp -d "${TMPDIR:-$out}/hostload-release.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/source" "$work/verify"
git archive -o "$work/source.tar" "$commit"
tar -xf "$work/source.tar" -C "$work/source"
cd "$work/source"
sh build.sh
app=build/HostLoad.app
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
name="HostLoad-$version-$(uname -m).zip"
ditto -c -k --keepParent --norsrc "$app" "$work/$name"
ditto -x -k "$work/$name" "$work/verify"
copy="$work/verify/HostLoad.app"
codesign --verify --strict --verbose=2 "$copy"
cmp LICENSE "$copy/Contents/Resources/LICENSE.txt"
cmp NOTICE.md "$copy/Contents/Resources/NOTICE.md"
cmp "$app/Contents/MacOS/HostLoad" "$copy/Contents/MacOS/HostLoad"
cd "$work"
shasum -a 256 "$name" > "$name.sha256"
mv "$name" "$name.sha256" "$out/"
cd "$out"
shasum -a 256 -c "$name.sha256"
printf 'Packaged %s from %s\n' "$name" "$commit"