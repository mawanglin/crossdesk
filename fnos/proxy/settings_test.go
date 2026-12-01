package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestParseSettingsIgnoresCommentsAndBlankLines(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings.env")
	os.WriteFile(p, []byte("# c\n\nCD_SIGNAL_PORT=9099\nCD_PUBLIC_HOST=nas.example.com\n"), 0o600)
	m, err := ParseSettings(p)
	if err != nil {
		t.Fatal(err)
	}
	if m["CD_SIGNAL_PORT"] != "9099" || m["CD_PUBLIC_HOST"] != "nas.example.com" {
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
