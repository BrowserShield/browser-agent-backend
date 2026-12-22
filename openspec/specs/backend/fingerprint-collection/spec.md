# fingerprint-collection

## Purpose

Server-side deterministic fingerprint computation for BrowserShield:
authenticated, bounded ingestion of browser signal packages, canonical/core
digests, entropy, and an explainable risk score — with a synchronous reply
that never waits on persistence, rules, or AI. All heavier analysis
(persistence, similarity, rules, AI investigation) happens asynchronously
in workers.

Derived from the CSD415 Phase I final report (FR1–FR3) in the
`BrowserShield/documentation` repo. Field names, header names, the auth
scheme, and numeric risk weights are TBD in Phase I and must be decided by
an OpenSpec change here before implementation treats them as fixed.

## Requirements

### Requirement: Authenticated, bounded signal-package submission

The system SHALL accept signal packages only over HTTPS at
`POST /v1/fingerprints`, and SHALL authenticate, rate-limit, and
integrity-check each submission before any fingerprint computation. The
system SHALL reject packages larger than 1 MiB with 413, unauthenticated
requests with 401, rate-limited requests with 429, and malformed or
wrong-content-type requests with 400/415 — in all cases before compute.

#### Scenario: Oversized package rejected before compute

- **WHEN** a client submits a package larger than 1 MiB
- **THEN** the system rejects it with 413 and performs no fingerprint computation

#### Scenario: Unauthenticated submission rejected

- **WHEN** a submission lacks valid authentication (scheme TBD)
- **THEN** the system rejects it with 401 and performs no fingerprint computation

### Requirement: Deterministic digest and entropy computation

The system SHALL validate and normalise submitted signals, recording
missing features and out-of-bounds values as indicators rather than
discarding the package. It SHALL produce a canonical digest, a core digest,
per-feature entropy, and aggregate entropy. Identical input processed by
the same engine version SHALL produce identical output on any replica.

#### Scenario: Missing signal recorded as indicator

- **WHEN** a submitted package is missing a known signal
- **THEN** the computation records a missing-feature indicator for it and still produces digests and entropy

#### Scenario: Deterministic output across replicas

- **WHEN** the same package is processed by the same engine version on two replicas
- **THEN** both produce identical digests, entropy, and risk score

### Requirement: Explainable risk score

The system SHALL compute a risk score in the range 0.0–1.0 as a configurable
weighted sum `R = Σ(w_i · s_i)` with weights summing to 1, where the
components are: missing-feature fraction, out-of-bounds fraction,
signal-group coverage shortfall, and entropy deficit. Fingerprint
similarity SHALL NOT be a component of the risk score; similarity feeds
the rule engine instead. (Exact weights and the entropy estimator are TBD
in Phase I.)

#### Scenario: Score is explainable from components

- **WHEN** a risk score is returned for a package
- **THEN** each component sub-score (missing, out-of-bounds, coverage, entropy deficit) is available to explain how the score arose

#### Scenario: Similarity does not alter risk

- **WHEN** a package closely matches or differs from stored fingerprints
- **THEN** its risk score is unchanged by that similarity (similarity is evaluated separately by the rule engine)

### Requirement: Non-blocking synchronous reply

The collection reply SHALL return immediately with digests, entropy, risk
score, and indicators, without waiting for database persistence, rule
evaluation, or AI investigation. When a last-known session decision exists
in Redis, the reply SHALL include it (also via response headers; header
names TBD).

#### Scenario: Reply does not wait for async analysis

- **WHEN** the database, rule engine, or LLM is unavailable or slow
- **THEN** the collection reply still returns the computed digests/entropy/risk promptly, and analysis completes later in workers

#### Scenario: Last-known decision surfaced

- **WHEN** a previous decision exists for the submitting session
- **THEN** the reply includes that decision without blocking on fresh rule evaluation

### Requirement: Idempotent asynchronous persistence

The system SHALL persist each accepted collection asynchronously through an
asynq task keyed for idempotency by package ID, so at-least-once delivery
creates exactly one stored collection record. Failed tasks SHALL retry
with backoff and be re-runnable from the archived queue.

#### Scenario: Duplicate delivery stores one record

- **WHEN** the same package-ID task is delivered twice
- **THEN** exactly one collection record exists afterwards (package ID is the PostgreSQL primary key)

#### Scenario: Failed persistence is retried and recoverable

- **WHEN** persistence fails transiently
- **THEN** the task retries with backoff, and an archived failed task can be re-run to completion
