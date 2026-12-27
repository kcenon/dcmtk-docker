#!/usr/bin/env bash
set -euo pipefail
# Host runner for an isolated Compose project with fresh fixture catalogs.
export HOST_UID="${HOST_UID:-$(id -u)}"
export HOST_GID="${HOST_GID:-$(id -g)}"
LOG=$(mktemp -t storage-recovery-XXXXXX)
docker compose exec -T test-client bash /tests/test-concurrent-store.sh | tee "${LOG}"
WORK=$(sed -n 's/^Concurrent storage workspace: //p' "${LOG}")
[ -n "${WORK}" ] || exit 1

# Exercise actual transfers between both PACS, with the complete loaded set.
docker compose exec -T test-client bash -s -- "${WORK}" <<'MOVE'
set -euo pipefail
source /tests/test-helpers.sh
source /tests/integrity-helpers.sh
cut -f2 "$1/disjoint.tsv" | sort -u > "$1/recovery-studies"
for direction in forward reverse; do
    host="${PACS_HOST:-pacs-server}"; ae="${PACS_AE_TITLE:-DCMTK_PACS}"
    dest="${PACS2_AE_TITLE:-DCMTK_PAC2}"; port="${PACS_PORT:-11112}"
    if [ "$direction" = reverse ]; then
        host="${PACS2_HOST:-pacs-server-2}"; ae="${PACS2_AE_TITLE:-DCMTK_PAC2}"
        dest="${PACS_AE_TITLE:-DCMTK_PACS}"; port="${PACS2_PORT:-${PACS_PORT:-11112}}"
    fi
    while read -r study; do
        log="$1/recovery-move-$direction-$study.log"
        timeout 60 movescu -v -S -to 5 -ta 10 -td 20 -aet "${AE_TITLE:-TEST_SCU}" \
            -aec "$ae" -aem "$dest" "$host" "$port" \
            -k QueryRetrieveLevel=STUDY -k "StudyInstanceUID=$study" > "$log" 2>&1
        grep -Eq '(Final Move Response|Move Response:).*\(Success\)' "$log"
    done < "$1/recovery-studies"
done
MOVE
verify() {
    docker compose exec -T test-client bash /tests/test-concurrent-store.sh --verify-only "${WORK}"
}
verify
for cycle in 1 2 3; do
    echo "Recovery: restart cycle ${cycle}"
    docker compose restart -t 10 pacs-server pacs-server-2
    docker compose up -d --no-build --wait --wait-timeout 120
    verify
done
docker compose up -d --no-build --force-recreate --wait --wait-timeout 120 pacs-server pacs-server-2
verify
docker compose kill -s SIGKILL pacs-server-2
docker compose up -d --no-build --wait --wait-timeout 120
verify

# Verify an aborted mid-dataset C-STORE leaves zero 0-byte orphan .dcm files.
docker compose exec -T test-client perl -MIO::Socket::INET -e '
use strict;
use warnings;
my $host = $ENV{PACS_HOST} // "pacs-server";
my $port = $ENV{PACS_PORT} // 11112;
my $aec  = $ENV{PACS_AE_TITLE} // "DCMTK_PACS";
my $aet  = $ENV{AE_TITLE} // "TEST_SCU";
sub item { my ($t, $b) = @_; pack("CCn", $t, 0, length($b)) . $b }
my $app_ctx = item(0x10, "1.2.840.10008.3.1.1.1");
my $pctx = item(0x20, pack("C C3", 1, 0, 0, 0)
    . item(0x30, "1.2.840.10008.5.1.4.1.1.2")
    . item(0x40, "1.2.840.10008.1.2"));
