package main

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

type fakeCtl struct {
	mu    sync.Mutex
	calls []string
}

func (f *fakeCtl) Run(action string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.calls = append(f.calls, action)
	return nil
}
func (f *fakeCtl) Status() map[string]string {
	return map[string]string{"crossdesk_server": "running"}
}

func newTestAPI(t *testing.T) (*API, *fakeCtl, string) {
	dir := t.TempDir()
	settings := filepath.Join(dir, "settings.env")
	os.WriteFile(settings, []byte("COTURN_AUTH_SECRET=s\nCD_PUBLIC_HOST=nas.example.com\n"), 0o600)
	ctl := &fakeCtl{}
	return &API{SettingsFile: settings, CertDir: filepath.Join(dir, "certs"), LogFile: filepath.Join(dir, "app.log"), Ctl: ctl}, ctl, settings
}

func TestInfoForNonAdminHidesSecrets(t *testing.T) {
	api, _, _ := newTestAPI(t)
	rr := httptest.NewRecorder()
	api.ServeHTTP(rr, httptest.NewRequest("GET", "/config/api/info", nil))
	body := rr.Body.String()
	if rr.Code != 200 || strings.Contains(body, "COTURN_AUTH_SECRET") || !strings.Contains(body, `"isAdmin":false`) {
		t.Fatalf("%d %s", rr.Code, body)
	}
}

func TestSettingsPostRequiresAdmin(t *testing.T) {
	api, ctl, _ := newTestAPI(t)
	rr := httptest.NewRecorder()
	api.ServeHTTP(rr, httptest.NewRequest("POST", "/config/api/settings", strings.NewReader(`{"CD_SIGNAL_PORT":"9100"}`)))
	if rr.Code != http.StatusForbidden || len(ctl.calls) != 0 {
		t.Fatalf("非管理员应 403，实际 %d", rr.Code)
	}
}

func TestSettingsPostAsAdminWritesAndRestarts(t *testing.T) {
	api, ctl, settings := newTestAPI(t)
	req := httptest.NewRequest("POST", "/config/api/settings", strings.NewReader(`{"CD_SIGNAL_PORT":"9100"}`))
	req.Header.Set("X-Trim-Isadmin", "true")
	rr := httptest.NewRecorder()
	api.ServeHTTP(rr, req)
	b, _ := os.ReadFile(settings)
	if rr.Code != 200 || !strings.Contains(string(b), "CD_SIGNAL_PORT=9100") || len(ctl.calls) != 1 || ctl.calls[0] != "restart" {
		t.Fatalf("%d %s %v", rr.Code, b, ctl.calls)
	}
	if !strings.Contains(rr.Body.String(), "已保存，正在重启") {
		t.Fatalf("应返回异步提示：%s", rr.Body.String())
	}
}

func TestSettingsPostRejectsInvalid(t *testing.T) {
	api, ctl, _ := newTestAPI(t)
	req := httptest.NewRequest("POST", "/config/api/settings", strings.NewReader(`{"CD_SIGNAL_PORT":"abc"}`))
	req.Header.Set("X-Trim-Isadmin", "true")
	rr := httptest.NewRecorder()
	api.ServeHTTP(rr, req)
	if rr.Code != http.StatusBadRequest || len(ctl.calls) != 0 {
		t.Fatalf("应 400，实际 %d", rr.Code)
	}
}

func TestActionWhitelist(t *testing.T) {
	api, ctl, _ := newTestAPI(t)
	req := httptest.NewRequest("POST", "/config/api/action", strings.NewReader(`{"action":"rm -rf"}`))
	req.Header.Set("X-Trim-Isadmin", "true")
	rr := httptest.NewRecorder()
	api.ServeHTTP(rr, req)
	if rr.Code != http.StatusBadRequest || len(ctl.calls) != 0 {
		t.Fatalf("应 400，实际 %d", rr.Code)
	}
}

func TestActionOKMessageIsAsync(t *testing.T) {
	api, ctl, _ := newTestAPI(t)
	req := httptest.NewRequest("POST", "/config/api/action", strings.NewReader(`{"action":"stop"}`))
	req.Header.Set("X-Trim-Isadmin", "true")
	rr := httptest.NewRecorder()
	api.ServeHTTP(rr, req)
	if rr.Code != 200 || !strings.Contains(rr.Body.String(), "stop 已提交") || len(ctl.calls) != 1 {
		t.Fatalf("%d %s", rr.Code, rr.Body.String())
	}
}

