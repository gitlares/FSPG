#!/bin/bash
# Inspect the signed app without rewriting the executable or its signature.
set -euo pipefail
app=${1:?Pass the path to a Release app}
exe="$app/Contents/MacOS/SequelPG"
sections=$(xcrun size -m "$exe")
if [[ $sections == *__LLVM_COV* || $sections == *__llvm_prf_cnts* ]]; then
    echo "Unexpected LLVM coverage in $exe. Build with ENABLE_CODE_COVERAGE=NO." >&2
    exit 1
fi
binary_bytes=$(stat -f %z "$exe")
app_kib=$(du -sk "$app" | cut -f1)
printf "Release executable %d bytes, app %d KiB\n" "$binary_bytes" "$app_kib"
if (( binary_bytes > 30 * 1024 * 1024 || app_kib > 85 * 1024 )); then
    echo "Warning: review size growth against the 30 MiB executable and 85 MiB app targets." >&2
fi
