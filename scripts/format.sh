#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$repo_root"

if ! command -v swiftformat >/dev/null 2>&1; then
    printf 'Missing required tool: swiftformat\n' >&2
    printf 'Install it from the repository root with: brew bundle\n' >&2
    exit 1
fi

swiftformat Sources Tests
