#!/bin/sh
# Fast parallel test runner for Purlory.
#
# Usage:
#   scripts/test-fast.sh [--skip-build]                 Run zero-UI headless module targets in parallel
#   scripts/test-fast.sh --all [--skip-build]           Run all Swift tests (headless parallel -> UI parallel -> perf serial)
#   scripts/test-fast.sh --ui [--skip-build]            Run PurloryCoreTests (UI parallel -> perf serial)
#   scripts/test-fast.sh --ui-functional [--skip-build] Run PurloryCoreTests functional/UI tests in parallel
#   scripts/test-fast.sh --perf [--skip-build]          Run CPU-sensitive latency/frame-budget regression tests serially
#   scripts/test-fast.sh --filter REGEX [--skip-build]  Run matching tests in parallel
set -eu
cd "$(dirname "$0")/.."

HEADLESS_FILTER="PurloryFoundationTests|PurloryDocumentEngineTests|PurloryStorageTests|PurloryInferenceTests|PurloryIntelligenceTests"
PERF_FILTER="NarrativeViewPerfTests|LongNovelLagRegressionTests|LongDocumentInputLatencyTests|LongDocumentRenderMeasurementTests|SerializationPerfTests|VisibleRangeRenderPerfTests"

if [ -z "${PURLORY_UI_TEST_WORKERS:-}" ]; then
    NCPU=$(sysctl -n hw.ncpu 2>/dev/null || echo 4)
    if [ "$NCPU" -gt 4 ]; then
        UI_WORKERS=4
    elif [ "$NCPU" -lt 1 ]; then
        UI_WORKERS=1
    else
        UI_WORKERS="$NCPU"
    fi
else
    UI_WORKERS="$PURLORY_UI_TEST_WORKERS"
fi

MODE="headless"
FILTER_REGEX=""
SKIP_BUILD=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --all)
            MODE="all"
            ;;
        --ui)
            MODE="ui"
            ;;
        --ui-functional)
            MODE="ui-functional"
            ;;
        --perf)
            MODE="perf"
            ;;
        --filter)
            shift
            [ "$#" -ge 1 ] || { echo "usage: $0 --filter REGEX [--skip-build]" >&2; exit 2; }
            MODE="filter"
            FILTER_REGEX="$1"
            ;;
        --skip-build)
            SKIP_BUILD=1
            ;;
        -h|--help)
            sed -n '2,10p' "$0"
            exit 0
            ;;
        *)
            echo "error: unknown option: $1" >&2
            exit 2
            ;;
    esac
    shift
done

ensure_built() {
    if [ "$SKIP_BUILD" -eq 0 ]; then
        swift build --build-tests
        SKIP_BUILD=1
    fi
}

run_headless() {
    ensure_built
    swift test --skip-build --parallel --filter "$HEADLESS_FILTER" --skip "$PERF_FILTER"
}

run_ui_functional() {
    ensure_built
    swift test --skip-build --parallel --num-workers "$UI_WORKERS" --filter "PurloryCoreTests" --skip "$PERF_FILTER"
}

run_perf_serial() {
    ensure_built
    swift test --skip-build --filter "$PERF_FILTER"
}

case "$MODE" in
    headless)
        run_headless
        ;;
    all)
        run_headless
        run_ui_functional
        run_perf_serial
        ;;
    ui)
        run_ui_functional
        run_perf_serial
        ;;
    ui-functional)
        run_ui_functional
        ;;
    perf)
        run_perf_serial
        ;;
    filter)
        ensure_built
        swift test --skip-build --parallel --filter "$FILTER_REGEX"
        ;;
esac
