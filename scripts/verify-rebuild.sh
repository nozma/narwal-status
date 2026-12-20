#!/bin/bash
# Run after a frontend edit, before installing it. Never requests account access.
set -euo pipefail
cd "$(dirname "$0")/.."

code_hash() {
    local hash
    hash=$(/usr/bin/codesign -dvvv "$1" 2>&1 | /usr/bin/awk -F= '$1=="CDHash" {print $2}')
    [[ -n $hash ]] || return 1
    echo "$hash"
}

before=$(code_hash bin/narwal-status)
reader=$(code_hash bin/narwal-reader)
./bin/narwal-status check-access
./scripts/install.sh
[[ $(code_hash bin/narwal-reader) == "$reader" ]] || { echo "reader changed" >&2; exit 1; }
./bin/narwal-status check-access
if [[ $(code_hash bin/narwal-status) == "$before" ]]; then
    echo "CLI の内容に変更がなく、異なるビルド間の検証はできませんでした。" >&2
    exit 2
fi
echo "CLI の内容が変わり、reader は同一で、更新前後とも読み取りに成功しました。"
