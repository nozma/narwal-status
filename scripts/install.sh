#!/bin/bash
# Deploy only signed binaries. Keep the Keychain client byte-for-byte stable
# across frontend builds, even when SwiftPM relinks both products.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
case ${1:-} in
  ""|--update-reader|--remote-only) ;;
  *) echo "usage: scripts/install.sh [--update-reader|--remote-only]" >&2; exit 1 ;;
esac
[[ $# -le 1 ]] || exit 1

# A self-signed leaf is intentionally absent from the trusted-identity (-v) list.
identity=$(/usr/bin/security find-identity -p codesigning |
    /usr/bin/awk -F '"' '$2 == "Narwal Status Local Signing" {split($1, a, " "); print a[2]}')
if [[ ! $identity =~ ^[0-9A-Fa-f]{40}$ ]]; then
    echo "署名用ID Narwal Status Local Signing がないか、複数あります。README を確認してください。" >&2
    exit 1
fi

mkdir -p bin
stage=$(/usr/bin/mktemp -d bin/.install.XXXXXX)
trap '/bin/rm -rf "$stage"' EXIT

verify() {
    /usr/bin/codesign --verify --strict -R="identifier \"$2\" and certificate leaf = H\"$identity\"" "$1"
}

build_signed() {
    local product=$1 identifier=$2 input hash
    /usr/bin/swift build -c release --product "$product"
    input=".build/release/$product"
    hash=$(/usr/bin/shasum -a 256 "$input" | /usr/bin/awk '{print $1}')
    if [[ -f bin/$product && -f bin/.$product.sha256 && $(cat "bin/.$product.sha256") == "$hash" ]]; then
        verify "bin/$product" "$identifier"
        echo "変更なし $product"
        return
    fi
    /bin/cp "$input" "$stage/$product"
    /usr/bin/codesign --force --options runtime --timestamp=none --identifier "$identifier" \
        --sign "$identity" "$stage/$product"
    verify "$stage/$product" "$identifier"
    echo "$hash" > "$stage/.$product.sha256"
}

if [[ -e bin/narwal-reader ]]; then
    verify bin/narwal-reader local.narwal-status.reader
fi
if [[ -e bin/narwal-status ]]; then
    verify bin/narwal-status local.narwal-status
fi
if [[ ${1:-} == --remote-only ]]; then
    # No changes to the existing read-only installation or its Keychain client.
    [[ -x bin/narwal-reader && -x bin/narwal-status ]] || { echo 'Install the read-only CLI first.' >&2; exit 1; }
    build_signed narwal-remote local.narwal-status.remote
else
    if [[ ! -e bin/narwal-reader || ${1:-} == --update-reader ]]; then
        build_signed narwal-reader local.narwal-status.reader
    fi
    build_signed narwal-status local.narwal-status
fi
for product in narwal-reader narwal-status narwal-remote; do
    if [[ -f $stage/$product ]]; then
        /bin/mv -f "$stage/$product" "bin/$product"
        /bin/mv -f "$stage/.$product.sha256" "bin/.$product.sha256"
    fi
done
if [[ ${1:-} == --remote-only ]]; then
    echo '署名確認済み bin/narwal-remote'
else
    echo '署名確認済み bin/narwal-status'
fi
