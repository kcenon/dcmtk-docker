#!/usr/bin/env bash
set -euo pipefail
# Host-side negative verdict regressions for Area 3 suites (#141).
# Run only against an isolated synthetic Compose stack right before
# wipe-pacs-storage resets PACS state.

WORK=$(mktemp -d -t neg-verdict-XXXXXX)
PROBE=""
SUITE_COPY=""
EMPTY_TLS_DIR=""

cleanup() {
    local rc=$?
    trap - EXIT
    if [ -n "${PROBE}" ]; then
        docker compose exec -T test-client rm -rf "${PROBE}" >/dev/null 2>&1 || rc=1
    fi
    if [ -n "${SUITE_COPY}" ]; then
        docker compose exec -T test-client rm -rf "${SUITE_COPY}" >/dev/null 2>&1 || rc=1
    fi
    if [ -n "${EMPTY_TLS_DIR}" ]; then
        docker compose exec -T test-client rm -rf "${EMPTY_TLS_DIR}" >/dev/null 2>&1 || rc=1
    fi
    if [ "${rc}" -eq 0 ]; then
        rm -rf "${WORK}"
    else
        echo "Negative verdict logs retained: ${WORK}" >&2
    fi
    exit "${rc}"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

expect_failure() {
    local name="$1" marker="$2"
    shift 2
    local rc=0
    local log="${WORK}/${name}.log"
    "$@" >"${log}" 2>&1 || rc=$?
    if [ "${rc}" -eq 0 ] || ! grep -Fq "${marker}" "${log}"; then
        cat "${log}" >&2
        echo "ERROR: ${name} did not fail with marker '${marker}' (rc=${rc})" >&2
        return 1
    fi
    echo "PASS: ${name} failed cleanly (rc=${rc})"
}

# 1. Restricted-mode suite must fail against the permissive default stack (ANY).
expect_failure restricted-on-default \
    '[FAIL] C-ECHO: Primary PACS rejects unknown Calling AE (ROGUE_SCU)' \
    docker compose exec -T test-client bash /tests/test-restricted-mode.sh

# 2. test-echo.sh unused-port check must fail on both an open port and CLI overflow.
open_port="${DICOM_PORT:-11112}"
expect_failure echo-open-port \
    "[FAIL] C-ECHO: unused port ${open_port} connection refused" \
    docker compose exec -T -e "UNUSED_PORT=${open_port}" test-client bash /tests/test-echo.sh

expect_failure echo-overflow-port \
    '[FAIL] C-ECHO: unused port 99999 connection refused' \
    docker compose exec -T -e 'UNUSED_PORT=99999' test-client bash /tests/test-echo.sh

# 3. Zero-match C-FIND, MWL, and C-MOVE verdicts must fail when the negative query
# targets an unknown Called AE (Association Rejected), never passing as "0 matches".
# /tmp tmpfs is mounted noexec, so place executable wrapper probes under
# /dicom/testdata and remove them on cleanup.
PROBE=$(docker compose exec -T test-client mktemp -d /dicom/testdata/.neg-verdict-bin-XXXXXX)
docker compose exec -T test-client bash -s "${PROBE}" <<'WRAPPERS'
set -euo pipefail
dir="$1"
cat > "${dir}/findscu" <<'EOF'
#!/usr/bin/env bash
if [ "${NEG_ABORT_PAT001:-false}" = "true" ]; then
    for a in "$@"; do
        if [ "$a" = "PatientID=PAT001" ]; then
            printf 'I: Find Response: 1 (Pending)\nE: Injected association abort before Final Find Response\n' >&2
            exit 1
        fi
    done
fi
inject=false
for a in "$@"; do
    case "$a" in
        PatientID=NONEXISTENT|"0040,0100[0].0008,0060=ZZ") inject=true; break ;;
    esac
done
if [ "${inject}" = false ]; then
    exec /usr/bin/findscu "$@"
fi
args=()
replace_next=false
for a in "$@"; do
    if [ "${replace_next}" = true ]; then
        args+=("NONEXISTENT_AE")
        replace_next=false
    elif [ "$a" = "-aec" ]; then
        args+=("$a")
        replace_next=true
    else
        args+=("$a")
    fi
