package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"crypto/subtle"

	"machineheart/intake"
)

const (
	maxText   = 2000     // 一句话最多这么多字，模型本身只看前 128 个词
	maxTexts  = 32       // 一次最多给多少句算句向量
	maxBody   = 64 << 10 // 普通请求
	maxSync   = 32 << 20 // 新设备第一次全量推送时最大
	maxFailed = 5        // 连着输错这么多次就锁一会儿
	lockFor   = time.Minute
)

type Server struct {
	store    *Store
	analyzer *intake.Analyzer
	static   http.Handler
	guard    *guard
	invite   string
	model    string
	local    *time.Location
}

func NewServer(store *Store, analyzer *intake.Analyzer) *Server {
	return &Server{store: store, analyzer: analyzer, guard: newGuard(), local: time.Local}
}

func (s *Server) signup() string {
	if s.invite != "" {
		return "invite"
	}
	if n, err := s.store.UserCount(); err == nil && n == 0 {
		return "open"
	}
	return "closed"
}

// guard 防止有人反复试密码，并记住刚验证过的密码：日历软件每个请求都带密码，不能每次都慢慢算一遍。
type guard struct {
	mu     sync.Mutex
	now    func() time.Time
	failed map[string]failure
	passed map[[32]byte]pass
}

type failure struct {
	count int
	until time.Time
}

type pass struct {
	user    User
	expires time.Time
}

func newGuard() *guard {
	return &guard{now: time.Now, failed: map[string]failure{}, passed: map[[32]byte]pass{}}
}

// check 验证用户名和密码，返回 200、401 或 429。
func (g *guard) check(store *Store, name, password, ip string) (User, int) {
	name = strings.ToLower(strings.TrimSpace(name))
	who, key := name+"\x00"+ip, sha256.Sum256([]byte(name+"\x00"+password))
	g.mu.Lock()
	now := g.now()
	p, ok := g.passed[key]
	if ok && now.Before(p.expires) && store.unchanged(p.user) {
		g.mu.Unlock()
		return p.user, http.StatusOK
	}
	if now.Before(g.failed[who].until) {
		g.mu.Unlock()
		return User{}, http.StatusTooManyRequests
	}
	g.mu.Unlock()
	u, ok, err := store.Check(name, password)
	g.mu.Lock()
	defer g.mu.Unlock()
	if len(g.failed) > 10000 {
		clear(g.failed)
	}
	if len(g.passed) > 1000 {
		clear(g.passed)
	}
	if err != nil || !ok {
		f := g.failed[who]
		if f.count++; f.count >= maxFailed {
			f = failure{until: now.Add(lockFor)}
		}
		g.failed[who] = f
		return User{}, http.StatusUnauthorized
	}
	delete(g.failed, who)
	g.passed[key] = pass{u, now.Add(10 * time.Minute)}
	return u, http.StatusOK
}

// clientIP 是访客的地址。只有直接连过来的是内网（反向代理）时才信它报的 X-Real-IP。
func clientIP(r *http.Request) string {
	host, _, _ := net.SplitHostPort(r.RemoteAddr)
	if ip := net.ParseIP(host); ip != nil && (ip.IsPrivate() || ip.IsLoopback()) {
		if real := r.Header.Get("X-Real-IP"); real != "" {
			return real
		}
	}
	return host
}

func reply(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	e := json.NewEncoder(w)
	e.SetEscapeHTML(false)
	e.Encode(v)
}

func fail(w http.ResponseWriter, status int, message string) {
	reply(w, status, map[string]string{"error": message})
}

