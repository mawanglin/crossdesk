package main

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func newTestRouter(t *testing.T, adminUpstream string) *Router {
	api, _, _ := newTestAPI(t)
	web := t.TempDir()
	os.WriteFile(filepath.Join(web, "index.html"), []byte("WEB"), 0o644)
	cfg := t.TempDir()
	os.WriteFile(filepath.Join(cfg, "index.html"), []byte("CFG"), 0o644)
	return &Router{Prefix: "/app/crossdesk-server", API: api, ConfigDir: cfg, WebDir: web, AdminUpstream: adminUpstream}
}

func get(h http.Handler, path string) *httptest.ResponseRecorder {
	rr := httptest.NewRecorder()
	h.ServeHTTP(rr, httptest.NewRequest("GET", path, nil))
	return rr
}

func TestRootRedirectsToConfig(t *testing.T) {
	rr := get(newTestRouter(t, ""), "/app/crossdesk-server/")
	if rr.Code != http.StatusFound || rr.Header().Get("Location") != "/app/crossdesk-server/config/" {
		t.Fatalf("%d %s", rr.Code, rr.Header().Get("Location"))
	}
}

func TestStaticAndConfigJS(t *testing.T) {
	r := newTestRouter(t, "")
	if b := get(r, "/app/crossdesk-server/config/").Body.String(); b != "CFG" {
		t.Fatal(b)
	}
	if b := get(r, "/app/crossdesk-server/web/").Body.String(); b != "WEB" {
		t.Fatal(b)
	}
	rr := get(r, "/app/crossdesk-server/web/config.js")
	if !strings.Contains(rr.Body.String(), "wss://nas.example.com:9099") || !strings.HasPrefix(rr.Header().Get("Content-Type"), "application/javascript") {
		t.Fatalf("%s %s", rr.Header().Get("Content-Type"), rr.Body.String())
	}
}

func TestAdminProxyStripsPrefixAndRewritesRedirect(t *testing.T) {
	up := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/admin" {
			http.Redirect(w, r, "/admin/", http.StatusFound)
			return
		}
		w.Write([]byte("UP:" + r.URL.Path))
	}))
	defer up.Close()
	r := newTestRouter(t, up.URL)
	if b := get(r, "/app/crossdesk-server/api/admin/stats").Body.String(); b != "UP:/api/admin/stats" {
		t.Fatal(b)
	}
	if loc := get(r, "/app/crossdesk-server/admin").Header().Get("Location"); loc != "/app/crossdesk-server/admin/" {
		t.Fatal(loc)
	}
}

func TestPathTraversalBlocked(t *testing.T) {
	if rr := get(newTestRouter(t, ""), "/app/crossdesk-server/web/../../etc/passwd"); rr.Code == 200 && strings.Contains(rr.Body.String(), "root:") {
		t.Fatal("目录穿越")
	}
}
