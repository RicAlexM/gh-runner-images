#!/bin/bash
# OpenSSH sessions normally run outside the Aqua bootstrap namespace. Run
# the CI shell as the logged-in lume user inside that session so XCTest can
# reach the graphical testmanagerd. The guest remains an ephemeral VM.
set -euo pipefail
command=${SSH_ORIGINAL_COMMAND:-exec /bin/bash -l}
[[ $(id -un) == lume ]] || exit 1
exec /usr/bin/sudo -n /bin/launchctl asuser "$(id -u)" \
  /usr/bin/sudo -n -u lume -H -- /bin/bash -lc "$command"
