#!/usr/bin/env bash
set -euo pipefail

# DCMTK Docker PACS - Unified CLI Wrapper
# Usage: ./pacs.sh <command> [options]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${SCRIPT_DIR}"

# Project version - single source of truth is the VERSION file.
if [ -f "${SCRIPT_DIR}/VERSION" ]; then
    PACS_VERSION="$(cat "${SCRIPT_DIR}/VERSION")"
else
    PACS_VERSION="unknown"
fi

# Propagate host UID/GID so test-client keeps ./data owned by the caller.
export HOST_UID="${HOST_UID:-$(id -u)}"
export HOST_GID="${HOST_GID:-$(id -g)}"

# ── Docker Compose detection ─────────────────────
if docker compose version &>/dev/null; then
    DC="docker compose"
elif command -v docker-compose &>/dev/null; then
    DC="docker-compose"
else
    echo "Error: docker compose is not installed." >&2
    exit 1
fi

# ── Colors (TTY-aware) ───────────────────────────
if [ -t 1 ]; then
    C_GREEN='\033[0;32m'
    C_RED='\033[0;31m'
    C_YELLOW='\033[0;33m'
    C_CYAN='\033[0;36m'
    C_BOLD='\033[1m'
    C_DIM='\033[2m'
    C_RESET='\033[0m'
else
    C_GREEN='' C_RED='' C_YELLOW='' C_CYAN=''
    C_BOLD='' C_DIM='' C_RESET=''
fi

# ── Service definitions ──────────────────────────
ALL_SERVICES=(pacs-server pacs-server-2 storescp-receiver mwl-server test-client)
SCP_SERVICES=(pacs-server pacs-server-2 storescp-receiver mwl-server)
VALID_TESTS=(all echo store find move get pixeldata transfer-syntax load-smoke concurrent-store worklist adhoc-peers adhoc-cmove protocol-coverage tls)
STACK_HAS_CONTAINERS=false

# ── Helper functions ─────────────────────────────
info()  { printf "${C_CYAN}>>>${C_RESET} %s\n" "$*"; }
ok()    { printf "${C_GREEN}>>>${C_RESET} %s\n" "$*"; }
warn()  { printf "${C_YELLOW}>>>${C_RESET} %s\n" "$*"; }
err()   { printf "${C_RED}>>>${C_RESET} %s\n" "$*" >&2; }

ensure_env() {
    if [ ! -f .env ]; then
        info "Creating .env from env.default"
        cp env.default .env
    fi
}

# Resolve a compose service name to its current container ID under the
# active compose project. Prints the ID on stdout (empty if no container).
service_container_id() {
    local service="$1"
    ${DC} ps -q "${service}" 2>/dev/null | head -n1
}

# Make later compose calls use the files the existing stack was started with.
# pacs.sh passes no -f, so without this a recreated service is built from
# docker-compose.yml alone and loses overlays such as TLS or the restricted
# profile (#136). Compose records the files, comma-separated, in a label on
# each container; COMPOSE_PATH_SEPARATOR="," lets COMPOSE_FILE take that list
# as it is. Without containers, Compose resolves the files itself.
compose_uses_prebuilt_image() {
    case "${COMPOSE_FILE:-}" in
        *docker-compose.ghcr.yml*|*docker-compose.ci-image.yml*|*docker-compose.standalone.yml*)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

resolve_stack_compose_files() {
    local mode="${1:-strict}"
    local ids id files stack_files="" file
    local -a list
    STACK_HAS_CONTAINERS=false
    ids=$(${DC} ps -a -q)
    for id in ${ids}; do
        files=$(docker inspect --format '{{ index .Config.Labels "com.docker.compose.project.config_files" }}' "${id}")
        if [ -z "${files}" ]; then
            if [ "${mode}" = soft ]; then
                warn "Cannot tell which compose files started container ${id}; continuing with default compose files"
                return 0
            fi
            err "Cannot tell which compose files started container ${id}; run ./pacs.sh down first"
            exit 1
        fi
        if [ -z "${stack_files}" ]; then
            stack_files="${files}"
        elif [ "${files}" != "${stack_files}" ]; then
            if [ "${mode}" = soft ]; then
                warn "Containers of this stack were started with different compose files; continuing with default compose files"
                return 0
            fi
            err "Containers of this stack were started with different compose files:"
            err "  ${stack_files}"
            err "  ${files}"
            err "Run ./pacs.sh down, then start the stack with the overlays you want"
            exit 1
        fi
    done
    [ -n "${stack_files}" ] || return 0
    IFS=, read -r -a list <<<"${stack_files}"
    for file in "${list[@]}"; do
        if [ ! -f "${file}" ]; then
            if [ "${mode}" = soft ]; then
                warn "Compose file of the existing stack not found: ${file}; continuing with default compose files"
                return 0
            fi
            err "Compose file of the existing stack not found: ${file}; run ./pacs.sh down first"
            exit 1
        fi
    done
    STACK_HAS_CONTAINERS=true
    export COMPOSE_PATH_SEPARATOR=,
    export COMPOSE_FILE="${stack_files}"
    info "Keeping the compose files of the existing stack: ${stack_files}"
}

