#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$repo_root"

missing_tools=()
for tool in swiftlint swiftformat; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        missing_tools+=("$tool")
    fi
done

if ((${#missing_tools[@]} > 0)); then
    printf 'Missing required tool(s): %s\n' "${missing_tools[*]}" >&2
    printf 'Install them from the repository root with: brew bundle\n' >&2
    exit 1
fi

swiftlint_status=0
swiftformat_status=0
swiftlint lint --strict || swiftlint_status=$?
swiftformat Sources Tests --lint || swiftformat_status=$?

if ((swiftlint_status != 0)); then
    exit "$swiftlint_status"
fi
exit "$swiftformat_status"
