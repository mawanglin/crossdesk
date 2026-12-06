package main

import (
	"context"
	"crypto/tls"
	"log"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"strings"
	"sync"
)

type Router struct {
	Prefix        string
	API           *API
	ConfigDir     string
	WebDir        string
	AdminUpstream string // 仅供测试注入的覆盖值（非空时优先）；正常运行时每次请求读 settings 计算

	once      sync.Once
	transport *http.Transport
	proxy     *httputil.ReverseProxy
}

// upstream 返回管理后台上游地址；空串表示未启用。每次请求读取当前 settings。
func (rt *Router) upstream() (string, error) {
	if rt.AdminUpstream != "" {
		return rt.AdminUpstream, nil
	}
	s, err := ParseSettings(rt.API.SettingsFile)
	if err != nil {
		return "", err
	}
	if s["CD_ADMIN_USER"] == "" {
		return "", nil
	}
	return "https://127.0.0.1:" + s["CD_SIGNAL_PORT"], nil
}

// init 创建共享的 Transport 和 ReverseProxy（只建一次）。
func (rt *Router) init() {
	rt.once.Do(func() {
		rt.transport = &http.Transport{
			// 回环连接，上游证书主机名是公网域名
			TLSClientConfig: &tls.Config{InsecureSkipVerify: true},
			// 信令服务（websocketpp）回完 HTTP 请求就关连接，却不带 Connection: close。
			// 复用连接时 POST 可能拿到 EOF 变成 502，所以每个请求用新连接（回环，开销很小）。
			DisableKeepAlives: true,
		}
		rp := &httputil.ReverseProxy{Transport: rt.transport}
		rp.Director = func(req *http.Request) {
			t := req.Context().Value(upstreamKey{}).(*url.URL)
			req.URL.Scheme = t.Scheme
			req.URL.Host = t.Host
			req.URL.Path = req.Context().Value(pathKey{}).(string)
			req.URL.RawPath = ""
			req.Host = t.Host
			req.Header.Del("X-CrossDesk-Internal-Key") // 内部密钥只能由本程序自己发，不能经网关从外面带进来
		}
		rp.ModifyResponse = func(resp *http.Response) error {
			if loc := resp.Header.Get("Location"); strings.HasPrefix(loc, "/") && !strings.HasPrefix(loc, "//") {
				resp.Header.Set("Location", rt.Prefix+loc)
			}
			if cs := resp.Header.Values("Set-Cookie"); len(cs) > 0 {
				resp.Header.Del("Set-Cookie")
				for _, c := range cs {
					resp.Header.Add("Set-Cookie", rewriteCookie(c, rt.Prefix))
				}
			}
			return nil
		}
		rt.proxy = rp
	})
}

type upstreamKey struct{}
type pathKey struct{}

func (rt *Router) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	p := strings.TrimPrefix(r.URL.Path, rt.Prefix)
	if p == "" {
		p = "/"
	}
	switch {
	case p == "/":
		http.Redirect(w, r, rt.Prefix+"/config/", http.StatusFound)
	case strings.HasPrefix(p, "/config/api/"):
		c := r.Clone(r.Context())
		c.URL.Path = p
		rt.API.ServeHTTP(w, c)
	case p == "/web/config.js":
		s, err := ParseSettings(rt.API.SettingsFile)
		if err != nil {
			log.Printf("读取配置失败：%v", err)
			http.Error(w, "读取配置失败", http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "application/javascript; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		w.Write([]byte(WebConfigJS(s)))
	case strings.HasPrefix(p, "/config/"):
		http.StripPrefix(rt.Prefix+"/config", staticFiles(rt.ConfigDir)).ServeHTTP(w, r)
	case strings.HasPrefix(p, "/web/"):
		http.StripPrefix(rt.Prefix+"/web", staticFiles(rt.WebDir)).ServeHTTP(w, r)
	case p == "/admin" || strings.HasPrefix(p, "/admin/") || strings.HasPrefix(p, "/api/admin/"):
		rt.admin(w, r, p)
	default:
		http.NotFound(w, r)
	}
}

func (rt *Router) admin(w http.ResponseWriter, r *http.Request, p string) {
	// 上游页面只在 /admin（无斜杠）。网关下统一用 /admin/，页面里的相对路径 assets/、../api/admin/ 才能解析对。
	switch p {
	case "/admin":
		http.Redirect(w, r, rt.Prefix+"/admin/", http.StatusFound)
		return
	case "/admin/":
		p = "/admin"
	}
	up, err := rt.upstream()
	if err != nil {
		log.Printf("读取配置失败：%v", err)
		http.Error(w, "读取配置失败", http.StatusInternalServerError)
		return
	}
	if up == "" {
		http.Error(w, "管理后台未启用", http.StatusServiceUnavailable)
		return
	}
	target, err := url.Parse(up)
	if err != nil {
		log.Printf("上游地址不合法：%v", err)
		http.Error(w, "上游地址不合法", http.StatusInternalServerError)
		return
	}
	rt.init()
	// 管理后台前端的绝对路径（/admin/assets、/api/admin）在打包时改成了相对路径（见 scripts/assemble-server.sh），
	// 这里不改写响应体；Set-Cookie 的 Path=/ 在网关前缀下仍然有效。
	ctx := context.WithValue(r.Context(), upstreamKey{}, target)
	ctx = context.WithValue(ctx, pathKey{}, p)
	rt.proxy.ServeHTTP(w, r.WithContext(ctx))
}

// staticFiles 提供页面静态文件。设 no-cache：浏览器每次都按 Last-Modified 向服务器确认，
// 升级后不会继续用缓存里的旧 style.css / app.js（没设时浏览器会按文件年龄自行缓存一段时间）。
func staticFiles(dir string) http.Handler {
	files := http.FileServer(noListFS{http.Dir(dir)})
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-cache")
		files.ServeHTTP(w, r)
	})
}

// noListFS 不列目录：目录里没有 index.html 时当作不存在。
type noListFS struct{ fs http.FileSystem }

func (n noListFS) Open(name string) (http.File, error) {
	f, err := n.fs.Open(name)
	if err != nil {
		return nil, err
	}
	if st, err := f.Stat(); err == nil && st.IsDir() {
		idx, err := n.fs.Open(strings.TrimSuffix(name, "/") + "/index.html")
		if err != nil {
			f.Close()
			return nil, os.ErrNotExist
		}
		idx.Close()
	}
	return f, nil
}

// rewriteCookie 改写上游管理后台的会话 Cookie：
//   - 去掉 Secure：飞牛网页常用 http://<NAS>:5666 打开，浏览器会丢弃 Secure Cookie，导致登录后立刻又回到登录页；
//     HttpOnly、SameSite=Strict 保留，前面还有飞牛网关的登录校验。
//   - Path=/ 收窄到网关前缀，不把会话发给同源的其他飞牛应用。
func rewriteCookie(c, prefix string) string {
	parts := strings.Split(c, ";")
	out := parts[:1]
	for _, p := range parts[1:] {
		a := strings.TrimSpace(p)
		switch {
		case strings.EqualFold(a, "Secure"):
			continue
		case strings.EqualFold(a, "Path=/"):
			out = append(out, " Path="+prefix+"/")
		default:
			out = append(out, p)
		}
	}
	return strings.Join(out, ";")
}
