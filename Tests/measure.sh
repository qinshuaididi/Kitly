#!/bin/bash
# Read process summaries only. Diagnostic mode uses an isolated pasteboard.
set -eu
cd "$(dirname "$0")/.."
if pgrep -x Kitly >/dev/null; then echo '请先退出正在运行的 Kitly，再运行此测试。'; exit 1; fi
for n in 1 2 3; do
    open -W -n --stdout "$PWD/build/check-$n.log" --stderr "$PWD/build/check-error-$n.log" "$PWD/build/Release/Kitly.app" --args --diagnostics &
    job=$!
    sleep 2
    for name in Kitly Maccy Snipaste; do
        pid=$(pgrep -x "$name" | head -1)
        if [[ -n "$pid" ]]; then
            vmmap -summary "$pid" 2>/dev/null | awk -v ident="$name" '/^Physical footprint:/ {print ident, $3}'
        fi
    done
    wait "$job"
    cat "build/check-$n.log"
done
