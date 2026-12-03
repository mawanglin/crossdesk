package main

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestValidateFileCertSource(t *testing.T) {
	cur := DefaultSettings()
	if err := ValidateUpdate(map[string]string{"CD_CERT_SOURCE": "file"}, cur); err == nil {
		t.Fatal("file 模式没填证书路径应被拒绝")
	}
	ok := map[string]string{"CD_CERT_SOURCE": "file", "CD_CERT_FILE": "/etc/letsencrypt/live/a.example.com/fullchain.pem",
		"CD_KEY_FILE": "/etc/letsencrypt/live/a.example.com/privkey.pem"}
	if err := ValidateUpdate(ok, cur); err != nil {
		t.Fatal(err)
	}
	for _, bad := range []string{"relative/path.pem", "/a b.pem", "/a;reboot", "/a/../etc/shadow"} {
		if err := ValidateUpdate(map[string]string{"CD_CERT_FILE": bad}, cur); err == nil {
			t.Errorf("证书路径 %q 应被拒绝", bad)
		}
	}
}

func TestValidateWebPort(t *testing.T) {
	cur := DefaultSettings()
	for _, v := range []string{"", "0", "9098"} {
		if err := ValidateUpdate(map[string]string{"CD_WEB_PORT": v}, cur); err != nil {
			t.Errorf("CD_WEB_PORT=%q 应允许：%v", v, err)
		}
	}
	for _, v := range []string{"9099", "3490", "55000", "abc"} {
		if err := ValidateUpdate(map[string]string{"CD_WEB_PORT": v}, cur); err == nil {
			t.Errorf("CD_WEB_PORT=%q 应被拒绝", v)
		}
	}
}

func TestSetCommandValidatesAndWrites(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings.env")
	os.WriteFile(p, []byte("COTURN_AUTH_SECRET=s\nCD_SIGNAL_PORT=9099\n"), 0o600)
	if err := runSet(p, []string{"CD_PUBLIC_HOST=a.example.com", "CD_ADMIN_USER=admin", "CD_ADMIN_PASS=pw"}); err != nil {
		t.Fatal(err)
	}
	m, _ := ParseSettings(p)
	if m["CD_PUBLIC_HOST"] != "a.example.com" || m["COTURN_AUTH_SECRET"] != "s" || m["CD_ADMIN_PASS"] != "pw" {
		t.Fatalf("%v", m)
	}
	if err := runSet(p, []string{"CD_SIGNAL_PORT=70000"}); err == nil {
		t.Fatal("非法端口应被拒绝")
	}
	if err := runSet(p, []string{"CD_SIGNAL_PORT"}); err == nil {
		t.Fatal("缺少 = 应被拒绝")
	}
	if m2, _ := ParseSettings(p); m2["CD_SIGNAL_PORT"] != "9099" {
		t.Fatal("校验失败时不应改文件")
	}
}

func TestWebOnlyHandler(t *testing.T) {
	dir := t.TempDir()
	web := filepath.Join(dir, "web")
	os.MkdirAll(filepath.Join(web, "assets"), 0o755)
	os.WriteFile(filepath.Join(web, "index.html"), []byte("WEB"), 0o644)
	sf := filepath.Join(dir, "settings.env")
	os.WriteFile(sf, []byte("CD_PUBLIC_HOST=a.example.com\nCD_SIGNAL_PORT=9099\nCD_ADMIN_PASS=secret\n"), 0o600)
	h := WebOnlyHandler(sf, web)
	if b := get(h, "/").Body.String(); b != "WEB" {
		t.Fatal(b)
	}
	if rr := get(h, "/config.js"); !strings.Contains(rr.Body.String(), "wss://a.example.com:9099") || strings.Contains(rr.Body.String(), "secret") {
		t.Fatal(rr.Body.String())
	}
	for _, p := range []string{"/assets/", "/config/api/info", "/admin/", "/../settings.env", "/%2e%2e/settings.env"} {
		rr := get(h, p)
		if rr.Code == http.StatusOK || strings.Contains(rr.Body.String(), "CD_") {
			t.Errorf("%s 不应可访问：%d %s", p, rr.Code, rr.Body.String())
		}
	}
}

func webAuthReq(h http.Handler, path, user, pass, ip string) *httptest.ResponseRecorder {
	rr := httptest.NewRecorder()
	r := httptest.NewRequest("GET", path, nil)
	r.RemoteAddr = ip + ":12345"
	if user != "" || pass != "" {
		r.SetBasicAuth(user, pass)
	}
	h.ServeHTTP(rr, r)
	return rr
}

func newAuthWeb(t *testing.T, extra string) (http.Handler, string) {
	dir := t.TempDir()
	web := filepath.Join(dir, "web")
	os.MkdirAll(web, 0o755)
	os.WriteFile(filepath.Join(web, "index.html"), []byte("WEB"), 0o644)
	sf := filepath.Join(dir, "settings.env")
	os.WriteFile(sf, []byte("CD_PUBLIC_HOST=a.example.com\nCD_SIGNAL_PORT=9099\n"+extra), 0o600)
	return WebOnlyHandler(sf, web), sf
}

