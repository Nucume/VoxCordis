#!/usr/bin/env bash
# Copies the AppStream file to <dest> with a <release> line for <version> on
# top, so software centres show the version that is installed without a hand
# edit for every release. A version with a dash (0.4.6-beta.1) is marked as
# a development release. The date is today's (or SOURCE_DATE_EPOCH's).
# Usage: packaging/linux/write-metainfo.sh <version> <dest>
set -euo pipefail

version=$1
dest=$2
here=$(cd "$(dirname "$0")" && pwd)
src="$here/com.nucume.voxcordis.metainfo.xml"

if grep -q "<release version=\"$version\"" "$src"; then
  cp "$src" "$dest"
  exit 0
fi
date=$(date -u ${SOURCE_DATE_EPOCH:+-d "@$SOURCE_DATE_EPOCH"} +%Y-%m-%d)
type=''
[[ $version == *-* ]] && type=' type="development"'
line="    <release version=\"$version\" date=\"$date\"$type/>"
awk -v line="$line" '{ print } /<releases>/ { print line }' "$src" > "$dest"
grep -q "<release version=\"$version\"" "$dest"
