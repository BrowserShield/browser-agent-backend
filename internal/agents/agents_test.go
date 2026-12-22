package agents

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"iter"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	protocol "github.com/a2aproject/a2a-go/v2/a2a"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/adk/v2/model"
	"google.golang.org/genai"

	"backend/internal/agents/investigation"
	"backend/internal/agents/super"
)

const (
	testSuperToken         = "test-super-token"
	testInvestigationToken = "test-investigation-token"
)

type scriptedModel struct {
	name  string
	mu    sync.Mutex
	steps []*model.LLMResponse
	calls int
}

func (m *scriptedModel) Name() string { return m.name }

func (*scriptedModel) Capabilities() model.Capabilities { return model.Capabilities{} }

func (m *scriptedModel) GenerateContent(context.Context, *model.LLMRequest, bool) iter.Seq2[*model.LLMResponse, error] {
	return func(yield func(*model.LLMResponse, error) bool) {
		m.mu.Lock()
		index := m.calls
		m.calls++
		m.mu.Unlock()

		if index >= len(m.steps) {
			yield(nil, fmt.Errorf("scripted model %s: unexpected call %d", m.name, index+1))
			return
		}
		yield(m.steps[index], nil)
	}
}

func (m *scriptedModel) callCount() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.calls
}

func textStep(text string) *model.LLMResponse {
	return &model.LLMResponse{
		Content:      genai.NewContentFromText(text, genai.RoleModel),
		TurnComplete: true,
	}
}

func toolStep(id, name string, args map[string]any) *model.LLMResponse {
	return &model.LLMResponse{
		Content: &genai.Content{
			Role: genai.RoleModel,
			Parts: []*genai.Part{{
				FunctionCall: &genai.FunctionCall{ID: id, Name: name, Args: args},
			}},
		},
		TurnComplete: true,
	}
}

type fakeReader struct {
	mu      sync.Mutex
	records []investigation.Record
	getIDs  []string
	filters []investigation.ListFilter
}

func (r *fakeReader) Get(_ context.Context, investigationID string) (*investigation.Record, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.getIDs = append(r.getIDs, investigationID)
	for i := range r.records {
		if r.records[i].InvestigationID == investigationID {
			record := r.records[i]
			return &record, nil
		}
	}
	return nil, investigation.ErrNotFound
}

func (r *fakeReader) List(_ context.Context, filter investigation.ListFilter) ([]investigation.Record, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.filters = append(r.filters, filter)

	records := make([]investigation.Record, 0, len(r.records))
	for _, record := range r.records {
		if filter.SessionID != "" && record.SessionID != filter.SessionID {
			continue
		}
		if filter.Status != "" && record.Status != filter.Status {
			continue
		}
		records = append(records, record)
		if filter.Limit > 0 && len(records) >= filter.Limit {
			break
		}
	}
	return records, nil
}

func (r *fakeReader) getCallIDs() []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return append([]string(nil), r.getIDs...)
}

func (r *fakeReader) listFilters() []investigation.ListFilter {
	r.mu.Lock()
	defer r.mu.Unlock()
	return append([]investigation.ListFilter(nil), r.filters...)
}

func startRuntimeServer(t *testing.T, superModel, investigationModel model.LLM, reader investigation.Reader) (*Runtime, *httptest.Server) {
	t.Helper()

	listener, err := (&net.ListenConfig{}).Listen(t.Context(), "tcp", "127.0.0.1:0")
	require.NoError(t, err)

	rt, err := buildRuntime(Config{
		BaseURL:            "http://" + listener.Addr().String(),
		Version:            "0.1.0",
		SuperToken:         testSuperToken,
		InvestigationToken: testInvestigationToken,
	}, Dependencies{Evidence: reader}, superModel, investigationModel)
	if err != nil {
		_ = listener.Close()
		require.NoError(t, err)
	}

	mux := http.NewServeMux()
	for _, endpoint := range rt.Endpoints() {
		mux.Handle(endpoint.CardPath, endpoint.CardHandler)
		mux.Handle(endpoint.RPCPath, endpoint.RPCHandler)
	}
	srv := httptest.NewUnstartedServer(mux)
	srv.Listener = listener
	srv.Start()
	t.Cleanup(srv.Close)

	return rt, srv
}

