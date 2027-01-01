# Security Policy

`bloodstack-realtime` (`bloodstack_realtime`) — Realtime rooms, presence, pub/sub, heartbeat and backpressure core with an RFC 6455 WebSocket frame codec, in pure Blood.

This package follows the
[Bloodstack umbrella security policy](https://github.com/0xLulzSec/bloodstack/blob/main/SECURITY.md).
Where this file is stricter, this file wins for this package.

Blood is early pre-alpha, and this package inherits that reality.
This package uses Blood's `std.crypto` SHA-256/SHA-1 only where the
WebSocket protocol and resume-token derivation require them, and no
TLS. That cryptography is unaudited upstream; nothing here is
audited or certified. SHA-1 here is protocol compatibility
(`Sec-WebSocket-Accept`), not a security control.
Do not treat a green test or lint result from this package as a
security audit of your own code.

## Reporting a vulnerability

**Do not open a public issue for a security vulnerability.**

Report it privately to **anonymous@rebirth666.com**, or through
GitHub private vulnerability reporting for this repository:
<https://github.com/0xLulzSec/bloodstack-realtime/security/advisories/new>

A useful report includes:

- the package name and exact version, and the Blood toolchain version
  (`blood --version`);
- the affected component and the security property that fails;
- a minimal reproduction: code, configuration, and steps;
- the impact you observed, and the conditions needed to trigger it.

Please do not include real credentials, tokens, or private data from
third parties. Redact secrets and use synthetic values.

## Responsible disclosure

- Coordinated-disclosure window: **90 days** from the private report,
  or until a fix is released, whichever comes first. If a fix needs
  longer, maintainers will say so in the private thread and agree a
  new date with the reporter.
- Do not access, modify, or exfiltrate data that is not yours while
  testing. Test against your own installation and your own data.
- Do not run denial-of-service tests against infrastructure you do
  not own.
- Good-faith reporters are credited in the advisory and changelog,
  unless they ask not to be named.
- There is currently **no paid bug-bounty program**.

## What to expect from maintainers

Targets for an independently maintained project, not an SLA:

| Step | Target |
|---|---|
| Acknowledge a private report | within 7 days |
| Confirm or dispute the issue, with reasoning | within 14 days |
| Fix released, or a dated plan shared with the reporter | within 90 days |
| Public advisory with the fix | together with the fixed release |

## Supported versions

| Scope | Supported |
|---|---|
| This package | The **latest released version**, on the Blood toolchain version stated in its release notes. |
| Older releases | **Not supported.** Security fixes land in a new release; upgrade to the latest. |
| Unreleased branches and forks | Not supported. |
| Before the first tag | Only the current `main`; no version is labeled shipped. |
| Blood itself | Upstream — report toolchain vulnerabilities to the Blood project. |

## Declared surface

- Capabilities (`caps`): none declared (`caps: []`); the socket
  transport's functions declare `needs { std.sys.Net, std.sys.Poll }`
  (plus `std.sys.Clock` for the client/convenience loop), so a
  consumer grants network access explicitly. Tests declare
  `test_caps: [.Net, .Clock, .Scheduler]` for the live loopback suite.
- FFI / native bridges: none
- Dependencies: none (`deps: []`)
- External services / data leaving the machine: the transport binds
  loopback only and refuses wildcard/public binds (no TLS in this
  package; bearer credentials must never cross a public interface in
  plaintext — terminate TLS in a proxy in front of the loopback
  listener). The core remains transport-agnostic for callers who own
  their own sockets/TLS.

The hub authenticates nobody: a principal is the verified result of
the caller's auth layer, and a client-supplied user string must never
be trusted as one. Keep the opening handshake's Origin allowlist
fail-closed, treat resume tokens as bearer secrets (bound to their
connection/principal, never logged), and do not widen room/scope
authorization beyond the default-deny checks to make a client work.

Anything beyond this declared surface is a defect; report it as above.

## Scope

In scope: this package's code and its published release artifacts.
Out of scope: the Blood toolchain itself (report upstream),
third-party services this package merely connects to, and
vulnerabilities that require an attacker to already control the
machine, the deployment environment, or the application's own
secrets. When in doubt, report privately and let maintainers triage.