my $ui = item(0x50, item(0x51, pack("N", 16384)) . item(0x52, "1.2.826.0.1.3680043.8.499.99"));
my $rq = pack("n n a16 a16 x32", 1, 0, sprintf("%-16s", $aec), sprintf("%-16s", $aet)) . $app_ctx . $pctx . $ui;
my $sock = IO::Socket::INET->new(PeerHost => $host, PeerPort => $port, Proto => "tcp", Timeout => 5) or die $!;
print {$sock} pack("CC N", 1, 0, length($rq)) . $rq;
my $hdr = "";
read($sock, $hdr, 6) == 6 or die "short ac header";
my ($ptype, $res, $plen) = unpack("CC N", $hdr);
die "unexpected PDU type: $ptype" unless $ptype == 2;
my $body = "";
read($sock, $body, $plen) == $plen or die "short ac body";
sub cmd_elem { my ($g, $e, $v) = @_; $v .= "\0" if length($v) % 2; pack("vvV", $g, $e, length($v)) . $v }
my $cmd = cmd_elem(0x0000, 0x0002, "1.2.840.10008.5.1.4.1.1.2")
        . cmd_elem(0x0000, 0x0100, pack("v", 1))
        . cmd_elem(0x0000, 0x0110, pack("v", 1))
        . cmd_elem(0x0000, 0x0700, pack("v", 0))
        . cmd_elem(0x0000, 0x0800, pack("v", 0))
        . cmd_elem(0x0000, 0x1000, "1.2.826.0.1.3680043.8.499.98.1");
my $full = cmd_elem(0x0000, 0x0000, pack("V", length($cmd))) . $cmd;
my $pdv_cmd = pack("N C C", 2 + length($full), 1, 0x03) . $full;
print {$sock} pack("CC N", 4, 0, length($pdv_cmd)) . $pdv_cmd;
my $partial = pack("vvV", 0x0008, 0x0016, 26) . "1.2.8";
my $pdv_ds = pack("N C C", 2 + length($partial), 1, 0x00) . $partial;
print {$sock} pack("CC N", 4, 0, length($pdv_ds)) . $pdv_ds;
$sock->flush();
close($sock);
'
docker compose exec -T test-client bash -s <<'ORPHAN'
set -euo pipefail
source /tests/test-helpers.sh
ensure_scp_reachable "primary PACS after aborted C-STORE" \
    "${PACS_HOST:-pacs-server}" "${PACS_PORT:-11112}" "${PACS_AE_TITLE:-DCMTK_PACS}" "${AE_TITLE:-TEST_SCU}"
orphans=$(find /dicom/primary-db /dicom/secondary-db -type f -name '*.dcm' -size 0 2>/dev/null || true)
if [ -n "${orphans}" ]; then
    echo "ERROR: zero-byte orphan DICOM files remain:" >&2
    printf '%s\n' "${orphans}" >&2
    exit 1
fi
ORPHAN
verify

# Verify pacs-data self-containment & read-only rootfs when recreated with GENERATE_TEST_DATA=false.
GENERATE_TEST_DATA=false docker compose up -d --no-build --force-recreate --wait --wait-timeout 120 pacs-server
pacs1_cid=$(docker compose ps -q pacs-server)
readonly_flag=$(docker inspect -f '{{.HostConfig.ReadonlyRootfs}}' "${pacs1_cid}")
test "${readonly_flag}" = "true"
pacs1_gen=$(docker compose exec -T pacs-server printenv GENERATE_TEST_DATA)
test "${pacs1_gen}" = "false"
verify

# Verify simulated 0-byte crash-orphan .dcm recovery on SIGKILL restart.
docker compose exec -T pacs-server-2 sh -c ': > "/dicom/db/${AE_TITLE}/CT_crash_orphan.dcm"'
docker compose kill -s SIGKILL pacs-server-2
docker compose up -d --no-build --wait --wait-timeout 120
docker compose exec -T test-client sh -c '
    test ! -e "/dicom/secondary-db/${PACS2_AE_TITLE:-DCMTK_PAC2}/CT_crash_orphan.dcm"
    orphans=$(find /dicom/secondary-db -type f -name "*.dcm" -size 0 2>/dev/null || true)
    test -z "${orphans}"
'
verify

# Verify graceful restart under active C-STORE load leaves zero orphans & full integrity.
docker compose exec -T test-client rm -f "${WORK}/load-started" "${WORK}/load-stop" "${WORK}/load-active.log"
run_load_worker() {
    docker compose exec -T test-client bash -s -- "${WORK}" <<'LOAD'
set -euo pipefail
w="$1"
touch "${w}/load-started"
while [ ! -f "${w}/load-stop" ]; do
    rc=0
    timeout 15 storescu -to 5 -ta 5 -td 5 \
        -aet "${AE_TITLE:-TEST_SCU}" -aec "${PACS2_AE_TITLE:-DCMTK_PAC2}" \
        +sd +r "${PACS2_HOST:-pacs-server-2}" "${PACS2_PORT:-${PACS_PORT:-11112}}" \
        "${w}/fixtures" >> "${w}/load-active.log" 2>&1 || rc=$?
    echo "rc=${rc}" >> "${w}/load-active.log"
    sleep 0.1
done
LOAD
}
run_load_worker &
load_pid=$!
load_ready=0
for _ in $(seq 1 30); do
    if docker compose exec -T test-client test -f "${WORK}/load-started"; then
        load_ready=1
        break
    fi
    sleep 0.5
