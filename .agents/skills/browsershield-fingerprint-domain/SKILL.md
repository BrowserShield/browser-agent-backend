---
name: browsershield-fingerprint-domain
description: BrowserShield fingerprint/fraud domain invariants from the CSD415 Phase I final report. Use when implementing or reviewing anything touching fingerprint collection, digests, entropy, risk scoring, similarity, rules, sessions, decisions, the AI investigation agent, or the dashboard. Prevents re-introducing designs the report explicitly rejected (client-side fingerprint computation, enforcement, AI deciding, behavioural profiling).
---

# BrowserShield Domain Invariants

Source: `BrowserShield/documentation` — *Project Report Final.pdf*
(CSD415 Project Phase I, October 2026). These are design invariants, not
optional preferences. If a task conflicts with one, stop and propose an
OpenSpec change in `browser-agent-specs` instead of silently deviating.

## The problem in one line

Passwords/OTP prove only that a secret was presented — not that the device
is genuine, untampered, or human-operated. BrowserShield recognises the
returning device itself (account takeover, credential stuffing, bots,
browser spoofing, fraudulent transactions).

## Invariants

1. **Client packages, server computes.** The JavaScript module only collects
   non-invasive device-level signals (browser, OS, screen, hardware, Canvas,
   WebGL, Audio, network) and packages them. It NEVER computes a fingerprint
   or score. No browser extension, no native software. The server-side engine
   version interprets signals, so clients never need redeploying for engine
   updates. Any modern browser (Win/macOS/Linux/Android/iOS).
2. **Deterministic compute.** Same input + same engine version = same output
   on any replica: canonical digest + core digest, per-feature and aggregate
   entropy, explainable risk score in 0.0–1.0. Risk is a configurable
   weighted sum (weights sum to 1) of: missing-feature fraction,
   out-of-bounds fraction, signal-group coverage shortfall, entropy deficit.
3. **Similarity is not risk.** Drift-tolerant similarity (0.0–1.0 vs stored
   fingerprints, tolerant of minor browser changes) feeds the rule engine;
   it does not enter the risk score.
4. **Sync reply never waits.** `POST /v1/fingerprints` is authenticated,
   rate-limited, integrity- and size-checked (HTTPS, max 1 MiB; reject
   401/429/413/400/415 before compute) and replies immediately with digests,
   entropy, risk, indicators, and the last known session decision (Redis,
   also in response headers). It never waits for DB writes, rules, or AI.
5. **Everything else is async.** Redis/asynq workers (fast lane:
   critical/default; slow lane: low) persist collections, match similarity,
   evaluate rules, expire decisions, notify. At-least-once delivery with
   idempotency keys (persist keyed by package ID), retries/backoff, archived
   tasks re-runnable. PostgreSQL is the system of record; Redis holds queue,
   active-session state, expiring decisions, and pub/sub — rebuildable from
   PostgreSQL.
6. **Rules are versioned and immutable.** Changing a rule means a new
   version. Every evaluation records rule ID + version, fired or not,
   severity, and evidence. Dry-run evaluates and records without affecting
   the decision. The five rules: impossible travel, frequent device change,
   excessive login attempts, known automation signature, low similarity on
   a known account.
7. **Sessions are monitored against a baseline** (IP, User-Agent, location)
   correlated with fingerprint continuity — a network switch (Wi-Fi →
   mobile data) with a continuous fingerprint is NOT a hijack.
8. **Decisions: Allow / Challenge / Block**, thresholds configurable.
   Uncertain ⇒ Challenge, never Block. Privacy-tool use alone never blocks
   (maximum Challenge) — fairness to privacy-tool users is a requirement.
   Every decision records outcome, rule version, reason, evidence snapshot,
   package IDs, engine version, dry-run flag, creation and expiry.
9. **Platform decides, application enforces.** BrowserShield records and
   delivers decisions (reply headers, `GET /v1/risk/session/{id}`,
   WebSocket `session.blocked`, dashboard); the protected application
   revokes sessions/denies requests. Enforcement inside BrowserShield is
   out of scope — never add it.
10. **AI explains, never decides.** The external-LLM investigation agent
    summarises anomalies, explains alerts, advises mitigation, and answers
    analyst natural-language queries on the low-priority queue. It never
    creates or alters a decision. If the LLM is down, ingestion, scoring,
    and rules continue unaffected.
11. **Privacy boundary.** Device-level signals only. No browsing history, no
    behavioural profiling, no label-trained ML classifiers, no extensions.
    (The literature survey's rejected alternatives — see report Ch. 2.)
12. **Audit everything that matters**: rule changes, analyst overrides and
    expiries, rule evaluations. Every alert must trace to a rule version, a
    signal, and a threshold (explainability by construction).

## Status honesty

The report is Phase I **design**: implementation and experimental
evaluation are the next phase. Numeric latency targets, exact risk weights,
auth scheme, header names, and wire field names are deliberately not fixed
in Phase I. Do not claim them as implemented facts — check the OpenSpec
store (`browser-agent-specs`) for what has been decided since.
