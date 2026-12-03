package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestParseSettingsIgnoresCommentsAndBlankLines(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings.env")
	os.WriteFile(p, []byte("# c\n\nCD_SIGNAL_PORT=9099\nCD_PUBLIC_HOST=nas.example.com\nCD_TURN_PORT=3478\n"), 0o600)
	m, err := ParseSettings(p)
	if err != nil {
		t.Fatal(err)
	}
	if m["CD_SIGNAL_PORT"] != "9099" || m["CD_PUBLIC_HOST"] != "nas.example.com" || m["CD_TURN_PORT"] != "3478" {
		t.Fatalf("got %v", m)
	}
}

func TestValidateRejectsBadValues(t *testing.T) {
	cases := map[string]string{
		"CD_SIGNAL_PORT": "70000",
		"CD_PUBLIC_HOST": "a b",
		"CD_ADMIN_PASS":  "x$(reboot)",
		"CD_CERT_SOURCE": "letsencrypt",
		"CD_INTERNAL_IP": "999.1.1.1",
	}
	for k, v := range cases {
		if err := ValidateUpdate(map[string]string{k: v}, DefaultSettings()); err == nil {
			t.Errorf("%s=%q 应被拒绝", k, v)
		}
	}
}

func TestValidateRejectsSecretKeys(t *testing.T) {
	if err := ValidateUpdate(map[string]string{"COTURN_AUTH_SECRET": "x"}, DefaultSettings()); err == nil {
		t.Fatal("接口不能修改密钥")
	}
}

func TestValidatePortRangeOrder(t *testing.T) {
	cur := DefaultSettings()
	if err := ValidateUpdate(map[string]string{"CD_MIN_PORT": "60001"}, cur); err == nil {
		t.Fatal("MIN 大于 MAX 应被拒绝")
	}
}

func TestWriteSettingsKeepsSecretsAndIsAtomic(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings.env")
	os.WriteFile(p, []byte("COTURN_AUTH_SECRET=abc\nCD_SIGNAL_PORT=9099\n"), 0o600)
	cur, _ := ParseSettings(p)
	if err := WriteSettings(p, cur, map[string]string{"CD_SIGNAL_PORT": "9100"}); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(p)
	s := string(b)
	if !strings.Contains(s, "COTURN_AUTH_SECRET=abc\n") || !strings.Contains(s, "CD_SIGNAL_PORT=9100\n") {
		t.Fatalf("内容不对：%s", s)
	}
	if fi, _ := os.Stat(p); fi.Mode().Perm() != 0o600 {
		t.Fatalf("权限应为 600，实际 %v", fi.Mode().Perm())
	}
}

func TestPublicViewHidesSecretsAndPassword(t *testing.T) {
	v := PublicView(map[string]string{"COTURN_AUTH_SECRET": "s", "CD_ADMIN_PASS": "p", "CD_ADMIN_USER": "u"})
	if _, ok := v["COTURN_AUTH_SECRET"]; ok {
		t.Fatal("不能返回密钥")
	}
	if v["CD_ADMIN_PASS"] != "" || v["CD_ADMIN_PASS_SET"] != "true" {
		t.Fatalf("密码只能返回是否已设置：%v", v)
	}
}

func TestPublicViewIsWhitelist(t *testing.T) {
	v := PublicView(map[string]string{"FOO": "bar", "CD_PUBLIC_HOST": "h", "CD_ADMIN_PASS": "p"})
	if _, ok := v["FOO"]; ok {
		t.Fatal("未知键 FOO 不应被返回")
	}
	if v["CD_PUBLIC_HOST"] != "h" {
		t.Fatalf("已知键应保留：%v", v)
	}
}

