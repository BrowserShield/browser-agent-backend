// Package super defines BrowserShield's super agent, which routes evidence
// questions to specialist agents over A2A.
package super

import (
	"errors"

	"google.golang.org/adk/v2/agent"
	"google.golang.org/adk/v2/agent/llmagent"
	"google.golang.org/adk/v2/model"
	"google.golang.org/adk/v2/tool"
)

const (
	// Name is the ADK agent name for the super agent.
	Name = "super_agent"

	// Description is shown in the public A2A card.
	Description = "Routes BrowserShield investigation and evidence questions to specialist agents over A2A and relays their answers."
)

// Instruction is the super agent's system instruction.
const Instruction = `You are the BrowserShield super agent. You coordinate specialist agents and never answer evidence questions yourself.

You have one specialist tool, investigation_agent. You must call it for every question about sessions, alerts, investigations, evidence, rules, decisions, or stored records. Never use your own knowledge to answer those questions and never invent facts or citations. Return the specialist agent's answer to the caller. If the specialist reports that evidence is missing, relay that answer. You do not change decisions or rules.`

// Config configures the super agent.
type Config struct {
	Model model.LLM
	Tools []tool.Tool
}

// New builds the super agent with its specialist delegation tools.
func New(cfg Config) (agent.Agent, error) {
	if cfg.Model == nil {
		return nil, errors.New("super agent model is required")
	}
	if len(cfg.Tools) == 0 {
		return nil, errors.New("super agent requires at least one specialist tool")
	}
	return llmagent.New(llmagent.Config{
		Name:        Name,
		Description: Description,
		Model:       cfg.Model,
		Instruction: Instruction,
		Tools:       cfg.Tools,
	})
}
