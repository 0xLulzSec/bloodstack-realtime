# Changelog

All notable changes to this package are documented in this file.
The format follows Keep a Changelog, and versions follow semantic versioning.

## Unreleased

### Added

- Real socket transport (`transport.blood`, 168 tests): a
  non-blocking loopback TCP listener with a `std.sys.Poll` readiness
  queue running the hub over WebSocket — strict Origin/Host
  handshake, bearer-credential authentication bound to a verified
  `Principal` (digest-only storage, no unauthenticated mode, public
  binds refused because there is no TLS), masked client frames with
  reassembly, control/room/topic envelope routing through the
  authorized hub paths only, hub outboxes drained onto the wire, and
  fail-closed backpressure at every buffer (head, inbound frame,
  reassembled message, per-connection unsent outbound bytes,
  connection/accept/message caps, handshake/idle deadlines; slow
  consumers are closed and counted, never silently dropped). A
  matching real-socket loopback client (`ws_client_connect_loopback`)
  and an examples `transport` demo are included. Live loopback tests
  prove room/topic delivery, default-deny, raw-socket adversarial
  handshakes/frames, backpressure close, capacity refusal and
  deadline reaping against real sockets. `SECURITY.md` now lists
  anonymous@rebirth666.com and `.github/CODEOWNERS` is added.

## [0.1.1] - 2027-01-01

### Changed

- Workspace toolchain pin moved from Blood 0.0.28 to Blood 0.0.29; package patch version bumped for the 0.0.29 retest. SHA256SUMS regenerated (workflow file excluded; it is landed separately).

## [0.1.0] - 2026-12-31

### Security

- Audit residual fixes (162 tests): replay recipients are now also
  session-bound, so a DM targeted at one device cannot be collected
  on resume by another device/session of the same user; plain
  `send_to_user` and the other user-only views/actions
  (`disconnect_user`, `presence_of`, `user_connections`,
  `resume_pending`, `is_online`) fail closed whenever the named
  user's live/resume audience spans more than one tenant, with
  tenant-bound replay for a single-tenant audience. Duplicate
  correlation-id suppression is keyed by (tenant, user), so a
  same-named user in another tenant reusing an id is not refused.
  The clock guard refuses implausible-future timestamps (past
  2100-01-01, or >366 days ahead of an established mark, u64::MAX
  included) without storing them, so one extreme `now_ms` cannot
  wedge the hub or the SSE parser. The SSE parser splits field
  lines on bare CR as well as LF/CRLF, and an explicit `retry: 0`
  surfaces instead of vanishing. `Hub.resume` no longer burns the
  single-use token on a post-auth capacity failure (retry once a
  slot frees), and a partial room/subscription restore sets
  `resync_required`. CI is pinned (checkout by 40-char SHA,
  ubuntu-24.04, Blood by SHA-256) and runs `ci-smoke.sh`. Wildcard SSE origin/host allowlist entries (`*`, subdomain wildcards) are refused fail-closed and never match-all, with an adversarial regression test also proving a tenant-bound subscribe/publish grant cannot be widened by `#`/`*` into another tenant; the README test count is corrected to the verified total.
  Integration with current `main` restores its differential
  r9-r11 security behaviour and tests that the hardening snapshot
  had overwritten: tenant-bound `send:` grants naming another
  tenant are refused at connect, the public authorization
  predicates refuse malformed scope grammar and malformed targets,
  WS/SSE request heads refuse body-framing headers, HTAB and
  dot-segment/percent-encoded paths, the SSE idle clock is armed
  by the first presented clock and reaps partial blocks too, and
  per-tenant correlation-id suppression is pinned. Test-name
  superset of `main` verified (162 >= 152).

- Differential review r11 (residual, auth/origin lane): the WS
  upgrade and SSE request-head validators now refuse body-framing
  headers — a nonzero or duplicate `Content-Length`, any
  `Transfer-Encoding`, and any `Expect` — since both GETs are
  bodyless and framing bytes after the blank line are a request
  body to one parser and WebSocket frames / a smuggled pipelined
  request to another (request-smuggling desync on a cookie-bearing
  connection); a single canonical `Content-Length: 0` stays
  accepted. An HTAB in the request target is refused on both
  transports (a request-line separator to some parsers, exempted
  from the head control check for header OWS), and the SSE head
  refuses a `Connection` header naming the Upgrade token (half an
  upgrade is the same upgrade-confusion shape as the already-
  refused `Upgrade` header; duplicate `Connection` is critical
  there too). 2 negative tests (150 total).

