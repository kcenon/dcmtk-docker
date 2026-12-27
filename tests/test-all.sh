#!/bin/bash
set -uo pipefail

# DCMTK PACS Test Suite Runner
# Executes all test scripts in sequence and reports aggregated results.
#
# Usage:
#   ./pacs.sh test [--verbose]
#
# Run it through pacs.sh: test-store.sh needs both PACS nodes empty, and
# `pacs.sh test` wipes their storage first. The primary PACS indexes the
# synthetic studies when it starts, so a direct
# `docker compose exec -T test-client /tests/test-all.sh` on a fresh stack
# stops in test-store.sh unless the storage was wiped the same way.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ── Parse arguments ───────────────────────────────────
export VERBOSE="${VERBOSE:-false}"
for arg in "$@"; do
    case "${arg}" in
        --verbose|-v) export VERBOSE=true ;;
    esac
done

# ── TTY detection and colors ─────────────────────────
if [ -t 1 ]; then
    C_GREEN='\033[0;32m'
    C_RED='\033[0;31m'
    C_BOLD='\033[1m'
    C_RESET='\033[0m'
else
    C_GREEN=''
    C_RED=''
    C_BOLD=''
    C_RESET=''
fi

# ── Configuration ─────────────────────────────────────
PACS_HOST="${PACS_HOST:-pacs-server}"
PACS_PORT="${PACS_PORT:-11112}"
PACS_AE="${PACS_AE_TITLE:-DCMTK_PACS}"

TOTAL_PASSED=0
TOTAL_FAILED=0
TOTAL_TESTS=0
# Process-level failures: a suite that aborts non-zero (e.g. a set -e mid-suite
# abort or an unreachable-SCP preamble) without printing any [FAIL] marker would
# otherwise leave TOTAL_FAILED at 0 and be masked as a pass. Tracked separately
# from the parsed [PASS]/[FAIL] counts and folded into the final verdict.
SUITES_FAILED=0
SUITE_RESULTS=""

# ── Banner ────────────────────────────────────────────
echo ""
printf "${C_BOLD}========================================${C_RESET}\n"
printf "${C_BOLD}  DCMTK PACS Test Suite${C_RESET}\n"
printf "${C_BOLD}========================================${C_RESET}\n"
echo "  PACS:     ${PACS_HOST}:${PACS_PORT} (${PACS_AE})"
echo "  Date:     $(date '+%Y-%m-%d %H:%M:%S')"
echo "  Verbose:  ${VERBOSE}"
printf "${C_BOLD}========================================${C_RESET}\n"
echo ""

# ── Wait for PACS readiness ──────────────────────────
echo "Waiting for PACS services to be ready..."

if [ -x /usr/local/bin/wait-for-pacs.sh ]; then
    /usr/local/bin/wait-for-pacs.sh "${PACS_HOST}" "${PACS_PORT}" "${PACS_AE}" 30 2
else
    WAIT_ECHO_ARGS=(-aet "${AE_TITLE:-TEST_SCU}" -aec "${PACS_AE}")
    if [ "${TLS_ENABLED:-false}" = "true" ]; then
        WAIT_CERT_DIR="${TLS_CERT_DIR:-/dicom/certs}"
        if [ ! -s "${WAIT_CERT_DIR}/client-key.pem" ] \
           || [ ! -s "${WAIT_CERT_DIR}/client-cert.pem" ] \
           || [ ! -s "${WAIT_CERT_DIR}/ca-cert.pem" ]; then
            echo "ERROR: TLS_ENABLED=true but client TLS material missing in ${WAIT_CERT_DIR}. Refusing cleartext fallback." >&2
            exit 1
        fi
        WAIT_ECHO_ARGS=(
            +tls "${WAIT_CERT_DIR}/client-key.pem" "${WAIT_CERT_DIR}/client-cert.pem"
            +cf "${WAIT_CERT_DIR}/ca-cert.pem" -rc
            -aet "${AE_TITLE:-TEST_SCU}" -aec "${PACS_AE}"
        )
    fi
    for i in $(seq 1 30); do
        if echoscu "${WAIT_ECHO_ARGS[@]}" "${PACS_HOST}" "${PACS_PORT}" >/dev/null 2>&1; then
            echo "PACS is ready."
            break
        fi
        if [ "$i" -eq 30 ]; then
            echo "ERROR: PACS not ready after 60 seconds. Aborting."
            exit 1
        fi
        sleep 2
    done
fi

echo ""