done
test "${load_ready}" -eq 1
sleep 1
docker compose restart -t 10 pacs-server-2
docker compose up -d --no-build --wait --wait-timeout 120
docker compose exec -T test-client touch "${WORK}/load-stop"
wait "${load_pid}"
docker compose exec -T test-client sh -c '
    test -s "$1/load-active.log"
    orphans=$(find /dicom/primary-db /dicom/secondary-db -type f -name "*.dcm" -size 0 2>/dev/null || true)
    test -z "${orphans}"
' _ "${WORK}"
verify

# Verify SIGKILL during active C-STORE load preserves baseline instances & leaves PACS writable.
docker compose exec -T test-client bash -s -- "${WORK}" <<'SIGKILL_PREP'
set -euo pipefail
source /tests/test-helpers.sh
w="$1"
rm -rf "${w}/sigkill-probes" "${w}/sigkill-load-started" "${w}/sigkill-load-stop" "${w}/sigkill-load.log"
mkdir -p "${w}/sigkill-probes"
n=0
while IFS= read -r -d '' src; do
    if [ "${n}" -lt 6 ]; then
        n=$((n + 1))
        dst="${w}/sigkill-probes/probe_${n}.dcm"
        cp "${src}" "${dst}"
        dcmodify -nb \
            -i "(0010,0010)=SIGKILL^PROBE" \
            -i "(0010,0020)=SIGKILL_${n}" \
            -i "(0020,000d)=${MANIFEST_OID_ROOT}.99.${n}" \
            -i "(0020,000e)=${MANIFEST_OID_ROOT}.99.${n}.1" \
            -i "(0008,0018)=${MANIFEST_OID_ROOT}.99.${n}.1.1" \
            "${dst}"
    fi
done < <(find "${w}/fixtures" -type f -name '*.dcm' -print0 | sort -z)
[ "${n}" -eq 6 ]
SIGKILL_PREP

run_sigkill_worker() {
    docker compose exec -T test-client bash -s -- "${WORK}" <<'SIGKILL_LOAD'
set -euo pipefail
w="$1"
touch "${w}/sigkill-load-started"
while [ ! -f "${w}/sigkill-load-stop" ]; do
    rc=0
    timeout 15 storescu -to 5 -ta 5 -td 5 \
        -aet "${AE_TITLE:-TEST_SCU}" -aec "${PACS2_AE_TITLE:-DCMTK_PAC2}" \
        +sd +r "${PACS2_HOST:-pacs-server-2}" "${PACS2_PORT:-${PACS_PORT:-11112}}" \
        "${w}/sigkill-probes" >> "${w}/sigkill-load.log" 2>&1 || rc=$?
    echo "rc=${rc}" >> "${w}/sigkill-load.log"
    sleep 0.1
done
SIGKILL_LOAD
}
run_sigkill_worker &
sigkill_pid=$!
sigkill_ready=0
for _ in $(seq 1 30); do
    if docker compose exec -T test-client test -f "${WORK}/sigkill-load-started"; then
        sigkill_ready=1
        break
    fi
    sleep 0.5
done
test "${sigkill_ready}" -eq 1
sleep 1
docker compose kill -s SIGKILL pacs-server-2
docker compose exec -T test-client touch "${WORK}/sigkill-load-stop"
wait "${sigkill_pid}"
docker compose up -d --no-build --wait --wait-timeout 120

docker compose exec -T test-client bash -s -- "${WORK}" <<'POST_SIGKILL'
set -euo pipefail
source /tests/test-helpers.sh
source /tests/integrity-helpers.sh
w="$1"
test -s "${w}/sigkill-load.log"
orphans=$(find /dicom/secondary-db -type f -name '*.dcm' -size 0 2>/dev/null || true)
test -z "${orphans}"
while IFS= read -r -d '' f; do
    dcmftest "${f}" >/dev/null 2>&1 || { echo "ERROR: corrupt dcm remaining: ${f}" >&2; exit 1; }
