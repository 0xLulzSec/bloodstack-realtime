# bloodstack-realtime

A realtime rooms / presence / pub-sub core with heartbeat, bounded
per-connection outboxes and four backpressure policies, default-deny
principal/scope authorization, ack-tracked delivery, reconnect/resume
with replay, per-connection rate limiting, an RFC 6455 WebSocket frame
codec with a fail-closed, Origin-allowlisted opening handshake, a
Server-Sent Events codec, and a real loopback TCP/WebSocket socket
transport — in **pure Blood Lang**, with no FFI and no dependencies.

The core is **transport-agnostic**: the `Hub` owns connection, room,
presence and subscription state and a bounded outbound queue per
connection, and performs no I/O. `transport.blood` is the socket
layer on top of it: a non-blocking TCP listener on loopback, one
`std.sys.Poll` readiness queue, the strict opening handshake with
bearer-credential authentication, masked client frames in, hub
outboxes drained onto the wire as server frames, and fail-closed
backpressure (below). The same hub also works unchanged behind your
own WebSocket/raw-TCP loop, an in-process channel or a test harness.

Time is explicit: every operation that needs it takes `now_ms`
(milliseconds, any epoch the caller chooses), so heartbeat, presence
expiry and tests are fully deterministic with no clock dependency.
The hub guards that clock monotonic (below): feed it a monotonic
source, and a wall-clock step backwards is clamped, not obeyed.

## Install

No release tag exists yet for this package (local development version 0.1.1), so there is no pinned `blood pkg add github:…@vX.Y.Z` install to copy today. Clone the repository next to your project and vendor it as a path dependency in `package.blood`:

```blood
Dep { name: "bloodstack_realtime", source: .Path { path: "../bloodstack-realtime" }, caps: [] }
```

Path dependencies must be workspace members: put a `workspace.blood`
at the common ancestor of your project and the clone, declaring both
(a bare `../bloodstack-realtime` path dependency without it is refused by the
toolchain):

```blood
Workspace {
    members: ["app", "bloodstack-realtime"]
    toolchain: "0.0.29"
}
```

That is, `app/` (your project; replace `app` with its directory name)
sits next to `bloodstack-realtime/` under that ancestor, and the `Dep` above goes in
`app/package.blood`. If your layout differs, adjust the member names
and the `Dep` path together so both still resolve to workspace members.

## Quick start

```blood
namespace app

pub fn main() needs { std.sys.Stdio } fails { std.sys.IoError } {
    let hub = bloodstack_realtime.Hub.new()
    let now: u64 = 100000
    // Principals are the verified result of your auth layer (token /
    // session check) — never a client-supplied user string. Scopes
    // are default-deny: no scope, no access.
    let ana = hub.connect(
        bloodstack_realtime.principal_with_scopes(
            bloodstack_realtime.principal("ana", "sess-ana"),
            ["join:chat:42", "publish:chat.#"],
        ), now,
    ).ok() ?? 0
    let budi = hub.connect(
        bloodstack_realtime.principal_with_scopes(
            bloodstack_realtime.principal("budi", "sess-budi"),
            ["join:chat:42", "subscribe:chat.#"],
        ), now,
    ).ok() ?? 0
    let _ = hub.join(ana, "chat:42", now)
    let _ = hub.join(budi, "chat:42", now)
    let _ = hub.subscribe(budi, "chat.#", now)

    // Chat pattern: everyone in the room except the sender.
    let sent = hub.broadcast_room_except(
        "chat:42", ana,
        bloodstack_realtime.envelope("chat.message", "halo semua"), now,
    )
    let delivery = match sent {
        .Ok(d) => d,
        .Err(m) => bloodstack_realtime.Delivery {
            envelope_id: 0, targeted: 0, queued: 0, dropped: 0,
            coalesced: 0, disconnected: Vec.new<u64>(),
        },
    }
    std.sys.Stdio.write_out("queued=${delivery.queued} dropped=${delivery.dropped}\n")?

    // The transport side: drain Budi's outbox, frame each envelope as
    // WebSocket text, and write the bytes to his socket.
    for env in hub.drain(budi, 0, now) {
        let frame = bloodstack_realtime.ws_encode_text(
            bloodstack_realtime.encode_envelope(env),
        )
        std.sys.Stdio.write_out("frame bytes=${frame.len()}\n")?
    }
}
```

## Concepts

- **Principal** — a verified identity from the caller's auth layer:
  user, tenant, session id (for revocation), credential expiry, and
  authorization **scopes** (`join:<room>`, `subscribe:<pattern>`,
  `publish:<pattern>`, `send:<user>`, `broadcast:*`). The hub checks
  expiry, revocation and scopes on every client-originated operation
  with default-deny, and stamps `from_connection` / `from_user` /
  `ts_ms` itself, so a forged sender in a client envelope never
  reaches a recipient.
- **Connection** — one transport attachment for a principal. A user may hold
  several connections (phone, laptop); presence and `send_to_user`
  aggregate across them. Connection ids are hub-assigned and monotonic.
- **Room** — a named member set (`chat:42`, `lobby`) with an optional
  capacity. `join` auto-creates a room with the default capacity;
  `create_room` presets one. `close_room` evicts every member.
- **Presence** — per-connection status (`Online` / `Away` / `Busy` /
  `Offline`), aggregated per user with online-beats-busy-beats-away
  ranking, plus a bounded presence-event queue (`connected`,
  `room_joined`, `status_changed`, `expired`, `slow_consumer`,
  `resumed`, …) the caller drains to fan out or log. Room presence is
  scoped to the room: a member's other rooms and devices never leak
  into a room snapshot. Events carry a monotonic `seq`; a gap means
  events were dropped at the cap and presence must be re-snapshotted.
- **Topic** — a dot-separated publish address (`chat.42.messages`).
  Subscriptions are patterns: `*` matches exactly one segment, a
  trailing `#` matches zero or more (`chat.#`, `chat.*.messages`, `#`).
- **Envelope** — the unit that travels: hub-assigned monotonic `id`,
  `event`, `room`, `topic`, `from_connection`, `from_user`, opaque
  text `payload`, `ts_ms` and `correlation_id`, with a strict version-1
  JSON wire form.
- **Outbox** — each connection's bounded FIFO of queued envelopes,
  capped by message count and encoded byte count. The caller drains
  it onto the transport; the hub never blocks on a slow reader.
- **Delivery** — the accounted outcome of every send: `targeted`,
  `queued`, `dropped`, `coalesced`, and the `disconnected` slow
  consumers for the caller to close. Loss is counted, never silent.

## Backpressure policies

When an outbox is full (either cap), `Config.policy` decides:

