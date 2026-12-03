package main

import (
	"bufio"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

type fakeDesktopCtl struct{ actions []string }

func (f *fakeDesktopCtl) Run(a string) error        { f.actions = append(f.actions, a); return nil }
func (f *fakeDesktopCtl) Status() map[string]string { return map[string]string{"desktop": "running"} }

func newTestDesktop(t *testing.T) (*DesktopAPI, *fakeDesktopCtl, string) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, "settings.env"), []byte("CDD_SIZE=1920x1080\nCDD_SERVER=official\nCDD_HOST=\nCDD_PORT=\n"), 0o600)
	os.WriteFile(filepath.Join(dir, "console.log"), []byte("状态: 在线\n设备 ID: 123456789\n连接密码: abc123\n"), 0o600)
	ctl := &fakeDesktopCtl{}
	return &DesktopAPI{
		SettingsFile: filepath.Join(dir, "settings.env"), ConsoleLog: filepath.Join(dir, "console.log"),
		ConsoleFIFO: filepath.Join(dir, "console.in"), CADir: filepath.Join(dir, "ca"),
		LogFile: filepath.Join(dir, "app.log"), Ctl: ctl,
	}, ctl, dir
}

func doReq(h http.Handler, method, path, body string, admin bool) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, strings.NewReader(body))
	if admin {
		r.Header.Set("X-Trim-Isadmin", "true")
	}
	rr := httptest.NewRecorder()
	h.ServeHTTP(rr, r)
	return rr
}

func TestDesktopInfoHidesPasswordFromNonAdmin(t *testing.T) {
	api, _, _ := newTestDesktop(t)
	var j struct {
		Console ConsoleStatus `json:"console"`
		LogTail []string      `json:"logTail"`
	}
	json.Unmarshal(doReq(api, "GET", "/status/api/info", "", false).Body.Bytes(), &j)
	if j.Console.ID != "123456789" || j.Console.Password != "" || j.LogTail != nil {
		t.Fatalf("%+v", j)
	}
	json.Unmarshal(doReq(api, "GET", "/status/api/info", "", true).Body.Bytes(), &j)
	if j.Console.Password != "abc123" {
		t.Fatalf("%+v", j)
	}
}

func TestDesktopPasswordWritesConsoleCommand(t *testing.T) {
	api, _, _ := newTestDesktop(t)
	if rr := doReq(api, "POST", "/status/api/password", `{"password":"Xy12ab"}`, true); rr.Code != 503 {
		t.Fatalf("FIFO 不存在时应 503，实际 %d", rr.Code)
	}
	if err := syscall.Mkfifo(api.ConsoleFIFO, 0o600); err != nil {
		t.Fatal(err)
	}
	f, _ := os.OpenFile(api.ConsoleFIFO, os.O_RDWR, 0) // 模拟 launch.sh 持有的读端
	defer f.Close()
	if rr := doReq(api, "POST", "/status/api/password", `{"password":"Xy12ab"}`, true); rr.Code != 200 {
		t.Fatalf("%d %s", rr.Code, rr.Body.String())
	}
	if rr := doReq(api, "POST", "/status/api/password", `{"random":true}`, true); rr.Code != 200 {
		t.Fatal(rr.Code)
	}
	sc := bufio.NewScanner(f)
	sc.Scan()
	if sc.Text() != "password Xy12ab" {
		t.Fatal(sc.Text())
	}
	sc.Scan()
	if sc.Text() != "random" {
		t.Fatal(sc.Text())
	}
	for _, bad := range []string{`{"password":"12345"}`, `{"password":"abc12\n"}`, `{"password":"abc 12"}`} {
		if rr := doReq(api, "POST", "/status/api/password", bad, true); rr.Code != 400 {
			t.Fatalf("%s 应 400，实际 %d", bad, rr.Code)
		}
	}
	if rr := doReq(api, "POST", "/status/api/password", `{"random":true}`, false); rr.Code != 403 {
		t.Fatal(rr.Code)
	}
}

