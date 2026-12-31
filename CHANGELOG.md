# Changelog

All notable changes to this package are documented in this file.
The format follows Keep a Changelog, and versions follow semantic versioning.

## Unreleased

### Security

- Differential review r4: SSE gains request-head validation at
  WebSocket-handshake parity (`sse_check_request_head` /
  `sse_check_request_head_strict` — required valid/allowlisted
  `Host`, Origin policy, duplicate `Cookie`/`Authorization`/
  `Last-Event-ID` refusal, `Upgrade` confusion refused, canonical
  cursor parsed), a session id is bound to one (user, tenant) across
  live connections and pending resume snapshots (a squatter can no
  longer evict another principal's snapshot or share its revocation),
  user/session ids refuse invisible/bidi Unicode spoofing codepoints
  and Unicode-space edges, resume entropy is capped at 1024 bytes
  with a distinct-byte diversity floor, the WS reassembler caps
  consecutive ping/pong frames outside a fragment at 128 (data frame
  resets, close always accepted), `CoalesceLatest` moves the
  replacement to the outbox tail so envelope id order (and ack/resume
  cursors) cannot skip intermediates, and coalesce/drop-oldest
  replacements that free the connection's own queued bytes go through
  under a full hub-wide byte budget (drop-oldest never evicts when the
  replacement still cannot fit globally). 12 negative tests
  (118 total).

- Differential review r3: resume tokens are oracle-resistant (one
  uniform `invalid resume token` error for missing/unknown/expired/
  wrong-principal/revoked presentations, and a matched token is
  consumed on first presentation whatever the outcome), room
  `presence()` no longer leaks connection ids or device counts
  (`presence_event_for_client` zeroes event ids for fan-out),
  queued+inflight together count against outbox caps so
  nack/requeue cannot exceed them, forged acks / empty drain-take
  polls / nack-requeue cycles are rate-bounded (successful
  ack/drain work is never charged), fresh connects are bounded by a
  per-(tenant,user) churn bucket retained across disconnect with an
  optional per-tenant concurrent cap, tenant-scope enforcement
  helpers (`principal_tenant_scopes_bound`,
  `principal_require_tenant_scopes`, opt-in
  `require_tenant_scoped_principals`) fail closed on unbound scopes,
  `ws_check_upgrade_request_strict` refuses an empty Host allowlist,
  WS fragmentation gains a default 30 s deadline, an interleaved
  control-frame cap and hard cap ceilings (compression extensions
  remain unnegotiated, RSV frames refused), and SSE
  `Last-Event-ID` parsing refuses body/folded/whitespace/leading-zero
  spoof shapes with a bounded variant against
  `hub.last_envelope_id()` (future resume cursors resync instead of
  silently skipping replay). 12 negative tests (106 total).
- Differential review: client send paths clear unauthorized
  room/topic envelope fields (DM/broadcast room+topic spoofing into
  resume replay), resume binds the snapshot tenant and re-authorizes
  replay against the new principal's scopes, resume replay respects
  outbox/global caps, `presence(room)` omits all-`Offline` (invisible)
  users, past-grace resume snapshots no longer read as present or
  collect replay, `valid_name` rejects consecutive separators,
  duplicate `Cookie`/`Authorization`/`Sec-WebSocket-Extensions`
  handshake headers and ambiguous (`//`, backslash, fragment) request
  paths are refused, SSE echoes the normalized Origin, invalid
  publishes no longer burn correlation ids, Disconnect-policy slow
  consumers are cut even when the global budget is full, and client
  fan-out rate cost scales with target count. 13 negative tests
  (94 total).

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
- SSE codec (`sse.blood`): injection-safe envelope/event encoding
  (SSE id = envelope id, the resume cursor), incremental capped
  parser with poisoning, heartbeat/comment/retry blocks, Origin-
  policy response headers, and strict `Last-Event-ID` parsing.
- Bounded presence-event queue (count + byte caps, drop-oldest with
  counter) and monotonic event `seq` on events and presence
  snapshots, so dropped deltas are detectable; disconnect reasons
  are sanitized against log/SSE injection.
- Per-connection token-bucket rate limiting on every client-originated
  operation (including `touch`/ping floods), per-user connection and
  per-connection room caps, and a hub-wide queued-byte budget.
- Ack-tracked delivery: `take_for_delivery` into a bounded inflight
  window, `ack`/`ack_through`/`nack`/`requeue_inflight`; unacked
  envelopes survive into the resume snapshot. `drain` remains as the
  documented at-most-once path.
- Reconnect/resume: single-use rotating resume tokens (caller CSPRNG
  entropy, digest-only storage), room/subscription restore rechecked
  against the new principal's scopes, bounded replay log covering
  room/topic/DM/broadcast traffic missed while away, deduplicated
  ordered replay, explicit `resync_required` past the buffer, Away
  presence during the grace window, and duplicate client
  correlation-id suppression.
- Presence scoping: `presence(room)` only ever exposes in-room
  connections and exactly that room; `is_online`/`online_users`
  exclude `Offline` status.
- Reassembler hardening: hand-built frames are re-validated (unknown
  opcode, fragmented/oversized control), fragment-count cap and
  deadline (`new_limited`/`push_at`), poison-until-reset after any
  error, and `ws_mask_key_from_entropy` for fresh client mask keys.
- Revoked-session pruning: TTL/`revoke_session_until` expiry, store
  cap with counted oldest-first eviction, `prune_revoked_sessions`.
- State-churn bounds: closed slow-consumer records count against
  `max_connections` and are pruned by `sweep`/`prune_closed`;
  auto-created rooms are garbage-collected when empty (explicit
  rooms persist); config values are clamped to ceilings; envelope
  decode caps input/payload/correlation/stream sizes; envelopes gain
  an optional `stream_id` so coalescing cannot cross server streams.
- 27 further tests, negative-first (74 total).
- Scaling indexes: hash indexes for connections, rooms, users,
  sessions, revoked sessions, resume snapshots (token/session/user)
  and duplicate correlation ids; segment-trie subscription indexes
  (live and resume-pending) so topic lookup/publish follows topic
  depth plus matches; tombstone removals with amortized compaction
  for connections, rooms, room members and resume snapshots;
  head-offset queues for presence events, revoked sessions and seen
  messages; single-pass room presence; incremental queued-byte and
  open/closed/room counters; revocation/resume pruning early-outs
  until the earliest entry is due. No lookup scans the connection
  table; `sweep`/`due_pings` remain one walk per janitor call.
- Monotonic clock guard: a `now_ms` high-water mark clamps regressed
  timestamps on every mutating operation (counted in
  `clock_regressions()`, readable via `last_now_ms()`), so a
  wall-clock step backwards cannot backdate activity, resurrect an
  expired principal, extend resume grace, prune revocations early,
  or stamp envelopes/events in the past.
- 10,000-connection local benchmark in `examples/`
  (`blood run --release -- bench`) with per-phase count verification,
  and 7 scaling/clock tests (81 total).

### Changed

- Breaking (r3): `hub.drain` / `take_for_delivery` / `ack` /
  `ack_through` / `nack` / `requeue_inflight` take `now_ms`;
  `Config` gains `connect_rate_per_sec`, `connect_rate_burst`,
  `max_connections_per_tenant` and
  `require_tenant_scoped_principals` (construct via
  `default_config()` and mutate; a literal `Config { .. }` must add
  the fields); room `presence()` returns empty `connections`
  (ids remain on the trusted `presence_of` view); inflight counts
  against outbox caps, so a full inflight window blocks new queueing
  until ack/drain; resume failures share one error string and a
  wrong-principal presentation burns the token; fresh connects are
  churn-rate-limited per (tenant,user) by default (10/s, burst 20);
  `WsReassembler.new` defaults to a 30 s fragment deadline and WS
  caps clamp to 16 MiB / 65,536 fragments; non-canonical
  `Last-Event-ID` shapes that were previously ignored or accepted
  are now errors.
- Breaking: `Config` gains the limit fields above (construct via
  `default_config()` and mutate), `Presence`/`PresenceEvent` gain
  `seq`, `Envelope` gains `stream_id` (wire form unchanged unless
  set), `HubStats` gains counters and loses `Copy`, a poisoned
  `WsReassembler` refuses pushes until `reset()`, room presence is
  room-scoped, `Offline` no longer counts as online, and client
  correlation ids must be unique per user.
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
