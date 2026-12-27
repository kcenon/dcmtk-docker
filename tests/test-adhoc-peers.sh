#!/bin/bash
set -euo pipefail

# Ad-hoc C-MOVE Peer Injection Test
# Verifies that scripts/inject-extra-peers.sh injects EXTRA_PEERS into a rendered
# dcmqrscp HostTable correctly: each peer becomes a HostTable entry defined BEFORE
# the all_peers line without widening all_peers by default (outbound-only), unless
# EXTRA_PEERS_ALLOW_INBOUND=true is set, and rejects invalid/colliding peers when
# EXTRA_PEERS_STRICT=true.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/test-helpers.sh"

# Locate the injector: image path first, repo path as a host-run fallback.
INJECT="/usr/local/bin/inject-extra-peers.sh"
[ -x "${INJECT}" ] || INJECT="${SCRIPT_DIR}/../scripts/inject-extra-peers.sh"

make_cfg() {
    cat <<'CFG'
HostTable BEGIN
test_client = (TEST_SCU, test-client, 11112)
store_scp = (STORE_SCP, storescp-receiver, 11112)
all_peers = test_client, store_scp
HostTable END
AETable BEGIN
DCMTK_PACS /dicom/db/DCMTK_PACS RW (200, 1024mb) ANY
AETable END
CFG
}

print_header "Ad-hoc C-MOVE Peer Injection Tests"

# Test 1: a single ad-hoc peer lands in HostTable while all_peers stays unchanged by default.
TEST_TOTAL=$((TEST_TOTAL + 1))
CFG1=$(mktemp)
make_cfg > "${CFG1}"
EXTRA_PEERS="adhoc=EXT_SCP:ext-host:11114" bash "${INJECT}" "${CFG1}"
if grep -q 'adhoc = (EXT_SCP, ext-host, 11114)' "${CFG1}" \
   && grep -qx 'all_peers = test_client, store_scp' "${CFG1}"; then
    print_pass "inject: single peer added to HostTable without widening all_peers"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "inject: single peer not injected cleanly"
    TEST_FAILED=$((TEST_FAILED + 1))
fi

# Test 2: the ad-hoc definition must precede the all_peers line.
TEST_TOTAL=$((TEST_TOTAL + 1))
def_line=$(grep -n '^adhoc = ' "${CFG1}" | head -1 | cut -d: -f1)
ref_line=$(grep -n '^all_peers = ' "${CFG1}" | head -1 | cut -d: -f1)
if [ -n "${def_line}" ] && [ -n "${ref_line}" ] && [ "${def_line}" -lt "${ref_line}" ]; then
    print_pass "inject: ad-hoc definition precedes all_peers line"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "inject: ad-hoc definition does not precede all_peers (def=${def_line} ref=${ref_line})"
    TEST_FAILED=$((TEST_FAILED + 1))
fi
rm -f "${CFG1}"

# Test 3: multiple peers are injected in HostTable while all_peers stays unchanged.
TEST_TOTAL=$((TEST_TOTAL + 1))
CFG2=$(mktemp)
make_cfg > "${CFG2}"
EXTRA_PEERS="a1=AE1:h1:11114 a2=AE2:h2:11115" bash "${INJECT}" "${CFG2}"
if grep -q 'a1 = (AE1, h1, 11114)' "${CFG2}" \
   && grep -q 'a2 = (AE2, h2, 11115)' "${CFG2}" \
   && grep -qx 'all_peers = test_client, store_scp' "${CFG2}"; then
    print_pass "inject: multiple peers added without widening all_peers"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "inject: multiple peers not injected cleanly"
    TEST_FAILED=$((TEST_FAILED + 1))
fi
rm -f "${CFG2}"