func TestActionBadJSONIs400(t *testing.T) {
	api, ctl, _ := newTestAPI(t)
	req := httptest.NewRequest("POST", "/config/api/action", strings.NewReader(`{not json`))
	req.Header.Set("X-Trim-Isadmin", "true")
	rr := httptest.NewRecorder()
	api.ServeHTTP(rr, req)
	if rr.Code != 400 || !strings.Contains(rr.Body.String(), "请求格式不对") || len(ctl.calls) != 0 {
		t.Fatalf("%d %s", rr.Code, rr.Body.String())
	}
}

func TestSettingsParseFailureIs500(t *testing.T) {
	api, ctl, _ := newTestAPI(t)
	api.SettingsFile = t.TempDir() // 目录：读取会失败
	req := httptest.NewRequest("POST", "/config/api/settings", strings.NewReader(`{"CD_SIGNAL_PORT":"9100"}`))
	req.Header.Set("X-Trim-Isadmin", "true")
	rr := httptest.NewRecorder()
	api.ServeHTTP(rr, req)
	if rr.Code != 500 || len(ctl.calls) != 0 {
		t.Fatalf("应 500，实际 %d %s", rr.Code, rr.Body.String())
	}
}

func TestSettingsConcurrentUpdatesKeepAll(t *testing.T) {
	api, _, settings := newTestAPI(t)
	var wg sync.WaitGroup
	for i := 0; i < 40; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			body := fmt.Sprintf(`{"CD_FNOS_CERT":"c%d"}`, i)
			if i%2 == 1 {
				body = fmt.Sprintf(`{"CD_INTERNAL_IP":"10.0.0.%d"}`, i)
			}
			req := httptest.NewRequest("POST", "/config/api/settings", strings.NewReader(body))
			req.Header.Set("X-Trim-Isadmin", "true")
			api.ServeHTTP(httptest.NewRecorder(), req)
		}(i)
	}
	wg.Wait()
	m, _ := ParseSettings(settings)
	if m["CD_FNOS_CERT"] == "" || m["CD_INTERNAL_IP"] == "" || m["COTURN_AUTH_SECRET"] != "s" {
		t.Fatalf("并发更新丢失：%v", m)
	}
}

func TestShellCtlRunReturnsImmediately(t *testing.T) {
	dir := t.TempDir()
	mark := filepath.Join(dir, "mark")
	script := filepath.Join(dir, "ctl.sh")
	os.WriteFile(script, []byte("#!/bin/sh\nsleep 2\necho done > "+mark+"\n"), 0o755)
	if _, err := exec.LookPath("sh"); err != nil {
		t.Skip("无 sh")
	}
	start := time.Now()
	if err := (ShellCtl{CtlCmd: script, RunDir: dir}).Run("restart"); err != nil {
		t.Fatal(err)
	}
	if d := time.Since(start); d > time.Second {
		t.Fatalf("Run 应在 1 秒内返回，实际 %v", d)
	}
	for i := 0; i < 100; i++ {
		if _, err := os.Stat(mark); err == nil {
			return
		}
		time.Sleep(100 * time.Millisecond)
	}
	t.Fatal("10 秒内标记文件未出现")
}

func TestShellCtlRunWritesOutputToLogFile(t *testing.T) {
	if _, err := exec.LookPath("sh"); err != nil {
		t.Skip("无 sh")
	}
	dir := t.TempDir()
	script := filepath.Join(dir, "ctl.sh")
	os.WriteFile(script, []byte("#!/bin/sh\necho hello-from-ctl\n"), 0o755)
	logFile := filepath.Join(dir, "app.log")
	if err := (ShellCtl{CtlCmd: script, RunDir: dir, LogFile: logFile}).Run("start"); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 100; i++ {
		if b, err := os.ReadFile(logFile); err == nil && strings.Contains(string(b), "hello-from-ctl") {
			return
		}
		time.Sleep(100 * time.Millisecond)
	}
	t.Fatal("10 秒内日志文件未包含 hello-from-ctl")
}

func TestTailReadsOnlyEndOfLargeFile(t *testing.T) {
	p := filepath.Join(t.TempDir(), "big.log")
	var b strings.Builder
	for i := 0; i < 50000; i++ {
		fmt.Fprintf(&b, "line-%06d\n", i)
	}
	os.WriteFile(p, []byte(b.String()), 0o644)
	got := tail(p, 3)
	if len(got) != 3 || got[2] != "line-049999" || got[0] != "line-049997" {
		t.Fatal(got)
	}
	if got := tail(filepath.Join(t.TempDir(), "none"), 3); got != nil {
		t.Fatal(got)
	}
}