- Differential review r11 (continued, auth/origin lane):
  duplicate suppression is keyed per (tenant, user), not per user
  alone — a same-named user in another tenant (even under
  `require_tenant_scoped_principals`) could burn and probe for a
  tenant's predictable sequential `correlation_id`s ("msg-1") and
  refuse its legitimate sends as duplicates. The WS upgrade and
  SSE request-head validators now also refuse dot-segment and
  percent-encoded-separator/dot request paths
  (`/public/../private`, `/public/%2e%2e/private`,
  `/events/%2fadmin`, `/events/%5cadmin`, `/..;x`, encoded NUL),
  which some stacks decode before routing and others only after
  an authz path-prefix check; ordinary percent-encoding, dotted
  names, and such sequences inside the query string stay
  accepted. 2 negative tests (152 total).

- Differential review r10 (residual): the public pre-check
  predicates (`principal_can_join/subscribe/publish/send/broadcast`)
  now gate scope grammar exactly as connect does — a malformed
  scope authorizes nobody there either. Previously a dotted/colon
  tenant's bound spelling (`send:acme.evil:budi`,
  `send:acme:evil:budi`, refused at connect because the tenant
  prefix must be one segment) still read as a grant in
  `principal_can_send` since it string-equals `<tenant>:<user>`,
  `join:chat:` authorized joining `chat:`, and `send:*` authorized
  an empty/invalid target user; the bare `send:<user>` form for a
  dotted tenant still works. `SseParser` idle deadline is pinned
  as not empty-buffer-only: silence holding a partial block is
  reaped by the earlier of the idle/partial deadlines, arming via
  `expire_idle` ends legacy clockless use (mixing fails closed),
  and a regressed `expire_idle` after an `expire_partial` probe
  arms at the clamped high-water clock. 2 negative tests
  (148 total).

- Differential review r9 (residual): a tenant-bound
  `send:<tenant>:<user>` grant naming a tenant other than the
  principal's own (or any tenant for an untenanted principal) is
  refused at connect/resume — it could never authorize a DM
  (both the named tenant and the target bind to the sender's
  tenant) yet read as a cross-tenant DM grant, the same dead-grant
  class as the r8 wildcard lookalikes; `send:*` stays the one
  explicit cross-tenant spelling in non-strict mode. `SseParser`
  idle clock now arms at the first presented clock (chunk, empty
  tick, or `expire_idle` check), so a peer silent from connect —
  which previously never started the idle deadline and could
  never be reaped by `expire_idle` — is bounded from connect time
  once the transport presents it; later empty ticks and expiry
  checks still do not count as activity, and `expire_partial`
  deliberately does not arm (a partial-deadline probe must not
  stamp activity and break a clockless stream). 2 negative tests
  (146 total).

### Security

- Differential review r8 (residual): `send:` scope grammar is
  exactly `send:*` / `send:<user>` / `send:<tenant>:<user>`.
  Decision on `send:*`: it stays the one explicit cross-tenant DM
  grant in non-strict mode, and `require_tenant_scoped_principals`
  refuses it at connect as unbound. Wildcard lookalikes
  (`send:acme:*`, `send:**`, `send:*:budi`, extra colons) are now
  malformed and refused at connect instead of passing the
  tenant-bound check as dead grants, and a tenant-bound grant can
  no longer alias a principal whose user id literally is
  `<tenant>:<user>` in the same or another tenant
  (`principal_can_send` mirrors the hub check). `SseParser` gains
  an idle deadline (90 s default via `new`/`new_limited`,
  `new_full(max, partial, idle)` to configure, 0 = explicitly
  none, clamped to 1 h): silence with an empty buffer is reaped
  by `push_at`/`expire_idle`, heartbeat comments count as
  activity, empty chunks and expiry checks do not, a late chunk
  does not resurrect the stream, and clockless chunks fail closed
  once activity is clock-stamped. 4 negative tests.

