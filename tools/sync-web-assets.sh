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
# The page shows text from other people's notes. Its own policy lets only Anki's scripts run; here they come from the app.
# Desktop sets the fonts and colours from outside, so they are added here. iOS zooms into inputs below 16 px.
python3 - $src/sveltekit/index.html $dst/page.html <<'P'
import re, sys
html = open(sys.argv[1]).read()
html, found = re.subn(r"script-src 'self' ('sha256-[A-Za-z0-9+/=]+')",
                      r"script-src yodcard://local/_app/ yodcard://local/_anki/ \1; object-src 'none'; frame-src 'none'; base-uri 'none'; form-action 'none'", html)
if found != 1:
    sys.exit("Anki's page has no content policy any more. Look at how it protects itself now.")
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
