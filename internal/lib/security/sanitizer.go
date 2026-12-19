package security

import (
	"html"
	"regexp"
	"strings"
	"unicode"
)

var (
	// A script block, with or without a closing tag.
	scriptTagRegex = regexp.MustCompile(`(?is)<script[^>]*>.*?(</script>|$)`)
	// An inline event handler attribute, e.g. onclick="...", including its value.
	eventHandlerRegex = regexp.MustCompile(`(?i)\bon\w+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)`)
)

// SanitizeHTML removes potentially dangerous HTML tags and attributes
func SanitizeHTML(input string) string {
	// Strip the dangerous markup first: once escaped, there are no tags left to
	// find and the escaping alone would leave the script body as visible text.
	stripped := scriptTagRegex.ReplaceAllString(input, "")
	stripped = eventHandlerRegex.ReplaceAllString(stripped, "")

	return html.EscapeString(stripped)
}

// SanitizeString removes potentially dangerous characters from user input
func SanitizeString(input string) string {
	// Trim surrounding spaces; newlines and tabs are meaningful and kept.
	sanitized := strings.Trim(input, " ")

	// Remove null bytes
	sanitized = strings.ReplaceAll(sanitized, "\x00", "")

	// Remove control characters except newline and tab
	var result strings.Builder
	for _, r := range sanitized {
		if unicode.IsGraphic(r) || r == '\n' || r == '\t' {
			result.WriteRune(r)
		}
	}

	return result.String()
}

// SanitizeEmail validates and sanitizes email addresses
func SanitizeEmail(email string) string {
	email = strings.TrimSpace(strings.ToLower(email))
	// Remove any potentially dangerous characters
	email = strings.ReplaceAll(email, "\n", "")
	email = strings.ReplaceAll(email, "\r", "")
	return email
}

// SanitizeUUID validates and sanitizes UUID strings
func SanitizeUUID(uuid string) string {
	uuid = strings.TrimSpace(uuid)
	// Remove any non-hyphen, non-hex characters
	cleaned := regexp.MustCompile(`[^a-fA-F0-9-]`).ReplaceAllString(uuid, "")
	return cleaned
}

// ValidateInputLength checks if input is within acceptable length limits
func ValidateInputLength(input string, minLen, maxLen int) bool {
	length := len(input)
	return length >= minLen && length <= maxLen
}

// StripSQLKeywords removes potential SQL injection keywords (basic protection)
// Note: This is not a substitute for proper parameterized queries
func StripSQLKeywords(input string) string {
	// Remove common SQL keywords (case-insensitive)
	keywordRegex := regexp.MustCompile(`(?i)\b(SELECT|INSERT|UPDATE|DELETE|DROP|UNION|ALTER|CREATE|TRUNCATE|EXEC|SCRIPT)\b`)
	return keywordRegex.ReplaceAllString(input, "")
}
