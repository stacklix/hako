package server

import "net/http"

const (
	releaseVersion      = "0.11.1"
	minimumIOSVersion   = "0.11.0"
	minimumAgentVersion = "1.6.10"
)

func serverVersion(w http.ResponseWriter, _ *http.Request) {
	respond(w, http.StatusOK, map[string]string{
		"serverVersion":       releaseVersion,
		"minimumIosVersion":   minimumIOSVersion,
		"minimumAgentVersion": minimumAgentVersion,
	})
}
