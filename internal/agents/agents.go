// Package agents builds BrowserShield's super and investigation agents and
// exposes their A2A endpoints. All ADK Go and A2A code stays in this package.
package agents

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"strings"

	"google.golang.org/adk/v2/agent"
	"google.golang.org/adk/v2/agent/remoteagent/v2"
	"google.golang.org/adk/v2/auth"
	"google.golang.org/adk/v2/model"
	"google.golang.org/adk/v2/model/openaimodel"
	"google.golang.org/adk/v2/tool"
	"google.golang.org/adk/v2/tool/agenttool"

	agenta2a "backend/internal/agents/a2a"
	"backend/internal/agents/investigation"
	"backend/internal/agents/super"
)

const (
	// DefaultSuperPath is the super agent A2A JSON RPC path.
	DefaultSuperPath = "/a2a/super"
	// DefaultInvestigationPath is the investigation agent A2A JSON RPC path.
	DefaultInvestigationPath = "/a2a/investigation"
	// DefaultVersion is the A2A agent card version.
	DefaultVersion = agenta2a.DefaultVersion
)

// ModelConfig is the OpenAI compatible model connection used by the agents.
type ModelConfig struct {
	BaseURL string
	APIKey  string
	Model   string
}

// Config configures the agent runtime and its A2A endpoints.
type Config struct {
	// BaseURL is the origin used in agent cards and for the internal A2A hop.
	BaseURL            string
	SuperPath          string
	InvestigationPath  string
	Version            string
	SuperToken         string
	InvestigationToken string
	Model              ModelConfig
}

// Dependencies are the read ports the agents may use.
type Dependencies struct {
	Evidence investigation.Reader
}

// Runtime holds both agents and their A2A endpoints.
type Runtime struct {
	Super                 agent.Agent
	Investigation         agent.Agent
	SuperEndpoint         *agenta2a.Endpoint
	InvestigationEndpoint *agenta2a.Endpoint
}

// Endpoints returns the super and investigation A2A endpoints for router mounting.
func (r *Runtime) Endpoints() []*agenta2a.Endpoint {
	return []*agenta2a.Endpoint{r.SuperEndpoint, r.InvestigationEndpoint}
}

type modelFactory func(ctx context.Context, cfg ModelConfig) (model.LLM, error)

// New builds the super and investigation agents from config and read ports.
func New(cfg Config, deps Dependencies) (*Runtime, error) {
	return newRuntime(context.Background(), cfg, deps, newOpenAIModel)
}

func newRuntime(ctx context.Context, cfg Config, deps Dependencies, factory modelFactory) (*Runtime, error) {
	cfg, err := resolveConfig(cfg)
	if err != nil {
		return nil, err
	}
	if deps.Evidence == nil {
		return nil, errors.New("investigation evidence reader is required")
	}
	if err := validateModelConfig(cfg.Model); err != nil {
		return nil, err
	}
	if factory == nil {
		factory = newOpenAIModel
	}
	investigationModel, err := factory(ctx, cfg.Model)
	if err != nil {
		return nil, fmt.Errorf("create investigation model: %w", err)
	}
	superModel, err := factory(ctx, cfg.Model)
	if err != nil {
		return nil, fmt.Errorf("create super agent model: %w", err)
	}

	return buildRuntime(cfg, deps, superModel, investigationModel)
}

