// Package a2a exposes ADK agents as A2A v1.0 JSON RPC servers with SSE streaming.
package a2a

import (
	"crypto/subtle"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"strings"

	protocol "github.com/a2aproject/a2a-go/v2/a2a"
	"github.com/a2aproject/a2a-go/v2/a2asrv"
	"github.com/a2aproject/a2a-go/v2/a2asrv/taskstore"
	"google.golang.org/adk/v2/agent"
	"google.golang.org/adk/v2/runner"
	adka2a "google.golang.org/adk/v2/server/adka2a/v2"
	"google.golang.org/adk/v2/session"
)

const (
	// DefaultVersion is the agent card version when none is configured.
	DefaultVersion = "0.1.0"

	securitySchemeBearer protocol.SecuritySchemeName = "bearerAuth"
)

// Config configures one A2A endpoint.
type Config struct {
	// BaseURL is the scheme and host used in the agent card and by callers.
	BaseURL string
	// Path is the JSON RPC endpoint path, for example /a2a/super.
	Path string
	// Version is the agent card version; empty uses DefaultVersion.
	Version string
	// Token is the bearer token required for JSON RPC calls. It must not be empty.
	Token string
	// PublicCard serves the card without a token. False protects the card too.
	PublicCard bool
}

// Endpoint holds the agent card and HTTP handlers for one mounted agent.
type Endpoint struct {
	Card        *protocol.AgentCard
	CardPath    string
	CardHandler http.Handler
	RPCPath     string
	RPCHandler  http.Handler
}

// NewEndpoint wires an ADK agent to an A2A v1.0 JSON RPC handler with an
// in-memory task store. The RPC handler always requires the configured bearer
// token; the card handler requires it unless Config.PublicCard is true.
func NewEndpoint(cfg Config, adkAgent agent.Agent) (*Endpoint, error) {
	if adkAgent == nil {
		return nil, errors.New("adk agent is required")
	}
	if cfg.Token == "" {
		return nil, errors.New("a2a bearer token is required")
	}
	baseURL, err := validateBaseURL(cfg.BaseURL)
	if err != nil {
		return nil, err
	}
	path, err := validatePath(cfg.Path)
	if err != nil {
		return nil, err
	}
	version := cfg.Version
	if version == "" {
		version = DefaultVersion
	}

	rpcURL := strings.TrimRight(baseURL, "/") + path
	card := &protocol.AgentCard{
		Name:        adkAgent.Name(),
		Description: adkAgent.Description(),
		Version:     version,
		SupportedInterfaces: []*protocol.AgentInterface{
			protocol.NewAgentInterface(rpcURL, protocol.TransportProtocolJSONRPC),
		},
		DefaultInputModes:  []string{"text/plain"},
		DefaultOutputModes: []string{"text/plain"},
		Skills:             adka2a.BuildAgentSkills(adkAgent),
		Capabilities:       protocol.AgentCapabilities{Streaming: true},
		SecuritySchemes: protocol.NamedSecuritySchemes{
			securitySchemeBearer: protocol.HTTPAuthSecurityScheme{
				Scheme:      "Bearer",
				Description: "Bearer token required for JSON RPC calls.",
			},
		},
		SecurityRequirements: protocol.SecurityRequirementsOptions{
			{securitySchemeBearer: protocol.SecuritySchemeScopes{}},
		},
	}

	cardHandler := a2asrv.NewStaticAgentCardHandler(card)
	if !cfg.PublicCard {
		cardHandler = RequireBearer(cfg.Token, cardHandler)
	}

	executor := adka2a.NewExecutor(adka2a.ExecutorConfig{
		RunnerConfig: runner.Config{
			AppName:        adkAgent.Name(),
			Agent:          adkAgent,
			SessionService: session.InMemoryService(),
		},
	})
	requestHandler := a2asrv.NewHandler(
		executor,
		a2asrv.WithTaskStore(taskstore.NewInMemory(nil)),
	)
	rpcHandler := RequireBearer(cfg.Token, a2asrv.NewJSONRPCHandler(requestHandler))

	return &Endpoint{
		Card:        card,
		CardPath:    path + a2asrv.WellKnownAgentCardPath,
		CardHandler: cardHandler,
		RPCPath:     path,
		RPCHandler:  rpcHandler,
	}, nil
}

// RequireBearer rejects requests without the configured bearer token.
// An empty expected token rejects every request.
func RequireBearer(token string, next http.Handler) http.Handler {
	expected := []byte(token)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		authorization := strings.TrimSpace(r.Header.Get("Authorization"))
		scheme, value, ok := strings.Cut(authorization, " ")
		if token == "" || !ok || !strings.EqualFold(scheme, "Bearer") ||
			subtle.ConstantTimeCompare([]byte(strings.TrimSpace(value)), expected) != 1 {
			w.Header().Set("WWW-Authenticate", `Bearer realm="a2a"`)
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func validateBaseURL(raw string) (string, error) {
	if strings.TrimSpace(raw) == "" {
		return "", errors.New("a2a base URL is required")
	}
	parsed, err := url.ParseRequestURI(raw)
	if err != nil {
		return "", fmt.Errorf("a2a base URL is invalid: %w", err)
	}
	if parsed.Scheme != "http" && parsed.Scheme != "https" {
		return "", errors.New("a2a base URL must use http or https")
	}
	if parsed.Host == "" {
		return "", errors.New("a2a base URL must include a host")
	}
	return raw, nil
}

func validatePath(path string) (string, error) {
	if !strings.HasPrefix(path, "/") || path == "/" || strings.HasSuffix(path, "/") {
		return "", errors.New("a2a path must start with /, be non-root, and have no trailing /")
	}
	if strings.Contains(path, "?") || strings.Contains(path, "#") {
		return "", errors.New("a2a path must not contain a query or fragment")
	}
	return path, nil
}
