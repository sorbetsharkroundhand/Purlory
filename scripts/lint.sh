#!/bin/sh
# Unified Purlory formatting, linting, boundary, and unused-code check.
#
# Usage:
#   scripts/lint.sh                 Full lint check (format --lint, swiftlint --strict, boundaries, unused code if index exists)
#   scripts/lint.sh --fix           Auto-format and auto-fix all Swift files
#   scripts/lint.sh --changed       Fast check on modified/untracked Swift files
#   scripts/lint.sh --staged        Fast check on staged Swift files (used by .githooks/pre-commit)
#   scripts/lint.sh --analyze       Include IndexStore unused-declaration check (required; fails if store missing)
set -eu
cd "$(dirname "$0")/.."

MODE="full"
FIX=0
FORCE_ANALYZE=0

for arg in "$@"; do
    case "$arg" in
        --fix) FIX=1 ;;
        --changed) MODE="changed" ;;
        --staged) MODE="staged" ;;
        --analyze) FORCE_ANALYZE=1 ;;
        -h|--help)
            sed -n '2,9p' "$0"
            exit 0
            ;;
        *)
            echo "error: unknown option: $arg" >&2
            exit 2
            ;;
    esac
done

require_tool() {
    if ! command -v "$1" >/dev/null 2>&1; then
        echo "error: '$1' is required. Install with: brew install $2" >&2
        exit 2
    fi
}

require_tool swiftformat swiftformat
require_tool swiftlint swiftlint

collect_changed_swift() {
    {
        git diff --name-only --diff-filter=ACMR HEAD -- '*.swift'
        git ls-files --others --exclude-standard -- '*.swift'
    } | sort -u | grep -E '^(Sources|Tests)/' || true
}

collect_staged_swift() {
    git diff --cached --name-only --diff-filter=ACMR -- '*.swift' | grep -E '^(Sources|Tests)/' || true
}

if [ "$MODE" = "changed" ] || [ "$MODE" = "staged" ]; then
    if [ "$MODE" = "staged" ]; then
        FILES=$(collect_staged_swift)
    else
        FILES=$(collect_changed_swift)
    fi

    if [ -z "$FILES" ]; then
        echo "No changed Swift files in Sources/ or Tests/"
    else
        if [ "$FIX" -eq 1 ]; then
            echo "$FILES" | tr '\n' '\0' | xargs -0 swiftformat
            echo "$FILES" | tr '\n' '\0' | xargs -0 swiftlint lint --fix --quiet
        fi
        echo "$FILES" | tr '\n' '\0' | xargs -0 swiftformat --lint
        echo "$FILES" | tr '\n' '\0' | xargs -0 swiftlint lint --strict --quiet
    fi

    python3 scripts/check-module-boundaries.py
    if [ "$FORCE_ANALYZE" -eq 1 ]; then
        python3 scripts/check-unused-code.py
    fi
    exit 0
fi

# Full mode
if [ "$FIX" -eq 1 ]; then
    swiftformat Sources Tests
    swiftlint lint --fix --quiet
fi

swiftformat Sources Tests --lint
swiftlint lint --strict --quiet
python3 scripts/check-module-boundaries.py

if [ "$FORCE_ANALYZE" -eq 1 ] || [ -d ".build/arm64-apple-macosx/debug/index/store" ] || [ -d ".build/debug/index/store" ]; then
    python3 scripts/check-unused-code.py
fi
