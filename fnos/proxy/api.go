package main

import (
	"bufio"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

// Controller 抽象 cmd/main 的调用，便于测试。
type Controller interface {
	Run(action string) error   // start | stop | restart
	Status() map[string]string // 进程名 → running | stopped | failed:<退出码>
}

// ShellCtl 调用 cmd/main，读取 run/<名字>.state。
type ShellCtl struct{ CtlCmd, RunDir string }

func (s ShellCtl) Run(action string) error {
	cmd := exec.Command(s.CtlCmd, action)
	cmd.Env = os.Environ()
	return cmd.Run()
}

func (s ShellCtl) Status() map[string]string {
	out := map[string]string{}
	for _, n := range []string{"crossdesk_server", "turnserver"} {
		b, err := os.ReadFile(filepath.Join(s.RunDir, n+".state"))
		if err != nil {
			out[n] = "stopped"
			continue
		}
		out[n] = strings.TrimSpace(string(b))
	}
	return out
}

type API struct {
	SettingsFile string
	CertDir      string
	LogFile      string
	FnosCertDirs []string // 飞牛证书目录（任务 13 在 NAS 上核实后填写）
	Ctl          Controller
}

func isAdmin(r *http.Request) bool { return r.Header.Get("X-Trim-Isadmin") == "true" }

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(v)
}

func tail(path string, n int) []string {
	f, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer f.Close()
	var lines []string
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 64*1024), 1024*1024)
	for sc.Scan() {
		lines = append(lines, sc.Text())
		if len(lines) > n {
			lines = lines[1:]
		}
	}
	return lines
}

func (a *API) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	switch {
	case r.URL.Path == "/config/api/info" && r.Method == http.MethodGet:
		a.info(w, r)
	case r.URL.Path == "/config/api/settings" && r.Method == http.MethodPost:
		a.settings(w, r)
	case r.URL.Path == "/config/api/action" && r.Method == http.MethodPost:
		a.action(w, r)
	case r.URL.Path == "/config/api/rootca" && r.Method == http.MethodGet:
		w.Header().Set("Content-Disposition", `attachment; filename="crossdesk-root-ca.crt"`)
		http.ServeFile(w, r, filepath.Join(a.CertDir, "api.crossdesk.cn_root.crt"))
	default:
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "not found"})
	}
}

func (a *API) info(w http.ResponseWriter, r *http.Request) {
	s, err := ParseSettings(a.SettingsFile)
	if err != nil {
		writeJSON(w, 500, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, 200, map[string]any{
		"settings":   PublicView(s),
		"isAdmin":    isAdmin(r),
		"status":     a.Ctl.Status(),
		"certs":      ListFnosCerts(a.FnosCertDirs),
		"clientHint": map[string]string{"host": s["CD_PUBLIC_HOST"], "port": s["CD_SIGNAL_PORT"]},
		"logTail":    tail(a.LogFile, 200),
	})
}

func (a *API) settings(w http.ResponseWriter, r *http.Request) {
	if !isAdmin(r) {
		writeJSON(w, 403, map[string]string{"error": "需要飞牛管理员"})
		return
	}
	var upd map[string]string
	if err := json.NewDecoder(io.LimitReader(r.Body, 64*1024)).Decode(&upd); err != nil {
		writeJSON(w, 400, map[string]string{"error": "请求格式不对"})
		return
	}
	cur, err := ParseSettings(a.SettingsFile)
	if err == nil {
		err = ValidateUpdate(upd, cur)
	}
	if err != nil {
		writeJSON(w, 400, map[string]string{"error": err.Error()})
		return
	}
	if err := WriteSettings(a.SettingsFile, cur, upd); err != nil {
		writeJSON(w, 500, map[string]string{"error": err.Error()})
		return
	}
	if err := a.Ctl.Run("restart"); err != nil {
		writeJSON(w, 500, map[string]string{"error": "已保存，但重启失败：" + err.Error()})
		return
	}
	writeJSON(w, 200, map[string]string{"ok": "已保存并重启"})
}

func (a *API) action(w http.ResponseWriter, r *http.Request) {
	if !isAdmin(r) {
		writeJSON(w, 403, map[string]string{"error": "需要飞牛管理员"})
		return
	}
	var req struct{ Action string }
	json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&req)
	switch req.Action {
	case "start", "stop", "restart":
	default:
		writeJSON(w, 400, map[string]string{"error": "不支持的操作"})
		return
	}
	if err := a.Ctl.Run(req.Action); err != nil {
		writeJSON(w, 500, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, 200, map[string]string{"ok": req.Action})
}

// ListFnosCerts 列出飞牛证书目录下的子目录名（每个子目录是一张证书）。目录不存在时返回空。
func ListFnosCerts(dirs []string) []string {
	var out []string
	for _, d := range dirs {
		ents, err := os.ReadDir(d)
		if err != nil {
			continue
		}
		for _, e := range ents {
			if e.IsDir() {
				out = append(out, e.Name())
			}
		}
	}
	return out
}
