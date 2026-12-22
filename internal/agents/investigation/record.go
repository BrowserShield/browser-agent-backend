// Package investigation defines BrowserShield's investigation agent and its
// read-only evidence tools.
package investigation

import (
	"context"
	"errors"
	"time"
)

const (
	// Name is the ADK agent name and A2A tool name for the investigation specialist.
	Name = "investigation_agent"

	// Description is shown in A2A cards and super agent tool declarations.
	Description = "Explains flagged BrowserShield sessions from stored evidence, summarises anomalies, recommends mitigations, and answers analyst questions with citations."

	// DefaultListLimit bounds list_investigations when no limit is given.
	DefaultListLimit = 20

	// MaxListLimit caps list_investigations results.
	MaxListLimit = 50
)

// ErrNotFound reports that a requested investigation record does not exist.
var ErrNotFound = errors.New("investigation record not found")

// Citation identifies one rule, signal, or threshold fact from an evidence snapshot.
type Citation struct {
	RuleID      string `json:"rule_id,omitempty"`
	RuleVersion string `json:"rule_version,omitempty"`
	Signal      string `json:"signal,omitempty"`
	Threshold   string `json:"threshold,omitempty"`
}

// Record is the read-only view of a stored investigation exposed to agent tools.
type Record struct {
	InvestigationID  string         `json:"investigation_id"`
	SessionID        string         `json:"session_id"`
	Status           string         `json:"status"`
	EvidenceSnapshot map[string]any `json:"evidence_snapshot,omitempty"`
	Summary          string         `json:"summary,omitempty"`
	Explanation      string         `json:"explanation,omitempty"`
	Recommendation   string         `json:"recommendation,omitempty"`
	Citations        []Citation     `json:"citations,omitempty"`
	ModelID          string         `json:"model_id,omitempty"`
	CreatedAt        *time.Time     `json:"created_at,omitempty"`
	StartedAt        *time.Time     `json:"started_at,omitempty"`
	CompletedAt      *time.Time     `json:"completed_at,omitempty"`
}

// ListFilter narrows a read-only investigation listing.
type ListFilter struct {
	SessionID string
	Status    string
	Limit     int
}

// Reader is the read-only evidence port for the investigation agent.
// Implementations must never mutate evidence, decisions, or rules.
type Reader interface {
	Get(ctx context.Context, investigationID string) (*Record, error)
	List(ctx context.Context, filter ListFilter) ([]Record, error)
}