done < <(find /dicom/secondary-db -type f -name '*.dcm' -print0)

verify_instance_integrity "${w}/disjoint.tsv" "${w}/post-sigkill" \
    "${PACS2_HOST:-pacs-server-2}" "${PACS2_PORT:-${PACS_PORT:-11112}}" "${PACS2_AE_TITLE:-DCMTK_PAC2}"

# Confirm secondary PACS accepts fresh stores and queries after active-load SIGKILL.
mkdir -p "${w}/post-crash-store"
src=$(find "${w}/fixtures" -type f -name '*.dcm' -print -quit)
cp "${src}" "${w}/post-crash-store/fresh.dcm"
dcmodify -nb \
    -i "(0010,0010)=POSTCRASH^OK" \
    -i "(0010,0020)=POSTCRASH_01" \
    -i "(0020,000d)=${MANIFEST_OID_ROOT}.99.999" \
    -i "(0020,000e)=${MANIFEST_OID_ROOT}.99.999.1" \
    -i "(0008,0018)=${MANIFEST_OID_ROOT}.99.999.1.1" \
    "${w}/post-crash-store/fresh.dcm"
store_out=$(storescu -v -to 5 -aet "${AE_TITLE:-TEST_SCU}" -aec "${PACS2_AE_TITLE:-DCMTK_PAC2}" \
    "${PACS2_HOST:-pacs-server-2}" "${PACS2_PORT:-${PACS_PORT:-11112}}" \
    "${w}/post-crash-store/fresh.dcm" 2>&1)
grep -Eq 'Store Response.*Success' <<<"${store_out}"
find_out=$(findscu -v -S -to 5 -aet "${AE_TITLE:-TEST_SCU}" -aec "${PACS2_AE_TITLE:-DCMTK_PAC2}" \
    "${PACS2_HOST:-pacs-server-2}" "${PACS2_PORT:-${PACS_PORT:-11112}}" \
    -k QueryRetrieveLevel=STUDY -k "StudyInstanceUID=${MANIFEST_OID_ROOT}.99.999" 2>&1 | tr -d '\0')
grep -Eq '(Final Find Response|Find Response:).*\(Success\)' <<<"${find_out}"
test "$(count_find_responses "${find_out}")" -eq 1
echo "PASS: active-load SIGKILL recovered with 0 orphans, 65 baseline instances intact, and PACS writable"
POST_SIGKILL

# Verify corrupt index.dat auto-recovery on pacs-server-2 (GENERATE_TEST_DATA=false).
docker compose exec -T pacs-server-2 sh -c 'printf "CORRUPT_INDEX_HEADER_PAYLOAD\n" > "/dicom/db/${AE_TITLE}/index.dat"'
docker compose restart -t 10 pacs-server-2
docker compose up -d --no-build --wait --wait-timeout 120
docker compose exec -T test-client bash -s -- "${WORK}" <<'POST_CORRUPT_IDX'
set -euo pipefail
source /tests/test-helpers.sh
source /tests/integrity-helpers.sh
w="$1"
verify_instance_integrity "${w}/disjoint.tsv" "${w}/post-corrupt-idx" \
    "${PACS2_HOST:-pacs-server-2}" "${PACS2_PORT:-${PACS_PORT:-11112}}" "${PACS2_AE_TITLE:-DCMTK_PAC2}"
find_out=$(findscu -v -S -to 5 -aet "${AE_TITLE:-TEST_SCU}" -aec "${PACS2_AE_TITLE:-DCMTK_PAC2}" \
    "${PACS2_HOST:-pacs-server-2}" "${PACS2_PORT:-${PACS_PORT:-11112}}" \
    -k QueryRetrieveLevel=STUDY -k "StudyInstanceUID=${MANIFEST_OID_ROOT}.99.999" 2>&1 | tr -d '\0')
grep -Eq '(Final Find Response|Find Response:).*\(Success\)' <<<"${find_out}"
test "$(count_find_responses "${find_out}")" -eq 1
echo "PASS: corrupt index.dat auto-rebuilt on startup with 65 baseline instances and external study intact"
POST_CORRUPT_IDX

