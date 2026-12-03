// crossdesk-fnos-proxy：飞牛网关和 crossdesk-server / crossdesk-desktop fpk 之间的代理。
// 服务端环境变量：GATEWAY_SOCKET GATEWAY_PREFIX SETTINGS_FILE CONFIG_HTML_DIR WEB_DIR CERT_DIR LOG_FILE CTL_CMD RUN_DIR FNOS_CERT_DIRS（冒号分隔）
// 通用 Linux 版 Web 控制端（PROXY_MODE=web）：WEB_LISTEN SETTINGS_FILE WEB_DIR CERT_DIR
// 改配置：crossdesk-fnos-proxy set <settings.env> KEY=VALUE ...
// 被控端（PROXY_MODE=desktop）：GATEWAY_SOCKET GATEWAY_PREFIX SETTINGS_FILE STATUS_HTML_DIR CONSOLE_LOG CA_DIR LOG_FILE CTL_CMD RUN_DIR
package main

import (
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
)

func mustEnv(k string) string {
	v := os.Getenv(k)
	if v == "" {
		log.Fatalf("缺少环境变量 %s", k)
	}
	return v
}

func desktopHandler(prefix string) http.Handler {
	run := mustEnv("RUN_DIR")
	logFile := mustEnv("LOG_FILE")
	return &DesktopRouter{
		Prefix:  prefix,
		PageDir: mustEnv("STATUS_HTML_DIR"),
		API: &DesktopAPI{
			SettingsFile: mustEnv("SETTINGS_FILE"),
			ConsoleLog:   mustEnv("CONSOLE_LOG"),
			ConsoleFIFO:  filepath.Join(run, "console.in"),
			CADir:        mustEnv("CA_DIR"),
			LogFile:      logFile,
			Ctl:          ShellCtl{CtlCmd: mustEnv("CTL_CMD"), RunDir: run, LogFile: logFile, Names: []string{"desktop"}},
		},
	}
}

func serverHandler(prefix string) http.Handler {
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
	return &Router{Prefix: prefix, API: api, ConfigDir: mustEnv("CONFIG_HTML_DIR"), WebDir: mustEnv("WEB_DIR")}
}

func main() {
	if len(os.Args) >= 2 && os.Args[1] == "set" {
		if len(os.Args) < 3 {
			fmt.Fprintln(os.Stderr, "用法：crossdesk-fnos-proxy set <settings.env> KEY=VALUE ...")
			os.Exit(2)
		}
		if err := runSet(os.Args[2], os.Args[3:]); err != nil {
			fmt.Fprintln(os.Stderr, "错误："+err.Error())
			os.Exit(1)
		}
		return
	}
	if len(os.Args) >= 2 && os.Args[1] == "token" {
		if len(os.Args) < 3 {
			fmt.Fprintln(os.Stderr, "用法：crossdesk-fnos-proxy token <settings.env> <子命令> [参数]")
			os.Exit(2)
		}
		if err := runToken(&TokenClient{SettingsFile: os.Args[2]}, os.Args[3:], os.Stdout); err != nil {
			fmt.Fprintln(os.Stderr, "错误："+err.Error())
			os.Exit(1)
		}
		return
	}
	if os.Getenv("PROXY_MODE") == "web" {
		serveWeb()
		return
	}
	sock := mustEnv("GATEWAY_SOCKET")
	prefix := mustEnv("GATEWAY_PREFIX")
	var handler http.Handler
	if os.Getenv("PROXY_MODE") == "desktop" {
		handler = desktopHandler(prefix)
	} else {
		handler = serverHandler(prefix)
	}
	os.Remove(sock)
	ln, err := net.Listen("unix", sock)
	if err != nil {
		log.Fatalf("监听 %s 失败：%v", sock, err)
	}
	os.Chmod(sock, 0o660) // 飞牛网关 trim_http_cgi 以 root 连接，不需要对其他用户开放
	log.Printf("crossdesk-fnos-proxy 监听 %s，前缀 %s", sock, prefix)
	log.Fatal(http.Serve(ln, handler))
}
