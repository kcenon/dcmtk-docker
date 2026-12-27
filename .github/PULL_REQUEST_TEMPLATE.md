## Summary

<!-- Describe what this PR changes and why. -->

## Verification

- [ ] All required CI checks (`Test Isolation`, `Host tests`, `Static Analysis`, `Documentation Audit`, `GitGuardian`) pass
- [ ] Local checks pass (`tests/test-adhoc-peers.sh`, `scripts/tests`, `scripts/readme_lint.py`)
- [ ] Security invariants preserved (`pacs`/caller non-root users, `cap_drop: ALL`, `read_only: true`, loopback `PACS_BIND_ADDR=127.0.0.1`)
- [ ] Commit messages, PR title/body, and comments use ASCII English with zero AI attribution
- [ ] Related documentation and CHANGELOG updated if behavior changed
