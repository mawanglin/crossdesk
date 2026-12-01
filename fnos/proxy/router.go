package main

import (
	"crypto/tls"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strings"
)

type Router struct {
	Prefix        string
	API           *API
	ConfigDir     string
	WebDir        string
	AdminUpstream string // 例如 https://127.0.0.1:9099；为空时管理后台返回 503
}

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
		s, _ := ParseSettings(rt.API.SettingsFile)
		w.Header().Set("Content-Type", "application/javascript; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		w.Write([]byte(WebConfigJS(s)))
	case strings.HasPrefix(p, "/config/"):
		http.StripPrefix(rt.Prefix+"/config", http.FileServer(http.Dir(rt.ConfigDir))).ServeHTTP(w, r)
	case strings.HasPrefix(p, "/web/"):
		http.StripPrefix(rt.Prefix+"/web", http.FileServer(http.Dir(rt.WebDir))).ServeHTTP(w, r)
	case p == "/admin" || strings.HasPrefix(p, "/admin/") || strings.HasPrefix(p, "/api/admin/"):
		rt.admin(w, r, p)
	default:
		http.NotFound(w, r)
	}
}

func (rt *Router) admin(w http.ResponseWriter, r *http.Request, p string) {
	if rt.AdminUpstream == "" {
		http.Error(w, "管理后台未启用", http.StatusServiceUnavailable)
		return
	}
	target, _ := url.Parse(rt.AdminUpstream)
	rp := httputil.NewSingleHostReverseProxy(target)
	// 回环连接，上游证书的主机名是公网域名，不做校验
	rp.Transport = &http.Transport{TLSClientConfig: &tls.Config{InsecureSkipVerify: true}}
	orig := rp.Director
	rp.Director = func(req *http.Request) {
		orig(req)
		req.URL.Path = p
		req.URL.RawPath = ""
		req.Host = target.Host
	}
	rp.ModifyResponse = func(resp *http.Response) error {
		if loc := resp.Header.Get("Location"); strings.HasPrefix(loc, "/") && !strings.HasPrefix(loc, "//") {
			resp.Header.Set("Location", rt.Prefix+loc)
		}
		return nil
	}
	rp.ServeHTTP(w, r)
}