use_stack_compose_files() {
    resolve_stack_compose_files strict
}

use_stack_compose_files_soft() {
    resolve_stack_compose_files soft
}

read_env_value() {
    local key="$1"
    local default="$2"
    local value="${!key:-}"

    if [ -n "${value}" ]; then
        printf '%s' "${value}"
        return 0
    fi

    local file
    for file in .env env.default; do
        if [ -f "${file}" ]; then
            value=$(awk -F= -v key="${key}" -v sq="'" '
                { sub(/\r$/, "") }
                $0 ~ /^[[:space:]]*#/ { next }
                {
                    lhs = $1
                    gsub(/^[[:space:]]+|[[:space:]]+$/, "", lhs)
                }
                lhs == key {
                    sub(/^[^=]*=/, "")
                    gsub(/^[[:space:]]+|[[:space:]]+$/, "")
                    if (length($0) >= 2 && ((substr($0, 1, 1) == "\"" && substr($0, length($0), 1) == "\"") ||
                                            (substr($0, 1, 1) == sq   && substr($0, length($0), 1) == sq))) {
                        $0 = substr($0, 2, length($0) - 2)
                    }
                    print
                    exit
                }
            ' "${file}")
            if [ -n "${value}" ]; then
                printf '%s' "${value}"
                return 0
            fi
        fi
    done

    printf '%s' "${default}"
}

is_loopback_host() {
    case "$1" in
        localhost|127.0.0.1|::1) return 0 ;;
        *) return 1 ;;
    esac
}

