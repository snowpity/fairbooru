# Verification

- [x] Run Rust workspace format, lint and tests, including invalid offsets, oversized chunks, job isolation and changed outputs.
- [x] Exercise a signed multi-part transfer with the disposable S3Proxy and verify the downloaded digest. Simulate a failed part, failed completion and failed copy.
- [x] Repeat both synthetic PNG cases in disposable containers with one CPU each, 448 MiB for the worker and 1,152 MiB for the processor. Check cgroup OOM events, processing flags, original hashes and derivative files.
- [x] Test missing, restricted, filtered and revoked reads alongside interrupted ranges, retry recovery, exhaustion and provider backoff.
- [ ] Verify the deployment on development and production after the checks pass.
