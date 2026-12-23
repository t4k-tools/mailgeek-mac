#!/bin/bash
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export CLANG_MODULE_CACHE_PATH="${TMPDIR:-/tmp}/mailgeek-mac-module-cache"
xcrun clang -c Sources/SMTP.c -o "$work/smtp.o"
xcrun swiftc -swift-version 5 -module-cache-path "$CLANG_MODULE_CACHE_PATH" -import-objc-header Sources/SMTP.h \
  Sources/HTMLMail.swift Sources/MailSearch.swift Sources/Mail.swift Sources/DraftShelf.swift Sources/ConnectionControl.swift Sources/MailPerformance.swift Sources/Transport.swift Sources/UploadLink.swift Sources/BodyStructure.swift Sources/IMAP.swift Sources/MailboxTree.swift Sources/Store.swift Sources/ReaderLayout.swift ../Migration/MigrationCore.swift Tests/MailChecks.swift Tests/PerformanceChecks.swift "$work/smtp.o" -lcurl -o "$work/check"
"$work/check" "$@"
