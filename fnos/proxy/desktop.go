package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
)

// DesktopAPI 是 crossdesk-desktop 状态页的后端。
// 控制台命令写进 ConsoleFIFO（launch.sh 把它接到 CrossDesk 无头控制台的 stdin），
// 状态从 ConsoleLog（script 记录的控制台输出）解析。
type DesktopAPI struct {
	SettingsFile string
	ConsoleLog   string
	ConsoleFIFO  string
	CADir        string
	LogFile      string
	Ctl          Controller
	mu           sync.Mutex
}

var (
	desktopKeys  = []string{"CDD_SIZE", "CDD_SERVER", "CDD_HOST", "CDD_PORT", "CDD_TOKEN"}
	reSize       = regexp.MustCompile(`^([0-9]{3,4})x([0-9]{3,4})$`)
	reDeskHost   = regexp.MustCompile(`^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$`)
	reDeskToken  = regexp.MustCompile(`^(cdt_[A-Za-z0-9_-]{43})?$`)
	errNoConsole = errors.New("桌面没有运行")
)

func validSize(v string) bool {
	m := reSize.FindStringSubmatch(v)
	if m == nil {
		return false
	}
	w, _ := strconv.Atoi(m[1])
	h, _ := strconv.Atoi(m[2])
	return w%2 == 0 && h%2 == 0 && w >= 320 && h >= 320 && w <= 8192 && h <= 8192
}

// ValidateDesktop 校验一次更新合并后的完整配置。
func ValidateDesktop(upd, cur map[string]string) error {
	m := map[string]string{}
	for _, k := range desktopKeys {
		m[k] = cur[k]
	}
	for k, v := range upd {
		if k == "CDD_CA" {
			continue
		}
		known := false
		for _, dk := range desktopKeys {
			known = known || dk == k
		}
		if !known {
			return fmt.Errorf("不支持的设置：%s", k)
		}
		m[k] = strings.TrimSpace(v)
	}
	if !validSize(m["CDD_SIZE"]) {
		return errors.New("分辨率格式为 宽x高，偶数，320～8192")
	}
	switch m["CDD_SERVER"] {
	case "official":
	case "custom":
		if !reDeskHost.MatchString(m["CDD_HOST"]) {
			return errors.New("请填写服务器地址（域名或 IP）")
		}
		if p, err := strconv.Atoi(m["CDD_PORT"]); err != nil || p < 1 || p > 65535 {
			return errors.New("端口应为 1～65535")
		}
	default:
		return errors.New("服务器只能选 official 或 custom")
	}
	if m["CDD_HOST"] != "" && !reDeskHost.MatchString(m["CDD_HOST"]) {
		return errors.New("服务器地址不合法")
	}
	if !reDeskToken.MatchString(m["CDD_TOKEN"]) {
		return errors.New("访问令牌格式不对（应为 cdt_ 开头的 47 位字符串）")
	}
	if ca, ok := upd["CDD_CA"]; ok && ca != "" {
		ca = strings.TrimSpace(ca)
		if len(ca) > 16*1024 || !strings.HasPrefix(ca, "-----BEGIN CERTIFICATE-----") || !strings.HasSuffix(ca, "-----END CERTIFICATE-----") {
			return errors.New("根证书应为 PEM 格式（-----BEGIN CERTIFICATE----- 开头），不超过 16 KB")
		}
	}
	return nil
}

// ConsoleSend 把一行命令写进控制台 FIFO。没有读端（桌面没运行）时返回 errNoConsole。
func (a *DesktopAPI) ConsoleSend(line string) error {
	f, err := os.OpenFile(a.ConsoleFIFO, os.O_WRONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return errNoConsole
	}
	defer f.Close()
	_, err = f.Write([]byte(line + "\n"))
	return err
}

func (a *DesktopAPI) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	switch {
	case r.URL.Path == "/status/api/info" && r.Method == http.MethodGet:
		a.info(w, r)
	case r.URL.Path == "/status/api/password" && r.Method == http.MethodPost:
		a.password(w, r)
	case r.URL.Path == "/status/api/settings" && r.Method == http.MethodPost:
		a.settings(w, r)
	case r.URL.Path == "/status/api/action" && r.Method == http.MethodPost:
		a.action(w, r)
	default:
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "not found"})
	}
}

func (a *DesktopAPI) info(w http.ResponseWriter, r *http.Request) {
	s, err := ParseSettings(a.SettingsFile)
	if err != nil {
		writeJSON(w, 500, map[string]string{"error": err.Error()})
		return
	}
	admin := isAdmin(r)
	cs := ParseConsole(strings.Join(tail(a.ConsoleLog, 400), "\n"))
	out := map[string]any{"isAdmin": admin, "state": a.Ctl.Status()["desktop"], "settings": map[string]string{}}
	view := out["settings"].(map[string]string)
	for _, k := range desktopKeys {
		if k == "CDD_TOKEN" && !admin {
			continue
		}
		view[k] = s[k]
	}
	_, caErr := os.Stat(filepath.Join(a.CADir, "extra.pem"))
	view["CDD_CA_SET"] = strconv.FormatBool(caErr == nil)
	if !admin {
		cs.Password = ""
	} else {
		out["logTail"] = tail(a.LogFile, 200)
	}
	out["console"] = cs
	writeJSON(w, 200, out)
}

