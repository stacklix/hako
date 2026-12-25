package server

import (
	"net/http"
	"strconv"

	"hako/server/internal/agent"
)

const (
	releaseVersion        = "0.20.11"
	minimumIOSVersion     = "0.18.65"
	minimumAgentVersion   = "1.12.0"
	minimumAndroidVersion = "1.1.2"
)

func serverVersion(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	respond(w, http.StatusOK, map[string]string{
		"serverVersion":             releaseVersion,
		"minimumIosVersion":         minimumIOSVersion,
		"minimumAgentVersion":       minimumAgentVersion,
		"minimumAndroidVersion":     minimumAndroidVersion,
		"terminalTransportProtocol": strconv.Itoa(agent.TerminalProtocol),
	})
}