wait_for_services() {
    # Wait for the given services to report healthy. Dumps the health status
    # and recent logs of any service that does not become ready in time.
    # Usage: wait_for_services <timeout_seconds> <service> [service ...]
    local timeout="$1"
    shift
    local services=("$@")

    if [ "${#services[@]}" -eq 0 ]; then
        services=("${SCP_SERVICES[@]}")
    fi

    local elapsed=0
    local interval=3
    info "Waiting for services to be healthy: ${services[*]} (timeout: ${timeout}s)..."

    while [ "${elapsed}" -lt "${timeout}" ]; do
        local pending=()
        local svc cid health
        for svc in "${services[@]}"; do
            cid=$(service_container_id "${svc}")
            if [ -z "${cid}" ]; then
                health="missing"
            else
                health=$(docker inspect --format='{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${cid}" 2>/dev/null || echo "missing")
            fi
            if [ "${health}" != "healthy" ]; then
                pending+=("${svc}")
            fi
        done

        if [ "${#pending[@]}" -eq 0 ]; then
            ok "All required services are healthy"
            return 0
        fi

        sleep "${interval}"
        elapsed=$((elapsed + interval))
    done

    err "Timeout waiting for healthy status after ${timeout}s"
    for svc in "${services[@]}"; do
        local cid health
        cid=$(service_container_id "${svc}")
        if [ -z "${cid}" ]; then
            health="missing"
        else
            health=$(docker inspect --format='{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${cid}" 2>/dev/null || echo "missing")
        fi
        if [ "${health}" != "healthy" ]; then
            warn "Service ${svc} is not healthy (status: ${health}); recent logs:"
            ${DC} logs --tail=50 "${svc}" 2>&1 || true
        fi
    done
    return 1
}

print_status_table() {
    printf "\n"
    printf "${C_BOLD}%-20s %-12s %-14s %-10s${C_RESET}\n" "SERVICE" "STATUS" "AE TITLE" "PORT"
    printf "%-20s %-12s %-14s %-10s\n" "────────────────────" "────────────" "──────────────" "──────────"

    for svc in "${ALL_SERVICES[@]}"; do
        local status_label status_color ae_title port cid

        cid=$(service_container_id "${svc}")

        # Container status
        local state health
        if [ -z "${cid}" ]; then
            state="not found"
            health="-"
        else
            state=$(docker inspect --format='{{.State.Status}}' "${cid}" 2>/dev/null || echo "not found")
            health=$(docker inspect --format='{{if .State.Health}}{{.State.Health.Status}}{{else}}-{{end}}' "${cid}" 2>/dev/null || echo "-")
        fi

        # Keep the color separate from the label so the ANSI escape bytes do not
        # count toward the printf field width; otherwise %-Nb on a colored
        # string misaligns the STATUS column in a TTY. C_* are empty in non-TTY
        # mode, so the uncolored output is unchanged.
        if [ "${state}" = "running" ] && [ "${health}" = "healthy" ]; then
            status_label="healthy"; status_color="${C_GREEN}"
        elif [ "${state}" = "running" ] && [ "${health}" = "-" ]; then
            status_label="running"; status_color="${C_YELLOW}"
        elif [ "${state}" = "running" ]; then
            status_label="${health}"; status_color="${C_YELLOW}"
        else
            status_label="${state}"; status_color="${C_RED}"
        fi

        # AE Title from container env
        if [ -n "${cid}" ]; then
            ae_title=$(docker inspect --format='{{range .Config.Env}}{{println .}}{{end}}' "${cid}" 2>/dev/null \
                | grep '^AE_TITLE=' | cut -d= -f2 || echo "-")
        else
            ae_title="-"
        fi
        [ -z "${ae_title}" ] && ae_title="-"

        # Host port mapping
        if [ -n "${cid}" ]; then
            port=$(docker inspect --format='{{range $p, $conf := .NetworkSettings.Ports}}{{range $conf}}{{.HostPort}}{{end}}{{end}}' "${cid}" 2>/dev/null || echo "-")
        else
            port="-"
        fi
        [ -z "${port}" ] && port="-"

        # Pad the uncolored label to the column width first, then wrap the
        # padded field in color via %b so the escape codes sit outside the
        # measured width and the STATUS column aligns with its header.
        local status_field
        printf -v status_field "%-12s" "${status_label}"
        printf "%-20s %b %-14s %-10s\n" "${svc}" "${status_color}${status_field}${C_RESET}" "${ae_title}" "${port}"
    done
    printf "\n"
}

# ── Commands ─────────────────────────────────────
cmd_up() {
    local flag_ghcr=false flag_pull=false flag_build=false
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --ghcr)  flag_ghcr=true ;;
            --pull)  flag_pull=true ;;
            --build) flag_build=true ;;
            *)
                err "Unknown option for 'up': $1"
                echo "Usage: ./pacs.sh up [--ghcr | --pull | --build]" >&2
                exit 1
                ;;
        esac
        shift
    done

    if [ "${flag_build}" = true ] && { [ "${flag_ghcr}" = true ] || [ "${flag_pull}" = true ]; }; then
        err "Conflicting options: --build cannot be combined with --ghcr or --pull"
        exit 1
    fi

    ensure_env
    use_stack_compose_files

    local env_use_ghcr
    env_use_ghcr=$(read_env_value "PACS_USE_GHCR" "false")
    case "${env_use_ghcr}" in
        true|false|"") ;;
        *)
            err "Invalid PACS_USE_GHCR='${env_use_ghcr}' (expected true or false)"
            exit 1
            ;;
    esac

    local want_ghcr=false
    if [ "${flag_ghcr}" = true ] || [ "${flag_pull}" = true ]; then
        want_ghcr=true
    elif [ "${flag_build}" = false ] && [ "${env_use_ghcr}" = "true" ]; then
        want_ghcr=true
    fi

    if [ "${STACK_HAS_CONTAINERS}" = true ]; then
        if [ "${flag_build}" = true ] && compose_uses_prebuilt_image; then
            err "Existing stack uses prebuilt image overlay; run './pacs.sh down' before '--build'"
            exit 1
        fi
        if { [ "${flag_ghcr}" = true ] || [ "${flag_pull}" = true ]; } && ! compose_uses_prebuilt_image; then
            err "Existing stack was started without docker-compose.ghcr.yml; run './pacs.sh down' before '--ghcr' or '--pull'"
            exit 1
        fi
    elif [ "${want_ghcr}" = true ]; then
        local existing_cf
        existing_cf=$(read_env_value "COMPOSE_FILE" "")
        case "${existing_cf}" in
            *docker-compose.ghcr.yml*|*docker-compose.ci-image.yml*|*docker-compose.standalone.yml*)
                ;;
            "")
                export COMPOSE_PATH_SEPARATOR=,
                export COMPOSE_FILE="docker-compose.yml,docker-compose.ghcr.yml"
                ;;
            *)
                local sep="${COMPOSE_PATH_SEPARATOR:-:}"
                export COMPOSE_FILE="${existing_cf}${sep}docker-compose.ghcr.yml"
                ;;
        esac
    fi

    local up_args=(-d)
    if [ "${want_ghcr}" = true ] || compose_uses_prebuilt_image; then
        up_args+=(--no-build)
        if [ "${flag_pull}" = true ]; then
            up_args+=(--pull always)
        fi
        info "Starting all services from prebuilt image..."
    else
        up_args+=(--build)
        info "Building and starting all services..."
    fi
    ${DC} up "${up_args[@]}"

    local timeout="${PACS_UP_TIMEOUT:-180}"
    if wait_for_services "${timeout}" "${ALL_SERVICES[@]}"; then
        print_status_table
    else
        print_status_table
        err "One or more services failed to become healthy within ${timeout}s"
        return 1
    fi
}

