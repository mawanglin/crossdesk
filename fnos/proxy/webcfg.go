package main

import (
	"encoding/json"
	"net"
	"strings"
)

func hostPort(host, port string) string {
	if strings.Contains(host, ":") && net.ParseIP(host) != nil {
		host = "[" + host + "]"
	}
	return host + ":" + port
}

// WebConfigJS 生成 Web 控制端在 web_client.js 之前加载的配置脚本。
func WebConfigJS(s map[string]string) string {
	host := s["CD_PUBLIC_HOST"]
	if host == "" {
		return "// 未设置公网地址：Web 控制端使用上游默认服务器。请在配置页填写公网地址。\n"
	}
	cfg := map[string]any{
		"signalingUrl": "wss://" + hostPort(host, s["CD_SIGNAL_PORT"]),
		"iceServers":   []map[string]any{{"urls": []string{"stun:" + hostPort(host, s["CD_TURN_PORT"])}}},
	}
	b, _ := json.Marshal(cfg)
	return "window.CROSSDESK_CONFIG = Object.assign({}, window.CROSSDESK_CONFIG || {}, " + string(b) + ");\n"
}
