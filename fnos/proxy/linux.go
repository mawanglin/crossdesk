package main

// 通用 Linux 版（deb / rpm / tar.gz）用到的部分：
//   - crossdesk-fnos-proxy set <settings.env> KEY=VALUE ...：crossdesk-server-ctl 改配置时调用，校验规则和飞牛配置页相同
//   - PROXY_MODE=web：没有飞牛网关，直接在 TCP 端口上用 HTTPS 提供 Web 控制端（只有静态页面和 config.js，没有配置接口）。
//     配置了 CD_WEB_USER / CD_WEB_PASS 时要求 HTTP Basic 登录；同一 IP 连续输错 webAuthMaxFails 次锁定 webAuthLockout。

import (
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"fmt"
	"log"
	"net"
	"net/http"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	webAuthMaxFails = 10
	webAuthLockout  = 15 * time.Minute
	webAuthMaxIPs   = 10000 // 记录的 IP 数上限，超过时清掉已过期的
)

// runSet 校验并写入一组 KEY=VALUE；任何一项不合法都不改文件。
func runSet(path string, args []string) error {
	if len(args) == 0 {
		return fmt.Errorf("没有要修改的配置")
	}
	upd := map[string]string{}
	for _, a := range args {
		k, v, ok := strings.Cut(a, "=")
		if !ok || k == "" {
			return fmt.Errorf("参数 %q 应为 KEY=VALUE", a)
		}
		upd[k] = v
	}
	cur, err := ParseSettings(path)
	if err != nil {
		return err
	}
	if err := ValidateUpdate(upd, cur); err != nil {
		return err
	}
	return WriteSettings(path, cur, upd)
}

// WebOnlyHandler 只提供 Web 控制端：/config.js 按当前配置生成，其余是 webDir 下的静态文件（不列目录）。
// 每次请求读取配置，所以登录密码改了立即生效。
func WebOnlyHandler(settingsFile, webDir string) http.Handler {
	return &webOnly{settings: settingsFile, files: http.FileServer(noListFS{http.Dir(webDir)}), fails: map[string]*authFail{}}
}

type authFail struct {
	n     int
	until time.Time
}

type webOnly struct {
	settings string
	files    http.Handler
	mu       sync.Mutex
	fails    map[string]*authFail
}

func clientIP(r *http.Request) string {
	if h, _, err := net.SplitHostPort(r.RemoteAddr); err == nil {
		return h
	}
	return r.RemoteAddr
}

func sameSecret(a, b string) bool {
	x, y := sha256.Sum256([]byte(a)), sha256.Sum256([]byte(b))
	return subtle.ConstantTimeCompare(x[:], y[:]) == 1
}

// locked 返回该 IP 还要锁多久（0 表示没锁）
func (h *webOnly) locked(ip string, now time.Time) time.Duration {
	h.mu.Lock()
	defer h.mu.Unlock()
	if f := h.fails[ip]; f != nil && now.Before(f.until) {
		return f.until.Sub(now)
	}
	return 0
}

func (h *webOnly) recordFail(ip string, now time.Time) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if len(h.fails) >= webAuthMaxIPs {
		for k, f := range h.fails {
			if f.n < webAuthMaxFails || now.After(f.until) {
				delete(h.fails, k)
			}
		}
	}
	f := h.fails[ip]
	if f == nil || (f.n >= webAuthMaxFails && now.After(f.until)) {
		f = &authFail{}
		h.fails[ip] = f
	}
	f.n++
	if f.n >= webAuthMaxFails {
		f.until = now.Add(webAuthLockout)
		log.Printf("Web 控制端：%s 连续 %d 次登录失败，锁定 %s", ip, f.n, webAuthLockout)
	}
}

func (h *webOnly) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	s, err := ParseSettings(h.settings)
	if err != nil {
		log.Printf("读取配置失败：%v", err)
		http.Error(w, "读取配置失败", http.StatusInternalServerError)
		return
	}
	if user, pass := s["CD_WEB_USER"], s["CD_WEB_PASS"]; user != "" && pass != "" {
		ip, now := clientIP(r), time.Now()
		if d := h.locked(ip, now); d > 0 {
			w.Header().Set("Retry-After", strconv.Itoa(int(d.Seconds())+1))
			http.Error(w, "登录失败次数过多，请稍后再试", http.StatusTooManyRequests)
			return
		}
		u, p, ok := r.BasicAuth()
		if !ok || !sameSecret(u, user) || !sameSecret(p, pass) {
			if ok { // 浏览器第一次不带账号来问，不算失败
				h.recordFail(ip, now)
			}
			w.Header().Set("WWW-Authenticate", `Basic realm="CrossDesk Web", charset="UTF-8"`)
			http.Error(w, "需要登录", http.StatusUnauthorized)
			return
		}
		h.mu.Lock()
		delete(h.fails, ip)
		h.mu.Unlock()
	}
	if r.URL.Path == "/config.js" {
		w.Header().Set("Content-Type", "application/javascript; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		w.Write([]byte(WebConfigJS(s)))
		return
	}
	h.files.ServeHTTP(w, r)
}

// serveWeb 以 HTTPS 监听 WEB_LISTEN，证书与信令服务相同（证书更新时 cmd/main 会整体重启）。
func serveWeb() {
	addr := mustEnv("WEB_LISTEN")
	certDir := mustEnv("CERT_DIR")
	cert, err := tls.LoadX509KeyPair(filepath.Join(certDir, "api.crossdesk.cn_bundle.crt"), filepath.Join(certDir, "api.crossdesk.cn.key"))
	if err != nil {
		log.Fatalf("加载证书失败：%v", err)
	}
	srv := &http.Server{
		Addr:      addr,
		Handler:   WebOnlyHandler(mustEnv("SETTINGS_FILE"), mustEnv("WEB_DIR")),
		TLSConfig: &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS12},
	}
	log.Printf("crossdesk-fnos-proxy（Web 控制端）监听 https://%s", addr)
	log.Fatal(srv.ListenAndServeTLS("", ""))
}
