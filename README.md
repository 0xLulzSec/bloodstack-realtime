# bloodstack-realtime

A realtime rooms / presence / pub-sub core with heartbeat, bounded
per-connection outboxes and four backpressure policies, default-deny
principal/scope authorization, plus an RFC 6455 WebSocket frame codec
with a fail-closed, Origin-allowlisted opening handshake — in **pure
Blood Lang**, with no FFI and no dependencies.

The core is **transport-agnostic**: the `Hub` owns connection, room,
presence and subscription state and a bounded outbound queue per
connection, and performs no I/O. The caller owns sockets (or any other
transport), feeds inbound events in, drains each connection's outbox
to write to the wire, and uses the bundled WebSocket codec to turn
envelopes into frames and back. The same hub works unchanged behind
WebSocket, raw TCP, an in-process channel or a test harness.

Time is explicit: every operation that needs it takes `now_ms`
(milliseconds, any epoch the caller chooses), so heartbeat, presence
expiry and tests are fully deterministic with no clock dependency.

## Install

Vendor the package and add it as a path dependency in `package.blood`, or:

```bash
blood pkg add github:0xLulzSec/bloodstack-realtime@v0.1.0 --name bloodstack_realtime
```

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
    for env in hub.drain(budi, 0) {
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
  ranking, plus a presence-event queue (`connected`, `room_joined`,
  `status_changed`, `expired`, `slow_consumer`, …) the caller drains
  to fan out or log.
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
| `.CoalesceLatest` | Replace a queued envelope with the same event/room/topic/sender in place; drop when there is none | Typing indicators, presence, cursor positions |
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

## API

### Hub lifecycle and connections

| Call | Meaning |
|---|---|
| `Hub.new()` / `Hub.with_config(cfg)` | Hub with defaults, or with a `Config` (zero selects the default except `max_connections` / `max_rooms` / `default_room_capacity`, where zero is unlimited; timeout is raised to at least the interval). `hub.config()` returns the effective config. |
| `hub.connect(principal, now_ms) -> Result<u64, str>` | Register a connection for a verified `Principal` (build with `principal(user, session_id)`, `principal_in_tenant`, `principal_with_scopes`, `principal_grant`, `principal_expiring`); returns its id. Refuses invalid/expired principals, revoked sessions, malformed scopes and connections past `max_connections`. There is no connect-by-user-string. |
| `hub.revoke_session(session_id, now_ms) -> u64` / `hub.is_revoked(session_id)` | Revoke a token/session: live connections using it are cut and reconnecting with it is refused. Returns connections cut. |
| `hub.disconnect_user(user, now_ms, reason) -> u64` | Cut every device of a user without revoking sessions. |
| `hub.disconnect(id, now_ms, reason) -> bool` | Forget a connection: an open one leaves its rooms and emits `room_left` + `disconnected`; a hub-closed slow consumer is simply forgotten. |
| `hub.connection(id)` / `hub.connections()` / `hub.all_connections()` | Snapshots (`Connection`): user, status, timestamps, rooms, subscriptions, outbox depth/bytes, closed flag and reason. `connections()` is open only. |
| `hub.is_connected(id)` / `hub.connection_count()` / `hub.user_connections(user)` | Liveness and multi-device lookup. |
| `hub.set_status(id, status, now_ms)` | Set presence status; `Ok(true)` when it changed (and a `status_changed` event was emitted). |
| `hub.touch(id, now_ms) -> bool` | Record inbound activity: refreshes presence and the ping clock. |

### Rooms and presence

| Call | Meaning |
|---|---|
| `hub.create_room(name, capacity, now_ms)` | Create explicitly (capacity 0 = config default); `Ok(false)` if it exists. |
| `hub.close_room(name, now_ms) -> bool` | Evict every member and remove the room. |
| `hub.join(id, room, now_ms)` | Join, auto-creating the room; requires a `join:` scope covering the room (checked before the room is created). `Ok(false)` if already a member, `Err` when unauthorized, expired/revoked, or full. |
| `hub.leave(id, room, now_ms)` / `hub.leave_all(id, now_ms)` | Leave one room / every room. |
| `hub.room(name)` / `hub.rooms()` / `hub.room_count()` | Room snapshots with capacity, creation time and members. |
| `hub.room_members(name)` / `hub.room_member_count(name)` / `hub.connection_rooms(id)` / `hub.is_member(id, room)` | Membership inspection. |
| `hub.presence(room) -> Vec<Presence>` | Aggregated presence of every user in the room. |
| `hub.presence_of(user)` / `hub.online_users(room)` / `hub.is_online(user)` | Per-user presence across devices. |
| `hub.drain_events(max)` / `hub.pending_events()` | Take presence events oldest-first (0 = all). |

Room and event names are letters, digits, `_`, `-` plus `.` / `:`
separators (`chat:42`), at most 128 bytes, with no leading or trailing
separator — see `valid_name`.

### Pub/sub topics

| Call | Meaning |
|---|---|
| `hub.subscribe(id, pattern, now_ms)` / `hub.unsubscribe(id, pattern)` | Manage a connection's patterns (bounded by `max_subscriptions_per_connection`; duplicates are `Ok(false)`). Subscribing requires a `subscribe:` scope whose pattern **covers** the requested one — a `chat.*.messages` grant cannot subscribe to `chat.#` or `#` and widen its view. `pattern_covers(grant, requested)` and `principal_can_join/subscribe/publish/send/broadcast` expose the same checks. |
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
never forward a raw client envelope through them.

| Call | Targets |
|---|---|
| `hub.send_to(id, env, now_ms)` | One connection (trusted server send). |
| `hub.send_to_from(sender_id, target_id, env, now_ms)` | Client DM: `send:` scope checked, sender stamped. |
| `hub.send_to_user(user, env, now_ms)` | Every open connection of the user. |
| `hub.broadcast(env, now_ms)` / `hub.broadcast_except(exclude_id, env, now_ms)` | Every open connection, optionally except one. A non-zero `exclude_id` is a client broadcast: `broadcast:*` scope required, sender stamped. |
| `hub.broadcast_room(room, env, now_ms)` / `hub.broadcast_room_except(room, exclude_id, env, now_ms)` | Room members; the envelope's room is set to the target. The except form is the chat pattern and requires the sender to be a member, with sender stamped. |
| `hub.publish(topic, env, now_ms)` | Every subscriber matching the topic (trusted server publish); the envelope's topic is set to the publish topic. |
| `hub.publish_from(id, topic, env, now_ms)` | Client publish: `publish:` scope checked against the topic, sender/timestamp stamped, activity clock refreshed. A subscribed sender also receives it. |

### Outbox, heartbeat, stats

| Call | Meaning |
|---|---|
| `hub.drain(id, max)` / `hub.peek(id, max)` | Take (or inspect) up to `max` queued envelopes FIFO, 0 = all. |
| `hub.outbox_len(id)` / `hub.outbox_bytes(id)` / `hub.clear_outbox(id)` | Outbox depth, encoded bytes, discard. |
| `hub.due_pings(now_ms)` / `hub.mark_ping_sent(id, now_ms)` | Heartbeat scheduling. |
| `hub.heartbeat_deadline(id)` / `hub.sweep(now_ms) -> Vec<u64>` | Expiry instant; expire silent connections — and principal-expired or revoked ones regardless of heartbeat — and return their ids. |
| `hub.stats() -> HubStats` | Connection/room counts and lifetime sends, queued, dropped, coalesced, disconnected and expired totals. |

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
30 s heartbeat interval, 90 s heartbeat timeout, `.DropOldest` policy.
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
messages: `push(frame)` returns `Ok(Some(message))` for a complete
data message and for each control frame — control frames interleaved
inside a fragmented message pass straight through — `Ok(None)` while a
fragment is incomplete, and `Err` on a continuation without a start, a
new data frame mid-fragment, a message over the byte cap, an invalid
close payload, or a completed text message that is not valid UTF-8
(validated on the joined message, so a multi-byte character may
straddle fragments). `in_fragment()` reports partial state. A
`WsMessage` carries `opcode`, raw `payload`, and validated `text` for
text messages.

### Opening handshake

| Call | Meaning |
|---|---|
| `ws_check_upgrade_request(headers, allowed_origins, allowed_hosts) -> Result<WsUpgrade, str>` | Validate a client's request head fail-closed and return the parsed `WsUpgrade` (path, host, origin, key, offered subprotocols): 16 KiB / 64-header caps, no control characters, exact `GET <path> HTTP/1.1`, no obs-fold or duplicate critical headers, required valid `Host` (allowlisted when `allowed_hosts` is non-empty), `Upgrade: websocket`, `Connection: Upgrade`, version 13, a well-formed key, token subprotocols — and the Origin check below. |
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

## Putting it together

A WebSocket server loop around the hub looks like this: validate the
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
closing any connection a `Delivery` lists in `disconnected`. Presence
events from `hub.drain_events` broadcast to the affected rooms.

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
accept=s3pPLMBiTxaQ9kYGzzhZRbK+xOo=
expired=1 remaining=1 presence=1
stats sends=2 queued=2 dropped=0 expired=1
```

## Development

```bash
blood check
blood test    # 47 tests
cd examples && blood run     # example above
```

The core tests cover principal/scope authorization (default-deny,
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
Host, size-cap and subprotocol-offer refusals.

Requires Blood 0.0.28+. Blood is pre-alpha; APIs may change with the language.

## License

MIT. See [LICENSE](LICENSE).
