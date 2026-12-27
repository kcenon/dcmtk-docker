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

rm -f "${LOG}"
echo 'PASS: concurrent storage, bidirectional C-MOVE, aborted C-STORE cleanup, restart, recreate (GENERATE_TEST_DATA=false, read_only=true), and idle SIGKILL recovery'
