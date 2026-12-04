package server

import "net/http"

const (
	releaseVersion        = "0.11.2"
	minimumIOSVersion     = "0.11.0"
	minimumAgentVersion   = "1.6.10"
	minimumAndroidVersion = "1.1.2"
)

func serverVersion(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	respond(w, http.StatusOK, map[string]string{
		"serverVersion":         releaseVersion,
		"minimumIosVersion":     minimumIOSVersion,
		"minimumAgentVersion":   minimumAgentVersion,
		"minimumAndroidVersion": minimumAndroidVersion,
	})
}
