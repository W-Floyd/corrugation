package backend

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func cfgHubSize() int {
	wsHub.mu.Lock()
	defer wsHub.mu.Unlock()
	return len(wsHub.clients)
}

func cfgWaitHub(t *testing.T, n int) {
	t.Helper()
	cfgEventually(t, "hub size", func() bool { return cfgHubSize() == n })
}

// cfgWSServer serves WsHandler with ValidateToken stubbed: token "tok-<name>"
// resolves to <name>, anything else is invalid. Restores globals on cleanup.
func cfgWSServer(t *testing.T) *httptest.Server {
	t.Helper()
	resetDB(t)
	prev := ValidateToken
	ValidateToken = func(tok string) (string, error) {
		if n, ok := strings.CutPrefix(tok, "tok-"); ok {
			return n, nil
		}
		return "", http.ErrNoCookie
	}
	srv := httptest.NewServer(http.HandlerFunc(WsHandler))
	t.Cleanup(func() {
		srv.Close()
		ValidateToken = prev
	})
	return srv
}

// cfgDial connects and waits until the server has registered the connection.
func cfgDial(t *testing.T, srv *httptest.Server, query string, header http.Header) *cfgWSConn {
	t.Helper()
	before := cfgHubSize()
	url := "ws" + strings.TrimPrefix(srv.URL, "http") + "/ws" + query
	c, resp, err := websocket.DefaultDialer.Dial(url, header)
	if err != nil {
		t.Fatalf("dial %s: %v", url, err)
	}
	if resp != nil {
		resp.Body.Close()
	}
	t.Cleanup(func() { c.Close() })
	cfgWaitHub(t, before+1)
	return cfgPump(c)
}

// cfgWSConn pumps reads into a channel: gorilla connections are unusable after
// a read deadline fires, so timeouts must happen on the channel instead.
type cfgWSConn struct {
	*websocket.Conn
	msgs chan string
}

func cfgPump(c *websocket.Conn) *cfgWSConn {
	w := &cfgWSConn{Conn: c, msgs: make(chan string, 16)}
	go func() {
		for {
			_, b, err := c.ReadMessage()
			if err != nil {
				close(w.msgs)
				return
			}
			w.msgs <- string(b)
		}
	}()
	return w
}

func cfgRecv(c *cfgWSConn, wait time.Duration) (string, bool) {
	select {
	case m, ok := <-c.msgs:
		return m, ok
	case <-time.After(wait):
		return "", false
	}
}

func TestCfgWSRouting(t *testing.T) {
	srv := cfgWSServer(t)
	aliceA := cfgDial(t, srv, "?token=tok-alice", nil)
	aliceB := cfgDial(t, srv, "", http.Header{"Authorization": {"Bearer tok-alice"}})
	bob := cfgDial(t, srv, "", http.Header{"Cookie": {"auth_token=tok-bob"}})
	anon := cfgDial(t, srv, "", nil)
	clients := map[string]*cfgWSConn{"aliceA": aliceA, "aliceB": aliceB, "bob": bob, "anon": anon}

	tests := []struct {
		name string
		send func()
		want map[string]bool // who must receive the message
		msg  string
	}{
		{"to alice reaches only her connections", func() { BroadcastToUser("alice", "hi-alice") },
			map[string]bool{"aliceA": true, "aliceB": true}, "hi-alice"},
		{"to bob", func() { BroadcastToUser("bob", "hi-bob") }, map[string]bool{"bob": true}, "hi-bob"},
		{"unknown user reaches nobody", func() { BroadcastToUser("carol", "x") }, map[string]bool{}, ""},
		{"BroadcastAll reaches everyone", func() { BroadcastAll("everyone") },
			map[string]bool{"aliceA": true, "aliceB": true, "bob": true, "anon": true}, "everyone"},
		{"Broadcast sends update to everyone", Broadcast,
			map[string]bool{"aliceA": true, "aliceB": true, "bob": true, "anon": true}, "update"},
		// "" means "no filter" in hub.broadcast, so an anonymous target fans out to all
		{"empty username fans out to all", func() { BroadcastToUser("", "anon-msg") },
			map[string]bool{"aliceA": true, "aliceB": true, "bob": true, "anon": true}, "anon-msg"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			tc.send()
			for name, c := range clients {
				got, ok := cfgRecv(c, 300*time.Millisecond)
				if tc.want[name] {
					if !ok || got != tc.msg {
						t.Errorf("%s: got %q ok=%v, want %q", name, got, ok, tc.msg)
					}
				} else if ok {
					t.Errorf("%s unexpectedly received %q", name, got)
				}
			}
		})
	}
}