func TestDesktopSettingsValidateSaveRestart(t *testing.T) {
	api, ctl, dir := newTestDesktop(t)
	ok := `{"CDD_SERVER":"custom","CDD_HOST":"nas.example.com","CDD_PORT":"9099","CDD_SIZE":"1600x900"}`
	if rr := doReq(api, "POST", "/status/api/settings", ok, true); rr.Code != 200 {
		t.Fatalf("%d %s", rr.Code, rr.Body.String())
	}
	b, _ := os.ReadFile(filepath.Join(dir, "settings.env"))
	for _, want := range []string{"CDD_SERVER=custom", "CDD_HOST=nas.example.com", "CDD_PORT=9099", "CDD_SIZE=1600x900"} {
		if !strings.Contains(string(b), want) {
			t.Fatalf("缺 %s：%s", want, b)
		}
	}
	if len(ctl.actions) != 1 || ctl.actions[0] != "restart" {
		t.Fatal(ctl.actions)
	}
	for _, bad := range []string{
		`{"CDD_SERVER":"custom","CDD_HOST":"","CDD_PORT":"9099"}`,
		`{"CDD_HOST":"a;b"}`, `{"CDD_PORT":"70000"}`, `{"CDD_SIZE":"1921x1080"}`, `{"CDD_SIZE":"100x100"}`,
		`{"CDD_SERVER":"evil"}`, `{"CDD_CA":"not a cert"}`, `{"OTHER":"x"}`,
	} {
		if rr := doReq(api, "POST", "/status/api/settings", bad, true); rr.Code != 400 {
			t.Fatalf("%s 应 400，实际 %d", bad, rr.Code)
		}
	}
	ca := `{"CDD_CA":"-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n"}`
	if rr := doReq(api, "POST", "/status/api/settings", ca, true); rr.Code != 200 {
		t.Fatalf("%d %s", rr.Code, rr.Body.String())
	}
	if b, _ := os.ReadFile(filepath.Join(dir, "ca", "extra.pem")); !strings.HasPrefix(string(b), "-----BEGIN CERTIFICATE-----") {
		t.Fatal(string(b))
	}
	if rr := doReq(api, "POST", "/status/api/settings", `{"CDD_CA":""}`, true); rr.Code != 200 {
		t.Fatal(rr.Code)
	}
	if _, err := os.Stat(filepath.Join(dir, "ca", "extra.pem")); !os.IsNotExist(err) {
		t.Fatal("CDD_CA 为空应删除 extra.pem")
	}
}

func TestDesktopTokenValidation(t *testing.T) {
	base := map[string]string{"CDD_SIZE": "1920x1080", "CDD_SERVER": "custom", "CDD_HOST": "nas.example.com", "CDD_PORT": "9099"}
	good := "cdt_" + strings.Repeat("A", 43)
	for _, tc := range []struct {
		v  string
		ok bool
	}{{"", true}, {good, true}, {"cdt_short", false}, {good + "x", false}, {"cdt_" + strings.Repeat("A", 42) + "?", false}} {
		err := ValidateDesktop(map[string]string{"CDD_TOKEN": tc.v}, base)
		if (err == nil) != tc.ok {
			t.Errorf("CDD_TOKEN=%q，校验错误：%v", tc.v, err)
		}
	}
}

func TestDesktopInfoTokenOnlyForAdmin(t *testing.T) {
	api, _, _ := newTestDesktop(t)
	token := "cdt_" + strings.Repeat("A", 43)
	if rr := doReq(api, "POST", "/status/api/settings", `{"CDD_TOKEN":"`+token+`"}`, true); rr.Code != 200 {
		t.Fatalf("保存令牌失败：%d %s", rr.Code, rr.Body.String())
	}
	for _, admin := range []bool{false, true} {
		rr := doReq(api, "GET", "/status/api/info", "", admin)
		var info struct {
			Settings map[string]string `json:"settings"`
		}
		if err := json.Unmarshal(rr.Body.Bytes(), &info); rr.Code != 200 || err != nil {
			t.Fatalf("读取设置失败：%d %v", rr.Code, err)
		}
		if value, exists := info.Settings["CDD_TOKEN"]; exists != admin || (admin && value != token) {
			t.Fatalf("管理员身份=%t，令牌字段存在=%t，令牌内容匹配=%t", admin, exists, value == token)
		}
	}
}

func TestDesktopReregisterRequiresAdminAndCustomServer(t *testing.T) {
	api, _, _ := newTestDesktop(t)
	request := func(admin bool) int {
		return doReq(api, "POST", "/status/api/action", `{"action":"reregister"}`, admin).Code
	}
	if status := request(false); status != 403 {
		t.Fatalf("non-admin status = %d", status)
	}
	if status := request(true); status != 409 {
		t.Fatalf("official server status = %d", status)
	}
	if err := os.WriteFile(api.SettingsFile, []byte("CDD_SERVER=custom\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if status := request(true); status != 503 {
		t.Fatalf("unavailable console status = %d", status)
	}
	if err := syscall.Mkfifo(api.ConsoleFIFO, 0600); err != nil {
		t.Fatal(err)
	}
	fifo, err := os.OpenFile(api.ConsoleFIFO, os.O_RDWR|syscall.O_NONBLOCK, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer fifo.Close()
	if status := request(true); status != 200 {
		t.Fatalf("reregister status = %d", status)
	}
	line, err := bufio.NewReader(fifo).ReadString('\n')
	if err != nil || line != "reregister confirm\n" {
		t.Fatalf("console command = %q, error = %v", line, err)
	}
}
