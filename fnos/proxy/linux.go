package main

// 通用 Linux 版（deb / rpm / tar.gz）用到的部分：
//   - crossdesk-fnos-proxy set <settings.env> KEY=VALUE ...：crossdesk-server-ctl 改配置时调用，校验规则和飞牛配置页相同
//   - PROXY_MODE=web：没有飞牛网关，直接在 TCP 端口上用 HTTPS 提供 Web 控制端（只有静态页面和 config.js，没有配置接口）

import (
	"crypto/tls"
	"fmt"
	"log"
	"net/http"
	"path/filepath"
	"strings"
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
func WebOnlyHandler(settingsFile, webDir string) http.Handler {
	files := http.FileServer(noListFS{http.Dir(webDir)})
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/config.js" {
			s, err := ParseSettings(settingsFile)
			if err != nil {
				log.Printf("读取配置失败：%v", err)
				http.Error(w, "读取配置失败", http.StatusInternalServerError)
				return
			}
			w.Header().Set("Content-Type", "application/javascript; charset=utf-8")
			w.Header().Set("Cache-Control", "no-store")
			w.Write([]byte(WebConfigJS(s)))
			return
		}
		files.ServeHTTP(w, r)
	})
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
