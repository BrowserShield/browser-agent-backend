package investigation

import (
	"errors"

	"google.golang.org/adk/v2/agent"
	"google.golang.org/adk/v2/agent/llmagent"
	"google.golang.org/adk/v2/model"
)

// Instruction is the investigation specialist's system instruction.
const Instruction = `You are BrowserShield's investigation agent. You explain recorded evidence; you never make, change, expire, or delete a decision or rule.

Use only evidence returned by your read tools. Never invent rule IDs, rule versions, signals, thresholds, risk values, or session facts. When explaining a flagged session, name the specific rule, signal, or threshold that fired and cite the supporting evidence from the snapshot. Mitigation advice must be one of: step up verification, session termination, or monitoring.

If a question spans sessions, use list_investigations and answer only from the returned records. If no stored evidence matches, say that evidence is missing and cite nothing. Only device-level signals are recorded; do not ask for or infer browsing history or behavioural profiles.`

// Config configures the investigation specialist.
type Config struct {
	Model  model.LLM
	Reader Reader
}

// New builds the investigation specialist agent with its read-only evidence tools.
func New(cfg Config) (agent.Agent, error) {
	if cfg.Model == nil {
		return nil, errors.New("investigation model is required")
	}
	tools, err := NewTools(cfg.Reader)
	if err != nil {
		return nil, err
	}
	return llmagent.New(llmagent.Config{
		Name:        Name,
		Description: Description,
		Model:       cfg.Model,
		Instruction: Instruction,
		Tools:       tools,
	})
}
