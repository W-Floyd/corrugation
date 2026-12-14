package backend

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/danielgtaylor/huma/v2/humatest"
	"github.com/lestrrat-go/jwx/v2/jwa"
	"github.com/lestrrat-go/jwx/v2/jwk"
	"github.com/lestrrat-go/jwx/v2/jwt"
)

const cfgIssuer = "https://idp.test/application/o/corrugation/"

type cfgAuthEnv struct {
	api    humatest.TestAPI
	key    jwk.Key
	issuer string
}

func cfgNewKey(t *testing.T, kid string) jwk.Key {
	t.Helper()
	raw, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	k, err := jwk.FromRaw(raw)
	if err != nil {
		t.Fatal(err)
	}
	k.Set(jwk.KeyIDKey, kid)
	k.Set(jwk.AlgorithmKey, jwa.RS256)
	return k
}

func cfgSign(t *testing.T, key jwk.Key, issuer, username string, exp time.Time) string {
	t.Helper()
	tok, err := jwt.NewBuilder().
		Issuer(issuer).
		IssuedAt(time.Now().Add(-2*time.Hour)).
		Expiration(exp).
		Claim("preferred_username", username).
		Build()
	if err != nil {
		t.Fatal(err)
	}
	signed, err := jwt.Sign(tok, jwt.WithKey(jwa.RS256, key))
	if err != nil {
		t.Fatal(err)
	}
	return string(signed)
}

// cfgNewAuthAPI mirrors main.go: JWKS from an httptest server, middleware on a
// humatest API, then RegisterHandlers. Resets the DB.
func cfgNewAuthAPI(t *testing.T) *cfgAuthEnv {
	t.Helper()
	resetDB(t)
	key := cfgNewKey(t, "k1")
	pub, err := jwk.PublicKeyOf(key)
	if err != nil {
		t.Fatal(err)
	}
	set := jwk.NewSet()
	set.AddKey(pub)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		json.NewEncoder(w).Encode(set)
	}))
	t.Cleanup(srv.Close)

	prevValidate, prevCfg := ValidateToken, globalAuthConfig
	t.Cleanup(func() { ValidateToken, globalAuthConfig = prevValidate, prevCfg })

	_, api := humatest.New(t)
	api.UseMiddleware(NewAuthMiddleware(api, cfgIssuer, srv.URL, false))
	RegisterHandlers(api)
	return &cfgAuthEnv{api: api, key: key, issuer: cfgIssuer}
}

func (e *cfgAuthEnv) token(t *testing.T, username string) string {
	t.Helper()
	return cfgSign(t, e.key, e.issuer, username, time.Now().Add(time.Hour))
}

func cfgBearer(tok string) string { return "Authorization: Bearer " + tok }

func cfgSetLocalLogin(t *testing.T, on bool) {
	t.Helper()
	if err := SetInitialAllowLocalUsernameLogin(on); err != nil {
		t.Fatal(err)
	}
}

