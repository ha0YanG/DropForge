#!/bin/bash
# The source checkout never needs a prebuilt executable. Only download on explicit request.
set -euo pipefail
tools=$1
archives="${DROP_FORGE_ARCHIVES:-$tools/archives}"
mkdir -p "$tools" "$archives"

verify_digest() {
    local line
    line=$(/usr/bin/shasum -a 256 "$1")
    [[ "${line%% *}" == "$2" ]] || { echo "SHA-256 mismatch for $(basename "$1")" >&2; exit 1; }
}

extract_tool() {
    local url=$1 archive_sha=$2 member=$3 tool_sha=$4 archive output
    archive="$archives/${url##*/}"
    output="$tools/${member##*/}"
    if [[ ! -f "$archive" ]]; then
        if [[ "${DROP_FORGE_FETCH:-0}" != 1 ]]; then
            echo "Missing ${url##*/}. Run DROP_FORGE_FETCH=1 ./build.sh or supply DROP_FORGE_ARCHIVES." >&2
            exit 1
        fi
        /usr/bin/curl -q --fail --show-error --location --proto '=https' --proto-redir '=https' \
            --retry 2 --connect-timeout 15 --max-time 300 --output "$archive.part" "$url"
        verify_digest "$archive.part" "$archive_sha"
        mv "$archive.part" "$archive"
    fi
    verify_digest "$archive" "$archive_sha"
    /usr/bin/tar -xOf "$archive" "$member" > "$output.part"
    verify_digest "$output.part" "$tool_sha"
    chmod 755 "$output.part"
    mv "$output.part" "$output"
}

extract_tool 'https://github.com/ip7z/7zip/releases/download/26.06/7z2606-mac.tar.xz' \
    b6f17920b4240940461dac8ef4009891881ac44d2a5ead625ede2ec8472185dd 7zz \
    56cf8eb2fdc6f9c0ac5d7a3cd238505814ac8ed6b88a7c64a7e3256036252c60
extract_tool 'https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.6.0-mac-arm64.tar.gz' \
    bc6bf84cc70f3f8574fba797d1e4a7dea4feebe9fa4be919f202413ea2b3b8f2 libwebp-1.6.0-mac-arm64/bin/cwebp \
    07ba910950253f18ca227d085848ff39be530f6ef22005e778cd48d4850734f2