var badChars = []string{";", "&", "|", "(", ")", "<", ">", `\`, " ", "\n", "$", "`", `"`, "'"}

func TestValidateRejectsShellMetacharsInPassword(t *testing.T) {
	for _, c := range badChars {
		upd := map[string]string{"CD_ADMIN_USER": "admin", "CD_ADMIN_PASS": "ab" + c + "cd"}
		if err := ValidateUpdate(upd, DefaultSettings()); err == nil {
			t.Errorf("密码含 %q 应被拒绝", c)
		}
	}
	if err := ValidateUpdate(map[string]string{"CD_ADMIN_USER": "admin", "CD_ADMIN_PASS": strings.Repeat("a", 129)}, DefaultSettings()); err == nil {
		t.Error("超过 128 位应被拒绝")
	}
}

func TestWriteSettingsRejectsBadValuesAndKeys(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings.env")
	for _, c := range badChars {
		if err := WriteSettings(p, DefaultSettings(), map[string]string{"CD_ADMIN_PASS": "ab" + c + "cd"}); err == nil {
			t.Errorf("值含 %q 应返回错误", c)
		}
	}
	for _, k := range []string{"lower", "A B", "1ABC", "A;B", "A=B", ""} {
		if err := WriteSettings(p, DefaultSettings(), map[string]string{k: "x"}); err == nil {
			t.Errorf("键 %q 应返回错误", k)
		}
	}
	if _, err := os.Stat(p); err == nil {
		t.Error("出错时不应写文件")
	}
}

func TestWriteSettingsRoundTripsThroughBash(t *testing.T) {
	pass := "aZ09_.,:@%+=/^-"
	p := filepath.Join(t.TempDir(), "settings.env")
	if err := WriteSettings(p, DefaultSettings(), map[string]string{"CD_ADMIN_PASS": pass, "CD_FNOS_CERT": "*.example.com"}); err != nil {
		t.Fatal(err)
	}
	out, err := exec.Command("bash", "-c", `set -e; . "$1"; printf %s "$CD_ADMIN_PASS"`, "_", p).Output()
	if err != nil {
		t.Fatal(err)
	}
	if string(out) != pass {
		t.Fatalf("bash 读回 %q，应为 %q", out, pass)
	}
}

func TestValidateSignalAndTurnPortConflicts(t *testing.T) {
	cur := DefaultSettings()
	cases := []map[string]string{
		{"CD_SIGNAL_PORT": "3490"},                     // 与默认 TURN 相同
		{"CD_SIGNAL_PORT": "55000"},                    // 落在媒体范围
		{"CD_TURN_PORT": "50000"},                      // 范围起点
		{"CD_TURN_PORT": "60000"},                      // 范围终点
		{"CD_MIN_PORT": "3000", "CD_MAX_PORT": "9100"}, // 范围盖住信令端口 9099
	}
	for _, upd := range cases {
		if err := ValidateUpdate(upd, cur); err == nil {
			t.Errorf("%v 应被拒绝", upd)
		}
	}
	if err := ValidateUpdate(map[string]string{"CD_SIGNAL_PORT": "9100", "CD_TURN_PORT": "3479"}, cur); err != nil {
		t.Errorf("合法组合被拒绝：%v", err)
	}
}

func TestLimitSettings(t *testing.T) {
	cur := DefaultSettings()
	ok := map[string]string{
		"CD_ALLOW_TOKENLESS": "1", "CD_TURN_SESSION_MBPS": "0", "CD_TURN_TOTAL_MBPS": "100000",
		"CD_TURN_DEVICE_QUOTA": "10", "CD_TURN_TOTAL_QUOTA": "0", "CD_MAX_CONNECTIONS": "1",
		"CD_CONN_PER_IP_PER_MIN": "20",
	}
	if err := ValidateUpdate(ok, cur); err != nil {
		t.Fatalf("合法值被拒：%v", err)
	}
	bad := []map[string]string{
		{"CD_ALLOW_TOKENLESS": "yes"}, {"CD_TURN_SESSION_MBPS": "-1"}, {"CD_TURN_TOTAL_MBPS": "100001"},
		{"CD_TURN_DEVICE_QUOTA": "1.5"}, {"CD_MAX_CONNECTIONS": "0"}, {"CD_MAX_CONNECTIONS": "100001"},
		{"CD_CONN_PER_IP_PER_MIN": "19"}, {"CD_CONN_PER_IP_PER_MIN": "10001"}, {"CD_TURN_TOTAL_QUOTA": "007"},
		{"CD_INTERNAL_KEY": "abc"},
	}
	for _, b := range bad {
		if err := ValidateUpdate(b, cur); err == nil {
			t.Errorf("非法值被接受：%v", b)
		}
	}
	d := DefaultSettings()
	want := map[string]string{"CD_ALLOW_TOKENLESS": "0", "CD_TURN_SESSION_MBPS": "0", "CD_TURN_TOTAL_MBPS": "0",
		"CD_TURN_DEVICE_QUOTA": "10", "CD_TURN_TOTAL_QUOTA": "200", "CD_MAX_CONNECTIONS": "500", "CD_CONN_PER_IP_PER_MIN": "60"}
	for k, v := range want {
		if d[k] != v {
			t.Errorf("默认值 %s=%q，期望 %q", k, d[k], v)
		}
	}
	if _, ok := PublicView(map[string]string{"CD_INTERNAL_KEY": "secret"})["CD_INTERNAL_KEY"]; ok {
		t.Error("PublicView 不应返回内部密钥")
	}
}