func TestCfgAuthMiddleware(t *testing.T) {
	env := cfgNewAuthAPI(t)
	otherKey := cfgNewKey(t, "k1") // same kid, different material: signature must fail
	valid := env.token(t, "alice")
	expired := cfgSign(t, env.key, env.issuer, "alice", time.Now().Add(-time.Hour))
	wrongIssuer := cfgSign(t, env.key, "https://evil.test/", "alice", time.Now().Add(time.Hour))
	badSig := cfgSign(t, otherKey, env.issuer, "alice", time.Now().Add(time.Hour))

	tests := []struct {
		name      string
		path      string
		headers   []string
		localOn   bool
		want      int
		wantQuery string // username expected from /api/me when want == 200
	}{
		{"valid bearer", "/api/me", []string{cfgBearer(valid)}, false, 200, "alice"},
		{"valid cookie", "/api/me", []string{"Cookie: auth_token=" + valid}, false, 200, "alice"},
		{"missing token", "/api/me", nil, false, 401, ""},
		{"expired", "/api/me", []string{cfgBearer(expired)}, false, 401, ""},
		{"wrong issuer", "/api/me", []string{cfgBearer(wrongIssuer)}, false, 401, ""},
		{"wrong signature", "/api/me", []string{cfgBearer(badSig)}, false, 401, ""},
		{"garbage", "/api/me", []string{cfgBearer("not-a-jwt")}, false, 401, ""},
		{"auth path is open", "/api/auth/config", nil, false, 200, ""},
		{"non-auth api path guarded", "/api/capabilities", nil, false, 401, ""},
		{"local fallback: plain username", "/api/me", []string{cfgBearer("bob")}, true, 200, "bob"},
		{"local on: missing token still 401", "/api/me", nil, true, 401, ""},
		{"local on: valid JWT still wins", "/api/me", []string{cfgBearer(valid)}, true, 200, "alice"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			cfgSetLocalLogin(t, tc.localOn)
			t.Cleanup(func() { cfgSetLocalLogin(t, false) })
			hs := make([]any, len(tc.headers))
			for i, h := range tc.headers {
				hs[i] = h
			}
			resp := env.api.Get(tc.path, hs...)
			if resp.Code != tc.want {
				t.Fatalf("code = %d, want %d: %s", resp.Code, tc.want, resp.Body.String())
			}
			// Only a verified JWT (every signed token here is alice's) earns the mark: not a 401, an open path, or the local fallback.
			wantMark := ""
			if tc.want == 200 && tc.wantQuery == "alice" {
				wantMark = "1"
			}
			if got := resp.Header().Get(SignedInHeader); got != wantMark {
				t.Fatalf("%s = %q, want %q", SignedInHeader, got, wantMark)
			}
			if tc.want == 200 && tc.wantQuery != "" {
				var me MeResponse
				if err := json.Unmarshal(resp.Body.Bytes(), &me); err != nil {
					t.Fatal(err)
				}
				if me.Username != tc.wantQuery {
					t.Fatalf("username = %q, want %q", me.Username, tc.wantQuery)
				}
			}
		})
	}
}

func TestCfgAuthMiddlewareSetsValidateToken(t *testing.T) {
	env := cfgNewAuthAPI(t)
	if ValidateToken == nil {
		t.Fatal("ValidateToken not set")
	}
	if u, err := ValidateToken(env.token(t, "carol")); err != nil || u != "carol" {
		t.Fatalf("got %q, %v", u, err)
	}
	if _, err := ValidateToken("junk"); err == nil {
		t.Fatal("expected error for junk token")
	}
}

func TestCfgUsernameAndUserFromContext(t *testing.T) {
	resetDB(t)
	if got := UsernameFromContext(context.Background()); got != "" {
		t.Fatalf("empty ctx username = %q", got)
	}
	// non-string value under the key must not panic or leak through
	if got := UsernameFromContext(context.WithValue(context.Background(), usernameContextKey, 42)); got != "" {
		t.Fatalf("non-string value = %q", got)
	}

	name, user, id, err := UserFromContext(context.Background())
	if err != nil || name != "" || user != nil || id != nil {
		t.Fatalf("anonymous: %q %v %v %v", name, user, id, err)
	}

	ctx := context.WithValue(context.Background(), usernameContextKey, "dave")
	name, user, id, err = UserFromContext(ctx)
	if err != nil || name != "dave" || user == nil || id == nil || *id != user.ID || user.Username != "dave" {
		t.Fatalf("named: %q %+v %v %v", name, user, id, err)
	}
	var n int64
	db.Model(&User{}).Where("username = ?", "dave").Count(&n)
	if n != 1 {
		t.Fatalf("user rows = %d, want 1", n)
	}
	_, _, id2, _ := UserFromContext(ctx)
	if *id2 != *id {
		t.Fatalf("second lookup changed ID: %d vs %d", *id2, *id)
	}
}

