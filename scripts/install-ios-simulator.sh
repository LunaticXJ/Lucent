#!/usr/bin/env bash
set -euo pipefail
exec bash "$(dirname "$0")/lucent.sh" install ios-sim "$@"
