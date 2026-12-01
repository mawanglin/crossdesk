package main

import (
	"strings"
	"testing"
)

func TestWebConfigJS(t *testing.T) {
	js := WebConfigJS(map[string]string{"CD_PUBLIC_HOST": "nas.example.com", "CD_SIGNAL_PORT": "9099", "CD_TURN_PORT": "3478"})
	for _, want := range []string{
		`window.CROSSDESK_CONFIG`,
		`"signalingUrl":"wss://nas.example.com:9099"`,
		`"urls":["stun:nas.example.com:3478"]`,
	} {
		if !strings.Contains(js, want) {
			t.Fatalf("缺少 %s：\n%s", want, js)
		}
	}
}

func TestWebConfigJSBracketsIPv6(t *testing.T) {
	js := WebConfigJS(map[string]string{"CD_PUBLIC_HOST": "2001:db8::1", "CD_SIGNAL_PORT": "9099", "CD_TURN_PORT": "3478"})
	if !strings.Contains(js, `wss://[2001:db8::1]:9099`) {
		t.Fatal(js)
	}
}

func TestWebConfigJSEmptyHostKeepsUpstreamDefault(t *testing.T) {
	if js := WebConfigJS(map[string]string{"CD_PUBLIC_HOST": ""}); !strings.Contains(js, "未设置公网地址") || strings.Contains(js, "CROSSDESK_CONFIG =") {
		t.Fatal(js)
	}
}
