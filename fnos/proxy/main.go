// crossdesk-fnos-proxy：飞牛网关和 crossdesk-server fpk 之间的代理。
// 环境变量：GATEWAY_SOCKET GATEWAY_PREFIX SETTINGS_FILE CONFIG_HTML_DIR WEB_DIR CERT_DIR LOG_FILE CTL_CMD RUN_DIR FNOS_CERT_DIRS（冒号分隔）
package main

import (
	"log"
	"net"
	"net/http"
	"os"
	"strings"
)

func mustEnv(k string) string {
	v := os.Getenv(k)
	if v == "" {
		log.Fatalf("缺少环境变量 %s", k)
	}
	return v
}

func main() {
	sock := mustEnv("GATEWAY_SOCKET")
	logFile := mustEnv("LOG_FILE")
	api := &API{
		SettingsFile: mustEnv("SETTINGS_FILE"),
		CertDir:      mustEnv("CERT_DIR"),
		LogFile:      logFile,
		Ctl:          ShellCtl{CtlCmd: mustEnv("CTL_CMD"), RunDir: mustEnv("RUN_DIR"), LogFile: logFile},
	}
	if d := os.Getenv("FNOS_CERT_DIRS"); d != "" {
		api.FnosCertDirs = strings.Split(d, ":")
	}
	rt := &Router{Prefix: mustEnv("GATEWAY_PREFIX"), API: api, ConfigDir: mustEnv("CONFIG_HTML_DIR"), WebDir: mustEnv("WEB_DIR")}
	os.Remove(sock)
	ln, err := net.Listen("unix", sock)
	if err != nil {
		log.Fatalf("监听 %s 失败：%v", sock, err)
	}
	os.Chmod(sock, 0o660) // 飞牛网关 trim_http_cgi 以 root 连接，不需要对其他用户开放
	log.Printf("crossdesk-fnos-proxy 监听 %s，前缀 %s", sock, rt.Prefix)
	log.Fatal(http.Serve(ln, rt))
}
