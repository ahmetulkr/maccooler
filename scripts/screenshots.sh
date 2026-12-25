#!/bin/bash
# Renders the README screenshots into docs/<language>/ from made-up data. Needs screen recording permission.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build
dir="$(swift build --show-bin-path)"
cp -R Localization/*.lproj "$dir/"
for language in ${LANGUAGES:-en}; do
    mkdir -p "docs/$language"
    for section in ${*:-overview performance memory cleanup apps files map system}; do
        for mode in light dark; do
            dark=0; [ "$mode" = dark ] && dark=1
            MACCOOLER_SHOT="$PWD/docs/$language/$section-$mode.png" MACCOOLER_DARK=$dark \
                "$dir/MacCooler" -section "$section" -AppleLanguages "($language)" -ApplePersistenceIgnoreState YES
        done
    done
done