| Policy | Behaviour | Typical use |
|---|---|---|
| `.DropOldest` (default) | Evict from the head until the new envelope fits | Chat, feeds — freshest state wins |
| `.DropNewest` | Refuse the incoming envelope | Ordered streams that must not gap |
| `.CoalesceLatest` | Replace a queued envelope with the same event/room/topic/sender, moved to the tail so outbox id order holds; drop when there is none | Typing indicators, presence, cursor positions |
| `.Disconnect` | Cut the slow consumer off: out of its rooms, subscriptions and outbox cleared, record kept `closed` until the caller closes the transport and calls `disconnect` | Strict consumers that must keep up or reconnect |

An envelope larger than the whole outbox byte cap is dropped under
every policy except `.Disconnect`, which cuts the consumer off.
Payloads above `max_payload_bytes` are refused with an error before
any delivery is attempted.

## Heartbeat and expiry

`due_pings(now)` lists connections idle for at least
`heartbeat_interval_ms` whose last ping is also an interval old; the
caller sends each a ping (a WebSocket ping frame via `ws_encode_ping`)
and calls `mark_ping_sent`. Any inbound activity — a pong or a real
message — calls `touch`, refreshing presence. `sweep(now)` expires
connections silent for longer than `heartbeat_timeout_ms`: they leave
their rooms, emit `expired`, are forgotten, and their ids are returned
for the caller to close on its transport. `heartbeat_deadline(id)`
gives the expiry instant for scheduling the next sweep.

## Scaling and the clock guard

Lookups never scan the connection table. Connections, rooms, users,
sessions, revoked sessions, resume snapshots and duplicate-message
ids live in hash indexes; subscriptions (live and resume-pending)
live in a segment trie, so `subscribers(topic)` and topic publish
cost topic depth plus matches, not total subscriptions. Removals
tombstone in place with amortized compaction — disconnecting one of
10,000 connections, leaving a 10,000-member room, and dropping the
oldest presence event are all O(1)-ish instead of scan-and-copy.
Presence aggregation is a single pass, queued-byte accounting is
incremental (no per-publish rescan), and revocation/resume pruning
early-outs until the earliest entry is actually due. `sweep` and
`due_pings` still walk the table once per call — they are the
periodic janitor, sized by connections, not by traffic.

The local benchmark builds 10,000 connections (the default cap) in
one hub — connect/join/subscribe, indexed lookups, topic publish,
room and full broadcast, drain, mass disconnect — verifying counts
at every phase:

```bash
cd examples && blood run --release -- bench
```