cmd_down() {
    info "Stopping all services..."
    use_stack_compose_files_soft
    ${DC} down
    ok "All services stopped"
}

cmd_status() {
    # Check if any container exists for this compose project
    local running
    running=$(${DC} ps -q 2>/dev/null | wc -l | tr -d ' ')

    if [ "${running}" -eq 0 ]; then
        warn "No services are running. Start with: ./pacs.sh up"
        return 0
    fi

    print_status_table
}

# Wipe the PACS storage directories on the host side, scoped to the
# compose project's PACS service containers. Required before re-running
# test-store.sh against a stack that already holds studies from a prior
# run; the test-client container itself has no Docker CLI and no access
# to the PACS volumes (see issue #19).
#
# The PACS entrypoint re-indexes synthetic test data on every container
# start unless a .indexed marker exists. After wiping storage we recreate
# the marker so the restart leaves PACS empty rather than re-populating
# it from /dicom/testdata. See scripts/entrypoint.sh.
clean_pacs_storage() {
    local svc storage_dir state cid
    storage_dir="/dicom/db"
    for svc in pacs-server pacs-server-2; do
        cid=$(service_container_id "${svc}")
        if [ -z "${cid}" ]; then
            state="not found"
        else
            state=$(docker inspect --format='{{.State.Status}}' "${cid}" 2>/dev/null || echo "not found")
        fi
        if [ "${state}" != "running" ]; then
            warn "${svc} not running; skipping host-side cleanup"
            continue
        fi
        info "Wiping ${svc}:${storage_dir} (host-side cleanup)"
        ${DC} exec -T "${svc}" sh -c "
            find '${storage_dir}' -mindepth 1 -delete 2>/dev/null || true
            mkdir -p \"${storage_dir}/\${AE_TITLE}\"
            touch \"${storage_dir}/\${AE_TITLE}/.indexed\"
        "
    done

    # Restart the PACS services so dcmqrscp re-reads its (now-empty) index.
    info "Restarting PACS services to reload empty index"
    ${DC} restart pacs-server pacs-server-2 >/dev/null
    if ! wait_for_services "${PACS_RESTART_WAIT_TIMEOUT:-60}" pacs-server pacs-server-2; then
        err "PACS services did not become healthy after storage cleanup"
        return 1
    fi
}

cmd_test() {
    # If the first arg looks like an option (starts with '-'), treat the suite
    # as the default 'all' and forward every arg to the test script. Otherwise
    # consume exactly one positional arg as the suite name.
    local suite="all"
    if [ "$#" -gt 0 ] && [ "${1#-}" = "$1" ]; then
        suite="$1"
        shift
    fi

    # Validate suite name
    local valid=false
    for t in "${VALID_TESTS[@]}"; do
        if [ "${suite}" = "${t}" ]; then
            valid=true
            break
        fi
    done

    if [ "${valid}" = false ]; then
        err "Unknown test suite: ${suite}"
        echo "Available: ${VALID_TESTS[*]}"
        exit 1
    fi

    # Check if test-client is running
    local cid state
    cid=$(service_container_id test-client)
    if [ -z "${cid}" ]; then
        state="not found"
    else
        state=$(docker inspect --format='{{.State.Status}}' "${cid}" 2>/dev/null || echo "not found")
    fi
    if [ "${state}" != "running" ]; then
        err "test-client container is not running. Start with: ./pacs.sh up"
        exit 1
    fi

    # Fail fast when cleartext-only suites are invoked against an active TLS stack.
    local tc_env=""
    tc_env=$(docker inspect --format='{{range .Config.Env}}{{println .}}{{end}}' "${cid}" 2>/dev/null || true)
    if grep -qx 'TLS_ENABLED=true' <<<"${tc_env}"; then
        case "${suite}" in
            tls|worklist|adhoc-peers|pixeldata|protocol-coverage) ;;
            *)
                err "Test suite '${suite}' uses cleartext DICOM SCUs and cannot run against the TLS overlay."
                err "Run './pacs.sh test tls' for mTLS verification, or restart without docker-compose.tls.yml for '${suite}'."
                exit 1
                ;;
        esac
    fi

    # Defense in depth: ensure every SCP and test-client fixture generation is
    # healthy before invoking the test entry points (issue #20, #141).
    if ! wait_for_services "${PACS_TEST_WAIT_TIMEOUT:-120}" "${ALL_SERVICES[@]}"; then
        err "Required services are not healthy; aborting test run."
        exit 1
    fi

    # Suites that require PACS to start empty need host-side cleanup,
    # because the in-container helper cannot reach the PACS volumes.
    case "${suite}" in
        store|all) clean_pacs_storage ;;
    esac

    local script
    if [ "${suite}" = "all" ]; then
        script="/tests/test-all.sh"
    else
        script="/tests/test-${suite}.sh"
    fi

    # Host environment is not inherited by an exec process in a running
    # container. Forward only the documented load settings, when provided.
    # Keep each assignment a single argument; never evaluate its contents.
    local key
    local exec_args=(-T)
    for key in LOAD_SMOKE_PARALLEL LOAD_SMOKE_REPEAT LOAD_SMOKE_TIMEOUT LOAD_SMOKE_FIND_REPS; do
        if [ "${!key+x}" = x ]; then
            exec_args+=(-e "${key}=${!key}")
        fi
    done

    info "Running test suite: ${suite}"
    ${DC} exec "${exec_args[@]}" test-client bash "${script}" "$@"
}

