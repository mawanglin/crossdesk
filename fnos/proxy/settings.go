package main

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

var secretKeys = map[string]bool{"COTURN_AUTH_SECRET": true, "COTURN_STATELESS_NONCE_SECRET": true, "CD_INTERNAL_KEY": true}

var (
	reHost = regexp.MustCompile(`^[A-Za-z0-9.:-]{1,253}$`)
	reCert = regexp.MustCompile(`^[A-Za-z0-9._*-]{0,253}$`)
	reUser = regexp.MustCompile(`^[A-Za-z0-9_.-]{0,64}$`)
	rePath = regexp.MustCompile(`^(/[A-Za-z0-9_.@+-]+)+$`)
	rePass = regexp.MustCompile(`^[A-Za-z0-9_.,:@%+=/^-]{0,128}$`)
	// 写入 settings.env 的值会被 bash source，只放行安全字符（* 用于通配证书名）
	reValue = regexp.MustCompile(`^[A-Za-z0-9_.,:@%+=/^*-]*$`)
	reKey   = regexp.MustCompile(`^[A-Z][A-Z0-9_]*$`)
)

func DefaultSettings() map[string]string {
	return map[string]string{
		"CD_PUBLIC_HOST": "", "CD_INTERNAL_IP": "", "CD_SIGNAL_PORT": "9099", "CD_TURN_PORT": "3478",
		"CD_MIN_PORT": "50000", "CD_MAX_PORT": "60000", "CD_CERT_SOURCE": "selfsigned", "CD_FNOS_CERT": "",
		"CD_ADMIN_USER": "", "CD_ADMIN_PASS": "",
		"CD_ALLOW_TOKENLESS": "0", "CD_TURN_SESSION_MBPS": "0", "CD_TURN_TOTAL_MBPS": "0",
		"CD_TURN_DEVICE_QUOTA": "10", "CD_TURN_TOTAL_QUOTA": "200",
		"CD_MAX_CONNECTIONS": "500", "CD_CONN_PER_IP_PER_MIN": "60",
	}
}

func ParseSettings(path string) (map[string]string, error) {
	m := DefaultSettings()
	f, err := os.Open(path)
	if err != nil {
		if os.IsNotExist(err) {
			return m, nil
		}
		return nil, err
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		k, v, ok := strings.Cut(line, "=")
		if ok {
			m[strings.TrimSpace(k)] = strings.TrimSpace(v)
		}
	}
	return m, sc.Err()
}

func port(v string, min int) error {
	n, err := strconv.Atoi(v)
	if err != nil || n < min || n > 65535 || strconv.Itoa(n) != v {
		return fmt.Errorf("端口必须是 %d–65535 的整数", min)
	}
	return nil
}

func intRange(v string, lo, hi int) error {
	n, err := strconv.Atoi(v)
	if err != nil || n < lo || n > hi || strconv.Itoa(n) != v {
		return fmt.Errorf("必须是 %d–%d 的整数", lo, hi)
	}
	return nil
}

func validateOne(k, v string) error {
	switch k {
	case "CD_PUBLIC_HOST":
		if v != "" && !reHost.MatchString(v) {
			return fmt.Errorf("公网地址格式不对")
		}
	case "CD_INTERNAL_IP":
		if ip := net.ParseIP(v); v != "" && (ip == nil || ip.To4() == nil) {
			return fmt.Errorf("对内 IP 必须是 IPv4")
		}
	case "CD_SIGNAL_PORT", "CD_TURN_PORT":
		return port(v, 1)
	case "CD_MIN_PORT", "CD_MAX_PORT":
		return port(v, 1024)
	case "CD_CERT_SOURCE":
		if v != "selfsigned" && v != "fnos" && v != "file" {
			return fmt.Errorf("证书来源只能是 selfsigned、fnos 或 file")
		}
	case "CD_CERT_FILE", "CD_KEY_FILE":
		// 通用 Linux 版用：已有证书的绝对路径
		if v != "" && (!rePath.MatchString(v) || strings.Contains(v, "/../") || strings.HasSuffix(v, "/..")) {
			return fmt.Errorf("必须是绝对路径，只能含字母、数字和 _.@+-")
		}
	case "CD_WEB_PORT":
		// 通用 Linux 版用：Web 控制端的 HTTPS 端口，空或 0 表示不启用
		if v != "" && v != "0" {
			return port(v, 1)
		}
	case "CD_FNOS_CERT":
		if !reCert.MatchString(v) {
			return fmt.Errorf("证书名格式不对")
		}
	case "CD_ADMIN_USER", "CD_WEB_USER":
		if !reUser.MatchString(v) {
			return fmt.Errorf("用户名只能用字母、数字和 _.-")
		}
	case "CD_ADMIN_PASS", "CD_WEB_PASS":
		if !rePass.MatchString(v) {
			return fmt.Errorf("密码只能用字母、数字和 _.,:@%%+=/^-，最长 128 位")
		}
	case "CD_ALLOW_TOKENLESS":
		if v != "0" && v != "1" {
			return fmt.Errorf("只能是 0 或 1")
		}
	case "CD_TURN_SESSION_MBPS", "CD_TURN_TOTAL_MBPS", "CD_TURN_DEVICE_QUOTA", "CD_TURN_TOTAL_QUOTA":
		return intRange(v, 0, 100000)
	case "CD_MAX_CONNECTIONS":
		return intRange(v, 1, 100000)
	case "CD_CONN_PER_IP_PER_MIN":
		return intRange(v, 20, 10000)
	default:
		return fmt.Errorf("不允许修改 %s", k)
	}
	return nil
}