# Test 4: a no-op when EXTRA_PEERS is empty (default).
TEST_TOTAL=$((TEST_TOTAL + 1))
CFG3=$(mktemp); CFG3B=$(mktemp)
make_cfg > "${CFG3}"
cp "${CFG3}" "${CFG3B}"
EXTRA_PEERS="" bash "${INJECT}" "${CFG3}"
if diff -q "${CFG3}" "${CFG3B}" >/dev/null; then
    print_pass "inject: no-op when EXTRA_PEERS is empty"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "inject: config modified despite empty EXTRA_PEERS"
    TEST_FAILED=$((TEST_FAILED + 1))
fi
rm -f "${CFG3}" "${CFG3B}"

# Test 5: malformed entries are skipped (no config corruption); valid ones land.
TEST_TOTAL=$((TEST_TOTAL + 1))
CFG4=$(mktemp)
make_cfg > "${CFG4}"
EXTRA_PEERS="bad=ONLYAE x=A:h:abc good=GOODAE:gh:11116" bash "${INJECT}" "${CFG4}" 2>/dev/null
if grep -q 'good = (GOODAE, gh, 11116)' "${CFG4}" \
   && grep -qx 'all_peers = test_client, store_scp' "${CFG4}" \
   && ! grep -q 'bad' "${CFG4}" \
   && ! grep -q '( , ' "${CFG4}" \
   && ! grep -q ', )' "${CFG4}"; then
    print_pass "inject: malformed peers skipped, valid peer injected, no corruption"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "inject: malformed-peer handling incorrect"
    TEST_FAILED=$((TEST_FAILED + 1))
fi
rm -f "${CFG4}"

# Test 6: an indented all_peers line (production-style) is matched as anchor.
TEST_TOTAL=$((TEST_TOTAL + 1))
CFG5=$(mktemp)
cat > "${CFG5}" <<'CFG'
HostTable BEGIN
  modality_ct1 = (CT1, ct1-host, 104)
  all_peers      = modality_ct1
HostTable END
CFG
EXTRA_PEERS="adhoc=EXT_SCP:ext-host:11114" bash "${INJECT}" "${CFG5}" 2>/dev/null
def5=$(grep -n '^adhoc = ' "${CFG5}" | head -1 | cut -d: -f1)
ref5=$(grep -n 'all_peers[[:space:]]*=' "${CFG5}" | head -1 | cut -d: -f1)
if [ -n "${def5}" ] && [ -n "${ref5}" ] && [ "${def5}" -lt "${ref5}" ] \
   && grep -qx '  all_peers      = modality_ct1' "${CFG5}"; then
    print_pass "inject: indented all_peers anchor matched and kept unchanged"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "inject: indented all_peers handling incorrect"
    TEST_FAILED=$((TEST_FAILED + 1))
fi
rm -f "${CFG5}"

# Test 7: out-of-range ports are skipped (0, > 65535); the valid peer lands.
TEST_TOTAL=$((TEST_TOTAL + 1))
CFG6=$(mktemp)
make_cfg > "${CFG6}"
EXTRA_PEERS="zero=Z:zh:0 big=B:bh:70000 ok=OKAE:okh:11117" bash "${INJECT}" "${CFG6}" 2>/dev/null
if grep -q 'ok = (OKAE, okh, 11117)' "${CFG6}" \
   && grep -qx 'all_peers = test_client, store_scp' "${CFG6}" \
   && ! grep -q 'zero' "${CFG6}" \
   && ! grep -q 'big' "${CFG6}"; then
    print_pass "inject: out-of-range ports skipped, valid peer injected"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "inject: out-of-range port handling incorrect"
    TEST_FAILED=$((TEST_FAILED + 1))
fi
rm -f "${CFG6}"