cmd_logs() {
    # Only consume the first arg as a service name when it doesn't start with
    # '-'. This preserves docker compose log options such as --tail, --since,
    # and --timestamps when no service is specified.
    local service=""
    if [ "$#" -gt 0 ] && [ "${1#-}" = "$1" ]; then
        service="$1"
        shift
    fi

    if [ -n "${service}" ]; then
        ${DC} logs -f "${service}" "$@"
    else
        ${DC} logs -f "$@"
    fi
}

cmd_shell() {
    local cid state
    cid=$(service_container_id test-client)
    if [ -z "${cid}" ]; then
        state="not found"
    else
        state=$(docker inspect --format='{{.State.Status}}' "${cid}" 2>/dev/null || echo "not found")
    fi
    if [ "${state}" != "running" ]; then
        err "test-client container is not running. Start with: ./pacs.sh up"
        exit 1
    fi

    info "Opening shell in test-client..."
    ${DC} exec test-client bash
}

cmd_reset() {
    warn "This will stop all services and wipe Docker volumes"
    use_stack_compose_files
    info "Stopping services..."
    ${DC} down -v

    ok "Volumes removed. Restarting..."
    cmd_up "$@"
}

cmd_clean() {
    warn "Removing all containers, images, and volumes for this project"
    use_stack_compose_files_soft
    ${DC} down -v --rmi local --remove-orphans
    ok "Cleaned up all Docker resources"
}

# Remove host-side generated DICOM data while preserving source fixtures.
# The test-client bind mounts ./data into /dicom/testdata and writes synthetic
# CT/MR/CR studies under data/ct, data/mr, data/cr (see issue #37). The
# data/dicom-templates directory is checked into git and must never be touched.
#
# Usage: ./pacs.sh clean-data [--dry-run]
cmd_clean_data() {
    local dry_run=false
    if [ "${1:-}" = "--dry-run" ] || [ "${1:-}" = "-n" ]; then
        dry_run=true
    fi

    # Resolve the data directory to an absolute path and refuse to act if it
    # is missing — guards against running from an unexpected CWD.
    local data_root="${SCRIPT_DIR}/data"
    if [ ! -d "${data_root}" ]; then
        err "data directory not found at ${data_root}"
        exit 1
    fi

    # Narrow allowlist of generated subdirectories. Anything not listed here
    # (notably data/dicom-templates) is left untouched.
    local generated_dirs=(ct mr cr dicom-output received)

    local removed=0
    local sub abs
    for sub in "${generated_dirs[@]}"; do
        abs="${data_root}/${sub}"
        if [ ! -e "${abs}" ]; then
            continue
        fi
        # Safety: refuse to delete anything that is not under data_root.
        case "${abs}" in
            "${data_root}/"*) ;;
            *) err "Refusing to remove ${abs}: outside ${data_root}"; exit 1 ;;
        esac
        if [ "${dry_run}" = true ]; then
            info "[dry-run] would remove ${abs}"
        else
            info "Removing ${abs}"
            rm -rf -- "${abs}"
        fi
        removed=$((removed + 1))
    done

    if [ "${removed}" -eq 0 ]; then
        ok "No generated data to remove"
    elif [ "${dry_run}" = true ]; then
        ok "Dry run complete (${removed} path(s) would be removed)"
    else
        ok "Removed ${removed} generated data path(s); source fixtures preserved"
    fi
}

