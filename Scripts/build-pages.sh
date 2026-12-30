#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
base="${1:-/Ulak}"
[[ "$base" =~ ^/[a-zA-Z0-9._-]+$ ]] || exit 2
work=$(mktemp -d "$PWD/.build/static.XXXXXX")
trap 'rm -rf "$work"' EXIT
site="$work/site"
xcrun docc process-archive transform-for-static-hosting .build/Ulak.doccarchive \
    --hosting-base-path "$base" --output-path "$site"

# DocC's combined module index lives at /documentation/.
cat >"$site/index.html" <<HTML
<!doctype html>
<html lang="en"><head>
<meta charset="utf-8">
<title>Ulak documentation</title>
<meta http-equiv="refresh" content="0; url=$base/documentation/">
</head><body><a href="$base/documentation/">Browse Ulak documentation</a></body></html>
HTML

python3 - "$site" "$base" <<'PY'
from pathlib import Path
import sys, json, re

site, base = Path(sys.argv[1]), sys.argv[2]
pages = list((site / 'data').rglob('*.json'))
for name in ['documentation', 'documentation/ulak', 'documentation/ulakcore',
             'documentation/ulaklogging', 'documentation/ulaktesting']:
    assert (site / 'data' / (name + '.json')).is_file(), name
for data in pages:
    text = data.read_text()
    json.loads(text)
    assert '/Users/' not in text and '/private/tmp/' not in text, data
    page = site / data.relative_to(site / 'data').with_suffix('') / 'index.html'
    html = page.read_text()
    assert base + '/' in html, page
    for asset in re.findall(r'(?:href|src)="(/[^"]+)"', html):
        assert asset.startswith(base + '/') and (site / asset[len(base)+1:]).is_file(), asset
assert not any(p.is_symlink() for p in site.rglob('*'))
print(f'Checked {len(pages)} DocC pages at {base}/documentation/')
PY
rm -rf .build/pages
mv "$site" .build/pages
