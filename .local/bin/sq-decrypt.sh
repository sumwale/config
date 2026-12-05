#!/bin/bash

set -euo pipefail

# ensure that only system paths are searched for all the utilities
export PATH="/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/sbin:/usr/local/bin"

#sq --password-file <(secret-tool lookup sequoia pqc) --quiet decrypt --recipient-file "$HOME/Documents/pgp-keys/sq-pqc-backup.pgp" "$@"
sq --password-file <(secret-tool lookup sequoia pqc) --quiet decrypt "$@"
