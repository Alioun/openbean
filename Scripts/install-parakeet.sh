#!/bin/zsh
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

case "$*" in
  "") folder=openbean ;;
  --dev) folder=openbean-dev ;;
  *) echo "Usage: Scripts/install-parakeet.sh [--dev]" >&2; exit 2 ;;
esac

models="$HOME/Library/Application Support/$folder/models"
target="$models/parakeet"
if [[ -e "$target" || -L "$target" ]]; then
  for file in encoder.int8.onnx decoder.int8.onnx joiner.int8.onnx tokens.txt; do
    if [[ ! -s "$target/$file" ]]; then
      echo "Incomplete model. Move $target aside and run the installer again." >&2
      exit 1
    fi
  done
  echo "Parakeet is already installed in $target"
  exit 0
fi

name=sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8
sha256=a2bc508667e1016024d4a335627c1f3d866a0b9e70a2279fed299b18e756e3d1
mkdir -p "$models"
tmp=$(mktemp -d "$models/.parakeet.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
echo "Downloading Parakeet TDT v3 for recordings (488 MB)…"
curl -fsSL --retry 2 -o model.tar.bz2 \
  "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/$name.tar.bz2"
echo "$sha256  model.tar.bz2" | shasum -a 256 -c -
tar -xjf model.tar.bz2
mv "$name" parakeet
mv -n parakeet "$models/"
echo "OpenBean will use Parakeet for recordings. Model folder: $target"