# ── Run test suites ──────────────────────────────────
run_suite() {
    local name="$1"
    local script="$2"

    if [ ! -f "${script}" ]; then
        # A missing suite is a regression, not a benign skip: count it so the
        # aggregate fails rather than silently dropping coverage.
        printf "${C_RED}[FAIL]${C_RESET} %s: script not found (%s)\n" "${name}" "${script}"
        SUITES_FAILED=$((SUITES_FAILED + 1))
        return
    fi

    local output
    local exit_code=0
    output=$(bash "${script}" 2>&1) || exit_code=$?

    echo "${output}"
    echo ""

    # Count [PASS], [FAIL], and [SKIP] lines directly from test output.
    local passed failed skipped total
    passed=$(grep -c '^\[PASS\]' <<<"${output}" || true)
    failed=$(grep -c '^\[FAIL\]' <<<"${output}" || true)
    skipped=$(grep -c '^\[SKIP\]' <<<"${output}" || true)
    total=$((passed + failed))

    TOTAL_PASSED=$((TOTAL_PASSED + passed))
    TOTAL_FAILED=$((TOTAL_FAILED + failed))
    TOTAL_TESTS=$((TOTAL_TESTS + total))

    if [ "${exit_code}" -eq 0 ]; then
        if [ "${total}" -eq 0 ] && [ "${skipped}" -gt 0 ]; then
            SUITE_RESULTS="${SUITE_RESULTS}$(printf "  ${C_GREEN}[SKIP]${C_RESET} %s: %d skipped\n" "${name}" "${skipped}")\n"
        elif [ "${total}" -eq 0 ] && [ "${skipped}" -eq 0 ]; then
            SUITE_RESULTS="${SUITE_RESULTS}$(printf "  ${C_RED}[FAIL]${C_RESET} %s: produced 0 assertions and 0 skips\n" "${name}")\n"
            SUITES_FAILED=$((SUITES_FAILED + 1))
        else
            local skip_note=""
            [ "${skipped}" -gt 0 ] && skip_note=" (${skipped} skipped)"
            SUITE_RESULTS="${SUITE_RESULTS}$(printf "  ${C_GREEN}[PASS]${C_RESET} %s: %d/%d passed%s\n" "${name}" "${passed}" "${total}" "${skip_note}")\n"
        fi
    else
        # Record the process-level failure even if the suite printed no [FAIL]
        # markers (e.g. it aborted under set -e before any assertion ran).
        SUITE_RESULTS="${SUITE_RESULTS}$(printf "  ${C_RED}[FAIL]${C_RESET} %s: %d/%d passed, %d failed (exit %d)\n" "${name}" "${passed}" "${total}" "${failed}" "${exit_code}")\n"
        SUITES_FAILED=$((SUITES_FAILED + 1))
    fi
}

run_suite "C-ECHO"    "${SCRIPT_DIR}/test-echo.sh"
run_suite "C-STORE"   "${SCRIPT_DIR}/test-store.sh"
run_suite "C-FIND"    "${SCRIPT_DIR}/test-find.sh"
run_suite "C-MOVE"    "${SCRIPT_DIR}/test-move.sh"
run_suite "C-GET"     "${SCRIPT_DIR}/test-get.sh"
run_suite "PixelData" "${SCRIPT_DIR}/test-pixeldata.sh"
run_suite "MWL"       "${SCRIPT_DIR}/test-worklist.sh"
run_suite "Ad-hocPeers" "${SCRIPT_DIR}/test-adhoc-peers.sh"
run_suite "Ad-hocCMoveE2E" "${SCRIPT_DIR}/test-adhoc-cmove.sh"
run_suite "TransferSyntax" "${SCRIPT_DIR}/test-transfer-syntax.sh"
run_suite "LoadSmoke"    "${SCRIPT_DIR}/test-load-smoke.sh"
run_suite "ProtocolCoverage" "${SCRIPT_DIR}/test-protocol-coverage.sh"
run_suite "TLS"          "${SCRIPT_DIR}/test-tls.sh"

# ── Final Summary ─────────────────────────────────────
echo ""
printf "${C_BOLD}========================================${C_RESET}\n"
printf "${C_BOLD}  Test Suite Summary${C_RESET}\n"
printf "${C_BOLD}========================================${C_RESET}\n"
echo ""
printf '%b' "${SUITE_RESULTS}"
printf "${C_BOLD}========================================${C_RESET}\n"
printf "  Total: ${C_BOLD}%d/%d${C_RESET} passed" "${TOTAL_PASSED}" "${TOTAL_TESTS}"
if [ "${TOTAL_FAILED}" -gt 0 ]; then
    printf ", ${C_RED}%d failed${C_RESET}" "${TOTAL_FAILED}"
fi
echo ""
if [ "${SUITES_FAILED}" -gt 0 ]; then
    printf "  ${C_RED}Suites aborted/failed at the process level: %d${C_RESET}\n" "${SUITES_FAILED}"
fi
printf "${C_BOLD}========================================${C_RESET}\n"
echo ""

if [ "${TOTAL_FAILED}" -gt 0 ] || [ "${SUITES_FAILED}" -gt 0 ]; then
    printf "${C_RED}RESULT: FAILED${C_RESET}"
    if [ "${SUITES_FAILED}" -gt 0 ]; then
        printf "${C_RED} (%d suite(s) aborted or failed at the process level)${C_RESET}" "${SUITES_FAILED}"
    fi
    printf "\n"
    exit 1
else
    printf "${C_GREEN}RESULT: ALL TESTS PASSED${C_RESET}\n"
    exit 0
fi
