---
doc_id: "DCM-GUID-005"
doc_title: "Troubleshooting"
doc_version: "1.0.0"
doc_date: "2026-12-28"
doc_status: "Released"
project: "dcmtk-docker"
category: "GUID"
---

# Troubleshooting

Part of the dcmtk-docker documentation; start from the [README](../README.md).

## "Association rejected" / "Connection refused"

1. **Check the service is running**: `./pacs.sh status` — all services should show "healthy"
2. **Check the AE Title**: DICOM AE Titles are case-sensitive. Use exactly `DCMTK_PACS`, not `dcmtk_pacs`.
   `/usr/local/bin/healthcheck-pacs.sh` issues `echoscu -aec ${AE_TITLE}` against itself in permissive mode
   (falling back to `nc -z` in restricted cleartext mode and `openssl s_client` mTLS with SAN verification when
   `TLS_ENABLED=true`), so a container will be marked `unhealthy` if `AE_TITLE` does not match what `dcmqrscp` loaded.
3. **Check the port**: The four DICOM listeners use `DICOM_PORT` inside Docker (default `11112`). The default published host ports are 11112, 11113, 11114, and 11115. Use the configured internal port for calls between containers.
4. **Check the network**: Services must be on the same Docker network (`dicom-net`)

```bash
# Verify service health
./pacs.sh status

# Check PACS logs
./pacs.sh logs pacs-server

# Test DICOM connectivity
docker compose exec test-client echoscu -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112
```

## C-MOVE fails / "No matching destination"

C-MOVE requires the destination AE to be registered in the PACS HostTable.

1. **Check the HostTable**: `docker compose exec pacs-server cat /tmp/dcmqrscp.cfg`
2. **Verify the destination is reachable**: `docker compose exec test-client echoscu -aet TEST_SCU -aec STORE_SCP storescp-receiver 11112`
3. **Destination AE must match**: The `-aem` value in `movescu` must match a HostTable entry

## "No such SOP Class" / Transfer syntax errors

Uncompressed transfer is the default. Set `DICOM_TRANSFER_SYNTAX` to
`jpeg-lossless`, `jpeg-ls-lossless`, `rle-lossless`, or `deflated` to negotiate
the corresponding compressed syntax. See [Lossless transfer syntax presets](09_configuration.md#lossless-transfer-syntax-presets)
for the incoming and outgoing options.

If the sender and receiver cannot negotiate the file's syntax, decompress it
before storing it. Use `dcmconv +te` for Deflated Explicit VR Little Endian, or
the decoder that matches pixel compression (`dcmdjpeg`, `dcmdjpls`, `dcmdrle`)
because `dcmconv` cannot decode compressed pixel data:

```bash
# JPEG (use dcmdjpls for JPEG-LS and dcmdrle for RLE)
docker compose exec test-client \
    dcmdjpeg /dicom/testdata/compressed.dcm /dicom/testdata/uncompressed.dcm
```

The image has no JPEG 2000 decoder; convert JPEG 2000 files with another
toolkit first.

## Tests fail with "0 studies found"

Test data may not have been loaded into the PACS:

```bash
# Check if test data exists
docker compose exec test-client ls -la /dicom/testdata/ct/

# Manually store test data (target modality folders to skip dicom-templates/*.dump)
docker compose exec test-client \
    storescu -v -aet TEST_SCU -aec DCMTK_PACS \
    +sd +r pacs-server 11112 \
    /dicom/testdata/ct /dicom/testdata/mr /dicom/testdata/cr

# Verify with C-FIND
docker compose exec test-client \
    findscu -v -S -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY -k PatientName="*" -k StudyInstanceUID
```

## Reset everything

```bash
# Full reset: stop containers, remove volumes, rebuild
./pacs.sh reset

# Or manually:
docker compose down -v
docker compose up -d --build
```

## Debug logging

```bash
# Increase log verbosity
# In .env, set:
LOG_LEVEL=debug

# Restart the affected service
docker compose up -d pacs-server
docker compose logs -f pacs-server
```