func TestCfgLocalLogin(t *testing.T) {
	api := newTestAPI(t)
	prev := globalAuthConfig
	t.Cleanup(func() { globalAuthConfig = prev })

	body := map[string]string{"username": "erin"}
	if resp := api.Post("/api/auth/local/login", body); resp.Code != http.StatusForbidden {
		t.Fatalf("disabled: %d %s", resp.Code, resp.Body.String())
	}
	cfgSetLocalLogin(t, true)
	resp := api.Post("/api/auth/local/login", body)
	if resp.Code != http.StatusOK {
		t.Fatalf("enabled: %d %s", resp.Code, resp.Body.String())
	}
	var out struct{ Username string }
	json.Unmarshal(resp.Body.Bytes(), &out)
	if out.Username != "erin" {
		t.Fatalf("username = %q", out.Username)
	}
	if resp := api.Post("/api/auth/local/login", map[string]string{}); resp.Code != http.StatusUnprocessableEntity {
		t.Fatalf("missing username: %d", resp.Code)
	}
}

func TestCfgAuthConfigEndpoint(t *testing.T) {
	api := newTestAPI(t)
	prev := globalAuthConfig
	t.Cleanup(func() { globalAuthConfig = prev })
	SetAuthConfig(AuthFrontendConfig{Enabled: true, ClientID: "cid", AuthorizationEndpoint: "https://a", TokenEndpoint: "https://t"})

	get := func() AuthFrontendConfig {
		resp := api.Get("/api/auth/config")
		if resp.Code != 200 {
			t.Fatalf("code %d", resp.Code)
		}
		var c AuthFrontendConfig
		json.Unmarshal(resp.Body.Bytes(), &c)
		return c
	}
	c := get()
	if !c.Enabled || c.ClientID != "cid" || c.AuthorizationEndpoint != "https://a" || c.TokenEndpoint != "https://t" || c.AllowLocalUsernameLogin {
		t.Fatalf("%+v", c)
	}
	// AllowLocalUsernameLogin always comes from the DB row, not from SetAuthConfig.
	cfgSetLocalLogin(t, true)
	if !get().AllowLocalUsernameLogin {
		t.Fatal("DB flag not reflected")
	}
}

func TestCfgFetchOIDCConfig(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Write([]byte(`{"issuer":"i","jwks_uri":"j","authorization_endpoint":"a","token_endpoint":"t"}`))
	}))
	defer srv.Close()
	c, err := FetchOIDCConfig(srv.URL, false)
	if err != nil || *c != (OIDCConfig{Issuer: "i", JWKSURI: "j", AuthorizationEndpoint: "a", TokenEndpoint: "t"}) {
		t.Fatalf("%+v %v", c, err)
	}
	bad := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.Write([]byte("<html>")) }))
	defer bad.Close()
	if _, err := FetchOIDCConfig(bad.URL, false); err == nil {
		t.Fatal("expected decode error")
	}
}