# Verify truncated index.dat reconciliation and collision-safe quarantine preservation.
docker compose exec -T pacs-server-2 sh -c '
    ae_dir="/dicom/db/${AE_TITLE}"
    perl -e "truncate(\$ARGV[0], int((-s \$ARGV[0]) / 2)) or die \$!" "${ae_dir}/index.dat"
    mkdir -p "${ae_dir}/.corrupt"
    printf "FIRST_CORRUPT\n" > "${ae_dir}/.corrupt/CT_repeat_bad.dcm.corrupt"
    printf "SECOND_CORRUPT\n" > "${ae_dir}/CT_repeat_bad.dcm"
'
docker compose restart -t 10 pacs-server-2
docker compose up -d --no-build --wait --wait-timeout 120
docker compose exec -T test-client bash -s -- "${WORK}" <<'POST_TRUNC_IDX'
set -euo pipefail
source /tests/test-helpers.sh
source /tests/integrity-helpers.sh
w="$1"
pacs2_ae="${PACS2_AE_TITLE:-DCMTK_PAC2}"
db2="/dicom/secondary-db/${pacs2_ae}"
test ! -e "${db2}/CT_repeat_bad.dcm"
grep -qx 'FIRST_CORRUPT' "${db2}/.corrupt/CT_repeat_bad.dcm.corrupt"
sibling=$(find "${db2}/.corrupt" -maxdepth 1 -type f -name 'CT_repeat_bad.dcm.*.corrupt' -print -quit)
test -n "${sibling}"
grep -qx 'SECOND_CORRUPT' "${sibling}"
verify_instance_integrity "${w}/disjoint.tsv" "${w}/post-trunc-idx" \
    "${PACS2_HOST:-pacs-server-2}" "${PACS2_PORT:-${PACS_PORT:-11112}}" "${pacs2_ae}"
find_out=$(findscu -v -S -to 5 -aet "${AE_TITLE:-TEST_SCU}" -aec "${pacs2_ae}" \
    "${PACS2_HOST:-pacs-server-2}" "${PACS2_PORT:-${PACS_PORT:-11112}}" \
    -k QueryRetrieveLevel=STUDY -k "StudyInstanceUID=${MANIFEST_OID_ROOT}.99.999" 2>&1 | tr -d '\0')
grep -Eq '(Final Find Response|Find Response:).*\(Success\)' <<<"${find_out}"
test "$(count_find_responses "${find_out}")" -eq 1
echo "PASS: truncated index.dat and collision-safe quarantine recovered cleanly"
POST_TRUNC_IDX

# Verify OID_ROOT and WLM_STATION_AE re-seeding quarantines corrupt .dcm files,
# preserves externally stored non-seed studies, and cleanly replaces prior seed state.
docker compose exec -T pacs-server sh -c 'find /dicom/db -mindepth 1 -delete 2>/dev/null || true'
GENERATE_TEST_DATA=true OID_ROOT=1.2.826.0.1.3680043.8.499 WLM_STATION_AE=MODALITY01 \
    docker compose up -d --no-build --force-recreate --wait --wait-timeout 120 pacs-server mwl-server

docker compose exec -T test-client bash -s -- "${WORK}" <<'EXT_SEED'
set -euo pipefail
source /tests/test-helpers.sh
w="$1"
mkdir -p "${w}/ext-study"
cat > "${w}/ext-study/ext.dump" <<'EOF'
(0008,0016) UI [1.2.840.10008.5.1.4.1.1.7]
(0008,0018) UI [2.25.88801.1.1.1]
(0008,0020) DA [20250201]
(0008,0030) TM [100000]
(0008,0050) SH [ACC_EXT]
(0008,0060) CS [OT]
(0008,1030) LO [External Preserved Study]
(0010,0010) PN [EXTERNAL^SURVIVED]
(0010,0020) LO [EXT_KEEP]
(0020,000d) UI [2.25.88801.1]
(0020,000e) UI [2.25.88801.1.1]
(0020,0010) SH [EXT01]
(0020,0011) IS [1]
(0020,0013) IS [1]
EOF
dump2dcm "${w}/ext-study/ext.dump" "${w}/ext-study/ext.dcm"
ext_store=$(storescu -v -to 5 -aet "${AE_TITLE:-TEST_SCU}" -aec "${PACS_AE_TITLE:-DCMTK_PACS}" \
    "${PACS_HOST:-pacs-server}" "${PACS_PORT:-11112}" "${w}/ext-study/ext.dcm" 2>&1)