- Audit fixes: replay-log recipients are tenant-qualified, so a DM
  (or room/topic/broadcast envelope) targeted at one tenant's user
  can no longer be collected on `Hub.resume` by a same-named user in
  another tenant, including under `require_tenant_scoped_principals`
  (only the explicitly cross-tenant `send_to_user`, refused in
  strict mode, records an any-tenant recipient). WebSocket and SSE
  request-head parsers refuse a bare CR (header smuggling via
  parser differential) and an unterminated head (no blank line);
  `sse_last_event_id` refuses bare CR too. `sse_encode` copies whole
  runs between line delimiters instead of slicing single bytes, so
  multi-byte UTF-8 payloads encode intact instead of panicking.
  Token-bucket refill (client, ack, connect) saturates at capacity
  without computing an overflowing `elapsed * rate`, and
  revocation-TTL / heartbeat / SSE partial deadlines saturate at
  u64::MAX instead of wrapping. `ci-smoke.sh` now runs in CI so
  example/quick-start output drift fails the build.

- Differential review r7 (residual): the remaining user-only
  views/actions — `disconnect_user`, `presence_of`,
  `user_connections`, `resume_pending`, `is_online` — are labelled
  cross-tenant by design (a same-named user in another tenant is
  cut / merged / leaked) and fail closed under
  `require_tenant_scoped_principals` (0 / `None` / empty / false),
  with new `*_tenant` forms addressing exactly one (tenant, user)
  (empty tenant = untenanted principals only, malformed tenant
  addresses nobody); `disconnect_user_tenant` forgets only that
  tenant's resume state. `send_to_from` now binds the target
  connection's tenant: a tenant-bound `send:<tenant>:<user>` grant
  reaches that tenant's user (it previously matched nothing, and a
  bare `send:<user>` reached a same-named user in any tenant);
  only an explicit `send:*` crosses tenants, and
  `principal_can_send` accepts the tenant-bound spelling. The
  per-user connection cap is per (tenant, user), so a same-named
  user in another tenant cannot consume a principal's device
  allowance. `SseParser` clamps `max_event_bytes` to
  `SSE_MAX_EVENT_BYTES` (64 MiB; 0 = 1 MiB default) instead of
  honoring an unbounded caller-supplied cap, with
  `event_cap_bytes()` reporting the effective cap. 5 negative
  tests (135 total).

- Differential review r6 (residual): new tenant-bound
  `send_to_user_tenant(tenant, user, ...)` (live plus tenant-bound
  resume replay, room/topic cleared, malformed tenant/user and
  empty-tenant-in-strict-mode refused); plain `send_to_user` is
  labelled user-only/cross-tenant and refused outright under
  `require_tenant_scoped_principals`, since its unbound replay entry
  could be collected later by a same-named resume in another
  tenant. `SseParser` gains a partial-block deadline (30 s default
  via `new`, `new_limited(max, timeout_ms)` to configure, 0 =
  explicitly none, clamped to 1 h): `push_at(chunk, now_ms)`
  enforces it (drip bytes do not extend it, a late terminator does
  not resurrect an expired partial, regressed clocks are clamped),
  clockless `push`/`push_at(..., 0)` fails closed on partials while
  a deadline is configured, and `partial_deadline_ms()` /
  `expire_partial(now_ms)` let the transport reap a silent peer.
  4 negative tests (130 total).

- Differential review r5 (residual): successful ack/`ack_through`/
  drain/take work is no longer gated on the ack-abuse bucket (forged
  acks draining it cannot block the legitimate ack until refill;
  `nack`/`requeue_inflight` stay gated), clockless WS
  `push`/`push_at(..., 0)` fails closed on fragmented messages while
  a fragment deadline is configured instead of bypassing it,
  connect-churn bucket eviction only evicts fully-refilled buckets
  (a new distinct principal is refused fail-closed when none is
  full, so churn cannot reset an allowance), trusted broadcast is
  labelled cross-tenant and refused across tenants under
  `require_tenant_scoped_principals` with a new tenant-bound
  `broadcast_tenant`/`broadcast_tenant_except`, room `presence()`
  coarsens `last_seen_ms` to a whole minute, `ack_through` refuses
  a cursor above `hub.last_envelope_id()` in-hub, and SSE gains
  `sse_check_request_head_bounded`/`_strict_bounded`. 8 negative
  tests (126 total).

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
