package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
)

// fakeServer 模拟服务端 /api/admin/tokens，记录收到的密钥头
func fakeServer(t *testing.T, gotKey *string) *httptest.Server {
	return httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		*gotKey = r.Header.Get("X-CrossDesk-Internal-Key")
		w.Header().Set("Content-Type", "application/json")
		switch {
		case r.Method == "GET" && r.URL.Path == "/api/admin/tokens":
			io.WriteString(w, `{"tokens":[{"id":1,"name":"默认","token":"cdt_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","revoked":false,"created_at":1,"last_used_at":0,"last_used_ip":"","device_count":0}],"allow_tokenless":false,"rejected_24h":{"missing":0,"invalid":0,"banned":0}}`)
		case r.Method == "POST" && r.URL.Path == "/api/admin/tokens":
			b, _ := io.ReadAll(r.Body)
			var in map[string]string
			json.Unmarshal(b, &in)
			w.WriteHeader(201)
			json.NewEncoder(w).Encode(map[string]any{"id": 2, "name": in["name"], "token": "cdt_BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", "revoked": false})
		case r.Method == "POST" && r.URL.Path == "/api/admin/tokens/1/revoke":
			io.WriteString(w, `{"id":1,"name":"默认","revoked":true}`)
		default:
			w.WriteHeader(404)
			io.WriteString(w, `{"error":"not_found","message":"接口不存在"}`)
		}
	}))
}

func writeSettings(t *testing.T, extra string) string {
	p := filepath.Join(t.TempDir(), "settings.env")
	os.WriteFile(p, []byte("CD_SIGNAL_PORT=9099\nCD_INTERNAL_KEY=k3y\n"+extra), 0o600)
	return p
}

func TestTokenClientSendsKey(t *testing.T) {
	var got string
	srv := fakeServer(t, &got)
	defer srv.Close()
	c := &TokenClient{SettingsFile: writeSettings(t, ""), BaseURL: srv.URL}
	code, body, err := c.Do("GET", "", nil)
	if err != nil || code != 200 || !strings.Contains(string(body), "默认") {
		t.Fatalf("code=%d err=%v body=%s", code, err, body)
	}
	if got != "k3y" {
		t.Fatalf("内部密钥头=%q", got)
	}
}

func TestTokenCLI(t *testing.T) {
	var got string
	srv := fakeServer(t, &got)
	defer srv.Close()
	c := &TokenClient{SettingsFile: writeSettings(t, ""), BaseURL: srv.URL}
	var out bytes.Buffer
	if err := runToken(c, []string{"list"}, &out); err != nil || !strings.Contains(out.String(), "默认") {
		t.Fatalf("list：%v %s", err, out.String())
	}
	out.Reset()
	if err := runToken(c, []string{"add", "Cob 手机"}, &out); err != nil || !strings.Contains(out.String(), "cdt_BBBB") {
		t.Fatalf("add：%v %s", err, out.String())
	}
	out.Reset()
	if err := runToken(c, []string{"revoke", "默认"}, &out); err != nil {
		t.Fatalf("revoke by name：%v", err)
	}
	if err := runToken(c, []string{"revoke", "cdt_AAAA"}, &out); err != nil {
		t.Fatalf("revoke by prefix：%v", err)
	}
	if err := runToken(c, []string{"revoke", "不存在"}, &out); err == nil {
		t.Fatal("找不到的令牌应报错")
	}
	if err := runToken(c, []string{"bogus"}, &out); err == nil {
		t.Fatal("未知子命令应报错")
	}
}

func TestConfigTokensAdminOnly(t *testing.T) {
	var got string
	srv := fakeServer(t, &got)
	defer srv.Close()
	a := &API{SettingsFile: writeSettings(t, ""), Tokens: &TokenClient{BaseURL: srv.URL}}
	a.Tokens.SettingsFile = a.SettingsFile
	req := httptest.NewRequest("GET", "/config/api/tokens", nil)
	rec := httptest.NewRecorder()
	a.ServeHTTP(rec, req)
	if rec.Code != 403 {
		t.Fatalf("非管理员应 403，得到 %d", rec.Code)
	}
	req = httptest.NewRequest("GET", "/config/api/tokens", nil)
	req.Header.Set("X-Trim-Isadmin", "true")
	rec = httptest.NewRecorder()
	a.ServeHTTP(rec, req)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), "默认") {
		t.Fatalf("管理员 GET：%d %s", rec.Code, rec.Body.String())
	}
	req = httptest.NewRequest("POST", "/config/api/tokens/1/revoke", strings.NewReader("{}"))
	req.Header.Set("X-Trim-Isadmin", "true")
	rec = httptest.NewRecorder()
	a.ServeHTTP(rec, req)
	if rec.Code != 200 {
		t.Fatalf("revoke：%d", rec.Code)
	}
	for _, p := range []string{"/config/api/tokens/1/../../stats", "/config/api/tokens/x/revoke", "/config/api/tokens/1/explode"} {
		req = httptest.NewRequest("POST", p, nil)
		req.Header.Set("X-Trim-Isadmin", "true")
		rec = httptest.NewRecorder()
		a.ServeHTTP(rec, req)
		if rec.Code != 404 {
			t.Errorf("%s 应 404，得到 %d", p, rec.Code)
		}
	}
}

// 上游 websocketpp 回完 HTTP 请求就关连接，却不带 Connection: close。
// 客户端若复用连接，紧接着的 POST 会拿到 EOF（Go 不会重试 POST）。
func TestTokenClientNoConnectionReuse(t *testing.T) {
	var conns int32
	srv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hj, ok := w.(http.Hijacker)
		if !ok {
			t.Fatal("no hijacker")
		}
		c, buf, err := hj.Hijack()
		if err != nil {
			t.Fatal(err)
		}
		body := `{"tokens":[]}`
		fmt.Fprintf(buf, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s", len(body), body)
		buf.Flush()
		// 同一连接上再来请求时直接断开不回应：等同于客户端恰好在服务端关连接时复用了它
		go func() { b := make([]byte, 1); buf.Read(b); c.Close() }()
	}))
	srv.Config.ConnState = func(_ net.Conn, s http.ConnState) {
		if s == http.StateNew {
			atomic.AddInt32(&conns, 1)
		}
	}
	srv.StartTLS()
	defer srv.Close()
	c := &TokenClient{SettingsFile: writeSettings(t, ""), BaseURL: srv.URL}
	for i := 0; i < 3; i++ {
		if _, _, err := c.Do("GET", "", nil); err != nil {
			t.Fatalf("GET %d：%v", i, err)
		}
		if _, _, err := c.Do("POST", "/1/revoke", map[string]string{}); err != nil {
			t.Fatalf("POST %d：%v", i, err)
		}
	}
	if n := atomic.LoadInt32(&conns); n != 6 {
		t.Fatalf("连接数=%d，应为每个请求一条（6）", n)
	}
}