cmd_echo() {
    local bind_addr default_host="localhost"
    bind_addr=$(read_env_value "PACS_BIND_ADDR" "127.0.0.1")
    if [ -n "${bind_addr}" ] && ! is_loopback_host "${bind_addr}" \
       && [ "${bind_addr}" != "0.0.0.0" ] && [ "${bind_addr}" != "::" ]; then
        default_host="${bind_addr}"
    fi

    local host="${1:-${default_host}}"
    local port="${2:-}"
    local called_ae="${3:-}"
    local calling_ae="${4:-}"
    local pacs1_ae pacs2_ae storescp_ae wlm_ae
    local pacs1_host_port pacs2_host_port storescp_host_port wlm_host_port internal_port

    pacs1_ae=$(read_env_value "PACS1_AE_TITLE" "DCMTK_PACS")
    pacs2_ae=$(read_env_value "PACS2_AE_TITLE" "DCMTK_PAC2")
    storescp_ae=$(read_env_value "STORESCP_AE_TITLE" "STORE_SCP")
    wlm_ae=$(read_env_value "WLM_AE_TITLE" "DCMTK_WLM")
    pacs1_host_port=$(read_env_value "PACS1_HOST_PORT" "11112")
    pacs2_host_port=$(read_env_value "PACS2_HOST_PORT" "11113")
    storescp_host_port=$(read_env_value "STORESCP_HOST_PORT" "11114")
    wlm_host_port=$(read_env_value "WLM_HOST_PORT" "11115")
    internal_port=$(read_env_value "DICOM_PORT" "11112")
    [ -n "${port}" ] || port="${pacs1_host_port}"

    local is_local_bind=false
    if is_loopback_host "${host}" || { [ -n "${bind_addr}" ] && [ "${host}" = "${bind_addr}" ]; }; then
        is_local_bind=true
    fi

    if [ -z "${called_ae}" ]; then
        if [ "${is_local_bind}" = true ] && [ "${port}" = "${pacs2_host_port}" ]; then
            called_ae="${pacs2_ae}"
        elif [ "${is_local_bind}" = true ] && [ "${port}" = "${storescp_host_port}" ]; then
            called_ae="${storescp_ae}"
        elif [ "${is_local_bind}" = true ] && [ "${port}" = "${wlm_host_port}" ]; then
            called_ae="${wlm_ae}"
        else
            called_ae="${pacs1_ae}"
        fi
    fi
    if [ -z "${calling_ae}" ]; then
        calling_ae=$(read_env_value "TEST_SCU_AE_TITLE" "TEST_SCU")
    fi

    local cid="" state="not found" tls_active=false container_env=""
    cid=$(service_container_id test-client)
    if [ -n "${cid}" ]; then
        state=$(docker inspect --format='{{.State.Status}}' "${cid}" 2>/dev/null || echo "not found")
        if [ "${state}" = "running" ]; then
            container_env=$(docker inspect --format='{{range .Config.Env}}{{println .}}{{end}}' "${cid}" 2>/dev/null || true)
            if grep -qx 'TLS_ENABLED=true' <<<"${container_env}"; then
                tls_active=true
            fi
        fi
    fi

    local target_host="${host}"
    local target_port="${port}"
    local is_wlm=false
    if [ "${is_local_bind}" = true ]; then
        case "${port}" in
            "${pacs1_host_port}") target_host="pacs-server"; target_port="${internal_port}" ;;
            "${pacs2_host_port}") target_host="pacs-server-2"; target_port="${internal_port}" ;;
            "${storescp_host_port}") target_host="storescp-receiver"; target_port="${internal_port}" ;;
            "${wlm_host_port}") target_host="mwl-server"; target_port="${internal_port}"; is_wlm=true ;;
        esac
    elif [ "${host}" = "mwl-server" ]; then
        is_wlm=true
    fi

    local target_uses_tls=false
    if [ "${tls_active}" = true ] && [ "${is_wlm}" = false ]; then
        if [ "${host}" != "${target_host}" ] \
           || [ "${host}" = "pacs-server" ] \
           || [ "${host}" = "pacs-server-2" ] \
           || [ "${host}" = "storescp-receiver" ]; then
            target_uses_tls=true
        fi
    fi

    local target_requires_container=false
    if [ "${target_uses_tls}" = false ] \
       && [ "${state}" = "running" ] \
       && { [ "${target_host}" = "pacs-server" ] || [ "${target_host}" = "pacs-server-2" ]; }; then
        local pacs_cid pacs_env="" pacs_files=""
        pacs_cid=$(service_container_id "${target_host}")
        if [ -n "${pacs_cid}" ]; then
            pacs_env=$(docker inspect --format='{{range .Config.Env}}{{println .}}{{end}}' "${pacs_cid}" 2>/dev/null || true)
            pacs_files=$(docker inspect --format '{{ index .Config.Labels "com.docker.compose.project.config_files" }}' "${pacs_cid}" 2>/dev/null || true)
            if grep -q '^CONFIG_TEMPLATE=.*restricted' <<<"${pacs_env}" \
               || [[ "${pacs_files}" == *docker-compose.restricted.yml* ]]; then
                target_requires_container=true
            fi
        fi
    fi

    if [ "${target_uses_tls}" = true ]; then
        info "C-ECHO to ${target_host}:${target_port} (mTLS via test-client container, called AE: ${called_ae}, calling AE: ${calling_ae})"
        if ${DC} exec -T test-client echoscu \
                +tls /dicom/certs/client-key.pem /dicom/certs/client-cert.pem \
                +cf /dicom/certs/ca-cert.pem -rc \
                -aet "${calling_ae}" -aec "${called_ae}" "${target_host}" "${target_port}"; then
            ok "C-ECHO succeeded"
        else
            err "C-ECHO failed"
            return 1
        fi
    elif [ "${target_requires_container}" = false ] && command -v echoscu &>/dev/null; then
        info "C-ECHO to ${host}:${port} (host, called AE: ${called_ae}, calling AE: ${calling_ae})"
        if echoscu -aet "${calling_ae}" -aec "${called_ae}" "${host}" "${port}"; then
            ok "C-ECHO succeeded"
        else
            err "C-ECHO failed"
            return 1
        fi
    else
        if [ "${state}" != "running" ]; then
            err "No local echoscu and test-client is not running"
            exit 1
        fi

        info "C-ECHO to ${target_host}:${target_port} (via test-client container, called AE: ${called_ae}, calling AE: ${calling_ae})"
        if ${DC} exec -T test-client echoscu -aet "${calling_ae}" -aec "${called_ae}" "${target_host}" "${target_port}"; then
            ok "C-ECHO succeeded"
        else
            err "C-ECHO failed"
            return 1
        fi
    fi
}

