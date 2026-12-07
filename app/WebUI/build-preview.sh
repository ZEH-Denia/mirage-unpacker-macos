#!/bin/bash
set -euo pipefail

web_dir="$(cd "$(dirname "$0")" && pwd)"
work_dir="$web_dir/../.build/pkd-reference-preview"
upstream="$work_dir/upstream"
revision=6dedc5d0e7f54b04740bf250d82dab23f9f0a72e
output="$work_dir/ReferencePreview"

mkdir -p "$work_dir" "$output" "$web_dir/.reference"
if [[ ! -d "$upstream/.git" ]]; then
    git init -q "$upstream"
fi
if ! git -C "$upstream" cat-file -e "$revision^{commit}" 2>/dev/null; then
    git -C "$upstream" fetch --depth=1 https://github.com/bilalgursen/liquid-glass.git "$revision"
fi
git -C "$upstream" archive "$revision" src/components/liquid-glass LICENSE | tar -xf - -C "$web_dir/.reference" --strip-components=0
patch -d "$web_dir/.reference" -p1 -f -i "$web_dir/compact-glass.patch"

cd "$web_dir"
npm ci --no-audit --no-fund
./node_modules/.bin/tailwindcss -i styles.css -o "$output/styles.css" --minify
./node_modules/.bin/esbuild main.jsx --bundle --format=iife --target=safari17 --jsx=automatic \
    --minify --define:process.env.NODE_ENV='"production"' --outfile="$output/main.js"
cp index.html "$output/index.html"
cp "$web_dir/.reference/LICENSE" "$output/LiquidGlass-LICENSE.txt"
for dependency in react react-dom @ui-sdk/core @ui-sdk/react; do
    license_name="${dependency//\//-}"
    cp "node_modules/$dependency/LICENSE" "$output/$license_name-LICENSE.txt"
done
printf '%s\n' "$output"