func TestCfgFirstAdminAndAdminGating(t *testing.T) {
	env := cfgNewAuthAPI(t)
	alice, bob := cfgBearer(env.token(t, "alice")), cfgBearer(env.token(t, "bob"))

	me := func(h string) MeResponse {
		resp := env.api.Get("/api/me", h)
		if resp.Code != 200 {
			t.Fatalf("me: %d %s", resp.Code, resp.Body.String())
		}
		var m MeResponse
		json.Unmarshal(resp.Body.Bytes(), &m)
		return m
	}
	if m := me(alice); !m.IsAdmin || !m.JustBecameAdmin {
		t.Fatalf("first user should be promoted: %+v", m)
	}
	if m := me(alice); !m.IsAdmin || m.JustBecameAdmin {
		t.Fatalf("promotion must be one-shot: %+v", m)
	}
	if m := me(bob); m.IsAdmin || m.JustBecameAdmin {
		t.Fatalf("second user must not be admin: %+v", m)
	}

	adminOnly := []struct {
		method, path string
		body         any
	}{
		{"GET", "/api/users", nil},
		{"PUT", "/api/users/bob/admin", map[string]bool{"isAdmin": true}},
		{"GET", "/api/backfill/preview", nil},
		{"POST", "/api/backfill/records", nil},
		{"POST", "/api/backfill/artifacts", nil},
		{"POST", "/api/backfill/suggestions", nil},
		{"POST", "/api/backfill/legacy-embeddings", nil},
		{"PUT", "/api/config/global", cfgFullGlobalBody()},
	}
	for _, tc := range adminOnly {
		t.Run(tc.method+" "+tc.path, func(t *testing.T) {
			do := func(h string) int {
				args := []any{h}
				if tc.body != nil {
					args = append(args, tc.body)
				}
				return env.api.Do(tc.method, tc.path, args...).Code
			}
			if got := do(bob); got != http.StatusForbidden {
				t.Fatalf("non-admin: %d", got)
			}
			if got := do(cfgBearer("")); got != http.StatusUnauthorized {
				t.Fatalf("no token: %d", got)
			}
		})
	}

	if resp := env.api.Get("/api/users", alice); resp.Code != 200 {
		t.Fatalf("admin list users: %d", resp.Code)
	} else {
		var users []UserInfo
		json.Unmarshal(resp.Body.Bytes(), &users)
		if len(users) != 2 {
			t.Fatalf("users = %+v", users)
		}
	}
	if resp := env.api.Get("/api/backfill/preview", alice); resp.Code != 200 {
		t.Fatalf("admin preview: %d %s", resp.Code, resp.Body.String())
	}

	// self-demotion blocked; unknown user 404; grant works and takes effect immediately
	if resp := env.api.Put("/api/users/alice/admin", alice, map[string]bool{"isAdmin": false}); resp.Code != 403 {
		t.Fatalf("self demote: %d", resp.Code)
	}
	if resp := env.api.Put("/api/users/nobody/admin", alice, map[string]bool{"isAdmin": true}); resp.Code != 404 {
		t.Fatalf("unknown user: %d", resp.Code)
	}
	if resp := env.api.Put("/api/users/bob/admin", alice, map[string]bool{"isAdmin": true}); resp.Code != 200 {
		t.Fatalf("grant: %d %s", resp.Code, resp.Body.String())
	}
	if !me(bob).IsAdmin {
		t.Fatal("grant not visible (stale user cache?)")
	}
	if resp := env.api.Put("/api/users/alice/admin", bob, map[string]bool{"isAdmin": false}); resp.Code != 200 {
		t.Fatalf("revoke by other admin: %d", resp.Code)
	}
	if resp := env.api.Get("/api/users", alice); resp.Code != 403 {
		t.Fatalf("revoked admin still admin: %d", resp.Code)
	}
}

func TestCfgAnonymousRequireAdmin(t *testing.T) {
	api := newTestAPI(t)
	// auth disabled: no user concept, admin endpoints are open
	if resp := api.Get("/api/users"); resp.Code != 200 {
		t.Fatalf("%d", resp.Code)
	}
	// auth enabled but the token resolves to an empty username: not admin
	prev := ValidateToken
	t.Cleanup(func() { ValidateToken = prev })
	ValidateToken = func(string) (string, error) { return "", nil }
	if err := requireAdmin(context.Background()); err == nil {
		t.Fatal("empty username must not be admin")
	}
}

