package main

// 访问令牌管理：带本机内部密钥（CD_INTERNAL_KEY）调用服务端 /api/admin/tokens。
// 飞牛配置页（/config/api/tokens…）和 crossdesk-server-ctl token 都走这里。

import (
	"bytes"
	"crypto/tls"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"
)

type TokenClient struct {
	SettingsFile string
	BaseURL      string // 仅测试注入；为空时用 https://127.0.0.1:<CD_SIGNAL_PORT>
	client       *http.Client
}

func (c *TokenClient) http() *http.Client {
	if c.client == nil {
		c.client = &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{
			TLSClientConfig: &tls.Config{InsecureSkipVerify: true}, // 回环连接，证书是公网域名的
			// 信令服务（websocketpp）回完 HTTP 请求就关连接，却不带 Connection: close。
			// 复用连接时紧接着的 POST 可能拿到 EOF（Go 不重试 POST），所以每个请求用新连接。
			DisableKeepAlives: true,
		}}
	}
	return c.client
}

// Do 发请求；path 是 /api/admin/tokens 之后的部分（"" 或 "/1/revoke"）。返回状态码和响应体。
func (c *TokenClient) Do(method, path string, body any) (int, []byte, error) {
	s, err := ParseSettings(c.SettingsFile)
	if err != nil {
		return 0, nil, err
	}
	if s["CD_INTERNAL_KEY"] == "" {
		return 0, nil, fmt.Errorf("配置里缺少 CD_INTERNAL_KEY，请重启服务后重试")
	}
	base := c.BaseURL
	if base == "" {
		base = "https://127.0.0.1:" + s["CD_SIGNAL_PORT"]
	}
	var rd io.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		rd = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, base+"/api/admin/tokens"+path, rd)
	if err != nil {
		return 0, nil, err
	}
	req.Header.Set("X-CrossDesk-Internal-Key", s["CD_INTERNAL_KEY"])
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := c.http().Do(req)
	if err != nil {
		return 0, nil, fmt.Errorf("连不上信令服务（服务是否在运行？）：%w", err)
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	return resp.StatusCode, b, err
}

var reTokenSub = regexp.MustCompile(`^/[0-9]{1,18}/(rename|revoke|restore|delete|devices)$`)

// tokens 处理配置页的 /config/api/tokens…（仅飞牛管理员），原样转发状态码和响应体。
func (a *API) tokens(w http.ResponseWriter, r *http.Request) {
	if !isAdmin(r) {
		writeJSON(w, http.StatusForbidden, map[string]string{"error": "需要飞牛管理员"})
		return
	}
	sub := strings.TrimPrefix(r.URL.Path, "/config/api/tokens")
	ok := (sub == "" && (r.Method == http.MethodGet || r.Method == http.MethodPost)) ||
		(reTokenSub.MatchString(sub) && (r.Method == http.MethodPost) != strings.HasSuffix(sub, "/devices"))
	if !ok {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "接口不存在"})
		return
	}
	var body any
	if r.Method == http.MethodPost {
		var m map[string]any
		if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&m); err != nil && err != io.EOF {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "请求体必须是 JSON"})
			return
		}
		if m == nil {
			m = map[string]any{}
		}
		body = m
	}
	c := a.Tokens
	if c == nil {
		c = &TokenClient{SettingsFile: a.SettingsFile}
	}
	code, b, err := c.Do(r.Method, sub, body)
	if err != nil {
		writeJSON(w, http.StatusBadGateway, map[string]string{"error": err.Error()})
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(code)
	w.Write(b)
}

type tokenItem struct {
	ID          uint64 `json:"id"`
	Name        string `json:"name"`
	Token       string `json:"token"`
	Revoked     bool   `json:"revoked"`
	CreatedAt   int64  `json:"created_at"`
	LastUsedAt  int64  `json:"last_used_at"`
	LastUsedIP  string `json:"last_used_ip"`
	DeviceCount int    `json:"device_count"`
}

func apiError(code int, b []byte) error {
	var e struct{ Error, Message string }
	json.Unmarshal(b, &e)
	if e.Message != "" {
		return fmt.Errorf("%s", e.Message)
	}
	return fmt.Errorf("服务端返回 %d %s", code, e.Error)
}