cmd_help() {
    cat <<EOF
${C_BOLD}DCMTK Docker PACS - CLI Wrapper${C_RESET} ${C_DIM}v${PACS_VERSION}${C_RESET}

${C_BOLD}Usage:${C_RESET}
  ./pacs.sh <command> [options]

${C_BOLD}Commands:${C_RESET}
  ${C_GREEN}up${C_RESET} [--ghcr | --pull | --build]
                    Start all services (local build by default; --ghcr uses
                    prebuilt GHCR image with --no-build; --pull forces pull)
  ${C_GREEN}down${C_RESET}              Stop all services
  ${C_GREEN}status${C_RESET}            Show service health, ports, and AE titles
  ${C_GREEN}test${C_RESET} [suite]      Run tests (all, echo, store, find, move, get, pixeldata,
                    transfer-syntax, load-smoke, concurrent-store, worklist,
                    adhoc-peers, adhoc-cmove, protocol-coverage, tls)
                    Note: the restricted-mode suite is CI-only (compose overlay),
                    not a './pacs.sh test' target
  ${C_GREEN}logs${C_RESET} [service]    Tail logs (all or specific service)
  ${C_GREEN}shell${C_RESET}             Open bash in the test-client container
  ${C_GREEN}reset${C_RESET}             Stop, wipe volumes, and restart fresh
  ${C_GREEN}clean${C_RESET}             Remove all containers, images, and volumes
  ${C_GREEN}clean-data${C_RESET} [--dry-run]
                    Remove host-side generated DICOM data (data/ct, data/mr,
                    data/cr, data/dicom-output, data/received); preserves
                    data/dicom-templates source fixtures
  ${C_GREEN}echo${C_RESET} [host] [port] [called-ae] [calling-ae]
                    Quick C-ECHO verification
  ${C_GREEN}add-peer${C_RESET} <name> <ae> <host> <port>
                    Register an ad-hoc C-MOVE destination and restart PACS
  ${C_GREEN}version${C_RESET}           Show the dcmtk-docker version
  ${C_GREEN}help${C_RESET}              Show this help message

${C_BOLD}Examples:${C_RESET}
  ./pacs.sh up                    # Build locally and start everything
  ./pacs.sh up --ghcr             # Start from prebuilt GHCR image (no build)
  ./pacs.sh up --pull             # Pull latest tag from GHCR and start
  ./pacs.sh test                  # Run all tests
  ./pacs.sh test echo             # Run only C-ECHO tests
  ./pacs.sh logs pacs-server      # Tail primary PACS logs
  ./pacs.sh echo localhost 11112             # Primary PACS C-ECHO
  ./pacs.sh echo localhost 11113 DCMTK_PAC2  # Secondary PACS C-ECHO
  ./pacs.sh reset                 # Fresh restart with clean data

${C_BOLD}Services:${C_RESET}
  pacs-server        Primary PACS (C-ECHO/STORE/FIND/MOVE)
  pacs-server-2      Secondary PACS for multi-PACS tests
  storescp-receiver  Store SCP receiver for C-MOVE testing
  mwl-server        Modality Worklist SCP (findscu -W)
  test-client        Interactive client with all DCMTK SCU tools
EOF
}

