# Examples

The package example lives in `../main.blood` and runs with:

```bash
cd examples && blood run
```

It connects two users, joins them to a room, subscribes one to a topic
pattern, delivers a room broadcast (sender excluded) and a topic
publish with backpressure accounting, carries the first drained
envelope over a masked client WebSocket frame and decodes it back as a
server would, computes the RFC 6455 handshake accept key, and expires
a silent connection through the heartbeat sweep. No socket is opened:
the hub and codec are transport-agnostic, so the example runs anywhere.

With `bench`, the same program instead builds 10,000 connections in
one hub and times connect/join/subscribe, indexed lookups, topic
publish, room and full broadcast, drain, and mass disconnect,
verifying counts at every phase:

```bash
cd examples && blood run --release -- bench
```
