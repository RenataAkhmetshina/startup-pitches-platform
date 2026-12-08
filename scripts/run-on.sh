#!/usr/bin/env bash
# Run shell commands on an instance through SSM Run Command:
#   scripts/run-on.sh <instance-id> '<commands>'
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
run_on "${1:?instance id}" "${2:?commands}"
