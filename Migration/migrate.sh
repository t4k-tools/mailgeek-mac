#!/bin/bash
set -eu
cd "$(dirname "$0")"
if pgrep -x Geek >/dev/null; then
    echo "Chiudi MailGeek con Cmd+Q, poi esegui di nuovo questo comando." >&2
    exit 1
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export CLANG_MODULE_CACHE_PATH="${TMPDIR:-/tmp}/mailgeek-mac-module-cache"
xcrun swiftc -swift-version 5 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    MigrationCore.swift main.swift -o "$work/MailGeekMigration"
codesign --force --sign - --identifier local.gm.MailGeek.Migration "$work/MailGeekMigration"
"$work/MailGeekMigration"
