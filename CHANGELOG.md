# Changelog

All notable changes to this package are documented in this file.
The format follows Keep a Changelog, and versions follow semantic versioning.

## Unreleased

### Added

- Principal/scope authorization: `Principal` (user, tenant, session
  id, expiry, scopes), `join:` / `subscribe:` / `publish:` / `send:` /
  `broadcast:*` scopes checked default-deny on every
  client-originated operation, `pattern_covers` so a subscribe grant
  cannot be widened, hub-stamped `from_connection` / `from_user` /
  `ts_ms` on client sends, room-membership enforcement for
  `broadcast_room_except`, `send_to_from`, session revocation
  (`revoke_session`, `disconnect_user`), and principal expiry
  enforced at connect, per operation, and in `sweep`.
- WebSocket handshake hardening: `WsUpgrade`, Origin allowlist
  (CSWSH defense; absent/`null`/unlisted origins refused, and any
  Origin refused when no allowlist is configured), Host validation
  and allowlist, request-line grammar, duplicate critical-header
  refusal, head/header-count caps, RFC 7230 token subprotocols with
  offer-checked selection (`ws_select_subprotocol`,
  `ws_handshake_response_selected`), and unknown mask modes failing
  closed.
- 11 negative auth/Origin tests (47 total).

### Changed

- Breaking: `hub.connect(user, now_ms)` is now
  `hub.connect(principal, now_ms)` — identity comes from the caller's
  auth layer, never a bare user string; `hub.subscribe` takes
  `now_ms`; `ws_check_upgrade_request(headers, allowed_origins,
  allowed_hosts)` returns `WsUpgrade` instead of the bare key.
  `send_to` / `send_to_user` / `broadcast` / `broadcast_room` /
  `publish` are documented trusted server operations.

- Library shape for registry listing (bloodbank): removed `entry` from the
  library manifest, declared `caps: []` (smallest true set; see manifest),
  moved the example program to the `examples/` workspace member, and pinned
  the toolchain in `workspace.blood`.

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