// readJSON 读请求体，失败时已经回好了错误。
func readJSON(w http.ResponseWriter, r *http.Request, limit int64, v any) bool {
	raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, limit))
	if err != nil {
		fail(w, http.StatusRequestEntityTooLarge, "请求太大")
		return false
	}
	if err := json.Unmarshal(raw, v); err != nil {
		fail(w, http.StatusBadRequest, "请求格式不对")
		return false
	}
	return true
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	p := r.URL.Path
	switch {
	case p == "/.well-known/caldav":
		http.Redirect(w, r, davRoot, http.StatusMovedPermanently)
		return
	case strings.HasPrefix(p, davRoot), p == "/" && (r.Method == "PROPFIND" || r.Method == http.MethodOptions):
		s.dav(w, r)
		return
	}
	routes := map[string]struct {
		method string
		handle http.HandlerFunc
	}{
		"/api/health":   {"GET", s.health},
		"/api/analyze":  {"POST", s.analyze},
		"/api/embed":    {"POST", s.embed},
		"/api/register": {"POST", s.register},
		"/api/login":    {"POST", s.login},
		"/api/password": {"POST", s.password},
		"/api/logout":   {"POST", s.logout},
		"/api/me": {"GET", s.signedIn(func(w http.ResponseWriter, r *http.Request, u User) {
			reply(w, 200, map[string]string{"name": u.Name, "feed": u.Feed})
		})},
		"/api/sync":         {"POST", s.signedIn(s.sync)},
		"/api/calendar.ics": {"GET", s.feed},
	}
	if route, ok := routes[p]; ok {
		if r.Method != route.method {
			fail(w, http.StatusMethodNotAllowed, "只接受 "+route.method)
			return
		}
		route.handle(w, r)
		return
	}
	if strings.HasPrefix(p, "/api/") {
		fail(w, http.StatusNotFound, "没有这个接口")
		return
	}
	if s.static == nil {
		http.Error(w, "没有找到网页文件，先在 app/ 下执行 flutter build web", http.StatusNotFound)
		return
	}
	s.static.ServeHTTP(w, r)
}

func (s *Server) health(w http.ResponseWriter, r *http.Request) {
	reply(w, 200, map[string]any{"ok": true, "sync": true, "signup": s.signup(), "version": version, "model": s.model})
}

func (s *Server) analyze(w http.ResponseWriter, r *http.Request) {
	var q struct {
		Text   string `json:"text"`
		Now    string `json:"now"`
		Cuts   []int  `json:"cuts"`
		Intent string `json:"intent"`
		Detail bool   `json:"detail"`
	}
	if !readJSON(w, r, maxBody, &q) {
		return
	}
	q.Text = strings.TrimSpace(q.Text)
	if n := utf8.RuneCountInString(q.Text); n == 0 || n > maxText {
		fail(w, 400, fmt.Sprintf("text 不能为空，最多 %d 个字", maxText))
		return
	}
	if q.Intent != "" && !slices.Contains(intake.Intents, q.Intent) {
		fail(w, 400, "intent 只能是 "+strings.Join(intake.Intents, "、"))
		return
	}
	// 「明天」「周五」按用户那边的时间算，所以让客户端把自己的本地时间带过来。
	now := time.Now().In(s.local)
	if q.Now != "" {
		var err error
		if now, err = time.Parse(timeLayout, q.Now); err != nil {
			fail(w, 400, "now 要写成 2026-12-24T10:00 这样的本地时间")
			return
		}
	}
	start := time.Now()
	items := s.analyzer.Analyze(q.Text, intake.Options{Now: now, Cuts: q.Cuts, Intent: q.Intent, Detail: q.Detail})
	reply(w, 200, map[string]any{"items": items, "ms": float64(time.Since(start).Microseconds()) / 1000})
}

func (s *Server) embed(w http.ResponseWriter, r *http.Request) {
	var q struct {
		Texts []string `json:"texts"`
	}
	if !readJSON(w, r, maxBody*4, &q) {
		return
	}
	if q.Texts == nil || len(q.Texts) > maxTexts || slices.ContainsFunc(q.Texts, func(t string) bool { return utf8.RuneCountInString(t) > maxText }) {
		fail(w, 400, fmt.Sprintf("需要 texts，最多 %d 句", maxTexts))
		return
	}
	out := make([][]int, len(q.Texts))
	for i, t := range q.Texts {
		out[i] = s.analyzer.Embed(t)
	}
	reply(w, 200, map[string]any{"vectors": out})
}

