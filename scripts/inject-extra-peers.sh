#!/bin/bash
set -euo pipefail

# Inject ad-hoc C-MOVE peers into a rendered dcmqrscp config.
#
# dcmqrscp resolves C-MOVE destinations from HostTable (CNF_HETable), while
# inbound access control matches AETable Peers (`all_peers` in restricted mode).
# By default, injected peers are defined in HostTable before `all_peers` so
# they act only as outbound C-MOVE destinations without widening inbound access.
#
# Usage: inject-extra-peers.sh <rendered_config_file>
#   EXTRA_PEERS="name=AE:host:port name2=AE2:host2:port2"   (space-separated)
#   EXTRA_PEERS_ALLOW_INBOUND=false|true  (default: false; true appends names to all_peers)
#   EXTRA_PEERS_STRICT=false|true         (default: false standalone, true in entrypoint.sh;
#                                          true exits non-zero on invalid/colliding entries)
#
# Validation enforces the same rules as `pacs.sh add-peer`:
#   - shape: exact name=AE:host:port (no commas, parens, whitespace)
#   - name: [A-Za-z0-9_]+, not reserved (all_peers), not already in HostTable,
#     and not duplicated in the current batch
#   - AE: [A-Za-z0-9_]+ with length 1..16 (DICOM AE Title limit)
#   - host: [A-Za-z0-9.-]+ starting/ending with alphanumeric and without '..'
#   - port: numeric integer 1..65535
#
# awk is used (not sed) so behavior matches across Linux and macOS.

CFG="${1:?usage: inject-extra-peers.sh <config_file>}"

# Nothing to do when no extra peers are configured.
if [ -z "${EXTRA_PEERS:-}" ]; then
    exit 0
fi

if [ ! -f "${CFG}" ]; then
    echo "inject-extra-peers: config file not found: ${CFG}" >&2
    exit 1
fi

TMP_CFG=$(mktemp "${CFG}.tmp.XXXXXX")
trap 'rm -f "${TMP_CFG}"' EXIT

if awk -v peers="${EXTRA_PEERS}" \
       -v allow_inbound="${EXTRA_PEERS_ALLOW_INBOUND:-false}" \
       -v strict="${EXTRA_PEERS_STRICT:-false}" '
BEGIN {
    reserved["all_peers"] = 1
    in_ht = 0
    parsed = 0
    valid = 0
    errors = 0
    names = ""
}
# Pass 1: collect existing HostTable symbolic names so EXTRA_PEERS cannot
# shadow or duplicate static peers (or redefine all_peers).
NR == FNR {
    if ($0 ~ /^[[:space:]]*HostTable[[:space:]]+BEGIN/) {
        in_ht = 1
    } else if ($0 ~ /^[[:space:]]*HostTable[[:space:]]+END/) {
        in_ht = 0
    } else if (in_ht && $0 ~ /^[[:space:]]*[A-Za-z0-9_]+[[:space:]]*=/) {
        sym = $0
        sub(/^[[:space:]]*/, "", sym)
        sub(/[[:space:]]*=.*$/, "", sym)
        reserved[sym] = 1
    }
    next
}
# Pass 2: validate EXTRA_PEERS once and rewrite the config.
!parsed {
    parsed = 1
    n = split(peers, arr, /[[:space:]]+/)
    for (i = 1; i <= n; i++) {
        if (arr[i] == "") continue
        if (split(arr[i], kv, "=") != 2 || kv[1] == "" || kv[2] == "") {
            print "inject-extra-peers: skipping malformed peer (need name=AE:host:port): " arr[i] > "/dev/stderr"
            errors++
            continue
        }
        name = kv[1]
        if (name !~ /^[A-Za-z0-9_]+$/) {
            print "inject-extra-peers: skipping peer with invalid name: " arr[i] > "/dev/stderr"
            errors++
            continue
        }
        if (name in reserved) {
            print "inject-extra-peers: skipping peer colliding with existing HostTable entry: " arr[i] > "/dev/stderr"
            errors++
            continue
        }
        if (name in seen) {
            print "inject-extra-peers: skipping peer with duplicate name: " arr[i] > "/dev/stderr"
            errors++
            continue
        }
        if (split(kv[2], hp, ":") != 3 || hp[1] == "" || hp[2] == "" || hp[3] == "") {
            print "inject-extra-peers: skipping malformed peer (need AE:host:port): " arr[i] > "/dev/stderr"
            errors++
            continue
        }
        ae = hp[1]
        host = hp[2]
        port = hp[3]
        if (ae !~ /^[A-Za-z0-9_]+$/ || length(ae) > 16) {
            print "inject-extra-peers: skipping peer with invalid AE title (1-16 A-Za-z0-9_): " arr[i] > "/dev/stderr"
            errors++
            continue
        }
        if (host !~ /^[A-Za-z0-9]/ || host !~ /[A-Za-z0-9]$/ || host ~ /[^A-Za-z0-9.-]/ || host ~ /\.\./) {
            print "inject-extra-peers: skipping peer with invalid host: " arr[i] > "/dev/stderr"
            errors++
            continue
        }
        if (port !~ /^[0-9]+$/ || +port < 1 || +port > 65535) {
            print "inject-extra-peers: skipping peer with out-of-range port (1-65535): " arr[i] > "/dev/stderr"
            errors++
            continue
        }
        seen[name] = 1
        valid++
        entries[valid] = name " = (" ae ", " host ", " port ")"
        names = names ", " name
    }
    if (strict == "true" && errors > 0) {
        print "inject-extra-peers: strict mode rejected " errors " invalid peer entry(s)" > "/dev/stderr"
        exit 1
    }
}
# Preferred anchor: emit entries before all_peers. Leave all_peers untouched
# unless EXTRA_PEERS_ALLOW_INBOUND=true explicitly grants inbound whitelist access.
/^[[:space:]]*all_peers[[:space:]]*=/ {
    for (i = 1; i <= valid; i++) print entries[i]
    if (allow_inbound == "true") {
        print $0 names
    } else {
        print $0
    }
    injected = 1
    next
}
# Fallback: no all_peers line -> define the peers before HostTable END.
/^[[:space:]]*HostTable[[:space:]]+END/ {
    if (!injected) {
        for (i = 1; i <= valid; i++) print entries[i]
        injected = 1
    }
    print
    next
}
{ print }
END {
    if (valid > 0 && !injected) {
        print "inject-extra-peers: WARNING: no all_peers or HostTable END anchor in " FILENAME "; " valid " peer(s) not injected" > "/dev/stderr"
        if (strict == "true") exit 1
    }
}
' "${CFG}" "${CFG}" > "${TMP_CFG}"; then
    mv "${TMP_CFG}" "${CFG}"
else
    exit $?
fi