func (a *DesktopAPI) password(w http.ResponseWriter, r *http.Request) {
	if !isAdmin(r) {
		writeJSON(w, 403, map[string]string{"error": "需要飞牛管理员"})
		return
	}
	var req struct {
		Password string `json:"password"`
		Random   bool   `json:"random"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&req); err != nil {
		writeJSON(w, 400, map[string]string{"error": "请求格式不对"})
		return
	}
	cmd := "random"
	if !req.Random {
		if !rePwdVal.MatchString(req.Password) {
			writeJSON(w, 400, map[string]string{"error": "密码应为 6 位字母或数字"})
			return
		}
		cmd = "password " + req.Password
	}
	if err := a.ConsoleSend(cmd); err != nil {
		code := 500
		if errors.Is(err, errNoConsole) {
			code = 503
		}
		writeJSON(w, code, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, 200, map[string]string{"ok": "已提交，几秒后刷新可看到新密码"})
}

func (a *DesktopAPI) settings(w http.ResponseWriter, r *http.Request) {
	if !isAdmin(r) {
		writeJSON(w, 403, map[string]string{"error": "需要飞牛管理员"})
		return
	}
	var upd map[string]string
	if err := json.NewDecoder(io.LimitReader(r.Body, 64*1024)).Decode(&upd); err != nil {
		writeJSON(w, 400, map[string]string{"error": "请求格式不对"})
		return
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	cur, err := ParseSettings(a.SettingsFile)
	if err != nil {
		writeJSON(w, 500, map[string]string{"error": err.Error()})
		return
	}
	if err := ValidateDesktop(upd, cur); err != nil {
		writeJSON(w, 400, map[string]string{"error": err.Error()})
		return
	}
	if ca, ok := upd["CDD_CA"]; ok {
		delete(upd, "CDD_CA")
		p := filepath.Join(a.CADir, "extra.pem")
		if ca == "" {
			os.Remove(p)
		} else {
			os.MkdirAll(a.CADir, 0o700)
			if err := os.WriteFile(p+".tmp", []byte(strings.TrimSpace(ca)+"\n"), 0o600); err == nil {
				err = os.Rename(p+".tmp", p)
			}
			if err != nil {
				writeJSON(w, 500, map[string]string{"error": err.Error()})
				return
			}
		}
	}
	for k, v := range upd {
		upd[k] = strings.TrimSpace(v)
	}
	if len(upd) > 0 {
		if err := WriteSettings(a.SettingsFile, cur, upd); err != nil {
			writeJSON(w, 500, map[string]string{"error": err.Error()})
			return
		}
	}
	if err := a.Ctl.Run("restart"); err != nil {
		writeJSON(w, 500, map[string]string{"error": "已保存，但重启失败：" + err.Error()})
		return
	}
	writeJSON(w, 200, map[string]string{"ok": "已保存，桌面正在重启"})
}

func (a *DesktopAPI) action(w http.ResponseWriter, r *http.Request) {
	if !isAdmin(r) {
		writeJSON(w, 403, map[string]string{"error": "需要飞牛管理员"})
		return
	}
	var req struct{ Action string }
	if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&req); err != nil {
		writeJSON(w, 400, map[string]string{"error": "请求格式不对"})
		return
	}
	switch req.Action {
	case "start", "stop", "restart":
	case "reregister":
		a.mu.Lock()
		defer a.mu.Unlock()
		settings, err := ParseSettings(a.SettingsFile)
		if err != nil {
			writeJSON(w, 500, map[string]string{"error": err.Error()})
			return
		}
		if settings["CDD_SERVER"] != "custom" {
			writeJSON(w, 409, map[string]string{"error": "仅自建服务器支持重新注册"})
			return
		}
		if err := a.ConsoleSend("reregister confirm"); err != nil {
			code := 500
			if errors.Is(err, errNoConsole) {
				code = 503
			}
			writeJSON(w, code, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, 200, map[string]string{"ok": "已请求重新注册，请查看设备状态"})
		return
	default:
		writeJSON(w, 400, map[string]string{"error": "不支持的操作"})
		return
	}
	if err := a.Ctl.Run(req.Action); err != nil {
		writeJSON(w, 500, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, 200, map[string]string{"ok": req.Action + " 已提交"})
}

// DesktopRouter：/ → 状态页；/status/api/* → API；/status/* → 静态文件。
type DesktopRouter struct {
	Prefix  string
	API     *DesktopAPI
	PageDir string
}

func (rt *DesktopRouter) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	p := strings.TrimPrefix(r.URL.Path, rt.Prefix)
	switch {
	case p == "" || p == "/":
		http.Redirect(w, r, rt.Prefix+"/status/", http.StatusFound)
	case strings.HasPrefix(p, "/status/api/"):
		c := r.Clone(r.Context())
		c.URL.Path = p
		rt.API.ServeHTTP(w, c)
	case strings.HasPrefix(p, "/status/"):
		http.StripPrefix(rt.Prefix+"/status", http.FileServer(noListFS{http.Dir(rt.PageDir)})).ServeHTTP(w, r)
	default:
		http.NotFound(w, r)
	}
}
