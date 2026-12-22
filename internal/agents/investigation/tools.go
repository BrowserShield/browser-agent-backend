package investigation

import (
	"context"
	"errors"
	"fmt"
	"strings"

	"google.golang.org/adk/v2/agent"
	"google.golang.org/adk/v2/tool"
	"google.golang.org/adk/v2/tool/functiontool"
)

type getInvestigationArgs struct {
	InvestigationID string `json:"investigation_id"`
}

type getInvestigationResult struct {
	Found         bool    `json:"found"`
	Investigation *Record `json:"investigation,omitempty"`
}

type listInvestigationsArgs struct {
	SessionID string `json:"session_id,omitempty"`
	Status    string `json:"status,omitempty"`
	Limit     int    `json:"limit,omitempty"`
}

type listInvestigationsResult struct {
	Investigations []Record `json:"investigations"`
	Count          int      `json:"count"`
}

// NewTools builds the investigation agent's read-only evidence tools.
func NewTools(reader Reader) ([]tool.Tool, error) {
	if reader == nil {
		return nil, errors.New("investigation reader is required")
	}

	getTool, err := functiontool.New(functiontool.Config{
		Name:        "get_investigation",
		Description: "Read one stored BrowserShield investigation by investigation ID. Returns its evidence snapshot, result, and citations, or found=false when no record exists. Read only.",
	}, func(ctx agent.Context, args getInvestigationArgs) (getInvestigationResult, error) {
		return getInvestigation(ctx, reader, args)
	})
	if err != nil {
		return nil, fmt.Errorf("create get_investigation tool: %w", err)
	}

	listTool, err := functiontool.New(functiontool.Config{
		Name:        "list_investigations",
		Description: "List stored BrowserShield investigations, optionally filtered by session ID or status. Use this for questions that span stored sessions. Read only.",
	}, func(ctx agent.Context, args listInvestigationsArgs) (listInvestigationsResult, error) {
		return listInvestigations(ctx, reader, args)
	})
	if err != nil {
		return nil, fmt.Errorf("create list_investigations tool: %w", err)
	}

	return []tool.Tool{getTool, listTool}, nil
}

func getInvestigation(ctx context.Context, reader Reader, args getInvestigationArgs) (getInvestigationResult, error) {
	investigationID := strings.TrimSpace(args.InvestigationID)
	if investigationID == "" {
		return getInvestigationResult{}, errors.New("investigation_id is required")
	}

	record, err := reader.Get(ctx, investigationID)
	if err != nil {
		if errors.Is(err, ErrNotFound) {
			return getInvestigationResult{Found: false}, nil
		}
		return getInvestigationResult{}, fmt.Errorf("read investigation: %w", err)
	}
	if record == nil {
		return getInvestigationResult{Found: false}, nil
	}
	return getInvestigationResult{Found: true, Investigation: record}, nil
}

func listInvestigations(ctx context.Context, reader Reader, args listInvestigationsArgs) (listInvestigationsResult, error) {
	limit := args.Limit
	if limit <= 0 {
		limit = DefaultListLimit
	}
	if limit > MaxListLimit {
		limit = MaxListLimit
	}

	records, err := reader.List(ctx, ListFilter{
		SessionID: strings.TrimSpace(args.SessionID),
		Status:    strings.TrimSpace(args.Status),
		Limit:     limit,
	})
	if err != nil {
		return listInvestigationsResult{}, fmt.Errorf("list investigations: %w", err)
	}
	if records == nil {
		records = []Record{}
	}
	return listInvestigationsResult{Investigations: records, Count: len(records)}, nil
}