func buildRuntime(cfg Config, deps Dependencies, superModel, investigationModel model.LLM) (*Runtime, error) {
	cfg, err := resolveConfig(cfg)
	if err != nil {
		return nil, err
	}
	if deps.Evidence == nil {
		return nil, errors.New("investigation evidence reader is required")
	}
	if investigationModel == nil {
		return nil, errors.New("investigation model is required")
	}
	if superModel == nil {
		return nil, errors.New("super agent model is required")
	}

	investigationAgent, err := investigation.New(investigation.Config{
		Model:  investigationModel,
		Reader: deps.Evidence,
	})
	if err != nil {
		return nil, fmt.Errorf("create investigation agent: %w", err)
	}
	investigationEndpoint, err := agenta2a.NewEndpoint(agenta2a.Config{
		BaseURL:    cfg.BaseURL,
		Path:       cfg.InvestigationPath,
		Version:    cfg.Version,
		Token:      cfg.InvestigationToken,
		PublicCard: false,
	}, investigationAgent)
	if err != nil {
		return nil, fmt.Errorf("create investigation endpoint: %w", err)
	}

	remoteInvestigation, err := remoteagent.NewA2A(remoteagent.A2AConfig{
		Name:        investigation.Name,
		Description: investigation.Description,
		AgentCard:   investigationEndpoint.Card,
		Auth: auth.ProviderFunc(func(context.Context) (auth.Credential, error) {
			return auth.BearerCredential{Token: cfg.InvestigationToken}, nil
		}),
		DisallowEscalate: true,
	})
	if err != nil {
		return nil, fmt.Errorf("create remote investigation agent: %w", err)
	}

	superTools := []tool.Tool{
		agenttool.New(remoteInvestigation, &agenttool.Config{SkipSummarization: true}),
	}
	superAgent, err := super.New(super.Config{
		Model: superModel,
		Tools: superTools,
	})
	if err != nil {
		return nil, fmt.Errorf("create super agent: %w", err)
	}
	superEndpoint, err := agenta2a.NewEndpoint(agenta2a.Config{
		BaseURL:    cfg.BaseURL,
		Path:       cfg.SuperPath,
		Version:    cfg.Version,
		Token:      cfg.SuperToken,
		PublicCard: true,
	}, superAgent)
	if err != nil {
		return nil, fmt.Errorf("create super endpoint: %w", err)
	}

	return &Runtime{
		Super:                 superAgent,
		Investigation:         investigationAgent,
		SuperEndpoint:         superEndpoint,
		InvestigationEndpoint: investigationEndpoint,
	}, nil
}

func newOpenAIModel(ctx context.Context, cfg ModelConfig) (model.LLM, error) {
	return openaimodel.NewModel(ctx, cfg.Model, &openaimodel.ClientConfig{
		APIKey:  cfg.APIKey,
		BaseURL: cfg.BaseURL,
		API:     openaimodel.APIChatCompletions,
	})
}

func resolveConfig(cfg Config) (Config, error) {
	if cfg.SuperPath == "" {
		cfg.SuperPath = DefaultSuperPath
	}
	if cfg.InvestigationPath == "" {
		cfg.InvestigationPath = DefaultInvestigationPath
	}
	if cfg.Version == "" {
		cfg.Version = DefaultVersion
	}

	if err := validateEndpointURL("base URL", cfg.BaseURL); err != nil {
		return cfg, err
	}
	if cfg.SuperToken == "" {
		return cfg, errors.New("super agent bearer token is required")
	}
	if cfg.InvestigationToken == "" {
		return cfg, errors.New("investigation agent bearer token is required")
	}
	return cfg, nil
}

func validateModelConfig(cfg ModelConfig) error {
	if strings.TrimSpace(cfg.BaseURL) == "" {
		return errors.New("model base URL is required")
	}
	if strings.TrimSpace(cfg.APIKey) == "" {
		return errors.New("model API key is required")
	}
	if strings.TrimSpace(cfg.Model) == "" {
		return errors.New("model name is required")
	}
	if err := validateEndpointURL("model base URL", cfg.BaseURL); err != nil {
		return err
	}
	return nil
}

func validateEndpointURL(name, raw string) error {
	if strings.TrimSpace(raw) == "" {
		return fmt.Errorf("%s is required", name)
	}
	parsed, err := url.ParseRequestURI(raw)
	if err != nil {
		return fmt.Errorf("%s is invalid: %w", name, err)
	}
	if parsed.Scheme != "http" && parsed.Scheme != "https" {
		return fmt.Errorf("%s must use http or https", name)
	}
	if parsed.Host == "" {
		return fmt.Errorf("%s must include a host", name)
	}
	return nil
}
