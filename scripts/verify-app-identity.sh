#!/bin/bash
# Compare signed bundles using Apple's TN3127 procedure.
set -euo pipefail
official=false
if [[ "${1:-}" == --official ]]; then
    official=true
    shift
fi
candidate=${1:?Expected a signed app}
reference=${2:-}

requirement() {
    local dr
    dr=$(codesign -d -r- "$1" | sed -n 's/^designated => //p') || return 1
    [[ -n "$dr" && "$dr" != *$'\n'* ]] || return 1
    printf '%s\n' "$dr"
}

[[ $(/usr/bin/plutil -extract CFBundleIdentifier raw "$candidate/Contents/Info.plist") == com.xahacktech.infinite-remote ]] || { echo 'Unexpected bundle identifier.' >&2; exit 1; }
id='identifier "com.xahacktech.infinite-remote"'
codesign --verify --deep --strict -R="anchor apple generic and $id" "$candidate"
# Pin the shipping identity even on clean release builders. Certificate renewal
# within the same Developer ID team does not change this requirement.
if [[ "$official" == true || -n "${REMOTEDESK_SOURCE_COMMIT:-}" ]] || codesign --verify -R='certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$candidate" 2>/dev/null; then
    codesign --verify -R="$id and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"28CG45X4J3\"" "$candidate"
fi

if [[ -n "$reference" ]]; then
    old=$(requirement "$reference")
    new=$(requirement "$candidate")
    if ! codesign --verify --strict -R="$old" "$candidate" ||
       ! codesign --verify --strict -R="$new" "$reference"; then
        printf 'Incompatible signing identity with %s. Use its signing identity to preserve privacy grants.\n' "$reference" >&2
        exit 1
    fi
fi