# ── Ad-hoc C-MOVE peer registration ──────────────
# Register an ad-hoc C-MOVE destination by appending to EXTRA_PEERS in .env and
# restarting the PACS so dcmqrscp re-reads its HostTable. dcmqrscp only loads its
# config at startup, so a restart is required for the new destination to apply.
cmd_add_peer() {
    local name="${1:-}" ae="${2:-}" host="${3:-}" port="${4:-}"
    if [ -z "${name}" ] || [ -z "${ae}" ] || [ -z "${host}" ] || [ -z "${port}" ]; then
        err "Usage: ./pacs.sh add-peer <name> <ae-title> <host> <port>"
        echo "  Registers an ad-hoc C-MOVE destination (sets EXTRA_PEERS) and"
        echo "  restarts the PACS so dcmqrscp picks it up."
        exit 1
    fi
    ensure_env
    # Validate fields so a malformed or colliding entry never reaches EXTRA_PEERS
    # or the HostTable injector (see scripts/inject-extra-peers.sh).
    case "${name}" in ""|*[!A-Za-z0-9_]*) err "Invalid peer name '${name}' (letters, digits, underscore only)"; exit 1 ;; esac
    case "${name}" in
        all_peers|test_client|store_scp|pacs1|pacs2)
            err "Peer name '${name}' collides with reserved HostTable entry"; exit 1 ;;
    esac
    case "${ae}"   in ""|*[!A-Za-z0-9_]*) err "Invalid AE title '${ae}' (letters, digits, underscore only)"; exit 1 ;; esac
    if [ "${#ae}" -gt 16 ]; then
        err "Invalid AE title '${ae}' (maximum 16 characters)"
        exit 1
    fi
    case "${host}" in
        ""|*[!A-Za-z0-9.-]*|-*|*-|.*|*.|*..*)
            err "Invalid host '${host}'"; exit 1 ;;
    esac
    case "${port}" in ""|*[!0-9]*) err "Invalid port '${port}' (must be numeric)"; exit 1 ;; esac
    if [ "$((10#${port}))" -lt 1 ] || [ "$((10#${port}))" -gt 65535 ]; then
        err "Invalid port '${port}' (must be 1-65535)"
        exit 1
    fi
    local current newval
    current=$(read_env_value "EXTRA_PEERS" "")
    local existing_entry
    for existing_entry in ${current}; do
        if [ "${existing_entry%%=*}" = "${name}" ]; then
            err "Peer name '${name}' already exists in EXTRA_PEERS"
            exit 1
        fi
    done
    # Before .env changes, so a refusal leaves it untouched.
    use_stack_compose_files
    local entry="${name}=${ae}:${host}:${port}"
    if [ -n "${current}" ]; then
        newval="${current} ${entry}"
    else
        newval="${entry}"
    fi
    local env_line_val="${newval}"
    if [[ "${newval}" == *" "* ]]; then
        env_line_val="\"${newval}\""
    fi
    local env_tmp
    env_tmp=$(mktemp .env.tmp.XXXXXX)
    if awk -v newval="${env_line_val}" '
        BEGIN { replaced = 0 }
        !replaced && $0 ~ /^[[:space:]]*EXTRA_PEERS=/ {
            print "EXTRA_PEERS=" newval
            replaced = 1
            next
        }
        { print }
        END {
            if (!replaced) {
                print "EXTRA_PEERS=" newval
            }
        }
    ' .env > "${env_tmp}"; then
        mv "${env_tmp}" .env
    else
        rm -f "${env_tmp}"
        err "Failed to update .env with new peer"
        exit 1
    fi
    info "Registered ad-hoc peer: ${entry}"
    info "Restarting PACS services to apply..."
    if compose_uses_prebuilt_image; then
        ${DC} up -d --no-build pacs-server pacs-server-2
    else
        ${DC} up -d pacs-server pacs-server-2
    fi
    if wait_for_services "${PACS_RESTART_WAIT_TIMEOUT:-60}" pacs-server pacs-server-2; then
        ok "Peer '${name}' is now a valid C-MOVE destination"
        info "EXTRA_PEERS=${newval}"
    else
        err "PACS services did not become healthy after restart"
        return 1
    fi
}

# ── Main dispatch ────────────────────────────────
command="${1:-help}"
shift 2>/dev/null || true

case "${command}" in
    up)      cmd_up "$@" ;;
    down)    cmd_down "$@" ;;
    status)  cmd_status "$@" ;;
    test)    cmd_test "$@" ;;
    logs)    cmd_logs "$@" ;;
    shell)   cmd_shell "$@" ;;
    reset)   cmd_reset "$@" ;;
    clean)   cmd_clean "$@" ;;
    clean-data) cmd_clean_data "$@" ;;
    echo)    cmd_echo "$@" ;;
    add-peer) cmd_add_peer "$@" ;;
    version|--version|-v) echo "dcmtk-docker ${PACS_VERSION}" ;;
    help|-h|--help) cmd_help ;;
    *)
        err "Unknown command: ${command}"
        echo "Run './pacs.sh help' for usage."
        exit 1
        ;;
esac