func TestWebAuthRequiredWhenConfigured(t *testing.T) {
	h, _ := newAuthWeb(t, "CD_WEB_USER=u\nCD_WEB_PASS=p@ss\n")
	for _, p := range []string{"/", "/config.js", "/index.html"} {
		rr := webAuthReq(h, p, "", "", "192.0.2.1")
		if rr.Code != http.StatusUnauthorized || !strings.HasPrefix(rr.Header().Get("WWW-Authenticate"), "Basic ") {
			t.Fatalf("%s 未登录应 401 并要求 Basic 认证：%d %q", p, rr.Code, rr.Header().Get("WWW-Authenticate"))
		}
		if strings.Contains(rr.Body.String(), "wss://") || strings.Contains(rr.Body.String(), "WEB") {
			t.Fatalf("%s 未登录不应返回内容", p)
		}
	}
	if rr := webAuthReq(h, "/", "u", "wrong", "192.0.2.1"); rr.Code != http.StatusUnauthorized {
		t.Fatalf("密码错误应 401：%d", rr.Code)
	}
	if rr := webAuthReq(h, "/", "U", "p@ss", "192.0.2.1"); rr.Code != http.StatusUnauthorized {
		t.Fatalf("用户名大小写不同应 401：%d", rr.Code)
	}
	if rr := webAuthReq(h, "/", "u", "p@ss", "192.0.2.1"); rr.Code != 200 || rr.Body.String() != "WEB" {
		t.Fatalf("正确账号应 200：%d %s", rr.Code, rr.Body.String())
	}
	if rr := webAuthReq(h, "/config.js", "u", "p@ss", "192.0.2.1"); !strings.Contains(rr.Body.String(), "wss://a.example.com:9099") {
		t.Fatal(rr.Body.String())
	}
}

func TestWebAuthOffWhenNotConfigured(t *testing.T) {
	h, _ := newAuthWeb(t, "")
	if rr := webAuthReq(h, "/", "", "", "192.0.2.1"); rr.Code != 200 {
		t.Fatalf("未设置登录密码时应直接可访问：%d", rr.Code)
	}
}

func TestWebAuthFollowsSettingsChange(t *testing.T) {
	h, sf := newAuthWeb(t, "")
	cur, _ := ParseSettings(sf)
	if err := WriteSettings(sf, cur, map[string]string{"CD_WEB_USER": "u", "CD_WEB_PASS": "p"}); err != nil {
		t.Fatal(err)
	}
	if rr := webAuthReq(h, "/", "", "", "192.0.2.1"); rr.Code != http.StatusUnauthorized {
		t.Fatalf("设置登录密码后应立即生效：%d", rr.Code)
	}
}

func TestWebAuthLocksOutAfterRepeatedFailures(t *testing.T) {
	h, _ := newAuthWeb(t, "CD_WEB_USER=u\nCD_WEB_PASS=p\n")
	for i := 0; i < webAuthMaxFails; i++ {
		webAuthReq(h, "/", "u", "bad", "198.51.100.9")
	}
	rr := webAuthReq(h, "/", "u", "p", "198.51.100.9")
	if rr.Code != http.StatusTooManyRequests || rr.Header().Get("Retry-After") == "" {
		t.Fatalf("连续输错后应暂时锁定（即使这次密码正确）：%d", rr.Code)
	}
	if rr := webAuthReq(h, "/", "u", "p", "203.0.113.5"); rr.Code != 200 {
		t.Fatalf("其他 IP 不受影响：%d", rr.Code)
	}
}

func TestWebAuthSuccessResetsFailures(t *testing.T) {
	h, _ := newAuthWeb(t, "CD_WEB_USER=u\nCD_WEB_PASS=p\n")
	for i := 0; i < webAuthMaxFails-1; i++ {
		webAuthReq(h, "/", "u", "bad", "198.51.100.10")
	}
	webAuthReq(h, "/", "u", "p", "198.51.100.10")
	for i := 0; i < webAuthMaxFails-1; i++ {
		webAuthReq(h, "/", "u", "bad", "198.51.100.10")
	}
	if rr := webAuthReq(h, "/", "u", "p", "198.51.100.10"); rr.Code != 200 {
		t.Fatalf("登录成功后应清零失败计数：%d", rr.Code)
	}
}

func TestValidateWebUserPass(t *testing.T) {
	cur := DefaultSettings()
	if err := ValidateUpdate(map[string]string{"CD_WEB_USER": "u"}, cur); err == nil {
		t.Fatal("只填用户名应被拒绝")
	}
	if err := ValidateUpdate(map[string]string{"CD_WEB_USER": "u", "CD_WEB_PASS": "p"}, cur); err != nil {
		t.Fatal(err)
	}
	if err := ValidateUpdate(map[string]string{"CD_WEB_USER": "a:b", "CD_WEB_PASS": "p"}, cur); err == nil {
		t.Fatal("用户名含冒号应被拒绝（Basic 认证用冒号分隔）")
	}
	if err := ValidateUpdate(map[string]string{"CD_WEB_USER": "u", "CD_WEB_PASS": "x$(reboot)"}, cur); err == nil {
		t.Fatal("密码含 shell 元字符应被拒绝")
	}
}
