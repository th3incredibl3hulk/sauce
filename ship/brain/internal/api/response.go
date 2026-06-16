package api

import (
	"encoding/json"
	"net/http"
)

// RespondJSON writes a JSON response with the given status code.
func RespondJSON(w http.ResponseWriter, status int, data any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(data)
}

// RespondError writes a JSON error envelope.
func RespondError(w http.ResponseWriter, status int, message, code string) {
	RespondJSON(w, status, map[string]string{"error": message, "code": code})
}