type credentials struct {
	Name     string `json:"name"`
	Password string `json:"password"`
	New      string `json:"new"`
	Device   string `json:"device"`
	Invite   string `json:"invite"`
}

func userFail(w http.ResponseWriter, err error) {
	var u UserError
	if errors.As(err, &u) {
		fail(w, 400, string(u))
		return
	}
	serverError(w, err)
}

func (s *Server) register(w http.ResponseWriter, r *http.Request) {
	var q credentials
	if !readJSON(w, r, maxBody, &q) {
		return
	}
	switch s.signup() {
	case "closed":
		fail(w, 403, "这台服务器不开放注册")
		return
	case "invite":
		if subtle.ConstantTimeCompare([]byte(q.Invite), []byte(s.invite)) != 1 {
			fail(w, 403, "邀请码不对")
			return
		}
	}
	session, err := s.store.Register(q.Name, q.Password, q.Device)
	if err != nil {
		userFail(w, err)
		return
	}
	reply(w, 200, session)
}

// verify 验证密码，不对时已经回好了错误。
func (s *Server) verify(w http.ResponseWriter, r *http.Request, q credentials) (User, bool) {
	u, status := s.guard.check(s.store, q.Name, q.Password, clientIP(r))
	switch status {
	case http.StatusTooManyRequests:
		fail(w, status, "输错次数太多，过一分钟再试")
	case http.StatusUnauthorized:
		fail(w, status, "用户名或密码不对")
	}
	return u, status == http.StatusOK
}

func (s *Server) login(w http.ResponseWriter, r *http.Request) {
	var q credentials
	if !readJSON(w, r, maxBody, &q) {
		return
	}
	u, ok := s.verify(w, r, q)
	if !ok {
		return
	}
	session, err := s.store.startSession(u, q.Device)
	if err != nil {
		serverError(w, err)
		return
	}
	reply(w, 200, session)
}

// 改密码：其他设备全部退出，订阅地址也换掉，返回这台设备的新会话。
func (s *Server) password(w http.ResponseWriter, r *http.Request) {
	var q credentials
	if !readJSON(w, r, maxBody, &q) {
		return
	}
	u, ok := s.verify(w, r, q)
	if !ok {
		return
	}
	if err := s.store.SetPassword(u.ID, q.New); err != nil {
		userFail(w, err)
		return
	}
	if u, ok = s.verify(w, r, credentials{Name: q.Name, Password: q.New}); !ok {
		return
	}
	session, err := s.store.startSession(u, q.Device)
	if err != nil {
		serverError(w, err)
		return
	}
	reply(w, 200, session)
}

func bearer(r *http.Request) string {
	token, _ := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	return token
}

func (s *Server) logout(w http.ResponseWriter, r *http.Request) {
	if err := s.store.Logout(bearer(r)); err != nil {
		serverError(w, err)
		return
	}
	reply(w, 200, map[string]any{})
}

func (s *Server) signedIn(next func(http.ResponseWriter, *http.Request, User)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		u, ok := s.store.UserOf(bearer(r))
		if !ok {
			fail(w, 401, "没有登录，或者登录已经失效")
			return
		}
		next(w, r, u)
	}
}

func (s *Server) sync(w http.ResponseWriter, r *http.Request, u User) {
	var q struct {
		Since *int64  `json:"since"`
		Cells *[]Cell `json:"cells"`
	}
	if !readJSON(w, r, maxSync, &q) {
		return
	}
	if q.Since == nil || q.Cells == nil {
		fail(w, 400, "需要 since 和 cells")
		return
	}
	if slices.ContainsFunc(*q.Cells, func(c Cell) bool { return !c.valid() }) {
		fail(w, 400, "cells 里有格式不对的项")
		return
	}
	cells, cursor, err := s.store.Exchange(u.ID, *q.Since, *q.Cells)
	if err != nil {
		serverError(w, err)
		return
	}
	reply(w, 200, map[string]any{"cells": cells, "cursor": cursor})
}

