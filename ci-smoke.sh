#!/usr/bin/env bash
# CI smoke for bloodstack-realtime: the package's own test suite run
# for real from a clean copy (verdict cache bypassed, one worker, so
# a green result means the tests executed in this run), example
# output verbatim, and a clean consumer package running the README
# quick-start snippet verbatim through a path dependency, plus a
# default-deny probe so the consumer check cannot pass vacuously.
# Everything runs in a unique tmp dir; nothing is written into the
# package itself.
set -u
export PATH="$HOME/.blood/bin:$PATH"
BLOOD_BIN="${BLOOD_BIN:-blood}"
cd "$(dirname "$0")" || exit 1
TMP="$(mktemp -d "${TMPDIR:-/tmp}/bloodstack-realtime-smoke.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
fails=0

cp -r "$PWD" "$TMP/pkg"

# Own suite, no verdict cache: executed>=1, failed=0, no cached=.
(cd "$TMP/pkg" && BLOOD_NO_VERDICT_CACHE=1 BLOOD_JOBS=1 timeout 600 "$BLOOD_BIN" test) \
  > "$TMP/suite.txt" 2>&1
rc=$?
[ "$rc" -eq 0 ] || { echo "SMOKE FAIL: blood test exit $rc"; cat "$TMP/suite.txt"; fails=$((fails+1)); }
grep -Eq "executed=[1-9][0-9]* passed=[1-9][0-9]* failed=0 skipped=0 refused=0" "$TMP/suite.txt" \
  || { echo "SMOKE FAIL: blood test did not execute cleanly"; cat "$TMP/suite.txt"; fails=$((fails+1)); }
grep -q "cached=" "$TMP/suite.txt" \
  && { echo "SMOKE FAIL: verdict cache was used despite BLOOD_NO_VERDICT_CACHE=1"; cat "$TMP/suite.txt"; fails=$((fails+1)); }

# Example, verbatim output (examples/README.md walkthrough).
(cd "$TMP/pkg/examples" && timeout 300 "$BLOOD_BIN" run) > "$TMP/example.txt" 2>&1
rc=$?
[ "$rc" -eq 0 ] || { echo "SMOKE FAIL: example exit $rc"; cat "$TMP/example.txt"; fails=$((fails+1)); }
cat > "$TMP/expected-example.txt" <<'EOF'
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
EOF
diff -u "$TMP/expected-example.txt" "$TMP/example.txt" \
  || { echo "SMOKE FAIL: example output drifted"; fails=$((fails+1)); }

# Clean consumer: fresh package, path dependency on this library,
# README quick-start snippet verbatim as its main, then a
# default-deny probe appended in the same main.
mkdir -p "$TMP/ws/consumer"
cp -r "$PWD" "$TMP/ws/bloodstack-realtime"
cat > "$TMP/ws/workspace.blood" <<'EOF'
Workspace {
    members: ["consumer", "bloodstack-realtime"]
    toolchain: "0.0.28"
}
EOF
cat > "$TMP/ws/consumer/package.blood" <<'EOF'
Package {
    name: "realtime_consumer"
    version: "0.1.0"
    entry: "app.main"
    caps: [.Stdio]
    deps: [
        Dep { name: "bloodstack_realtime", source: .Path { path: "../bloodstack-realtime" }, caps: [] }
    ]
}
EOF
cat > "$TMP/ws/consumer/main.blood" <<'EOF'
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

    // Anti-vacuum: a principal with no scopes is default-denied.
    let eve = hub.connect(
        bloodstack_realtime.principal("eve", "sess-eve"), now,
    ).ok() ?? 0
    let denied_join = hub.join(eve, "chat:42", now)
    std.sys.Stdio.write_out("unscoped_join_refused=${denied_join is .Err}\n")?
}
EOF
(cd "$TMP/ws/consumer" && timeout 300 "$BLOOD_BIN" run) > "$TMP/consumer.txt" 2>&1
rc=$?
[ "$rc" -eq 0 ] || { echo "SMOKE FAIL: consumer exit $rc"; cat "$TMP/consumer.txt"; fails=$((fails+1)); }
cat > "$TMP/expected-consumer.txt" <<'EOF'
queued=1 dropped=0
frame bytes=136
unscoped_join_refused=true
EOF
diff -u "$TMP/expected-consumer.txt" "$TMP/consumer.txt" \
  || { echo "SMOKE FAIL: consumer quick-start output"; fails=$((fails+1)); }

echo "realtime smoke: $fails failure(s)"
[ "$fails" -eq 0 ]
