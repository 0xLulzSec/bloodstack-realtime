# Changelog

All notable changes to this package are documented in this file.
The format follows Keep a Changelog, and versions follow semantic versioning.

## [0.1.0] - 2026-12-31

### Added

- Transport-agnostic realtime `Hub` in pure Blood: connection registry
  with per-user multi-device aggregation, named rooms with capacities,
  presence status and a presence-event queue.
- Pub/sub topics with `*` single-segment and trailing `#`
  multi-segment subscription patterns.
- Message envelope with hub-assigned monotonic ids, correlation ids and
  a strict version-1 JSON wire codec.
- Broadcast, room fan-out with sender exclusion, direct and per-user
  delivery, each returning an accounted `Delivery`.
- Bounded per-connection outboxes (message and byte caps) with four
  backpressure policies: drop-oldest, drop-newest, coalesce-latest and
  disconnect-slow-consumer.
- Explicit-time heartbeat: due-ping scheduling, activity touch,
  expiry sweep and per-connection deadlines.
- RFC 6455 WebSocket codec: frame encode/decode across all length
  tiers with masking modes and fail-closed protocol validation,
  fragmentation reassembly with interleaved control frames, close-code
  handling, and opening-handshake upgrade validation, accept key and
  101 response.
- 36 tests, including the RFC 6455 masked/unmasked frame and
  accept-key vectors.

Tested with Blood toolchain 0.0.28.
