#!/bin/bash
# Build the public website into ./public — this folder is what Render publishes.
# Only the website goes live; the mockups, product shots, logo files and tools stay in the repo only.
#
# Run locally:  bash tools/build.sh   (then: python3 -m http.server 5174 -d public)
set -euo pipefail
cd "$(dirname "$0")/.."

rm -rf public
mkdir -p public
cp mac.html styles.css script.js i18n.js dashboard.css dashboard.js public/
cp -R assets public/

# Until FU—NE opens, the public landing page is www.fu-ne.app and everything else sits behind its
# access PIN. So this site's home page and demo dashboard move there; index.html and dashboard.html
# stay in the repo for later. mac.html asks for the PIN itself (see the top of its <body>).
stub() {
  cat > "public/$1" <<HTML
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="robots" content="noindex">
  <meta http-equiv="refresh" content="0; url=$2">
  <link rel="canonical" href="$2">
  <title>FU—NE</title>
  <script>location.replace("$2" + location.hash);</script>
</head>
<body><a href="$2">FU—NE</a></body>
</html>
HTML
}
stub index.html "https://www.fu-ne.app/"
stub dashboard.html "https://www.fu-ne.app/app"

echo "Built $(find public -type f | wc -l | tr -d ' ') files into public/"
