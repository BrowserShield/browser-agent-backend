# client-signal-collection

## Purpose

The browser-side half of BrowserShield fingerprint collection: a JavaScript
module that runs in any modern browser, collects non-invasive device-level
signals, packages them for the Go service, and receives session decisions.
The client never computes fingerprints or scores — interpretation is
entirely server-side so engine updates never require client redeploys.

Derived from the CSD415 Phase I final report in the
`BrowserShield/documentation` repo. Wire field names and the
`session.blocked` event format are TBD in Phase I and must be decided by an
OpenSpec change here before implementation treats them as fixed.

## Requirements

### Requirement: Device-level signal collection only

The client module SHALL collect only non-invasive, device-level signals:
browser, OS, screen, hardware, Canvas, WebGL, Audio, and network
characteristics. It SHALL NOT collect browsing history, page content, or
behavioural/keystroke data, and it SHALL NOT require a browser extension
or any native software.

#### Scenario: Collection uses device signals only

- **WHEN** the module runs on a protected page
- **THEN** the submitted package contains only the device-level signal groups listed above

#### Scenario: No install or permission prompt

- **WHEN** a visitor loads a protected page in a modern browser (desktop or mobile)
- **THEN** collection works without installing an extension or granting extra permissions

### Requirement: Client never computes the fingerprint

The client module SHALL package collected signals and submit them to the
server, and SHALL NOT compute digests, entropy, similarity, or risk scores
locally. All computation SHALL happen in the server-side engine identified
by its engine version.

#### Scenario: Engine upgrade needs no client redeploy

- **WHEN** the server-side compute engine version changes
- **THEN** already-deployed client modules keep working, because signal interpretation is server-side

### Requirement: Session decision reception

The client module SHALL be able to receive asynchronous session decisions
from the server over `WS /v1/ws?session={id}`, including the
`session.blocked` push delivered when a Block decision is recorded.
(Exact event payload format is TBD in Phase I.) Receiving a decision does
not by itself enforce anything in the protected application — enforcement
remains the application's responsibility.

#### Scenario: Block decision pushed to the client

- **WHEN** a Block decision is recorded for the client's session
- **THEN** a `session.blocked` event is pushed to the connected client over the session WebSocket