func TestCfgMultiUserIsolation(t *testing.T) {
	env := cfgNewAuthAPI(t)
	alice, bob := cfgBearer(env.token(t, "alice")), cfgBearer(env.token(t, "bob"))

	create := func(h string, body map[string]any) (int, uint) {
		resp := env.api.Post("/api/record", h, body)
		var r Record
		json.Unmarshal(resp.Body.Bytes(), &r)
		return resp.Code, r.ID
	}
	list := func(h string) []Record {
		resp := env.api.Get("/api/records?global=true", h)
		if resp.Code != 200 {
			t.Fatalf("list: %d %s", resp.Code, resp.Body.String())
		}
		var rs []Record
		json.Unmarshal(resp.Body.Bytes(), &rs)
		return rs
	}

	code, aliceID := create(alice, map[string]any{"Title": "alice lamp", "ReferenceNumber": "R1"})
	if code != 200 {
		t.Fatalf("alice create: %d", code)
	}
	// per-owner unique reference numbers: bob may reuse R1, alice may not
	if code, _ = create(bob, map[string]any{"Title": "bob lamp", "ReferenceNumber": "R1"}); code != 200 {
		t.Fatalf("bob create same ref: %d", code)
	}
	if code, _ = create(alice, map[string]any{"Title": "dup", "ReferenceNumber": "R1"}); code != http.StatusConflict {
		t.Fatalf("alice dup ref: %d", code)
	}

	for name, h := range map[string]string{"alice": alice, "bob": bob} {
		rs := list(h)
		if len(rs) != 1 || rs[0].OwnerID == nil || !strings.Contains(*rs[0].Title, name) {
			t.Fatalf("%s sees %+v", name, rs)
		}
	}

	id := strconv.Itoa(int(aliceID))
	for _, tc := range []struct {
		name   string
		method string
		body   any
	}{
		{"get", "GET", nil},
		{"put", "PUT", map[string]any{"Title": "hijacked"}},
		{"patch", "PATCH", map[string]any{"Title": "hijacked"}},
		{"delete", "DELETE", nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			args := []any{bob}
			if tc.body != nil {
				args = append(args, tc.body)
			}
			resp := env.api.Do(tc.method, "/api/record/"+id, args...)
			if resp.Code != http.StatusNotFound {
				t.Fatalf("bob %s alice's record: %d %s", tc.method, resp.Code, resp.Body.String())
			}
		})
	}

	var got Record
	resp := env.api.Get("/api/record/"+id, alice)
	json.Unmarshal(resp.Body.Bytes(), &got)
	if resp.Code != 200 || got.Title == nil || *got.Title != "alice lamp" {
		t.Fatalf("alice's record damaged: %d %s", resp.Code, resp.Body.String())
	}

	if resp := env.api.Delete("/api/record/"+id, alice); resp.Code != 204 && resp.Code != 200 {
		t.Fatalf("alice delete own: %d", resp.Code)
	}
	if rs := list(bob); len(rs) != 1 {
		t.Fatalf("bob lost records: %+v", rs)
	}
}

func TestCfgUserCacheInvalidation(t *testing.T) {
	resetDB(t)
	u, err := loadUser("frank")
	if err != nil {
		t.Fatal(err)
	}
	if v, ok := userCache.Load("frank"); !ok || v.(User).ID != u.ID {
		t.Fatal("loadUser should populate cache")
	}
	if err := db.Model(&User{}).Where("username = ?", "frank").Update("is_admin", true).Error; err != nil {
		t.Fatal(err)
	}
	if u2, _ := loadUser("frank"); u2.IsAdmin {
		t.Fatal("cache should still serve stale row until invalidated")
	}
	invalidateUserCache("frank")
	if u3, _ := loadUser("frank"); !u3.IsAdmin {
		t.Fatal("invalidate did not force reload")
	}
	m := "model-x"
	if err := saveUser(User{Username: "frank", InfinityTextModel: &m}); err != nil {
		t.Fatal(err)
	}
	if u4, _ := loadUser("frank"); u4.InfinityTextModel == nil || *u4.InfinityTextModel != m {
		t.Fatal("saveUser should update row and cache")
	}
	var n int64
	db.Model(&User{}).Where("username = ?", "frank").Count(&n)
	if n != 1 {
		t.Fatalf("rows = %d", n)
	}
}

func TestCfgCrossUserReferences(t *testing.T) {
	env := cfgNewAuthAPI(t)
	alice, bob := cfgBearer(env.token(t, "alice")), cfgBearer(env.token(t, "bob"))
	au, _ := loadUser("alice")
	parent := cfgMkRecord(t, "alice parent", &au.ID)
	art := cfgMkArtifact(t, &parent.ID, &au.ID)
	_ = alice

	t.Run("parent in another user's tree", func(t *testing.T) {
		resp := env.api.Post("/api/record", bob, map[string]any{"Title": "child", "ParentID": parent.ID})
		if resp.Code == 200 {
			t.Fatalf("bob attached a child to alice's record: %s", resp.Body.String())
		}
	})
	t.Run("artifact owned by another user", func(t *testing.T) {
		resp := env.api.Post("/api/record", bob, map[string]any{"Title": "mine now", "Artifacts": []uint{art.ID}})
		if resp.Code == 200 {
			t.Fatalf("bob attached alice's artifact: %s", resp.Body.String())
		}
	})
	t.Run("bob cannot read alice's artifact", func(t *testing.T) {
		if resp := env.api.Get(fmt.Sprintf("/api/artifact/%d", art.ID), bob); resp.Code != http.StatusNotFound {
			t.Fatalf("status %d", resp.Code)
		}
	})
}