func listTokens(c *TokenClient) ([]tokenItem, error) {
	code, b, err := c.Do("GET", "", nil)
	if err != nil {
		return nil, err
	}
	if code != 200 {
		return nil, apiError(code, b)
	}
	var out struct{ Tokens []tokenItem }
	if err := json.Unmarshal(b, &out); err != nil {
		return nil, err
	}
	return out.Tokens, nil
}

// findToken 按名称、id 或令牌前缀（至少 8 个字符）找唯一一个令牌。
func findToken(c *TokenClient, key string) (tokenItem, error) {
	list, err := listTokens(c)
	if err != nil {
		return tokenItem{}, err
	}
	var hits []tokenItem
	for _, t := range list {
		if t.Name == key || strconv.FormatUint(t.ID, 10) == key || (len(key) >= 8 && strings.HasPrefix(t.Token, key)) {
			hits = append(hits, t)
		}
	}
	switch len(hits) {
	case 0:
		return tokenItem{}, fmt.Errorf("找不到令牌 %q", key)
	case 1:
		return hits[0], nil
	}
	return tokenItem{}, fmt.Errorf("%q 匹配到 %d 个令牌，请写全名称或更长的前缀", key, len(hits))
}

func fmtTime(s int64) string {
	if s == 0 {
		return "从未"
	}
	return time.Unix(s, 0).Format("2006-01-02 15:04")
}

// runToken 实现 crossdesk-fnos-proxy token <settings> <子命令>。
func runToken(c *TokenClient, args []string, out io.Writer) error {
	if len(args) == 0 {
		return fmt.Errorf("用法：token list | add <名称> | show <名称/前缀> | revoke | restore | delete | devices <名称/前缀>")
	}
	need := func() (tokenItem, error) {
		if len(args) != 2 {
			return tokenItem{}, fmt.Errorf("用法：token %s <名称、id 或令牌前缀>", args[0])
		}
		return findToken(c, args[1])
	}
	post := func(path string, body any) ([]byte, error) {
		code, b, err := c.Do("POST", path, body)
		if err == nil && code/100 != 2 {
			err = apiError(code, b)
		}
		return b, err
	}
	switch args[0] {
	case "list":
		list, err := listTokens(c)
		if err != nil {
			return err
		}
		if len(list) == 0 {
			fmt.Fprintln(out, "还没有访问令牌。用 token add <名称> 创建。")
		}
		for _, t := range list {
			st := "有效"
			if t.Revoked {
				st = "已吊销"
			}
			fmt.Fprintf(out, "%-4d %-20s %s…  %-6s 最后使用 %s %s  设备 %d\n", t.ID, t.Name, t.Token[:8], st, fmtTime(t.LastUsedAt), t.LastUsedIP, t.DeviceCount)
		}
	case "add":
		if len(args) != 2 {
			return fmt.Errorf("用法：token add <名称>")
		}
		b, err := post("", map[string]string{"name": args[1]})
		if err != nil {
			return err
		}
		var t tokenItem
		json.Unmarshal(b, &t)
		fmt.Fprintf(out, "已创建令牌“%s”：\n%s\n", t.Name, t.Token)
	case "show":
		t, err := need()
		if err != nil {
			return err
		}
		fmt.Fprintln(out, t.Token)
	case "revoke", "restore", "delete":
		t, err := need()
		if err != nil {
			return err
		}
		if _, err := post(fmt.Sprintf("/%d/%s", t.ID, args[0]), map[string]string{}); err != nil {
			return err
		}
		fmt.Fprintf(out, "已%s“%s”\n", map[string]string{"revoke": "吊销", "restore": "恢复", "delete": "删除"}[args[0]], t.Name)
	case "devices":
		t, err := need()
		if err != nil {
			return err
		}
		code, b, err := c.Do("GET", fmt.Sprintf("/%d/devices", t.ID), nil)
		if err != nil {
			return err
		}
		if code != 200 {
			return apiError(code, b)
		}
		var d struct {
			Devices []struct {
				DeviceID   string `json:"device_id"`
				LastSeenAt int64  `json:"last_seen_at"`
				Online     bool   `json:"online"`
			}
		}
		json.Unmarshal(b, &d)
		for _, x := range d.Devices {
			on := "离线"
			if x.Online {
				on = "在线"
			}
			fmt.Fprintf(out, "%s  %s  最后出现 %s\n", x.DeviceID, on, fmtTime(x.LastSeenAt))
		}
	default:
		return fmt.Errorf("未知子命令 %q", args[0])
	}
	return nil
}
