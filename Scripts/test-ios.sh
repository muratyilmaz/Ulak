#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
workspace="$work/Ulak.xcworkspace"
mkdir -p "$workspace/xcshareddata/xcschemes"

# A library product scheme may omit tests in a package with multiple products.
python3 - "$workspace" <<'PY'
from pathlib import Path
from xml.sax.saxutils import escape
import sys
root = Path(sys.argv[1])
path = escape(str(Path.cwd()), {'"': '&quot;'})
(root / 'contents.xcworkspacedata').write_text(
    f'<Workspace version="1.0"><FileRef location="absolute:{path}"/></Workspace>')
ref = (f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="UlakTests" '
       f'BuildableName="UlakTests.xctest" BlueprintName="UlakTests" ReferencedContainer="container:{path}"/>')
(root / 'xcshareddata/xcschemes/UlakTests.xcscheme').write_text(f'''<Scheme version="1.7">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
  <BuildActionEntries>
    <BuildActionEntry buildForTesting="YES">{ref}</BuildActionEntry>
  </BuildActionEntries>
</BuildAction>
<TestAction buildConfiguration="Debug">
  <Testables><TestableReference skipped="NO">{ref}</TestableReference></Testables>
</TestAction>
</Scheme>''')
PY

device=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
runtimes = json.load(sys.stdin)["devices"]
print(next(device["udid"] for runtime, devices in runtimes.items() if ".iOS-" in runtime
           for device in devices if device["name"].startswith("iPhone")))
')
xcodebuild test -workspace "$workspace" -scheme UlakTests \
    -destination "platform=iOS Simulator,id=$device" \
    -parallel-testing-enabled NO -derivedDataPath "$work/DerivedData"
