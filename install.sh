#!/bin/zsh
# Installs LocalFlow on this Mac: models, a local signing certificate, then the app itself.
# Options are passed to setup.sh (--skip-speech, --skip-cleanup). Safe to re-run.
set -euo pipefail
cd "${0:A:h}"
./setup.sh "$@"
./scripts/create-signing-cert.sh
./build.sh
open ~/Applications/LocalFlow.app