Clock guard: the hub keeps a `now_ms` high-water mark. Every mutating
operation presents its timestamp to the guard (even one that is then
refused — the presented time is still the caller's clock); one behind
the mark is clamped to it and counted in `hub.clock_regressions()`
(`hub.last_now_ms()` reads the mark). A regressed clock therefore
cannot backdate activity, resurrect an expired principal, extend a
resume grace window, prune revocations early, or stamp envelopes and
presence events in the past. Read-only `due_pings` clamps without
advancing the mark. Non-zero regressions mean the caller's clock
stepped backwards or two clocks are being mixed — switch to a
monotonic source; the guard is the seatbelt, not the steering.

## API

### Hub lifecycle and connections

| Call | Meaning |
|---|---|
| `Hub.new()` / `Hub.with_config(cfg)` | Hub with defaults, or with a `Config` (zero selects the default except `max_connections` / `max_rooms` / `default_room_capacity`, where zero is unlimited; timeout is raised to at least the interval). `hub.config()` returns the effective config. |
| `hub.connect(principal, now_ms) -> Result<u64, str>` | Register a connection for a verified `Principal` (build with `principal(user, session_id)`, `principal_in_tenant`, `principal_with_scopes`, `principal_grant`, `principal_expiring`); returns its id. Refuses invalid/expired principals, revoked sessions, malformed scopes, connections past `max_connections` / per-(tenant,user) / per-tenant caps, unbound tenant scopes when `require_tenant_scoped_principals` is set, and fresh connects past the per-(tenant,user) connect-churn rate (`connect_rate_per_sec`/`connect_rate_burst`, retained across disconnect; resume reconnects exempt). There is no connect-by-user-string. `hub.tenant_connection_count(tenant)` reads the fairness accounting. |
| `hub.revoke_session(session_id, now_ms) -> u64` / `hub.is_revoked(session_id)` | Revoke a token/session: live connections using it are cut, reconnecting and resuming with it are refused. Returns connections cut. Entries are pruned after `revoked_session_ttl_ms` (set it above the longest credential lifetime) or at an explicit `revoke_session_until(session_id, now_ms, expires_at_ms)`; the store is capped at `max_revoked_sessions`, oldest evicted first and counted. `prune_revoked_sessions(now_ms)` / `revoked_count()` expose the pruning. |
| `hub.issue_resume_token(id, entropy, now_ms)` / `hub.resume(principal, token, last_seen_id, entropy, now_ms)` | Reconnect/resume, below. |
| `hub.disconnect_user(user, now_ms, reason) -> u64` / `hub.disconnect_user_tenant(tenant, user, now_ms, reason)` | Cut every device of a user without revoking sessions (and forget their resume state). The user-only form fails closed (0) when the named user's audience spans more than one tenant, and always under `require_tenant_scoped_principals`; the tenant form cuts exactly one (tenant, user). Empty tenant = untenanted principals only. |
| `hub.disconnect(id, now_ms, reason) -> bool` | Forget a connection: an open one leaves its rooms and emits `room_left` + `disconnected`; a hub-closed slow consumer is simply forgotten. |
| `hub.connection(id)` / `hub.connections()` / `hub.all_connections()` | Snapshots (`Connection`): user, status, timestamps, rooms, subscriptions, outbox depth/bytes, closed flag and reason. `connections()` is open only. |
| `hub.is_connected(id)` / `hub.connection_count()` / `hub.user_connections(user)` / `hub.user_connections_tenant(tenant, user)` | Liveness and multi-device lookup. `user_connections` is user-only/cross-tenant and fails closed (empty) under `require_tenant_scoped_principals`; the tenant form returns one (tenant, user)'s ids. |
| `hub.set_status(id, status, now_ms)` | Set presence status; `Ok(true)` when it changed (and a `status_changed` event was emitted). |
| `hub.touch(id, now_ms) -> bool` | Record inbound activity: refreshes presence and the ping clock. |
| `hub.last_now_ms()` / `hub.clock_regressions()` | Clock-guard high-water mark and clamped-regression count (see Scaling and the clock guard). |

### Rooms and presence

| Call | Meaning |
|---|---|
| `hub.create_room(name, capacity, now_ms)` | Create explicitly (capacity 0 = config default); `Ok(false)` if it exists. |
| `hub.close_room(name, now_ms) -> bool` | Evict every member and remove the room. |
| `hub.join(id, room, now_ms)` | Join, auto-creating the room; requires a `join:` scope covering the room (checked before the room is created). `Ok(false)` if already a member, `Err` when unauthorized, expired/revoked, or full. |
| `hub.leave(id, room, now_ms)` / `hub.leave_all(id, now_ms)` | Leave one room / every room. |
| `hub.room(name)` / `hub.rooms()` / `hub.room_count()` | Room snapshots with capacity, creation time and members. |
| `hub.room_members(name)` / `hub.room_member_count(name)` / `hub.connection_rooms(id)` / `hub.is_member(id, room)` | Membership inspection. |
| `hub.presence(room) -> Vec<Presence>` | Presence of every visible user in the room, **scoped to the room**: only in-room connections contribute, `rooms` is exactly `[room]`, `connections` is always empty (connection ids and device counts never leak to members), `last_seen_ms` is coarsened to a whole minute (exact activity timing stays in the trusted `presence_of` view), nothing about other rooms/devices leaks, and a user whose in-room devices are all `Offline` (invisible) is omitted. Safe to fan out to members. `presence_event_for_client(event)` zeroes a presence event's connection id for fan-out; raw events, `presence_of`, `room_members`, `subscribers` and connection snapshots are trusted server views. |
| `hub.presence_of(user)` / `hub.presence_of_tenant(tenant, user)` / `hub.online_users(room)` / `hub.is_online(user)` / `hub.is_online_tenant(tenant, user)` / `hub.resume_pending(user)` / `hub.resume_pending_tenant(tenant, user)` | `presence_of` is the trusted full server view (all devices/rooms; a resume-pending user reads `Away`), but user-only/cross-tenant: a same-named user in another tenant merges in. Under `require_tenant_scoped_principals` the user-only forms (`presence_of`, `is_online`, `resume_pending`) fail closed (`None`/`false`); the `*_tenant` forms address exactly one (tenant, user). `is_online`/`online_users` exclude `Offline` status. Snapshots carry the presence-event `seq` they were taken at. |
| `hub.drain_events(max)` / `hub.peek_events(max)` / `hub.pending_events()` / `hub.events_dropped()` | Take (or inspect) presence events oldest-first (0 = all). The queue is capped by `max_events`/`max_event_bytes`; overflow drops the oldest, counted in `events_dropped()`, and the `seq` gap tells delta consumers to re-snapshot. |

Room and event names are letters, digits, `_`, `-` plus `.` / `:`
separators (`chat:42`), at most 128 bytes, with no leading or trailing
separator and no consecutive separators (`acme::x`, `acme.:x` are
invalid, so a name cannot alias a namespace split on the first
separator) — see `valid_name`.

### Pub/sub topics

| Call | Meaning |
|---|---|
| `hub.subscribe(id, pattern, now_ms)` / `hub.unsubscribe(id, pattern)` | Manage a connection's patterns (bounded by `max_subscriptions_per_connection`; duplicates are `Ok(false)`). Subscribing requires a `subscribe:` scope whose pattern **covers** the requested one — a `chat.*.messages` grant cannot subscribe to `chat.#` or `#` and widen its view. `pattern_covers(grant, requested)` and `principal_can_join/subscribe/publish/send/broadcast` expose the same checks (malformed scopes and malformed room/user targets authorize nobody there either, exactly as at connect). |
| `hub.subscriptions(id)` | A connection's patterns. |
| `hub.subscribers(topic)` / `hub.subscriber_count(topic)` | Open connections matching a topic, each listed once however many patterns match. |
| `valid_topic(topic)` / `valid_pattern(pattern)` / `topic_matches(pattern, topic)` | Topic grammar and matching: `*` is one segment, trailing `#` is zero or more. |

### Sending

Every send validates the envelope (event/room/topic grammar, payload
cap), stamps a monotonic envelope id, fills `ts_ms` from the send time
when zero, enqueues into each target's outbox under the backpressure
policy, and returns the accounted `Delivery`.

Client-originated sends are authorized and sender-stamped by the hub:
`publish_from` (needs a `publish:` scope matching the topic),
`broadcast_room_except` with a real sender id (sender must be a room
member), `broadcast_except` with a real sender id (needs
`broadcast:*`), and `send_to_from` (needs a `send:` scope covering
the target user) all overwrite `from_connection` / `from_user` /
`ts_ms` from the verified principal, whatever the client sent. The
remaining paths (`send_to`, `send_to_user`, `broadcast`,
`broadcast_room`, `publish`) are **trusted server operations** —
never forward a raw client envelope through them. Client paths also
clear the envelope dimension they do not authorize (a DM/broadcast
carries no room/topic, a room message no topic, a publish no room),
so a client cannot enrol another room's or topic's resume-pending
members as replay recipients by setting those fields.

| Call | Targets |
|---|---|
| `hub.send_to(id, env, now_ms)` | One connection (trusted server send). |
| `hub.send_to_from(sender_id, target_id, env, now_ms)` | Client DM: `send:` scope checked against the target user **in the sender's tenant** (bare `send:<user>` or tenant-bound `send:<tenant>:<user>`; only an explicit `send:*` crosses tenants and strict tenant mode refuses `send:*` at connect; wildcard lookalikes like `send:acme:*` are malformed, and a tenant-bound grant naming another tenant is refused at connect as a dead grant), sender stamped. |
| `hub.send_to_user(user, env, now_ms)` | Every open connection of the user (trusted, user-only; refused when the user's live/resume audience spans more than one tenant and outright under `require_tenant_scoped_principals`; single-tenant replay is tenant-bound). |
| `hub.send_to_user_tenant(tenant, user, env, now_ms)` | Trusted DM to one user's connections in one tenant only (live plus tenant-bound resume replay; room/topic cleared). Empty tenant = untenanted principals only. |
| `hub.broadcast(env, now_ms)` / `hub.broadcast_except(exclude_id, env, now_ms)` | Every open connection, optionally except one (trusted, cross-tenant by design; refused across tenants under `require_tenant_scoped_principals`). A non-zero `exclude_id` is a client broadcast: `broadcast:*` scope required, sender stamped. |
| `hub.broadcast_tenant(tenant, env, now_ms)` / `hub.broadcast_tenant_except(tenant, exclude_id, env, now_ms)` | Trusted broadcast to one tenant only (live plus resume-pending, tenant-bound replay); room/topic cleared. |
| `hub.broadcast_room(room, env, now_ms)` / `hub.broadcast_room_except(room, exclude_id, env, now_ms)` | Room members; the envelope's room is set to the target. The except form is the chat pattern and requires the sender to be a member, with sender stamped. |
| `hub.publish(topic, env, now_ms)` | Every subscriber matching the topic (trusted server publish); the envelope's topic is set to the publish topic. |
| `hub.publish_from(id, topic, env, now_ms)` | Client publish: `publish:` scope checked against the topic, sender/timestamp stamped, activity clock refreshed. A subscribed sender also receives it. |

**Rate limiting.** Every client-originated operation (`join`,
`subscribe`, `set_status`, `touch`, and the client send paths) costs
one token from a per-connection bucket (`client_rate_per_sec`
sustained, `client_rate_burst` capacity), except client fan-out
(broadcast / room broadcast / publish), which costs one extra token
per 128 targets, capped at the burst capacity; excess operations are
refused with `rate limit exceeded` and counted in
`stats().rate_limited_total`. A ping flood therefore cannot buy
unbounded pong work or keep itself alive: refused `touch` calls do
not refresh the heartbeat clock. Trusted server sends are not rate
limited. Per-user device and per-connection room caps
(`max_connections_per_user`, `max_rooms_per_connection`) and a
hub-wide queued-byte budget (`global_outbox_max_bytes`, drops counted
in the `Delivery`) bound the remaining amplification.

**Tenant scopes.** The hub does not partition itself by tenant:
`Principal.tenant` alone denies nothing, so mint tenant-namespaced
scopes (`join:acme:*`, `subscribe:acme.#`, `publish:acme.#`,
`send:acme:<user>`). `principal_tenant_scopes_bound(p)` /
`principal_require_tenant_scopes(p)` validate that every scope is so
bound (`join:*`, `subscribe:#`, `send:*`, `broadcast:*` and
other-tenant prefixes are not; the tenant must be a single name
segment), and `Config.require_tenant_scoped_principals = true` makes
the hub enforce it at connect/resume, refusing untenanted principals
too. `max_connections_per_tenant` (0 = unlimited) caps concurrent
open connections per tenant so one tenant cannot fill the hub.
Trusted server broadcasts cross tenants by design — that is the
server speaking to everyone, never forward a client envelope
through them. With `require_tenant_scoped_principals = true` the
hub refuses `broadcast`/`broadcast_except(0, ...)` when the
audience (live plus resume-pending) spans more than one tenant, so
strict mode cannot be silently undone by the trusted path;
`hub.broadcast_tenant(tenant, env, now_ms)` /
`broadcast_tenant_except(tenant, exclude_id, env, now_ms)` reach
one tenant only, with tenant-bound replay, and
`hub.send_to_user_tenant(tenant, user, env, now_ms)` is the
tenant-bound form of the user DM: user names are not
tenant-qualified, so plain `send_to_user` is refused whenever the
named user's audience spans tenants (and outright in strict mode),
with tenant-bound replay otherwise. Use tenant rooms/topics,
`broadcast_tenant`, or `send_to_user_tenant` for tenant traffic. The connect-churn bucket
store evicts only fully-refilled buckets, so eviction can never
reset a principal's allowance; when no bucket is full a new
distinct principal is refused until refill instead.

**Duplicate suppression.** On client send paths a non-empty
`correlation_id` is the client's message id and must be unique per
(tenant, user) within the last 1024 accepted — a same-named user
in another tenant can neither burn nor probe for it; a retry after
a lost ack is refused instead of delivered twice. Mint a fresh id
per message.

**Reconnect/resume.** `hub.issue_resume_token(id, entropy, now_ms)`
mints a single-use resume token for a live connection from at least
16–1024 bytes of caller-supplied CSPRNG entropy with at least 8
 distinct byte values (only its SHA-256 digest
is stored; issuing rotates). On disconnect/expiry/cut-off the hub
snapshots rooms, subscriptions and undelivered envelopes, and keeps
a bounded replay log of what each user was targeted at — including
room/topic traffic and DMs that arrive while they are away. Within
`resume_grace_ms`, `hub.resume(principal, token, last_seen_id,
entropy, now_ms)` reconnects the same user+session (wrong principal,
revoked session, expired grace and reused tokens are all refused
with the one uniform `invalid resume token` error, and a token
matching a live snapshot is consumed on first presentation whatever
the outcome, so it cannot be probed against principals or retried;
the owner then falls back to a fresh connect),
restores only the rooms/subscriptions the new principal's scopes
still authorize (the tenant must also match the snapshot), replays
only room/topic envelopes the new scopes still authorize, caps the
replay placed in the outbox by the outbox and hub-wide byte budgets
(oldest trimmed, signalled via `resync_required`), and returns the
missed envelopes deduplicated and
ordered in the new outbox for ack-tracked redelivery, plus the
rotated token. If the gap exceeded the replay caps,
`resync_required` is set and the replay must not be trusted as
complete. During the grace window the user reads `Away` instead of
flapping offline/online. `disconnect_user` and `revoke_session`
purge resume snapshots, so logout/revocation cannot be undone by a
token. Rooms auto-created by `join` are garbage-collected when their
last member leaves (explicitly created rooms persist), so room-name
churn cannot exhaust `max_rooms`.

### Outbox, heartbeat, stats

| Call | Meaning |
|---|---|
| `hub.drain(id, max, now_ms)` / `hub.peek(id, max)` | Take (or inspect) up to `max` queued envelopes FIFO, 0 = all. `drain` is destructive (at-most-once if the write then fails); prefer the ack path. |
| `hub.take_for_delivery(id, max, now_ms)` / `hub.ack(id, envelope_id, now_ms)` / `hub.ack_through(id, envelope_id, now_ms)` / `hub.nack(id, envelope_id, now_ms)` / `hub.requeue_inflight(id, now_ms)` | Ack-tracked delivery: envelopes move into a bounded inflight window (`inflight_max_messages`) and leave hub memory only on ack. Queued + inflight together count against the outbox message/byte caps, so `nack`/`requeue_inflight` (failed writes back to the head of the outbox, in order) can never push the outbox past its caps; unacked envelopes ride the resume snapshot on disconnect. Forged/duplicate acks are refused. `inflight_len`/`inflight_bytes` inspect the window. `hub.last_envelope_id()` bounds any client cursor. |

**Ack/drain rate limiting.** Successful ack/`ack_through`/drain/take
work is self-limiting (it only retires or moves queued envelopes
forward) and is never charged or gated, so transport throughput is
not throttled and forged acks cannot block the legitimate ack by
draining the bucket. The unbounded shapes are charged to a separate
per-connection bucket at the client rate: forged/duplicate/stale
acks, empty drain/take polls, and every `nack`/`requeue_inflight`
(take/nack cycling; those backward moves stay gated when the bucket
is empty — retry after refill, the envelope stays inflight).
`ack_through` also refuses a cursor above `hub.last_envelope_id()`
in-hub (charged, nothing cleared), so a spoofed or
previous-incarnation cursor can never clear the whole window.
| `hub.outbox_len(id)` / `hub.outbox_bytes(id)` / `hub.clear_outbox(id)` | Outbox depth, encoded bytes, discard. |
| `hub.due_pings(now_ms)` / `hub.mark_ping_sent(id, now_ms)` | Heartbeat scheduling. |
| `hub.heartbeat_deadline(id)` / `hub.sweep(now_ms) -> Vec<u64>` | Expiry instant; expire silent connections — and principal-expired or revoked ones regardless of heartbeat — and return their ids. |
| `hub.stats() -> HubStats` | Connection/room counts, lifetime sends/queued/dropped/coalesced/disconnected/expired totals, plus events dropped, rate-limited, acked, resumed and revoked-pruned counters, pending events, live queued bytes, and revoked/resume store sizes. |
| `hub.prune_closed(now_ms)` | Forget hub-closed slow-consumer records older than the heartbeat timeout (also run by `sweep`). Closed records count against `max_connections` until pruned or disconnected, so cut-off churn is bounded. |

### Envelope codec

`envelope(event, payload)`, `envelope_in_room(event, room, payload)`,
`envelope_on_topic(event, topic, payload)` and
`envelope_with_correlation(env, id)` build envelopes.
`encode_envelope(env)` produces the version-1 JSON wire form and
`envelope_size(env)` its byte length (the unit outbox byte caps count):

```json
{"v":1,"id":7,"event":"chat.message","room":"chat:42","topic":"","from":3,"user":"ana","payload":"halo","ts":123456,"corr":"corr-1"}
```

`decode_envelope(text)` is strict: unknown or duplicate keys, a wrong
version, trailing bytes, malformed escapes, unpaired surrogates,
control characters and invalid event/room/topic values all fail with
an error string instead of yielding a partial envelope. String escapes
including `\uXXXX` surrogate pairs round-trip, as do unicode payloads.

### Configuration

`default_config()` returns: 10,000 max connections, 1,000 max rooms,
unlimited default room capacity, 100 subscriptions per connection,
64 KiB max payload, outbox caps of 256 messages / 256 KiB,
30 s heartbeat interval, 90 s heartbeat timeout, `.DropOldest` policy,
4,096 presence events / 1 MiB, 32 connections per user, 64 rooms per
connection, a 60/s + 120-burst client rate limit, a 64 MiB global
outbox budget, a 256-message inflight window, a 512-message / 1 MiB
replay log, a 120 s resume grace window, revoked-session memory
of 24 h / 100,000 entries, a 10/s + 20-burst per-(tenant,user)
connect-churn rate, no per-tenant connection cap, and tenant-scope
enforcement off. Zero selects the default for every field
except `max_connections` / `max_rooms` / `default_room_capacity` /
`max_connections_per_tenant` (unlimited); absurd values are clamped
to ceilings so a fat-fingered
config cannot become a memory-exhaustion switch. Envelopes carry an
optional `stream_id` (`envelope_with_stream`): `CoalesceLatest` only
coalesces within the same event/room/topic/sender/stream, so two
server sources must set distinct stream ids.
`policy_name` / `parse_policy` and `status_name` / `parse_status`
convert the enums to and from their wire names (`drop_oldest`,
`coalesce_latest`, `online`, …).

## WebSocket codec (RFC 6455)

`ws.blood` is the wire layer a WebSocket transport plugs into the hub.
Decoding is fail-closed and streaming-friendly: `ws_decode_frame`
returns a `WsDecoded` whose `status` is `"ok"`, `"incomplete"` (feed
more bytes; nothing consumed) or `"error"` (protocol violation; close
the connection). On `"ok"`, `consumed` is the frame's byte length, so a
caller buffering a stream keeps the remainder for the next call.

| Call | Meaning |
|---|---|
| `ws_encode_frame(fin, opcode, payload, mask_key)` | One frame. Empty `mask_key` sends unmasked (server side); a 4-byte key masks (client side). Unknown opcodes, fragmented control frames and control payloads over 125 bytes are refused. |
| `ws_encode_text(text)` / `ws_encode_text_masked(text, key)` | Final text frame, server / client form. |
| `ws_encode_binary(payload)` / `ws_encode_binary_masked(payload, key)` | Final binary frame, server / client form. |
| `ws_encode_ping(payload)` / `ws_encode_pong(payload)` / `ws_pong_for(ping_frame)` | Control frames; the pong answering a ping carries the same payload. |
| `ws_encode_close(code, reason)` / `ws_encode_close_masked(code, reason, key)` / `ws_close_payload(code, reason)` | Close frame/payload with validated code (1000–1014 except 1004/1005/1006, plus 3000–4999) and a reason of at most 123 bytes. |
| `ws_parse_close(payload) -> Result<WsClose, str>` | Empty payload reads as code 1005 (no status); a 1-byte payload, a reserved code or a non-UTF-8 reason fails. |
| `ws_decode_frame(data, max_payload, mask_mode)` | Decode one frame. `max_payload` 0 selects the 1 MiB default; a declared length above the cap errors from the header alone. `mask_mode` is `WS_MASK_ANY`, `WS_MASK_REQUIRE` or `WS_MASK_FORBID`. |
| `ws_decode_client_frame(data, max_payload)` | Server side: client frames must be masked. |
| `ws_decode_server_frame(data, max_payload)` | Client side: server frames must not be masked. |
| `ws_frame_text(frame)` | Validated UTF-8 of a complete text frame. |
| `ws_apply_mask(payload, mask_key)` | Masking XOR, its own inverse. |
| `ws_opcode_name(opcode)` / `ws_is_control(opcode)` / `ws_valid_close_code(code)` | Opcode and close-code classification. Opcodes: `WS_OP_CONTINUATION` 0, `WS_OP_TEXT` 1, `WS_OP_BINARY` 2, `WS_OP_CLOSE` 8, `WS_OP_PING` 9, `WS_OP_PONG` 10. |

Rejected on decode, never partially yielded: RSV bits set, unknown
opcodes, fragmented or oversized control frames, non-minimal length
encodings (a 126-form length under 126, a 127-form length under
65536), a 64-bit length with the high bit set, payloads above the
cap, and masking that violates the selected mode. All three length
tiers (125 / 126–65535 / 65536+) encode and decode.

### Fragmentation

`WsReassembler.new(max_message_bytes)` (0 = 1 MiB) joins fragmented
messages: `push_at(frame, now_ms)` returns `Ok(Some(message))` for a complete
data message and for each control frame — control frames interleaved
inside a fragmented message pass straight through — `Ok(None)` while a
fragment is incomplete, and `Err` on a continuation without a start, a
new data frame mid-fragment, a message over the byte cap, an invalid
close payload, or a completed text message that is not valid UTF-8
(validated on the joined message, so a multi-byte character may
straddle fragments). `in_fragment()` reports partial state. A
`WsMessage` carries `opcode`, raw `payload`, and validated `text` for
text messages.

Frames are re-validated in the reassembler, not trusted: a hand-built
`WsFrame` with an unknown opcode, a fragmented or oversized control
frame, or a bad close payload is refused exactly as the wire decoder
would refuse it. `WsReassembler.new_limited(max_bytes, max_fragments,
fragment_timeout_ms)` adds a fragment-count cap (default 1024, so a
1-byte-fragment slowloris dies early) and a deadline enforced by
`push_at(frame, now_ms)`. Any error poisons the reassembler and drops
buffered payload; further pushes fail until `reset()`, so a message
can never be assembled across a protocol violation.
Clockless `push(frame)` (and `push_at(frame, 0)`) fails closed on
fragmented messages while a deadline is configured — it cannot
enforce the deadline, and mixing it with `push_at` was a bypass;
single-frame messages and control frames still pass, and an
explicit zero deadline (`new_limited(..., 0)`) keeps clockless
fragmentation available. `ws_mask_key_from_entropy(entropy)` derives a client masking key from
at least 16 bytes of caller CSPRNG entropy — draw fresh entropy per
frame, never reuse or hard-code a key. `WsReassembler.new` defaults
to a 30 s fragment deadline (enforced by `push_at`; clockless
`push` refuses fragmented messages), interleaved control frames inside one fragmented message are
capped at 128, consecutive ping/pong frames with no data frame
between them are capped at 128 (close always accepted), and caller
caps are clamped to hard ceilings (16 MiB
message/frame payload, 65,536 fragments) whatever is requested.
`ws_max_frame_bytes(max_payload)` is the receive-buffer bound to
enforce before decoding. Extensions are never negotiated: a
`permessage-deflate` offer is ignored, the 101 carries no extension
header, and RSV-bit (compressed) frames are refused — do not add a
decompressor without a decompressed-size cap at or below the
reassembler cap.

### Opening handshake

| Call | Meaning |
|---|---|
| `ws_check_upgrade_request(headers, allowed_origins, allowed_hosts) -> Result<WsUpgrade, str>` | Validate a client's request head fail-closed and return the parsed `WsUpgrade` (path, host, origin, key, offered subprotocols): 16 KiB / 64-header caps, no control characters or bare CR (every CR must be part of CRLF), a blank-line-terminated head, exact `GET <path> HTTP/1.1` (no HTAB, dot-segment or percent-encoded-separator/dot path), no obs-fold or duplicate critical headers, no body-framing headers (nonzero/duplicate `Content-Length`, any `Transfer-Encoding`/`Expect`; a single canonical `Content-Length: 0` is accepted), required valid `Host` (allowlisted when `allowed_hosts` is non-empty; empty accepts any valid Host), `Upgrade: websocket`, `Connection: Upgrade`, version 13, a well-formed key, token subprotocols — and the Origin check below. |
| `ws_check_upgrade_request_strict(headers, allowed_origins, allowed_hosts)` | Fail-closed variant: an empty `allowed_hosts` is refused instead of accepting any Host (DNS-rebinding / virtual-host confusion). Prefer it whenever the hub is reachable under more than one name. |
| `ws_origin_allowed(origin, allowed)` / `ws_valid_origin(origin)` / `ws_valid_host(host)` | Exact Origin allowlist matching after normalization (lowercased scheme/host, default port stripped); subdomains, other schemes/ports, `null` and path-bearing origins never match. |
| `ws_accept_key(client_key)` | `base64(SHA-1(key + GUID))`; the RFC 6455 example key `dGhlIHNhbXBsZSBub25jZQ==` yields `s3pPLMBiTxaQ9kYGzzhZRbK+xOo=`. |
| `ws_valid_client_key(key)` | Base64 for exactly 16 bytes. |
| `ws_select_subprotocol(offered, supported)` | The server's most preferred subprotocol the client actually offered, or `None`. |
| `ws_handshake_response_selected(upgrade, subprotocol)` | The `101` response head, refusing a subprotocol the client never offered. |
| `ws_handshake_response(client_key, subprotocol)` | The `101 Switching Protocols` response head; the subprotocol must be an RFC 7230 token (`:` and separators refused). |

**Origin policy (CSWSH defense).** When auth rides on cookies, a
malicious site can otherwise open a WebSocket as the victim.
`ws_check_upgrade_request` therefore takes an Origin allowlist:
non-empty (browser deployment) means `Origin` is required and must
exactly match an entry (`https://app.example.com`); empty
(non-browser deployment) means a request carrying an `Origin` header
is refused, so a browser can never silently ride cookie auth into a
hub that forgot to configure its allowlist. Refusals happen before
any `101` is written; the caller then authenticates the request and
connects the verified `Principal`.

## Server-Sent Events codec

`sse.blood` is the one-way server→client transport: take envelopes
from an outbox, `sse_encode_envelope` each one, write the block.
The SSE `id:` is the envelope id, so a reconnecting client's
`Last-Event-ID` header maps directly onto `Hub.resume`'s
`last_seen_id`.

| Call | Meaning |
|---|---|
| `sse_encode(event, id, data)` / `sse_encode_envelope(env)` | One SSE block. Event names must pass `valid_name`, ids must be plain tokens, and data is split into one `data:` line per payload line — a payload containing `\n\ndata: forged` cannot inject a second event. |
| `sse_parse_envelope(sse_event)` | Decode back to an envelope, refusing an SSE id/event that disagrees with the envelope inside. |
| `SseParser.new(max_event_bytes)` / `parser.push_at(chunk, now_ms)` / `parser.reset()` | Incremental parser for arbitrary chunk splits; the partial block is byte-capped and deadline-capped (30 s default): drip bytes do not extend the deadline, a late terminator does not resurrect an expired partial, and overflow/expiry poisons the parser until reset. Clockless `push(chunk)` passes complete blocks but fails closed on partials while a deadline is configured; `SseParser.new_limited(max, timeout_ms)` sets the deadline (0 = explicitly none, clamped to 1 h); the byte cap is clamped to `SSE_MAX_EVENT_BYTES` (64 MiB, 0 = 1 MiB default) and `parser.event_cap_bytes()` reports the effective cap. Schedule a timer at `parser.partial_deadline_ms()` and call `parser.expire_partial(now_ms)` to reap a peer holding a partial block. Silence is bounded separately by an idle deadline (90 s default; it applies whether the buffer is empty or holding a partial block, and the earlier of the idle/partial deadlines reaps; `SseParser.new_full(max, partial_ms, idle_ms)` sets it, 0 = explicitly none, clamped to 1 h, `parser.idle_limit_ms()` reports it): heartbeat comments count as activity, empty chunks and expiry checks do not move it, a late chunk does not resurrect the stream, and clockless chunks fail closed once activity is clock-stamped. The first presented clock (chunk, empty tick, or `expire_idle` check) arms the idle clock, so a peer silent from connect is bounded once the transport presents the connect time. Schedule a timer at `parser.idle_deadline_ms()` and call `parser.expire_idle(now_ms)` to reap a silent peer. Comments, `retry:` and unknown fields follow the spec. |
| `sse_heartbeat()` / `sse_comment(text)` / `sse_retry(ms)` | Comment heartbeat, sanitized comment (control characters refused), reconnection-delay hint (capped). |
| `sse_check_request_head(head, allowed_origins, allowed_hosts)` / `sse_check_request_head_strict(...)` | Validate the SSE request head fail-closed (WS-handshake parity): 16 KiB / 64-header caps, no bare CR, a blank-line-terminated head, exact `GET <path> HTTP/1.1` (no HTAB, dot-segment or percent-encoded-separator/dot path), no obs-fold/trailing data/ambiguous path, no duplicate `Host`/`Origin`/`Cookie`/`Authorization`/`Last-Event-ID`/`Connection`/`Content-Length`, no body-framing headers (nonzero `Content-Length`, any `Transfer-Encoding`/`Expect`), `Upgrade` and a `Connection: Upgrade` token refused, required valid `Host` (strict refuses an empty allowlist), Origin policy as below, canonical `Last-Event-ID` parsed into the returned `SseRequest`. Bound the cursor against `hub.last_envelope_id()` before trusting it, or use the bounded forms below. |
| `sse_check_request_head_bounded(head, allowed_origins, allowed_hosts, hub.last_envelope_id())` / `sse_check_request_head_strict_bounded(...)` | As above, plus a `Last-Event-ID` ahead of issued envelope ids is refused, so the bound cannot be forgotten between validation and resume/ack use. |
| `sse_response_headers(origin, allowed_origins)` | The `200 text/event-stream` head under the same Origin policy as the WebSocket handshake: an allowlist requires an exact Origin match (echoed in `Access-Control-Allow-Origin`, never `*`); wildcard allowlist entries (`*`, `https://*.example.com`) are invalid and refused fail-closed, never match-all; no allowlist refuses any Origin. |
| `sse_last_event_id(headers)` | Strict `Last-Event-ID` extraction: absent reads 0; duplicate/malformed/non-numeric, obs-folded, whitespace-before-colon, leading-zero and control-character shapes are errors, never a silent replay-everything reset; only the head is scanned (a cursor in the body is not a header). |
| `sse_last_event_id_bounded(headers, hub.last_envelope_id())` | As above, plus a cursor ahead of every issued envelope id (spoofed or previous-incarnation) is refused — never feed an unvalidated cursor to `ack_through` or resume. `Hub.resume` itself treats a future cursor as resync-from-buffer rather than silently skipping replay. |

Authenticate the SSE request in the auth layer and connect the
verified `Principal` before streaming. `EventSource` cannot set
`Authorization` headers, so use cookie auth plus the Origin check,
or a header-capable fetch client with a short-lived token; never put
a long-lived token in the URL query string.

## Socket transport (TCP/WebSocket, loopback)

`transport.blood` runs the hub on real sockets. It binds **loopback
only** (`127.0.0.1`, `localhost` or `::1`; port `0` = ephemeral,
read back with `TransportServer.port()`): this package performs no
TLS and the handshake carries a bearer credential, so a wildcard or
public bind is refused fail-closed instead of exposing that
credential in plaintext — terminate TLS in a proxy in front of the
loopback listener for remote clients. There is no unauthenticated
mode: `TransportServer.bind(cfg, hub, credentials)` requires at
least one `transport_credential(token, principal)` (only the
token's SHA-256 digest is kept), a handshake must present exactly
one `Authorization: Bearer <token>` header, and only that
credential's verified `Principal` is connected. Origin/Host checks
are the strict codec form (an empty `allowed_hosts` is refused at
bind time).

```blood
let cfg = transport_default_config()   // 127.0.0.1:0, strict hosts
cfg.allowed_origins = ["https://app.example.com"]
let creds = Vec.new<TransportCredential>()
creds.push(transport_credential(
    "ana-token-from-your-secret-store",
    principal_with_scopes(
        principal("ana", "sess-ana"),
        ["join:chat:42", "subscribe:chat.#", "publish:chat.#"],
    ),
).ok() ?? TransportCredential {
    token_hash: "", principal: principal("", ""),
})
let server = TransportServer.bind(cfg, Hub.new(), creds)  // Result
// Drive it: poll_once(timeout_ms, now_ms) services ready sockets,
// reaps handshake/idle deadlines, sweeps hub heartbeat expiry, sends
// due pings and flushes outboxes. serve_for(duration_ms) is the
// wall-clock convenience loop. publish()/broadcast_room() are the
// trusted server sends; both flush to sockets immediately.
```

Client protocol: after the `101`, the server sends a
`transport.ready` envelope (payload = hub connection id). Clients
send envelope JSON as masked text frames: control events
`transport.join` / `transport.subscribe` / `transport.leave` /
`transport.unsubscribe` (payload = room/pattern, answered by
`transport.joined` etc. or a bounded `transport.error`), room
traffic as an envelope with `room` set (routed through
`broadcast_room_except`: membership required, sender hub-stamped),
and topic traffic with `topic` set (through `publish_from`: publish
scope required, sender hub-stamped). `ws_client_connect_loopback`
plus `WsClient.send_envelope` / `recv_text` / `close` is the
matching real-socket client (caller supplies >= 16 bytes of CSPRNG
entropy for the handshake key and per-frame mask keys).

Backpressure is fail-closed at the socket layer too: handshake head,
inbound frame buffer, reassembled message, per-connection unsent
outbound bytes (`max_outbound_bytes`), connection count, accepts and
messages per poll round, and handshake/idle deadlines are all
capped (zero in `TransportConfig` selects the default, oversized
values clamp to ceilings). An envelope is only taken from a hub
outbox when its whole frame fits the connection's remaining
outbound cap; a slow consumer that crosses the cap — or one a hub
`Delivery` lists in `disconnected` — has its socket closed and is
counted in `TransportStats` (`backpressure_closes`,
`refused_over_capacity`, `deadline_closes`, `protocol_errors`,
`auth_refused`, …). Bytes are never silently dropped to make room,
and a partial write keeps its remainder until the socket is
writable again. Live loopback tests (including a raw-socket
adversarial peer: no/wrong/duplicate auth, evil/missing Origin,
unmasked frames, oversized heads) prove this against real sockets;
see `transport_tests.blood` and `cd examples && blood run --
transport`.

## Putting it together

With `transport.blood` (above) that loop is provided. Writing your
own around the hub looks like this: validate the
upgrade with `ws_check_upgrade_request(head, ["https://app.example.com"], ["api.example.com"])`
(Origin allowlist first, before any `101`), authenticate the request
(cookie/Bearer from the raw head) in your auth layer, answer with
`ws_handshake_response_selected`, and `hub.connect` the resulting
verified `Principal` with tenant-scoped scopes and the credential's
expiry. Then per socket buffer bytes and loop
`ws_decode_client_frame`, feeding frames to a `WsReassembler`;
complete text messages go through `decode_envelope` into the
authorized client paths only — `hub.join` / `hub.subscribe` /
`hub.broadcast_room_except` / `hub.publish_from` / `hub.send_to_from`
— which check scopes/membership and stamp the sender, so a forged
`from_user` in the client envelope is overwritten. Ping frames get
`ws_pong_for`, and any inbound frame calls `hub.touch`. On logout or
token compromise call `hub.revoke_session`. On a timer, send `ws_encode_ping` to `hub.due_pings`,
close the transports `hub.sweep` expires, and after every send drain
each touched outbox with `ws_encode_text(encode_envelope(env))`,
closing any connection a `Delivery` lists in `disconnected` — or,
for at-least-once delivery, `hub.take_for_delivery` each outbox, write,
then `hub.ack(id, envelope_id, now_ms)` (and `hub.nack` on write
failure). Issue each client a
resume token (`hub.issue_resume_token` with fresh CSPRNG entropy) so a
dropped transport can `hub.resume` with its last seen envelope id and
receive exactly what it missed; over SSE the same cursor arrives as
`Last-Event-ID` (validated with `sse_last_event_id_bounded` against
`hub.last_envelope_id()`). Presence events from `hub.drain_events`
broadcast to the affected rooms in `presence_event_for_client` form,
using room-scoped `hub.presence(room)` snapshots;
a `seq` gap in the event stream means re-snapshot instead of applying
deltas.

## Example

```bash
cd examples && blood run
```

Two users join a room, one subscribes to a topic, a room broadcast and
a topic publish are delivered and accounted, the first envelope rides
a masked client WebSocket frame and decodes back, the RFC 6455 accept
key is computed, and a silent connection expires on sweep:

```text
room delivery targeted=1 queued=1 dropped=0
topic delivery targeted=1 queued=1
presence in chat:42 = 2 users
budi outbox drained=2
ws frame status=ok consumed=140 of 140 bytes
round-trip event=chat.message room=chat:42 payload=halo semua
sse bytes=166
sse head path=/events host=api.example.com cursor=1
accept=s3pPLMBiTxaQ9kYGzzhZRbK+xOo=
expired=1 remaining=1 presence=1
stats sends=2 queued=2 dropped=0 expired=1
```

## Development

```bash
blood check
blood test --release    # 168 tests
cd examples && blood run     # example above
cd examples && blood run -- transport   # live loopback socket demo
cd examples && blood run --release -- bench   # 10k-connection benchmark
```

The transport tests run a real loopback TCP/WebSocket server and
clients (room + topic delivery with forged-sender stamping,
default-denied unauthorized client, raw-socket adversarial
handshakes/frames, slow-consumer backpressure close at the outbound
cap, over-capacity refusal and handshake-deadline reaping) plus bind
refusals (public bind, empty credentials, empty Host allowlist,
duplicate/short tokens). The core tests cover principal/scope authorization (default-deny,
tenant isolation, subscribe-cannot-widen, forged-sender stamping,
expiry and session revocation), connection ids and limits, room
create/join/leave/capacity/close, presence aggregation across devices
and status ranking, broadcast and room fan-out with sender exclusion,
multi-device user delivery, the topic-pattern matching table,
subscription limits and dedup, publish sender stamping, envelope JSON
round-trips (escapes, unicode, surrogate pairs) and strict-decode
refusals, all four backpressure policies under message and byte caps,
heartbeat due-pings/touch/deadline/sweep expiry, config normalization
and stats accounting. The codec tests check the RFC 6455 masked and
unmasked "Hello" frames and accept-key vector byte for byte, all
length tiers, incomplete-frame handling, streaming remainders, mask
modes, fail-closed protocol violations, ping/pong/close handling and
close-code validity, fragmentation reassembly with interleaved control
frames and UTF-8 straddling fragments, and upgrade-request validation
including the Origin allowlist (CSWSH), duplicate-header, request-line,
Host, size-cap and subprotocol-offer refusals. The hardening tests add
negative coverage for every limit above: event-queue count/byte caps
with seq gaps, closed-record and room churn bounds, rate-limit floods
(including ping floods) and refill, ack-window exhaustion, forged
acks and nack redelivery, coalesce stream separation, the global
outbox budget, duplicate correlation ids, presence room-scoping and
offline semantics, resume replay-once with wrong-principal/expired/
revoked/reused-token refusals and resync signalling, revoked-session
TTL pruning and cap eviction, disconnect-reason injection, reassembler
hand-built-frame refusal, poisoning, fragment caps and deadlines,
mask-key entropy requirements, and SSE injection, parser caps, Origin
policy and Last-Event-ID strictness. The scaling tests cover topic-trie
matching under unsubscribe/disconnect churn, monotonic-clock clamping
(backdated touch/connect/sweep/send), index consistency and
queued-byte accounting under churn, revoked-index eviction, multi-user
resume replay through the resume topic index, and a 1,200-connection
smoke; the 10,000-connection benchmark lives in `examples/`. The
differential security tests cover client room/topic spoofing into
resume replay, resume tenant/scope-downgrade withholding, offline
presence invisibility, resume outbox caps, duplicate
Cookie/Authorization handshake headers, ambiguous request paths
(including dot-segment/encoded-separator forms) and per-tenant
correlation-id duplicate suppression,
consecutive-separator names, Disconnect-policy cut-off under a full
global budget, past-grace presence, correlation-id burning by invalid
publishes, normalized SSE Origin echo, and fan-out rate cost. The r3
differential tests add resume-token oracle resistance (uniform error,
consume-on-presentation), presence connection-id hiding,
nack/requeue cap invariance, forged-ack/empty-drain/nack-cycle rate
bounds, connect-churn and per-tenant fairness, tenant-scope helper
and hub enforcement, future-cursor resync, strict Host allowlisting,
fragmentation control-flood/deadline/cap ceilings, compression-offer
non-negotiation, and Last-Event-ID spoof shapes.

Requires Blood 0.0.29+. Blood is pre-alpha; APIs may change with the language.

## License

MIT. See [LICENSE](LICENSE).
