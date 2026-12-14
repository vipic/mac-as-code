#!/bin/sh
# 仅用于新快照。所有中间文件位于不参与摘要的 metadata 目录。
set -eu
cd "$1"
[ ! -e SHA256SUMS ] || exit 1
work="$(mktemp -d metadata/checksums.XXXXXXXX)"
trap 'rm -rf "$work"' EXIT
export LC_ALL=C
# -exec ... + 按系统参数限制分批。任一批非零退出会让 find 失败。
find . -type f ! -path './restore.sh' ! -path './metadata/*' \
    -exec sh -c '
        plan=$1
        shift
        printf "%s\n" "$@" >>"$plan" || exit 1
        shasum -a 256 "$@"
    ' sh "$work/plan" {} + >"$work/sums"
[ -s "$work/sums" ] || { echo "没有可校验的数据文件。" >&2; exit 1; }
# 按完整相对路径逐行核对，保留文件名中的空格。无法无损表示时拒绝发布。
awk 'length($0) < 67 || substr($0,65,2) != "  " || substr($0,1,64) ~ /[^0-9a-f]/ { exit 1 }
     { print substr($0,67) }' "$work/sums" >"$work/actual"
cmp -s "$work/plan" "$work/actual" || { echo "摘要与计划文件不一致。" >&2; exit 1; }
mv "$work/sums" SHA256SUMS
