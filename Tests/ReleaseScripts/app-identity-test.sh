#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
app=${1:-dist/Infinite Remote.app}
reference=${2:-$app}
verify() { bash scripts/verify-app-identity.sh "$@"; }
reject() {
    if "$@"; then echo 'Unexpectedly accepted incompatible signing' >&2; exit 1; fi
}
verify "$app" "$reference"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
copy="$tmp/Infinite Remote.app"
ditto "$app" "$copy"
codesign --force --sign - "$copy"
reject verify "$copy"
reject verify "$app" "$copy"
reject env REMOTEDESK_SIGNING_IDENTITY=- bash scripts/build-app.sh
if [[ -n "${3:-}" ]]; then
    codesign --force --sign "$3" "$copy"
    verify "$copy"
    reject verify --official "$copy"
    reject verify "$copy" "$app"
    reject verify "$app" "$copy"
    reject env REMOTEDESK_SOURCE_COMMIT=test bash scripts/verify-app-identity.sh "$copy"
fi
echo 'App identity tests passed.'
