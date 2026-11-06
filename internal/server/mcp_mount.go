package server

import "net/http"

// MCPHandlers carries the two MCP server variants. The read-write server
// exposes every tool; the read-only server omits the write tools entirely so
// a read-only agent cannot even list them.
type MCPHandlers struct {
	ReadWrite http.Handler
	ReadOnly  http.Handler
}

// handleMCP serves the full MCP Streamable HTTP endpoint at /mcp. The daemon
// only listens on the owner-only Unix socket, so reaching it already proves
// the caller is the local user; `vocat mcp` bridges stdio clients onto it.
func (s *Server) handleMCP(w http.ResponseWriter, r *http.Request) {
	s.serveMCP(w, r, false)
}

// handleMCPReadOnly serves the read-only tool surface at /mcp/readonly
// (`vocat mcp --read-only`).
func (s *Server) handleMCPReadOnly(w http.ResponseWriter, r *http.Request) {
	s.serveMCP(w, r, true)
}

func (s *Server) serveMCP(w http.ResponseWriter, r *http.Request, readOnly bool) {
	if s.mcp == nil || s.mcp.ReadWrite == nil || s.mcp.ReadOnly == nil {
		writeError(w, http.StatusNotFound, "not_found", "MCP is not enabled")
		return
	}
	// The SDK handler reads the body itself; apply the same size cap the
	// /api JSON surface enforces so MCP posts cannot bypass it.
	r.Body = http.MaxBytesReader(w, r.Body, s.maxRequestBodyBytes)
	handler := s.mcp.ReadWrite
	if readOnly {
		handler = s.mcp.ReadOnly
	}
	handler.ServeHTTP(w, r)
}
