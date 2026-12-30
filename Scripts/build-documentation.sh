#!/bin/bash
set -euo pipefail
export LC_ALL=C

cd "$(dirname "$0")/.."
mkdir -p .build
work=$(mktemp -d "$PWD/.build/docc.XXXXXX")
trap 'rm -rf "$work"' EXIT
# DocC takes the merged archive's display name and bundle ID from the first input.
modules=(Ulak UlakCore UlakLogging UlakTesting)
mkdir "$work/modules"

# Pass through SwiftPM options so a sandboxed checkout can select writable caches.
xcrun swift build "$@"
bin=$(xcrun swift build "$@" --show-bin-path)
flags=(-swift-version 6 -sdk "$(xcrun --sdk macosx --show-sdk-path)"
       -target "$(uname -m)-apple-macosx13.0" -module-cache-path "$PWD/.build/docc-module-cache"
       -I "$bin" -I "$bin/Modules")

for module in "${modules[@]}"; do
    echo "Extracting $module"
    mkdir "$work/$module"
    xcrun swift-symbolgraph-extract "${flags[@]}" -module-name "$module" \
        -minimum-access-level public -skip-synthesized-members -output-dir "$work/$module"
done

archives=()
for module in "${modules[@]}"; do
    catalog="Sources/$module/$module.docc"
    for page in "$catalog"/*.md; do
        # Swift listings on one page form a single, independent example.
        awk '/^```swift$/ { code=1; next } /^```$/ { code=0 } code' "$page" > "$work/example.swift"
        if [[ -s "$work/example.swift" ]]; then
            echo "Checking $page"
            xcrun swiftc "${flags[@]}" -typecheck -warnings-as-errors "$work/example.swift"
        fi
    done

    archive="$work/modules/$module.doccarchive"
    xcrun docc convert "$catalog" --additional-symbol-graph-dir "$work/$module" \
        --warnings-as-errors --emit-lmdb-index --output-path "$archive"
    [[ -s "$archive/index/data.mdb" && -s "$archive/index/navigator.index" ]]
    archives+=("$archive")
done

merged="$work/merged.doccarchive"
xcrun docc merge "${archives[@]}" --synthesized-landing-page-name Ulak --output-path "$merged"

# DocC merges the JSON navigator but copies the first binary index unchanged.
# Keep the complete JSON navigator here and the native indexes in the separate archives.
rm -f "$merged/index/"{availability.index,data.mdb,navigator.index}
[[ -s "$merged/index/index.json" && -s "$merged/data/documentation.json" ]]

# Verify the module landing pages and every guide before replacing the previous build.
for module in "${modules[@]}"; do
    directory="$merged/data/documentation/$(echo "$module" | tr '[:upper:]' '[:lower:]')"
    for page in Sources/"$module"/"$module".docc/*.md; do
        name=$(basename "$page" .md)
        path="$directory/$(echo "$name" | tr '[:upper:]' '[:lower:]')"
        if [[ "$name" == "$module" ]]; then path="$directory"; fi
        [[ -s "$path.json" ]] || { echo "Missing documentation for $page" >&2; exit 1; }
    done
done
rm -rf .build/Ulak.doccarchive .build/UlakDocCModules
mv "$work/modules" .build/UlakDocCModules
mv "$merged" .build/Ulak.doccarchive
echo "Built .build/Ulak.doccarchive and individual archives in .build/UlakDocCModules"
