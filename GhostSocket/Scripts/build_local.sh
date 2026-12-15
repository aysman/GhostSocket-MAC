#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
echo "Katalog główny GhostSocket: ${REPO_ROOT}"

if [[ -f "${REPO_ROOT}/Package.swift" ]]; then
    swift build -c debug --package-path "${REPO_ROOT}"
elif compgen -G "${REPO_ROOT}/*.xcodeproj" >/dev/null || compgen -G "${REPO_ROOT}/*.xcworkspace" >/dev/null; then
    echo "Wykryto projekt Xcode w ${REPO_ROOT} — otwórz go w Xcode lub skonfiguruj xcodebuild."
else
    echo "Brak Package.swift lub projektu Xcode w katalogu głównym — sprawdź strukturę bazową z GhostSocket."
fi