# Test 8: a duplicate symbolic name is injected once; the duplicate is skipped.
TEST_TOTAL=$((TEST_TOTAL + 1))
CFG7=$(mktemp)
make_cfg > "${CFG7}"
EXTRA_PEERS="dup=AEA:ha:11118 dup=AEB:hb:11119" bash "${INJECT}" "${CFG7}" 2>/dev/null
dup_def_count=$(grep -c '^dup = ' "${CFG7}")
if [ "${dup_def_count}" -eq 1 ] \
   && grep -q 'dup = (AEA, ha, 11118)' "${CFG7}" \
   && ! grep -q 'dup = (AEB, hb, 11119)' "${CFG7}" \
   && grep -qx 'all_peers = test_client, store_scp' "${CFG7}"; then
    print_pass "inject: duplicate name injected once, duplicate skipped"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "inject: duplicate-name handling incorrect (dup_def_count=${dup_def_count})"
    TEST_FAILED=$((TEST_FAILED + 1))
fi
rm -f "${CFG7}"

# Test 9: redefining all_peers is rejected (#142).
TEST_TOTAL=$((TEST_TOTAL + 1))
CFG8=$(mktemp)
make_cfg > "${CFG8}"
EXTRA_PEERS="all_peers=EVIL:evil:104" bash "${INJECT}" "${CFG8}" 2>/dev/null
if ! grep -q 'EVIL' "${CFG8}" \
   && grep -qx 'all_peers = test_client, store_scp' "${CFG8}"; then
    print_pass "inject: rejects redefining all_peers"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "inject: accepted all_peers redefinition"
    TEST_FAILED=$((TEST_FAILED + 1))
fi
rm -f "${CFG8}"

# Test 10: colliding with an existing static HostTable entry is rejected (#142).
TEST_TOTAL=$((TEST_TOTAL + 1))
CFG9=$(mktemp)
make_cfg > "${CFG9}"
EXTRA_PEERS="store_scp=EVIL:evil:104 test_client=EVIL2:evil2:105" bash "${INJECT}" "${CFG9}" 2>/dev/null
if ! grep -q 'EVIL' "${CFG9}" \
   && [ "$(grep -c '^store_scp = ' "${CFG9}")" -eq 1 ] \
   && grep -qx 'all_peers = test_client, store_scp' "${CFG9}"; then
    print_pass "inject: rejects colliding with existing HostTable peers"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "inject: accepted collision with existing HostTable peers"
    TEST_FAILED=$((TEST_FAILED + 1))
fi
rm -f "${CFG9}"

# Test 11: HostTable tuple/comma/paren injection is rejected (#142).
TEST_TOTAL=$((TEST_TOTAL + 1))
CFG10=$(mktemp)
make_cfg > "${CFG10}"
EXTRA_PEERS="x=A,h,abc),(B:h2:104" bash "${INJECT}" "${CFG10}" 2>/dev/null
if ! grep -q 'x =' "${CFG10}" \
   && grep -qx 'all_peers = test_client, store_scp' "${CFG10}"; then
    print_pass "inject: rejects comma/paren tuple injection"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "inject: accepted tuple injection payload"
    TEST_FAILED=$((TEST_FAILED + 1))
fi
rm -f "${CFG10}"

# Test 12: AE Title >16 chars is rejected; 16-char AE Title is accepted.
TEST_TOTAL=$((TEST_TOTAL + 1))
CFG11=$(mktemp)
make_cfg > "${CFG11}"
EXTRA_PEERS="long=AE123456789012345:h1:11114 maxae=AE12345678901234:h2:11115" bash "${INJECT}" "${CFG11}" 2>/dev/null
if ! grep -q 'AE123456789012345' "${CFG11}" \
   && grep -q 'maxae = (AE12345678901234, h2, 11115)' "${CFG11}"; then
    print_pass "inject: enforces 16-char DICOM AE Title limit"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "inject: failed 16-char AE Title check"
    TEST_FAILED=$((TEST_FAILED + 1))
fi
rm -f "${CFG11}"

