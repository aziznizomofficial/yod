#!/bin/zsh
# Copy the prebuilt web assets of the matching Anki release (reviewer, MathJax, image occlusion and import pages)
# into the app. They come from Anki's own `aqt` package on PyPI, so no Node build is needed.
set -e
cd "${0:A:h}/.."
version=$(<vendor/anki/.version)
tmp=$(mktemp -d); trap 'rm -rf $tmp' EXIT
python3 -m pip download --no-deps -q -d $tmp aqt==$version
unzip -q $tmp/aqt-*.whl -d $tmp/x
src=$tmp/x/_aqt/data/web
dst=app/Resources/Web/_anki
rm -rf $dst app/Resources/Web/_app && mkdir -p $dst/js/vendor/mathjax $dst/css
cp $src/js/{reviewer,mathjax}.js $dst/js/
cp $src/css/{reviewer,webview}.css $dst/css/
cp -R $src/js/vendor/mathjax/{output,a11y,tex-chtml-full.js} $dst/js/vendor/mathjax/
cp -R $src/sveltekit/_app app/Resources/Web/_app
# The page's own content policy names hashes for a web server; the app's loader is the gatekeeper here.
# Desktop sets the fonts and colours from outside, so they are added here. iOS zooms into inputs below 16 px.
python3 - $src/sveltekit/index.html $dst/page.html <<'P'
import re, sys
html = open(sys.argv[1]).read()
html = re.sub(r'\s*<meta http-equiv="content-security-policy"[^>]*>', "", html, flags=re.I)
style = """<style>
		html, body, button, input, textarea { font-family: -apple-system, system-ui, sans-serif; }
		html { -webkit-text-size-adjust: 100%; }
		:root { --button-primary-bg: #7a45ec; --button-primary-gradient-start: #7a45ec; --button-primary-gradient-end: #7a45ec; --border-focus: #8e5cf5; }
		:root.night-mode { --canvas: #000; --button-primary-bg: #8e5cf5; --button-primary-gradient-start: #8e5cf5; --button-primary-gradient-end: #8e5cf5; }
		input, textarea, select { font-size: 16px !important; }
	</style>
	</head>"""
open(sys.argv[2], "w").write(html.replace("</head>", style, 1))
P
find app/Resources/Web -name '*.map' -delete
sed -i '' -E 's#/\*\# sourceMappingURL=[^*]*\*/##' $dst/css/*.css
echo "Anki web assets $version:"; du -sh app/Resources/Web/*