grep -Eq 'Store Response.*Success' <<<"${ext_store}"
EXT_SEED

docker compose exec -T pacs-server sh -c '
    ae_dir="/dicom/db/${AE_TITLE}"
    printf "NOT_A_DICOM_FILE_PAYLOAD\n" > "${ae_dir}/CT_bad_header.dcm"
    perl -e "print \"\0\" x 128, \"DICM\", pack(\"vvA2v\", 0x0002, 0x0010, \"UI\", 64), \"1.2.8\"" > "${ae_dir}/CT_truncated_body.dcm"
'

GENERATE_TEST_DATA=true OID_ROOT=2.25.44401 WLM_STATION_AE=MODALITY99 \
    docker compose up -d --no-build --force-recreate --wait --wait-timeout 120 pacs-server mwl-server
docker compose exec -T test-client bash -s -- "${WORK}" <<'RESEED'
set -euo pipefail
source /tests/test-helpers.sh
w="$1"
my_ae="${AE_TITLE:-TEST_SCU}"
pacs1_ae="${PACS_AE_TITLE:-DCMTK_PACS}"
db1="/dicom/primary-db/${pacs1_ae}"

test ! -e "${db1}/CT_bad_header.dcm"
test ! -e "${db1}/CT_truncated_body.dcm"
test -s "${db1}/.corrupt/CT_bad_header.dcm.corrupt"
test -s "${db1}/.corrupt/CT_truncated_body.dcm.corrupt"

pacs_out=$(findscu -v -S -aet "${my_ae}" -aec "${pacs1_ae}" \
    "${PACS_HOST:-pacs-server}" "${PACS_PORT:-11112}" \
    -k QueryRetrieveLevel=STUDY -k "0020,000D" 2>&1 | tr -d '\0')
grep -Eq '(Final Find Response|Find Response:).*\(Success\)' <<<"${pacs_out}"
pacs_studies=$(count_find_responses "${pacs_out}")
test "${pacs_studies}" -eq 4
pacs_new_oid=$(grep -cE '\(0020,000[dD]\).*\[2\.25\.44401\.' <<<"${pacs_out}" || true)
test "${pacs_new_oid}" -eq 3
pacs_ext=$(grep -cE '\(0020,000[dD]\).*\[2\.25\.88801\.1\]' <<<"${pacs_out}" || true)
test "${pacs_ext}" -eq 1
if grep -q '1\.2\.826\.0\.1\.3680043\.8\.499\.' <<<"${pacs_out}"; then
    echo "ERROR: stale default OID_ROOT study remains in pacs-server after re-seed" >&2
    exit 1
fi

mkdir -p "${w}/ext-get"
get_out=$(timeout 30 getscu -v -S -to 5 -aet "${my_ae}" -aec "${pacs1_ae}" \
    -od "${w}/ext-get" "${PACS_HOST:-pacs-server}" "${PACS_PORT:-11112}" \
    -k QueryRetrieveLevel=STUDY -k "StudyInstanceUID=2.25.88801.1" 2>&1)
grep -Eq 'Received C-GET Response \(Success\)' <<<"${get_out}"
ext_recv=$(find "${w}/ext-get" -type f -print -quit)
test -s "${ext_recv}"
ext_dump=$(dcmdump -Qn +P 0010,0010 +P 0008,0018 "${ext_recv}")
grep -q 'EXTERNAL\^SURVIVED' <<<"${ext_dump}"
grep -q '2\.25\.88801\.1\.1\.1' <<<"${ext_dump}"

mwl_out=$(findscu -v -W -aet "${my_ae}" -aec "${WLM_AE_TITLE:-DCMTK_WLM}" \
    "${WLM_HOST:-mwl-server}" "${WLM_PORT:-11112}" \
    -k "0010,0020" -k "0020,000D" -k "0040,0100[0].0040,0001" 2>&1 | tr -d '\0')