# Test 13: malformed hostnames are rejected; valid peer still lands.
TEST_TOTAL=$((TEST_TOTAL + 1))
CFG12=$(mktemp)
make_cfg > "${CFG12}"
EXTRA_PEERS="b1=AE1:-bad:11114 b2=AE2:bad-:11114 b3=AE3:bad..host:11114 ok=GOODAE:peer.local:11116" bash "${INJECT}" "${CFG12}" 2>/dev/null
if ! grep -qE '^(b1|b2|b3) = ' "${CFG12}" \
   && grep -q 'ok = (GOODAE, peer.local, 11116)' "${CFG12}"; then
    print_pass "inject: rejects malformed hostnames and keeps valid peer"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "inject: malformed hostname handling failed"
    TEST_FAILED=$((TEST_FAILED + 1))
fi
rm -f "${CFG12}"

# Test 14: EXTRA_PEERS_ALLOW_INBOUND=true appends valid peers to all_peers.
TEST_TOTAL=$((TEST_TOTAL + 1))
CFG13=$(mktemp)
make_cfg > "${CFG13}"
EXTRA_PEERS="adhoc=EXT_SCP:ext-host:11114" EXTRA_PEERS_ALLOW_INBOUND=true bash "${INJECT}" "${CFG13}"
if grep -q 'adhoc = (EXT_SCP, ext-host, 11114)' "${CFG13}" \
   && grep -qx 'all_peers = test_client, store_scp, adhoc' "${CFG13}"; then
    print_pass "inject: EXTRA_PEERS_ALLOW_INBOUND=true widens all_peers explicitly"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "inject: EXTRA_PEERS_ALLOW_INBOUND=true did not append to all_peers"
    TEST_FAILED=$((TEST_FAILED + 1))
fi
rm -f "${CFG13}"

# Test 15: EXTRA_PEERS_STRICT=true fails non-zero and leaves config untouched on invalid/colliding/dup entries.
TEST_TOTAL=$((TEST_TOTAL + 1))
CFG14=$(mktemp); CFG14_REF=$(mktemp)
make_cfg > "${CFG14}"
cp "${CFG14}" "${CFG14_REF}"
strict_ok=true
for bad_peers in \
    "bad=ONLYAE" \
    "all_peers=EVIL:evil:104" \
    "store_scp=EVIL:evil:104" \
    "dup=AEA:ha:11118 dup=AEB:hb:11119"; do
    if EXTRA_PEERS="${bad_peers}" EXTRA_PEERS_STRICT=true bash "${INJECT}" "${CFG14}" 2>/dev/null; then
        strict_ok=false
        break
    fi
    if ! diff -q "${CFG14}" "${CFG14_REF}" >/dev/null; then
        strict_ok=false
        break
    fi
done
if [ "${strict_ok}" = true ]; then
    print_pass "inject: EXTRA_PEERS_STRICT=true fails and preserves config on invalid/colliding/dup inputs"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "inject: EXTRA_PEERS_STRICT=true failed to reject or corrupted config"
    TEST_FAILED=$((TEST_FAILED + 1))
fi
rm -f "${CFG14}" "${CFG14_REF}"

# Test 16: EXTRA_PEERS_STRICT=true succeeds when all entries are valid.
TEST_TOTAL=$((TEST_TOTAL + 1))
CFG15=$(mktemp)
make_cfg > "${CFG15}"
if EXTRA_PEERS="p1=AE1:h1:11114 p2=AE2:h2:11115" EXTRA_PEERS_STRICT=true bash "${INJECT}" "${CFG15}" \
   && grep -q 'p1 = (AE1, h1, 11114)' "${CFG15}" \
   && grep -q 'p2 = (AE2, h2, 11115)' "${CFG15}" \
   && grep -qx 'all_peers = test_client, store_scp' "${CFG15}"; then
    print_pass "inject: EXTRA_PEERS_STRICT=true succeeds when all peers are valid"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "inject: EXTRA_PEERS_STRICT=true rejected valid input"
    TEST_FAILED=$((TEST_FAILED + 1))
fi
rm -f "${CFG15}"

print_summary "Ad-hoc Peers"
[ "${TEST_FAILED}" -eq 0 ]