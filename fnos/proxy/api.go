package main

import (
	"bufio"
	"encoding/json"
	"io"
	"log"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
)

// Controller 抽象 cmd/main 的调用，便于测试。
type Controller interface {
	// Run 异步执行 start | stop | restart：提交后立即返回，不等待完成。
	// restart/stop 会杀掉代理自己所在的进程组，所以绝不能同步等待。
	Run(action string) error
	Status() map[string]string // 进程名 → running | stopped | failed:<退出码>
}

// ShellCtl 调用 cmd/main，读取 run/<名字>.state。
// LogFile 非空时，cmd/main 的 stdout/stderr 追加写入该文件（应用日志）。
type ShellCtl struct {
	CtlCmd, RunDir, LogFile string
	Names                   []string // 要报告状态的服务名；为空时用服务端的 crossdesk_server、turnserver
}

func (s ShellCtl) Run(action string) error {
	cmd := exec.Command(s.CtlCmd, action)
	cmd.Env = os.Environ()
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	null, err := os.OpenFile(os.DevNull, os.O_RDWR, 0)
	if err != nil {
		return err
	}
	defer null.Close()
	out := null
	if s.LogFile != "" {
		f, err := os.OpenFile(s.LogFile, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o640)
		if err != nil {
			log.Printf("打开 cmd/main 日志 %s 失败，输出丢弃：%v", s.LogFile, err)
		} else {
			defer f.Close() // 子进程已继承句柄，父进程关闭自己的副本
			out = f
		}
	}
	cmd.Stdin, cmd.Stdout, cmd.Stderr = null, out, out
	if err := cmd.Start(); err != nil {
		return err
	}
	go func() { // 回收子进程，记录失败的退出码
		if err := cmd.Wait(); err != nil {
			log.Printf("cmd/main %s 失败：%v", action, err)
		}
	}()
	return nil
}

func (s ShellCtl) Status() map[string]string {
	names := s.Names
	if len(names) == 0 {
		names = []string{"crossdesk_server", "turnserver"}
	}
	out := map[string]string{}
	for _, n := range names {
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
	Tokens       *TokenClient // 为空时按 SettingsFile 创建
	mu           sync.Mutex   // 串行化 读-改-写 和控制动作
}

func isAdmin(r *http.Request) bool { return r.Header.Get("X-Trim-Isadmin") == "true" }

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(v)
}

// tail 返回文件最后 n 行，只读文件末尾 256 KiB，日志再大也不会整份读进内存。
func tail(path string, n int) []string {
	f, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer f.Close()
	const window = 256 * 1024
	skipFirst := false
	if st, err := f.Stat(); err == nil && st.Size() > window {
		if _, err := f.Seek(st.Size()-window, io.SeekStart); err == nil {
			skipFirst = true // 从中间开始读，第一行多半不完整
		}
	}
	var lines []string
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 64*1024), window)
	for sc.Scan() {
		if skipFirst {
			skipFirst = false
			continue
		}
		lines = append(lines, sc.Text())
		if len(lines) > n {
			lines = lines[1:]
		}
	}
	return lines
}

func (a *API) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	switch {
	case r.URL.Path == "/config/api/tokens" || strings.HasPrefix(r.URL.Path, "/config/api/tokens/"):
		a.tokens(w, r)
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
	a.mu.Lock()
	defer a.mu.Unlock()
	cur, err := ParseSettings(a.SettingsFile)
	if err != nil {
		writeJSON(w, 500, map[string]string{"error": err.Error()})
		return
	}
	if err := ValidateUpdate(upd, cur); err != nil {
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
	writeJSON(w, 200, map[string]string{"ok": "已保存，正在重启"})
}

func (a *API) action(w http.ResponseWriter, r *http.Request) {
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
	default:
		writeJSON(w, 400, map[string]string{"error": "不支持的操作"})
		return
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	if err := a.Ctl.Run(req.Action); err != nil {
		writeJSON(w, 500, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, 200, map[string]string{"ok": req.Action + " 已提交"})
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