type rpcResponse struct {
	status int
	header http.Header
	body   []byte
}

func postJSONRPC(t *testing.T, client *http.Client, url, token, method, text, accept string) rpcResponse {
	t.Helper()

	payload := map[string]any{
		"jsonrpc": "2.0",
		"id":      "req-1",
		"method":  method,
		"params": map[string]any{
			"message": map[string]any{
				"messageId": "msg-1",
				"role":      string(protocol.MessageRoleUser),
				"parts":     []map[string]any{{"text": text}},
			},
		},
	}
	raw, err := json.Marshal(payload)
	require.NoError(t, err)

	req, err := http.NewRequestWithContext(t.Context(), http.MethodPost, url, bytes.NewReader(raw))
	require.NoError(t, err)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", accept)
	req.Header.Set(protocol.SvcParamVersion, string(protocol.Version))
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}

	resp, err := client.Do(req)
	require.NoError(t, err)
	defer func() { _ = resp.Body.Close() }()
	body, err := io.ReadAll(resp.Body)
	require.NoError(t, err)
	return rpcResponse{status: resp.StatusCode, header: resp.Header.Clone(), body: body}
}

func getHTTP(t *testing.T, client *http.Client, url, token string) (int, []byte) {
	t.Helper()

	req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, url, nil)
	require.NoError(t, err)
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := client.Do(req)
	require.NoError(t, err)
	defer func() { _ = resp.Body.Close() }()
	body, err := io.ReadAll(resp.Body)
	require.NoError(t, err)
	return resp.StatusCode, body
}

func TestEndpointsServeCardsAndRequireBearer(t *testing.T) {
	rt, srv := startRuntimeServer(t,
		&scriptedModel{name: "super", steps: []*model.LLMResponse{textStep("ready")}},
		&scriptedModel{name: "investigation", steps: []*model.LLMResponse{textStep("ready")}},
		&fakeReader{},
	)

	status, body := getHTTP(t, srv.Client(), srv.URL+rt.SuperEndpoint.CardPath, "")
	require.Equal(t, http.StatusOK, status)
	var superCard protocol.AgentCard
	require.NoError(t, json.Unmarshal(body, &superCard))
	assert.Equal(t, super.Name, superCard.Name)
	require.Len(t, superCard.SupportedInterfaces, 1)
	assert.Equal(t, srv.URL+DefaultSuperPath, superCard.SupportedInterfaces[0].URL)
	assert.Equal(t, protocol.TransportProtocolJSONRPC, superCard.SupportedInterfaces[0].ProtocolBinding)
	assert.Equal(t, protocol.Version, superCard.SupportedInterfaces[0].ProtocolVersion)
	assert.True(t, superCard.Capabilities.Streaming)
	assert.NotEmpty(t, superCard.Skills)
	assert.Contains(t, superCard.SecuritySchemes, protocol.SecuritySchemeName("bearerAuth"))

	status, _ = getHTTP(t, srv.Client(), srv.URL+rt.InvestigationEndpoint.CardPath, "")
	assert.Equal(t, http.StatusUnauthorized, status)

	status, body = getHTTP(t, srv.Client(), srv.URL+rt.InvestigationEndpoint.CardPath, testInvestigationToken)
	require.Equal(t, http.StatusOK, status)
	var investigationCard protocol.AgentCard
	require.NoError(t, json.Unmarshal(body, &investigationCard))
	assert.Equal(t, investigation.Name, investigationCard.Name)
	require.Len(t, investigationCard.SupportedInterfaces, 1)
	assert.Equal(t, srv.URL+DefaultInvestigationPath, investigationCard.SupportedInterfaces[0].URL)

	for _, tc := range []struct {
		name string
		path string
		tok  string
	}{
		{name: "super without token", path: DefaultSuperPath},
		{name: "super wrong token", path: DefaultSuperPath, tok: "wrong"},
		{name: "investigation without token", path: DefaultInvestigationPath},
		{name: "investigation with super token", path: DefaultInvestigationPath, tok: testSuperToken},
	} {
		t.Run(tc.name, func(t *testing.T) {
			resp := postJSONRPC(t, srv.Client(), srv.URL+tc.path, tc.tok, "SendMessage", "hello", "application/json")
			assert.Equal(t, http.StatusUnauthorized, resp.status)
		})
	}
}