func (s *Server) feed(w http.ResponseWriter, r *http.Request) {
	u, ok := s.store.UserOfFeed(r.URL.Query().Get("key"))
	if !ok {
		fail(w, 401, "订阅地址不对，或者已经换过了")
		return
	}
	c, err := s.calendars(u)
	if err != nil {
		serverError(w, err)
		return
	}
	name, space := "机心", r.URL.Query().Get("space")
	if space != "" {
		sp := c.space(space)
		if sp == nil {
			fail(w, 404, "没有这个空间")
			return
		}
		name += " · " + sp.str("name")
	}
	var tasks []*Record
	for _, t := range c.tasks {
		if space == "" || c.homeOf(t) == space {
			tasks = append(tasks, t)
		}
	}
	slices.SortFunc(tasks, func(a, b *Record) int { return strings.Compare(a.ID, b.ID) })
	w.Header().Set("Content-Type", "text/calendar; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	io.WriteString(w, feed(tasks, name, c.local))
}

// static 发网页文件：按内容算 ETag，有预压缩好的 .br 就发它，字体分片长期缓存。
type static struct {
	dir   string
	fonts string // 缺字兜底的字体分片目录，没有就转去 Google Fonts
	mu    sync.Mutex
	tags  map[string]string // 路径+修改时间 → ETag
}

func newStatic(dir, fonts string) *static {
	return &static{dir: dir, fonts: fonts, tags: map[string]string{}}
}

// 网页自己画字，读不到系统字体，缺的字按需从这里下载。见 app/web/flutter_bootstrap.js。
const fontPath = "/fonts-fallback/"

var contentTypes = map[string]string{
	".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".mjs": "text/javascript; charset=utf-8",
	".json": "application/json", ".wasm": "application/wasm", ".css": "text/css", ".png": "image/png", ".svg": "image/svg+xml",
	".otf": "font/otf", ".ttf": "font/ttf", ".woff2": "font/woff2", ".ico": "image/x-icon", ".frag": "text/plain",
}

func (s *static) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		http.Error(w, "不支持", http.StatusMethodNotAllowed)
		return
	}
	name := path.Clean("/" + r.URL.Path)
	if name == "/" {
		name = "/index.html"
	}
	file := filepath.Join(s.dir, filepath.FromSlash(name))
	if font, ok := strings.CutPrefix(name, fontPath); ok {
		if s.fonts == "" {
			http.Redirect(w, r, "https://fonts.gstatic.com/s/"+font, http.StatusFound)
			return
		}
		file = filepath.Join(s.fonts, filepath.FromSlash(font))
	}
	st, err := os.Stat(file)
	if err != nil || st.IsDir() || strings.HasSuffix(name, ".br") {
		http.NotFound(w, r)
		return
	}
	h := w.Header()
	h.Set("Vary", "Accept-Encoding")
	if t, ok := contentTypes[path.Ext(name)]; ok {
		h.Set("Content-Type", t)
	}
	if strings.HasPrefix(name, fontPath) {
		h.Set("Cache-Control", "public, max-age=31536000, immutable")
	} else {
		h.Set("Cache-Control", "no-cache")
	}
	if strings.Contains(r.Header.Get("Accept-Encoding"), "br") {
		if b, err := os.Stat(file + ".br"); err == nil {
			h.Set("Content-Encoding", "br")
			file, st = file+".br", b
		}
	}
	key := file + st.ModTime().String()
	s.mu.Lock()
	tag := s.tags[key]
	s.mu.Unlock()
	f, err := os.Open(file)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer f.Close()
	if tag == "" {
		sum := sha256.New()
		io.Copy(sum, f)
		f.Seek(0, io.SeekStart)
		tag = `"` + hex.EncodeToString(sum.Sum(nil)[:12]) + `"`
		s.mu.Lock()
		s.tags[key] = tag
		s.mu.Unlock()
	}
	h.Set("ETag", tag)
	http.ServeContent(w, r, "", time.Time{}, f)
}