func TestCfgWSInvalidTokenIsAnonymous(t *testing.T) {
	srv := cfgWSServer(t)
	bad := cfgDial(t, srv, "?token=garbage", nil)
	bob := cfgDial(t, srv, "?token=tok-bob", nil)

	BroadcastToUser("bob", "for-bob")
	if got, ok := cfgRecv(bob, time.Second); !ok || got != "for-bob" {
		t.Fatalf("bob: %q %v", got, ok)
	}
	if got, ok := cfgRecv(bad, 200*time.Millisecond); ok {
		t.Fatalf("invalid token must not receive user-targeted messages, got %q", got)
	}
}

func TestCfgWSUnregistersOnClose(t *testing.T) {
	srv := cfgWSServer(t)
	c1 := cfgDial(t, srv, "?token=tok-a", nil)
	cfgDial(t, srv, "?token=tok-b", nil)
	c1.Close()
	cfgWaitHub(t, 1)
	BroadcastAll("still alive") // must not panic or block with a dead peer gone
}

func TestCfgWSNonWebSocketRequest(t *testing.T) {
	srv := cfgWSServer(t)
	resp, err := http.Get(srv.URL + "/ws")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status %d, want 400 from the upgrader", resp.StatusCode)
	}
	if cfgHubSize() != 0 {
		t.Fatal("failed upgrade must not register a client")
	}
}

func TestCfgUsernameFromRequest(t *testing.T) {
	prev := ValidateToken
	t.Cleanup(func() { ValidateToken = prev })
	stub := func(tok string) (string, error) {
		if n, ok := strings.CutPrefix(tok, "tok-"); ok {
			return n, nil
		}
		return "", http.ErrNoCookie
	}

	tests := []struct {
		name       string
		validate   func(string) (string, error)
		localLogin bool
		url        string
		header     http.Header
		cookie     string
		want       string
	}{
		{"auth disabled ignores tokens", nil, false, "/ws?token=tok-a", nil, "", ""},
		{"query token", stub, false, "/ws?token=tok-a", nil, "", "a"},
		{"bearer header", stub, false, "/ws", http.Header{"Authorization": {"Bearer tok-b"}}, "", "b"},
		{"cookie", stub, false, "/ws", nil, "tok-c", "c"},
		{"query wins over header and cookie", stub, false, "/ws?token=tok-q", http.Header{"Authorization": {"Bearer tok-h"}}, "tok-c", "q"},
		{"header wins over cookie", stub, false, "/ws", http.Header{"Authorization": {"Bearer tok-h"}}, "tok-c", "h"},
		{"no token", stub, false, "/ws", nil, "", ""},
		{"invalid token, local login off", stub, false, "/ws?token=bob", nil, "", ""},
		{"invalid token, local login on: token is the username", stub, true, "/ws?token=bob", nil, "", "bob"},
		{"no token, local login on", stub, true, "/ws", nil, "", ""},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			resetDB(t)
			ValidateToken = tc.validate
			if err := SetInitialAllowLocalUsernameLogin(tc.localLogin); err != nil {
				t.Fatal(err)
			}
			r := httptest.NewRequest(http.MethodGet, tc.url, nil)
			for k, v := range tc.header {
				r.Header[k] = v
			}
			if tc.cookie != "" {
				r.AddCookie(&http.Cookie{Name: "auth_token", Value: tc.cookie})
			}
			if got := usernameFromRequest(r); got != tc.want {
				t.Fatalf("got %q, want %q", got, tc.want)
			}
		})
	}
}

// Every successful record mutation must tell other open clients to reload;
// otherwise a record added on one device never appears on another.
func TestCfgWSRecordMutationsNotify(t *testing.T) {
	api := newTestAPI(t)
	srv := cfgWSServer(t)
	client := cfgDial(t, srv, "", nil)

	var id int
	tests := []struct {
		name   string
		do     func() int
		notify bool
	}{
		{"create", func() int {
			resp := api.Post("/api/record", map[string]any{"Title": "from phone"})
			var r Record
			json.Unmarshal(resp.Body.Bytes(), &r)
			id = int(r.ID)
			return resp.Code
		}, true},
		{"replace", func() int { return api.Put(fmt.Sprintf("/api/record/%d", id), map[string]any{"Title": "renamed"}).Code }, true},
		{"patch", func() int { return api.Patch(fmt.Sprintf("/api/record/%d", id), map[string]any{"Quantity": 2}).Code }, true},
		{"failed patch", func() int { return api.Patch("/api/record/99999", map[string]any{"Quantity": 2}).Code }, false},
		{"delete", func() int { return api.Delete(fmt.Sprintf("/api/record/%d", id)).Code }, true},
		{"reset", func() int { return api.Post("/api/reset").Code }, true},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			code := tc.do()
			if ok := code < 300; ok != tc.notify {
				t.Fatalf("status %d", code)
			}
			// Other messages (e.g. embedding_server_offline) may interleave.
			updated := false
			for {
				got, ok := cfgRecv(client, 300*time.Millisecond)
				if !ok {
					break
				}
				updated = updated || got == "update"
			}
			if updated != tc.notify {
				t.Errorf("update sent = %v, want %v", updated, tc.notify)
			}
		})
	}
}
