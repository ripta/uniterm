#!/usr/bin/env bash
#
# Deletes the compiled GhosttyKit modules under a DerivedData folder, then runs the command, if one is
# given: drop-ghosttykit-modules.sh DERIVED_DATA [command...]
#
# Xcode can keep the module it compiled from another `ghostty.h`, as when two branches with different
# Ghostty patches build into one folder, and the build then fails. So every Xcode build deletes them
# first. Swift files are not recompiled for it.
#
# A UI run gives its xcodebuild command here as run-ui-tests.sh's command, so the modules go under the
# screen lock and another run cannot put its own back before the build.

set -euo pipefail

derived_data="$1"
shift

# -H follows a DerivedData folder that is itself a link.
if [[ -e "$derived_data" ]]; then
  find -H "$derived_data" -type f -name 'GhosttyKit-*.pcm' -delete
fi

if (($#)); then
  exec "$@"
fi
