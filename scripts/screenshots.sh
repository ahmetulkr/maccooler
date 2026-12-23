#!/bin/bash
# Renders the README screenshots into docs/ from made-up data. Needs screen recording permission.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build
bin="$(swift build --show-bin-path)/MacCooler"
mkdir -p docs
for section in ${*:-overview memory cleanup map system battery}; do
    for mode in light dark; do
        dark=0; [ "$mode" = dark ] && dark=1
        MACCOOLER_SHOT="$PWD/docs/$section-$mode.png" MACCOOLER_DARK=$dark \
            "$bin" -section "$section" -ApplePersistenceIgnoreState YES
    done
done
