#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cache="$root/.build/node-v24.14.0"
mkdir -p "$cache"

fetch() {
  local arch="$1" checksum="$2"
  local archive="node-v24.14.0-darwin-$arch.tar.gz"
  if ! (cd "$cache" && printf '%s  %s\n' "$checksum" "$archive" | shasum -a 256 -c -s 2>/dev/null); then
    /usr/bin/curl --fail --silent --show-error --location --proto '=https' --retry 2 \
      "https://nodejs.org/dist/v24.14.0/$archive" --output "$cache/$archive.partial"
    (cd "$cache" && printf '%s  %s\n' "$checksum" "$archive.partial" | shasum -a 256 -c)
    mv "$cache/$archive.partial" "$cache/$archive"
  fi
  /usr/bin/tar -xzf "$cache/$archive" -C "$cache"
}

if [[ "${1:-}" == "--native" ]]; then
  if [[ "$(uname -m)" == "arm64" ]]; then
    fetch arm64 a1a54f46a750d2523d628d924aab61758a51c9dad3e0238beb14141be9615dd3
  else
    fetch x64 f2879eb810e25993a0578e5d878930266fd2eafcffe9f2839b3d8db354d4879e
  fi
else
  fetch arm64 a1a54f46a750d2523d628d924aab61758a51c9dad3e0238beb14141be9615dd3 &
  arm_job=$!
  fetch x64 f2879eb810e25993a0578e5d878930266fd2eafcffe9f2839b3d8db354d4879e &
  intel_job=$!
  wait "$arm_job"
  wait "$intel_job"
fi
