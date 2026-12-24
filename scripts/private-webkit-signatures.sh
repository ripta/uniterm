#!/bin/bash
#
# Reports whether this Mac's WebKit still has each private method uniterm calls, with the type
# signature uniterm expects.
#
# Usage: private-webkit-signatures.sh
#
# The script stands alone. Copy it to a Mac on another macOS version and run it there. It needs no
# checkout, no Xcode, and nothing installed: it asks the Objective-C runtime through osascript, which
# macOS ships. It changes nothing.
#
# The output names the macOS version and build, the architecture, and the WebKit version, then gives
# one line for each class and each method: same, changed, or missing. A changed line carries the
# signature this Mac has, which is what the table in PrivateWebKit.swift would need. The whole output
# is meant to be sent back as it is.
#
# It exits 0 when everything is the same, 1 when anything is changed or missing, and 2 when the
# runtime could not be asked.
#
# The two tables mirror PrivateSelector.all and the classes each PrivateCapability names, in
# Packages/UnitermKit/Sources/BrowserInspector. A package test fails when they differ.

set -u

classes() {
  cat <<'CLASSES'
_WKInspector
_WKProcessPoolConfiguration
_WKResourceLoadInfo
CLASSES
}

selectors() {
  cat <<'SELECTORS'
WKWebView _inspector @16@0:8
WKWebView _webProcessIdentifier i16@0:8
WKPreferences _setDeveloperExtrasEnabled: v20@0:8B16
WKPreferences _developerExtrasEnabled B16@0:8
WKWebView _setResourceLoadDelegate: v24@0:8@16
WKWebView _evaluateJavaScript:withSourceURL:inFrame:inContentWorld:withUserGesture:completionHandler: v60@0:8@16@24@32@40B48@?52
WKWebView _setOverrideDeviceScaleFactor: v24@0:8d16
_WKProcessPoolConfiguration setTimeZoneOverride: v24@0:8@16
_WKProcessPoolConfiguration timeZoneOverride @16@0:8
WKProcessPool _initWithConfiguration: @24@0:8@16
WKHTTPCookieStore _flushCookiesToDiskWithCompletionHandler: v24@0:8@?16
_WKResourceLoadInfo originalURL @16@0:8
_WKResourceLoadInfo originalHTTPMethod @16@0:8
_WKResourceLoadInfo frame @16@0:8
_WKResourceLoadInfo parentFrame @16@0:8
_WKResourceLoadInfo loadedFromCache B16@0:8
_WKFrameHandle frameID Q16@0:8
WKFrameInfo _handle @16@0:8
_WKInspector connect v16@0:8
_WKInspector show v16@0:8
_WKInspector hide v16@0:8
_WKInspector close v16@0:8
_WKInspector isConnected B16@0:8
_WKInspector isVisible B16@0:8
_WKInspector inspectorWebView @16@0:8
_WKInspector webView @16@0:8
SELECTORS
}

script="$(mktemp "${TMPDIR:-/tmp}/private-webkit-signatures.XXXXXX")"
trap 'rm -f "$script"' EXIT

# JavaScript for Automation reaches the Objective-C runtime with no compiler. The class and the
# selector go in as C strings, so the runtime functions take and return plain pointers.
cat >"$script" <<'JXA'
ObjC.import('Foundation');
ObjC.import('WebKit');
ObjC.bindFunction('objc_getClass', ['void *', ['char *']]);
ObjC.bindFunction('sel_registerName', ['void *', ['char *']]);
ObjC.bindFunction('class_getInstanceMethod', ['void *', ['void *', 'void *']]);
ObjC.bindFunction('method_getTypeEncoding', ['char *', ['void *']]);

function hasClass(name) {
  return !$.NSClassFromString(name).isNil();
}

// The signature this Mac has, or null when the class or the method is not there. The runtime
// answers a missing method with a null string, which the bridge raises as an exception.
function encoding(owner, name) {
  if (!hasClass(owner)) { return null; }

  try {
    return $.method_getTypeEncoding(
      $.class_getInstanceMethod($.objc_getClass(owner), $.sel_registerName(name)));
  } catch (error) {
    return null;
  }
}

function run(argv) {
  var lines = [];
  var different = 0;
  var info = $.NSBundle.bundleWithIdentifier('com.apple.WebKit').infoDictionary;

  lines.push('WebKit: ' + ObjC.unwrap(info.objectForKey('CFBundleShortVersionString')) + ' ('
    + ObjC.unwrap(info.objectForKey('CFBundleVersion')) + ')');

  argv[0].split('\n').filter(String).forEach(function (name) {
    if (hasClass(name)) {
      lines.push('same     class ' + name);
    } else {
      different++;
      lines.push('missing  class ' + name);
    }
  });

  argv[1].split('\n').filter(String).forEach(function (row) {
    var parts = row.split(' ');
    var actual = encoding(parts[0], parts[1]);

    if (actual === parts[2]) {
      lines.push('same     ' + row);
    } else if (actual === null) {
      different++;
      lines.push('missing  ' + row);
    } else {
      different++;
      lines.push('changed  ' + row + ' now ' + actual);
    }
  });

  lines.push('result: ' + (different === 0 ? 'all the same' : different + ' changed or missing'));

  return lines.join('\n');
}
JXA

echo "private-webkit-signatures, format 1"
echo "macOS: $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
echo "architecture: $(uname -m)"

if ! report="$(osascript -l JavaScript "$script" "$(classes)" "$(selectors)" 2>&1)"; then
  echo "error: the Objective-C runtime could not be asked: $report" >&2
  exit 2
fi

echo "$report"

case "$report" in
  *"result: all the same") exit 0 ;;
  *) exit 1 ;;
esac