func TestSuperAgentDelegatesToInvestigationOverA2A(t *testing.T) {
	now := time.Now().UTC()
	reader := &fakeReader{records: []investigation.Record{{
		InvestigationID:  "inv-1",
		SessionID:        "sess-1",
		Status:           "completed",
		EvidenceSnapshot: map[string]any{"rule_hits": []any{map[string]any{"rule_id": "R-TRAVEL", "rule_version": "v3"}}},
		Summary:          "Impossible travel",
		Explanation:      "Rule R-TRAVEL v3 fired at threshold 0.70.",
		Recommendation:   "step up verification",
		Citations:        []investigation.Citation{{RuleID: "R-TRAVEL", RuleVersion: "v3", Signal: "location", Threshold: "0.70"}},
		ModelID:          "test-model",
		CreatedAt:        &now,
		CompletedAt:      &now,
	}}}

	const specialistAnswer = "Rule R-TRAVEL v3 fired at threshold 0.70."
	investigationModel := &scriptedModel{name: "investigation", steps: []*model.LLMResponse{
		toolStep("call-1", "get_investigation", map[string]any{"investigation_id": "inv-1"}),
		textStep(specialistAnswer),
	}}
	superModel := &scriptedModel{name: "super", steps: []*model.LLMResponse{
		toolStep("call-1", investigation.Name, map[string]any{"request": "Why was session sess-1 flagged? Explain the rule that fired."}),
	}}

	_, srv := startRuntimeServer(t, superModel, investigationModel, reader)

	resp := postJSONRPC(t, srv.Client(), srv.URL+DefaultSuperPath, testSuperToken, "SendMessage", "Why was session sess-1 flagged?", "application/json")
	require.Equal(t, http.StatusOK, resp.status, string(resp.body))
	assert.Contains(t, string(resp.body), specialistAnswer)
	assert.Equal(t, 2, investigationModel.callCount())
	// SkipSummarization returns the specialist answer directly, so the super
	// agent model is not called again to rewrite it.
	assert.Equal(t, 1, superModel.callCount())
	assert.Equal(t, []string{"inv-1"}, reader.getCallIDs())
}

func TestInvestigationAgentListsStoredInvestigations(t *testing.T) {
	reader := &fakeReader{records: []investigation.Record{
		{InvestigationID: "inv-1", SessionID: "sess-1", Status: "completed"},
		{InvestigationID: "inv-2", SessionID: "sess-2", Status: "completed"},
	}}
	investigationModel := &scriptedModel{name: "investigation", steps: []*model.LLMResponse{
		toolStep("call-1", "list_investigations", map[string]any{"limit": 5}),
		textStep("Found 2 stored investigations."),
	}}
	superModel := &scriptedModel{name: "super", steps: []*model.LLMResponse{textStep("unused")}}

	_, srv := startRuntimeServer(t, superModel, investigationModel, reader)

	resp := postJSONRPC(t, srv.Client(), srv.URL+DefaultInvestigationPath, testInvestigationToken, "SendMessage", "How many stored investigations are there?", "application/json")
	require.Equal(t, http.StatusOK, resp.status, string(resp.body))
	assert.Contains(t, string(resp.body), "Found 2 stored investigations.")

	filters := reader.listFilters()
	require.Len(t, filters, 1)
	assert.Equal(t, 5, filters[0].Limit)
	assert.Empty(t, filters[0].SessionID)
}