done
exec /usr/bin/findscu "${args[@]}"
EOF
cat > "${dir}/movescu" <<'EOF'
#!/usr/bin/env bash
inject=false
for a in "$@"; do
    case "$a" in
        StudyInstanceUID=1.2.3.999.999.999) inject=true; break ;;
    esac
done
if [ "${inject}" = false ]; then
    exec /usr/bin/movescu "$@"
fi
args=()
replace_next=false
for a in "$@"; do
    if [ "${replace_next}" = true ]; then
        args+=("NONEXISTENT_AE")
        replace_next=false
    elif [ "$a" = "-aec" ]; then
        args+=("$a")
        replace_next=true
    else
        args+=("$a")
    fi
done
exec /usr/bin/movescu "${args[@]}"
EOF
chmod 0755 "${dir}/findscu" "${dir}/movescu"
WRAPPERS

PROBE_PATH="${PROBE}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
expect_failure find-zero-bad-ae \
    '[FAIL] C-FIND: nonexistent patient returns 0 results' \
    docker compose exec -T -e "PATH=${PROBE_PATH}" test-client bash /tests/test-find.sh

expect_failure worklist-zero-bad-ae \
    '[FAIL] MWL: nonexistent modality returns 0 worklist items' \
    docker compose exec -T -e "PATH=${PROBE_PATH}" test-client bash /tests/test-worklist.sh

expect_failure move-zero-bad-ae \
    '[FAIL] C-MOVE: nonexistent study (unexpected status' \
    docker compose exec -T -e "PATH=${PROBE_PATH}" test-client bash /tests/test-move.sh

expect_failure find-positive-aborted \
    '[FAIL] C-FIND: specific patient PAT001 (STUDY level)' \
    docker compose exec -T -e "PATH=${PROBE_PATH}" -e 'NEG_ABORT_PAT001=true' \
    test-client bash /tests/test-find.sh

docker compose exec -T test-client rm -rf "${PROBE}"
PROBE=""

# 4. test-all.sh must fail an empty 0/0/0 suite and report [SKIP] for skip-only suites.
SUITE_COPY=$(docker compose exec -T test-client mktemp -d /tmp/neg-verdict-suites-XXXXXX)
docker compose exec -T test-client bash -s "${SUITE_COPY}" <<'SUITES'
set -euo pipefail
dir="$1"
cp /tests/test-all.sh "${dir}/test-all.sh"
for s in test-echo.sh test-store.sh test-find.sh test-move.sh test-get.sh \
         test-pixeldata.sh test-worklist.sh test-adhoc-peers.sh \
         test-adhoc-cmove.sh test-transfer-syntax.sh test-load-smoke.sh \
         test-protocol-coverage.sh test-tls.sh; do
    printf '#!/bin/sh\necho "[PASS] stub %s"\n' "$s" > "${dir}/${s}"
    chmod 0755 "${dir}/${s}"
done
printf '#!/bin/sh\nexit 0\n' > "${dir}/test-echo.sh"
printf '#!/bin/sh\necho "[SKIP] skipped-only suite"\nexit 0\n' > "${dir}/test-store.sh"
SUITES

expect_failure empty-suite-rejected \
    '[FAIL] C-ECHO: produced 0 assertions and 0 skips' \
    docker compose exec -T test-client bash "${SUITE_COPY}/test-all.sh"
grep -Fq '[SKIP] C-STORE: 1 skipped' "${WORK}/empty-suite-rejected.log"
echo "PASS: skip-only suite reported as [SKIP], not [PASS]"

# 5. wait-for-pacs.sh must fail closed when TLS_ENABLED=true and certs are missing,
# never falling back to cleartext against the live PACS.
EMPTY_TLS_DIR=$(docker compose exec -T test-client mktemp -d /tmp/neg-empty-tls-XXXXXX)
expect_failure wait-tls-missing-certs \
    'ERROR: TLS_ENABLED=true but client TLS material missing' \
    docker compose exec -T -e TLS_ENABLED=true -e "TLS_CERT_DIR=${EMPTY_TLS_DIR}" \
    test-client /usr/local/bin/wait-for-pacs.sh \
    "${PACS_HOST:-pacs-server}" "${DICOM_PORT:-11112}" "${PACS_AE_TITLE:-DCMTK_PACS}" 2 1
docker compose exec -T test-client rm -rf "${EMPTY_TLS_DIR}"
EMPTY_TLS_DIR=""
