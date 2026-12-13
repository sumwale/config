#!/bin/bash

set -euo pipefail

# ensure that only system paths are searched for all the utilities
export PATH="/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/sbin:/usr/local/bin"

#sq decrypt --password-file=<(secret-tool lookup sequoia pqc) --quiet --recipient-file="$HOME/Documents/pgp-keys/sq-pqc-backup.pgp" "$@"
sq decrypt --password-file=<(secret-tool lookup sequoia pqc) --quiet "$@"