// ValidateUpdate 校验一次修改（只含要改的键），cur 是当前全部配置。
func ValidateUpdate(upd, cur map[string]string) error {
	for k, v := range upd {
		if secretKeys[k] {
			return fmt.Errorf("不允许修改 %s", k)
		}
		if err := validateOne(k, v); err != nil {
			return fmt.Errorf("%s：%w", k, err)
		}
	}
	merged := map[string]string{}
	for k, v := range cur {
		merged[k] = v
	}
	for k, v := range upd {
		merged[k] = v
	}
	lo, _ := strconv.Atoi(merged["CD_MIN_PORT"])
	hi, _ := strconv.Atoi(merged["CD_MAX_PORT"])
	if lo >= hi {
		return fmt.Errorf("媒体端口范围的起点必须小于终点")
	}
	sp, _ := strconv.Atoi(merged["CD_SIGNAL_PORT"])
	tp, _ := strconv.Atoi(merged["CD_TURN_PORT"])
	if sp == tp {
		return fmt.Errorf("信令端口和 TURN 端口不能相同")
	}
	for _, p := range []int{sp, tp} {
		if p >= lo && p <= hi {
			return fmt.Errorf("信令端口和 TURN 端口不能落在媒体端口范围内")
		}
	}
	if wp, _ := strconv.Atoi(merged["CD_WEB_PORT"]); wp > 0 {
		if wp == sp || wp == tp || (wp >= lo && wp <= hi) {
			return fmt.Errorf("Web 控制端端口不能和信令、TURN 端口相同，也不能落在媒体端口范围内")
		}
	}
	if merged["CD_CERT_SOURCE"] == "file" && (merged["CD_CERT_FILE"] == "" || merged["CD_KEY_FILE"] == "") {
		return fmt.Errorf("证书来源为 file 时必须填写证书和私钥路径")
	}
	if (merged["CD_WEB_USER"] == "") != (merged["CD_WEB_PASS"] == "") {
		return fmt.Errorf("Web 控制端的登录用户名和密码要么都填，要么都不填")
	}
	if (merged["CD_ADMIN_USER"] == "") != (merged["CD_ADMIN_PASS"] == "") {
		return fmt.Errorf("管理后台的用户名和密码要么都填，要么都不填")
	}
	return nil
}

// WriteSettings 把 cur 和 upd 合并后原子写入（先写临时文件再改名），权限 600。
func WriteSettings(path string, cur, upd map[string]string) error {
	merged := map[string]string{}
	for k, v := range cur {
		merged[k] = v
	}
	for k, v := range upd {
		merged[k] = v
	}
	keys := make([]string, 0, len(merged))
	for k := range merged {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var b strings.Builder
	b.WriteString("# 由 crossdesk-server 配置页维护，请勿手动加引号\n")
	for _, k := range keys {
		if !reKey.MatchString(k) {
			return fmt.Errorf("键名 %q 不合法", k)
		}
		if !reValue.MatchString(merged[k]) {
			return fmt.Errorf("%s 含非法字符", k)
		}
		fmt.Fprintf(&b, "%s=%s\n", k, merged[k])
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), ".settings-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if _, err := tmp.WriteString(b.String()); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Chmod(0o600); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), path)
}

// PublicView 返回可以给页面看的配置：只返回已知键，密码只返回是否已设置。
func PublicView(m map[string]string) map[string]string {
	out := map[string]string{}
	for k := range DefaultSettings() {
		out[k] = m[k]
	}
	out["CD_ADMIN_PASS_SET"] = strconv.FormatBool(m["CD_ADMIN_PASS"] != "")
	out["CD_ADMIN_PASS"] = ""
	return out
}
