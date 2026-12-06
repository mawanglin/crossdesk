package main

import (
	"net"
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
	cfg := get(r, "/app/crossdesk-server/config/")
	if b := cfg.Body.String(); b != "CFG" {
		t.Fatal(b)
	}
	// 静态页面每次都向服务器确认，升级后不会继续用缓存里的旧样式。
	if cc := cfg.Header().Get("Cache-Control"); cc != "no-cache" {
		t.Fatalf("Cache-Control = %q", cc)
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

func TestAdminDisabledWhenNoAdminUser(t *testing.T) {
	r := newTestRouter(t, "")
	if rr := get(r, "/app/crossdesk-server/admin/"); rr.Code != 503 || !strings.Contains(rr.Body.String(), "管理后台未启用") {
		t.Fatalf("%d %s", rr.Code, rr.Body.String())
	}
}

func TestAdminUpstreamReadFromCurrentSettings(t *testing.T) {
	up := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.Write([]byte("UP:" + r.URL.Path)) }))
	defer up.Close()
	r := newTestRouter(t, "")
	if rr := get(r, "/app/crossdesk-server/admin/"); rr.Code != 503 {
		t.Fatalf("未启用时应 503：%d", rr.Code)
	}
	_, port, _ := net.SplitHostPort(strings.TrimPrefix(up.URL, "https://"))
	cur, _ := ParseSettings(r.API.SettingsFile)
	if err := WriteSettings(r.API.SettingsFile, cur, map[string]string{"CD_ADMIN_USER": "a", "CD_ADMIN_PASS": "b", "CD_SIGNAL_PORT": port}); err != nil {
		t.Fatal(err)
	}
	if b := get(r, "/app/crossdesk-server/admin/x").Body.String(); b != "UP:/admin/x" {
		t.Fatalf("运行中改配置后应立即生效：%s", b)
	}
}

func TestAdminSettingsParseFailureIs500(t *testing.T) {
	r := newTestRouter(t, "")
	r.API.SettingsFile = t.TempDir()
	if rr := get(r, "/app/crossdesk-server/admin/"); rr.Code != 500 {
		t.Fatalf("应 500，实际 %d", rr.Code)
	}
}

func TestConfigJSParseFailureIs500(t *testing.T) {
	r := newTestRouter(t, "")
	r.API.SettingsFile = t.TempDir()
	if rr := get(r, "/app/crossdesk-server/web/config.js"); rr.Code != 500 {
		t.Fatalf("应 500，实际 %d", rr.Code)
	}
}

func TestAdminProxyUsesSharedTransport(t *testing.T) {
	r := newTestRouter(t, "https://127.0.0.1:1")
	r.init()
	tr, rp := r.transport, r.proxy
	get(r, "/app/crossdesk-server/admin/")
	get(r, "/app/crossdesk-server/admin/")
	if r.transport != tr || r.proxy != rp || !tr.DisableKeepAlives || !tr.TLSClientConfig.InsecureSkipVerify {
		t.Fatal("Transport 和 ReverseProxy 应只建一次且参数正确")
	}
}

func TestNoDirectoryListingAndNoTraversal(t *testing.T) {
	r := newTestRouter(t, "")
	os.MkdirAll(filepath.Join(r.WebDir, "assets"), 0o755)
	os.WriteFile(filepath.Join(r.WebDir, "assets", "a.js"), []byte("A"), 0o644)
	if rr := get(r, "/app/crossdesk-server/web/assets/"); rr.Code != http.StatusNotFound {
		t.Fatalf("目录无 index.html 时应 404，实际 %d：%s", rr.Code, rr.Body.String())
	}
	if b := get(r, "/app/crossdesk-server/web/assets/a.js").Body.String(); b != "A" {
		t.Fatal(b)
	}
	for _, p := range []string{"/app/crossdesk-server/web/../config/index.html", "/app/crossdesk-server/web/%2e%2e/%2e%2e/settings.env",
		"/app/crossdesk-server/config/..%2f..%2fsettings.env"} {
		if b := get(r, p).Body.String(); strings.Contains(b, "CD_") {
			t.Fatalf("%s 泄露了配置：%s", p, b)
		}
	}
}

func TestAdminSlashMapsToUpstreamAdmin(t *testing.T) {
	var got string
	up := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { got = r.URL.Path }))
	defer up.Close()
	r := newTestRouter(t, up.URL)
	if rr := get(r, "/app/crossdesk-server/admin"); rr.Code != http.StatusFound || rr.Header().Get("Location") != "/app/crossdesk-server/admin/" {
		t.Fatalf("%d %s", rr.Code, rr.Header().Get("Location"))
	}
	get(r, "/app/crossdesk-server/admin/")
	if got != "/admin" {
		t.Fatalf("上游收到 %q，应为 /admin", got)
	}
}

func TestAdminCookieDropsSecureAndScopesPath(t *testing.T) {
	up := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Add("Set-Cookie", "cd_admin_session=abc; HttpOnly; Secure; SameSite=Strict; Path=/")
		w.Write([]byte("ok"))
	}))
	defer up.Close()
	rr := get(newTestRouter(t, up.URL), "/app/crossdesk-server/api/admin/login")
	got := rr.Header().Get("Set-Cookie")
	if got != "cd_admin_session=abc; HttpOnly; SameSite=Strict; Path=/app/crossdesk-server/" {
		t.Fatalf("%q", got)
	}
}

func TestAdminProxyStripsInternalKey(t *testing.T) {
	up := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-CrossDesk-Internal-Key") != "" {
			t.Error("上游不应收到内部密钥头")
		}
		w.WriteHeader(http.StatusNoContent)
	}))
	defer up.Close()
	rt := newTestRouter(t, up.URL)
	req := httptest.NewRequest(http.MethodGet, rt.Prefix+"/api/admin/stats", nil)
	req.Header.Set("X-CrossDesk-Internal-Key", "x")
	rec := httptest.NewRecorder()
	rt.ServeHTTP(rec, req)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("上游应返回 204，实际 %d", rec.Code)
	}
}

// 信令服务回完就关连接却不带 Connection: close；代理复用连接时 POST 会变成 502。
func TestAdminProxyNoConnectionReuse(t *testing.T) {
	up := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, buf, err := w.(http.Hijacker).Hijack()
		if err != nil {
			t.Fatal(err)
		}
		buf.WriteString("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
		buf.Flush()
		go func() { b := make([]byte, 1); buf.Read(b); c.Close() }()
	}))
	up.StartTLS()
	defer up.Close()
	rt := newTestRouter(t, up.URL)
	for i := 0; i < 20; i++ {
		m := []string{http.MethodGet, http.MethodPost}[i%2]
		rec := httptest.NewRecorder()
		rt.ServeHTTP(rec, httptest.NewRequest(m, rt.Prefix+"/api/admin/stats", strings.NewReader("{}")))
		if rec.Code != http.StatusOK {
			t.Fatalf("第 %d 个请求（%s）：%d", i, m, rec.Code)
		}
	}
}