func TestInvestigationAgentReportsMissingEvidence(t *testing.T) {
	reader := &fakeReader{}
	investigationModel := &scriptedModel{name: "investigation", steps: []*model.LLMResponse{
		toolStep("call-1", "get_investigation", map[string]any{"investigation_id": "missing"}),
		textStep("Evidence is missing for that session."),
	}}
	superModel := &scriptedModel{name: "super", steps: []*model.LLMResponse{textStep("unused")}}

	_, srv := startRuntimeServer(t, superModel, investigationModel, reader)

	resp := postJSONRPC(t, srv.Client(), srv.URL+DefaultInvestigationPath, testInvestigationToken, "SendMessage", "What happened in session sess-missing?", "application/json")
	require.Equal(t, http.StatusOK, resp.status, string(resp.body))
	assert.Contains(t, string(resp.body), "Evidence is missing for that session.")
	assert.Equal(t, []string{"missing"}, reader.getCallIDs())
}

func TestSuperEndpointStreamsSSE(t *testing.T) {
	_, srv := startRuntimeServer(t,
		&scriptedModel{name: "super", steps: []*model.LLMResponse{textStep("streamed answer")}},
		&scriptedModel{name: "investigation", steps: []*model.LLMResponse{textStep("unused")}},
		&fakeReader{},
	)

	resp := postJSONRPC(t, srv.Client(), srv.URL+DefaultSuperPath, testSuperToken, "SendStreamingMessage", "Say hello", "text/event-stream")
	require.Equal(t, http.StatusOK, resp.status, string(resp.body))
	assert.Contains(t, resp.header.Get("Content-Type"), "text/event-stream")

	frames := parseSSEData(t, resp.body)
	require.NotEmpty(t, frames)

	var sawResult, sawText bool
	for _, frame := range frames {
		var envelope struct {
			JSONRPC string          `json:"jsonrpc"`
			Result  json.RawMessage `json:"result"`
			Error   json.RawMessage `json:"error"`
		}
		require.NoError(t, json.Unmarshal(frame, &envelope), string(frame))
		assert.Equal(t, "2.0", envelope.JSONRPC)
		assert.Empty(t, envelope.Error, "unexpected error frame: %s", string(frame))
		if len(envelope.Result) > 0 {
			sawResult = true
			if strings.Contains(string(envelope.Result), "streamed answer") {
				sawText = true
			}
		}
	}
	assert.True(t, sawResult)
	assert.True(t, sawText)
}

func parseSSEData(t *testing.T, body []byte) [][]byte {
	t.Helper()

	var frames [][]byte
	var data []string
	flush := func() {
		if len(data) > 0 {
			frames = append(frames, []byte(strings.Join(data, "\n")))
			data = nil
		}
	}

	scanner := bufio.NewScanner(bytes.NewReader(body))
	for scanner.Scan() {
		line := scanner.Text()
		if line == "" {
			flush()
			continue
		}
		if strings.HasPrefix(line, "data:") {
			data = append(data, strings.TrimSpace(strings.TrimPrefix(line, "data:")))
		}
	}
	require.NoError(t, scanner.Err())
	flush()
	return frames
}

func TestNewValidatesAgentConfiguration(t *testing.T) {
	reader := &fakeReader{}

	_, err := New(Config{}, Dependencies{Evidence: reader})
	require.Error(t, err)

	_, err = New(Config{
		BaseURL:            "http://127.0.0.1:8080",
		SuperToken:         "super",
		InvestigationToken: "investigation",
	}, Dependencies{})
	require.Error(t, err)

	rt, err := New(Config{
		BaseURL:            "http://127.0.0.1:8080",
		SuperToken:         "super",
		InvestigationToken: "investigation",
		Model: ModelConfig{
			BaseURL: "https://example.services.ai.azure.com/openai/v1",
			APIKey:  "test-key",
			Model:   "gpt-4.1-mini",
		},
	}, Dependencies{Evidence: reader})
	require.NoError(t, err)
	require.NotNil(t, rt)
	assert.Equal(t, super.Name, rt.Super.Name())
	assert.Equal(t, investigation.Name, rt.Investigation.Name())
	require.Len(t, rt.Endpoints(), 2)
}
