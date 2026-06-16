package api

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"

	"github.com/collibra/context-engine/internal/models"
)

// RespondJSON writes a JSON response with the given status code and data.
func RespondJSON(w http.ResponseWriter, status int, data any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(data)
}

// RespondError writes a JSON error response using the standard APIError format.
func RespondError(w http.ResponseWriter, status int, message, code string) {
	RespondJSON(w, status, models.APIError{Error: message, Code: code})
}

// maxBodySize is the maximum allowed request body size (1 MB).
const maxBodySize = 1 << 20

// DecodeJSON reads the request body (up to 1 MB) and decodes it into dst.
func DecodeJSON(r *http.Request, dst any) error {
	lr := io.LimitReader(r.Body, maxBodySize+1)
	data, err := io.ReadAll(lr)
	if err != nil {
		return err
	}
	if len(data) > maxBodySize {
		return fmt.Errorf("request body too large")
	}
	return json.Unmarshal(data, dst)
}

const largeBodySize = 10 << 20 // 10 MB

func DecodeLargeJSON(r *http.Request, dst any) error {
	lr := io.LimitReader(r.Body, largeBodySize+1)
	data, err := io.ReadAll(lr)
	if err != nil {
		return err
	}
	if len(data) > largeBodySize {
		return fmt.Errorf("request body too large")
	}
	return json.Unmarshal(data, dst)
}

func RenderMarkdown(resp *models.ResolveResponse) string {
	if resp == nil {
		return ""
	}
	name, _ := resp.Properties["name"].(string)
	def, _ := resp.Properties["definition"].(string)
	return fmt.Sprintf("# %s\n\n%s\n", name, def)
}
