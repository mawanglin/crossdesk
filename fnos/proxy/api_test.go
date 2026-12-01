package main

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type fakeCtl struct{ calls []string }

func (f *fakeCtl) Run(action string) error { f.calls = append(f.calls, action); return nil }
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
