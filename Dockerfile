# DCMTK PACS Test Environment
# Single image, multiple roles via ROLE environment variable
# Based on debian:trixie-slim with DCMTK 3.6.9 (apt).
# Pin the base manifest; accept Debian security revisions of DCMTK 3.6.9.
# An exact revision can be supplied with --build-arg DCMTK_PACKAGE_VERSION=...
# while that revision remains in the apt repositories. See docs/09_configuration.md.
FROM debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979 AS base
ARG DCMTK_PACKAGE_VERSION=3.6.9-*

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

LABEL maintainer="dcmtk-pacs-docker"
LABEL description="DCMTK-based PACS test environment with all DICOM tools"
LABEL org.opencontainers.image.title="dcmtk-docker"
LABEL org.opencontainers.image.source="https://github.com/kcenon/dcmtk-docker"
LABEL org.opencontainers.image.licenses="MIT"

# Install DCMTK and required utilities.
# Package revisions for supporting utilities follow Debian security updates;
# only dcmtk is constrained to 3.6.9-* per docs/09_configuration.md.
# hadolint ignore=DL3008
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get upgrade -y --no-install-recommends \
    && apt-get install -y --no-install-recommends \
    "dcmtk=${DCMTK_PACKAGE_VERSION}" \
    gettext-base \
    netcat-openbsd \
    openssl \
    && dpkg-query -W dcmtk > /usr/share/doc/dcmtk/package-version.txt \
    && rm -rf /var/lib/apt/lists/*

# Rebuild only the PACS executable from the matching authenticated Debian
# source package. The other SCU/codec tools remain the distribution binaries.
# An atomic filename reservation patch fixes concurrent C-STORE (#115).
FROM base AS pacs-source
WORKDIR /src
# hadolint ignore=DL3008
RUN sed -i 's/^Types: deb$/Types: deb deb-src/' /etc/apt/sources.list.d/debian.sources \
    && apt-get update && apt-get install -y --no-install-recommends \
       build-essential cmake patch libssl-dev zlib1g-dev libwrap0-dev \
       "libdcmtk-dev=$(dpkg-query -W -f='${Version}' dcmtk)" \
    && apt-get source "dcmtk=$(dpkg-query -W -f='${Version}' dcmtk)" \
    && rm -rf /var/lib/apt/lists/*
FROM pacs-source AS pacs-build
COPY patches/ /patches/
RUN bash /patches/build-pacs.sh

FROM base
COPY --from=pacs-build /build/bin/dcmqrscp /usr/local/bin/dcmqrscp
COPY --from=pacs-build /src/dcmtk-*/COPYRIGHT /usr/share/doc/dcmtk/COPYRIGHT.patched-pacs
COPY patches/atomic-store-filenames.patch /usr/share/doc/dcmtk/

# Create a dedicated non-root user and writable runtime directories. The DICOM
# port (11112) is >1024, so no privileged binding is required. Storage paths are
# owned by this user so the entrypoint's runtime mkdir/touch and Docker
# named-volume initialization (which inherits image ownership) work without root.
# NOTE: the Debian dcmtk package already creates a system "dcmtk" user/group,
# so we use a distinct "pacs" account to avoid a groupadd/useradd collision.
RUN groupadd -g 10001 pacs \
    && useradd -u 10001 -g pacs -d /dicom -s /usr/sbin/nologin pacs \
    && mkdir -p /dicom/db /dicom/testdata /dicom/received /dicom/worklist /dicom/certs /dicom/client-certs /etc/dcmtk

# Copy configuration templates, compliance test suites, version stamp, and scripts
COPY --chown=root:root config/ /etc/dcmtk/
COPY --chown=root:root tests/ /tests/
COPY --chown=root:root VERSION /usr/share/doc/dcmtk/dcmtk-docker-version.txt
COPY scripts/ /usr/local/bin/

# Replace the unpatched Debian binary with a symlink to the patched /usr/local/bin/dcmqrscp
# so absolute-path callers cannot invoke the unpatched binary. Keep /etc/dcmtk
# and /tests owned by root:root (read-only templates and suites) and grant
# ownership of writable /dicom paths only to the non-root pacs user; named
# volumes (pacs-data, received-data) inherit /dicom ownership on first mount.
RUN ln -sf /usr/local/bin/dcmqrscp /usr/bin/dcmqrscp \
    && chmod +x /usr/local/bin/*.sh \
    && chmod 0755 /etc/dcmtk /tests /tests/*.sh \
    && chmod 0644 /etc/dcmtk/* /usr/share/doc/dcmtk/dcmtk-docker-version.txt \
    && chown -R root:root /etc/dcmtk /tests /usr/share/doc/dcmtk/dcmtk-docker-version.txt \
    && chown -R pacs:pacs /dicom \
    && chmod 2775 /dicom/received

# Default DICOM port metadata; Compose publishes the configured DICOM_PORT.
EXPOSE 11112

# Default environment variables
ENV ROLE=pacs-server \
    AE_TITLE=DCMTK_PACS \
    DICOM_PORT=11112 \
    STORAGE_DIR=/dicom/db \
    LOG_LEVEL=info \
    MAX_PDU_SIZE=16384 \
    MAX_ASSOCIATIONS=16 \
    MAX_STUDIES=200 \
    MAX_BYTES_PER_STUDY=1024mb \
    GENERATE_TEST_DATA=true \
    TEST_DATA_DIR=/dicom/testdata \
    OID_ROOT=1.2.826.0.1.3680043.8.499

# Drop to the non-root user (numeric UID:GID for runtime portability)
USER 10001:10001

HEALTHCHECK --interval=10s --timeout=5s --start-period=60s --retries=6 \
    CMD ["/usr/local/bin/healthcheck-container.sh"]

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
