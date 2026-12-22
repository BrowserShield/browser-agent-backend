package agents

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/joho/godotenv"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/adk/v2/model"
	"google.golang.org/genai"
)

// TestFoundryChatCompletionsContract checks the Azure AI Foundry unified v1
// endpoint through ADK openaimodel. It is skipped unless explicitly enabled
// because it performs a live model call.
func TestFoundryChatCompletionsContract(t *testing.T) {
	if os.Getenv("BROWSER_SHIELD_LLM_CONTRACT") != "1" {
		t.Skip("set BROWSER_SHIELD_LLM_CONTRACT=1 and BOILERPLATE_LLM__* in .env to run the Foundry contract test")
	}

	loadRepoDotEnv(t)

	cfg := ModelConfig{
		BaseURL: os.Getenv("BOILERPLATE_LLM__BASE_URL"),
		APIKey:  os.Getenv("BOILERPLATE_LLM__API_KEY"),
		Model:   os.Getenv("BOILERPLATE_LLM__MODEL"),
	}
	require.NoError(t, validateModelConfig(cfg))

	ctx, cancel := context.WithTimeout(t.Context(), 60*time.Second)
	defer cancel()

	llm, err := newOpenAIModel(ctx, cfg)
	require.NoError(t, err)

	req := &model.LLMRequest{
		Model:    cfg.Model,
		Contents: []*genai.Content{genai.NewContentFromText("Reply with the single word OK.", genai.RoleUser)},
	}

	var text strings.Builder
	for resp, err := range llm.GenerateContent(ctx, req, false) {
		require.NoError(t, err)
		if resp == nil || resp.Content == nil {
			continue
		}
		for _, part := range resp.Content.Parts {
			if part != nil {
				text.WriteString(part.Text)
			}
		}
	}
	assert.NotEmpty(t, strings.TrimSpace(text.String()))
}

// loadRepoDotEnv walks up from the package directory to the backend module
// root and loads its .env file without overriding variables already set in
// the process. A missing .env at the module root is valid.
func loadRepoDotEnv(t *testing.T) {
	t.Helper()

	dir, err := os.Getwd()
	require.NoError(t, err)

	for {
		envPath := filepath.Join(dir, ".env")
		if info, statErr := os.Stat(envPath); statErr == nil && !info.IsDir() {
			require.NoError(t, godotenv.Load(envPath))
			return
		}
		if info, statErr := os.Stat(filepath.Join(dir, "go.mod")); statErr == nil && !info.IsDir() {
			return
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return
		}
		dir = parent
	}
}
