package config

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func setRequiredEnv(t *testing.T) {
	t.Helper()

	defaults := map[string]string{
		"BOILERPLATE_PRIMARY__ENV":                 "local",
		"BOILERPLATE_SERVER__PORT":                 "8080",
		"BOILERPLATE_SERVER__READ_TIMEOUT":         "30",
		"BOILERPLATE_SERVER__WRITE_TIMEOUT":        "30",
		"BOILERPLATE_SERVER__IDLE_TIMEOUT":         "60",
		"BOILERPLATE_SERVER__CORS_ALLOWED_ORIGINS": "http://localhost:3000",
		"BOILERPLATE_DATABASE__HOST":               "localhost",
		"BOILERPLATE_DATABASE__PORT":               "5432",
		"BOILERPLATE_DATABASE__USER":               "postgres",
		"BOILERPLATE_DATABASE__NAME":               "boilerplate",
		"BOILERPLATE_DATABASE__SSL_MODE":           "disable",
		"BOILERPLATE_DATABASE__MAX_OPEN_CONNS":     "25",
		"BOILERPLATE_DATABASE__MAX_IDLE_CONNS":     "25",
		"BOILERPLATE_DATABASE__CONN_MAX_LIFETIME":  "300",
		"BOILERPLATE_DATABASE__CONN_MAX_IDLE_TIME": "300",
		"BOILERPLATE_AUTH__SECRET_KEY":             "secret",
		"BOILERPLATE_REDIS__ADDRESS":               "localhost:6379",
		"BOILERPLATE_INTEGRATION__RESEND_API_KEY":  "resend_key",
	}
	for key, value := range defaults {
		t.Setenv(key, value)
	}
}

func TestLoadConfigReadsLLMConfig(t *testing.T) {
	setRequiredEnv(t)
	t.Setenv("BOILERPLATE_LLM__BASE_URL", "https://example.services.ai.azure.com/openai/v1")
	t.Setenv("BOILERPLATE_LLM__API_KEY", "test-key")
	t.Setenv("BOILERPLATE_LLM__MODEL", "gpt-4.1-mini")

	cfg, err := LoadConfig()
	require.NoError(t, err)
	require.NotNil(t, cfg.LLM)
	assert.Equal(t, "https://example.services.ai.azure.com/openai/v1", cfg.LLM.BaseURL)
	assert.Equal(t, "test-key", cfg.LLM.APIKey)
	assert.Equal(t, "gpt-4.1-mini", cfg.LLM.Model)
}

func TestLoadConfigRejectsPartialLLMConfig(t *testing.T) {
	setRequiredEnv(t)
	t.Setenv("BOILERPLATE_LLM__BASE_URL", "https://example.services.ai.azure.com/openai/v1")
	t.Setenv("BOILERPLATE_LLM__API_KEY", "")
	t.Setenv("BOILERPLATE_LLM__MODEL", "")

	_, err := LoadConfig()
	require.Error(t, err)
	assert.Contains(t, err.Error(), "LLM")
}

func TestValidateLLMConfigRejectsUnsupportedScheme(t *testing.T) {
	err := validateLLMConfig(&LLMConfig{
		BaseURL: "ftp://example.com/openai/v1",
		APIKey:  "test-key",
		Model:   "gpt-4.1-mini",
	})
	require.Error(t, err)
	assert.Contains(t, err.Error(), "http or https")
}