grep -Eq '(Final Find Response|Find Response:).*\(Success\)' <<<"${mwl_out}"
mwl_items=$(count_find_responses "${mwl_out}")
test "${mwl_items}" -eq 3
mwl_new_oid=$(grep -cE '\(0020,000[dD]\).*\[2\.25\.44401\.' <<<"${mwl_out}" || true)
test "${mwl_new_oid}" -eq 3
mwl_new_station=$(grep -cE '\(0040,0001\).*\[MODALITY99\]' <<<"${mwl_out}" || true)
test "${mwl_new_station}" -eq 3
if grep -qE '(MODALITY01|1\.2\.826\.0\.1\.3680043\.8\.499\.)' <<<"${mwl_out}"; then
    echo "ERROR: stale default worklist items remain in mwl-server after re-seed" >&2
    exit 1
fi
echo "PASS: corrupt .dcm quarantine, external study preservation, and OID_ROOT/WLM_STATION_AE re-seed verified"
RESEED

# Verify recursive seed/ corruption self-healing (bad header + truncated body with corrupt index.dat).
docker compose exec -T pacs-server sh -c '
    ae_dir="/dicom/db/${AE_TITLE}"
    printf "CORRUPT_SEED_HEADER\n" > "${ae_dir}/seed/ct/ct_pat001_1.dcm"
'
GENERATE_TEST_DATA=true OID_ROOT=2.25.44401 WLM_STATION_AE=MODALITY99 \
    docker compose restart -t 10 pacs-server
GENERATE_TEST_DATA=true OID_ROOT=2.25.44401 WLM_STATION_AE=MODALITY99 \
    docker compose up -d --no-build --wait --wait-timeout 120 pacs-server

docker compose exec -T pacs-server sh -c '
    ae_dir="/dicom/db/${AE_TITLE}"
    perl -e "print \"\0\" x 128, \"DICM\", pack(\"vvA2v\", 0x0002, 0x0010, \"UI\", 64), \"1.2.8\"" > "${ae_dir}/seed/mr/mr_pat002_s1_1.dcm"
    printf "CORRUPT_INDEX_AFTER_SEED_TRUNC\n" > "${ae_dir}/index.dat"
'
GENERATE_TEST_DATA=true OID_ROOT=2.25.44401 WLM_STATION_AE=MODALITY99 \
    docker compose restart -t 10 pacs-server
GENERATE_TEST_DATA=true OID_ROOT=2.25.44401 WLM_STATION_AE=MODALITY99 \
    docker compose up -d --no-build --wait --wait-timeout 120 pacs-server

docker compose exec -T test-client bash -s -- "${WORK}" <<'SEED_HEAL'
set -euo pipefail
source /tests/test-helpers.sh
my_ae="${AE_TITLE:-TEST_SCU}"
pacs1_ae="${PACS_AE_TITLE:-DCMTK_PACS}"
db1="/dicom/primary-db/${pacs1_ae}"

test -s "${db1}/.corrupt/ct_pat001_1.dcm.corrupt"
test -s "${db1}/.corrupt/mr_pat002_s1_1.dcm.corrupt"
seed_count=$(find "${db1}/seed" -type f -name '*.dcm' | wc -l | tr -d ' ')
test "${seed_count}" -eq 13
dcmftest "${db1}/seed/ct/ct_pat001_1.dcm" >/dev/null
dcmftest "${db1}/seed/mr/mr_pat002_s1_1.dcm" >/dev/null

pacs_out=$(findscu -v -S -aet "${my_ae}" -aec "${pacs1_ae}" \
    "${PACS_HOST:-pacs-server}" "${PACS_PORT:-11112}" \
    -k QueryRetrieveLevel=STUDY -k "0020,000D" 2>&1 | tr -d '\0')
grep -Eq '(Final Find Response|Find Response:).*\(Success\)' <<<"${pacs_out}"
test "$(count_find_responses "${pacs_out}")" -eq 4
test "$(grep -cE '\(0020,000[dD]\).*\[2\.25\.44401\.' <<<"${pacs_out}" || true)" -eq 3
test "$(grep -cE '\(0020,000[dD]\).*\[2\.25\.88801\.1\]' <<<"${pacs_out}" || true)" -eq 1
echo "PASS: recursive seed/ corruption quarantined, self-healed to 13 valid fixtures, and external study preserved"
SEED_HEAL

rm -f "${LOG}"
echo 'PASS: concurrent storage, bidirectional C-MOVE, aborted/crash-orphan & corrupt quarantine, recursive seed self-healing, live-load restart & SIGKILL, external study preservation, and OID_ROOT/MWL re-seed'
