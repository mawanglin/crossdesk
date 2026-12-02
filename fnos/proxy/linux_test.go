package main

import (
	"net/http"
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
	for _, v := range []string{"9099", "3478", "55000", "abc"} {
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
