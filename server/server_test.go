package main

import (
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

type client struct {
	t *testing.T
	s *Server
}

func newClient(t *testing.T) client {
	t.Helper()
	store, err := OpenStore(filepath.Join(t.TempDir(), "heart.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { store.db.Close() })
	store.rounds = 10
	s := NewServer(store, nil)
	s.local, _ = time.LoadLocation("Asia/Shanghai")
	return client{t, s}
}

func (c client) do(method, path, body string, headers ...string) (int, string, http.Header) {
	c.t.Helper()
	r := httptest.NewRequest(method, "http://heart.test"+path, strings.NewReader(body))
	for i := 0; i < len(headers); i += 2 {
		r.Header.Set(headers[i], headers[i+1])
	}
	w := httptest.NewRecorder()
	c.s.ServeHTTP(w, r)
	return w.Code, w.Body.String(), w.Header()
}

func (c client) register(name, password string) Session {
	c.t.Helper()
	code, body, _ := c.do("POST", "/api/register", `{"name":"`+name+`","password":"`+password+`","invite":"`+c.s.invite+`"}`)
	if code != 200 {
		c.t.Fatal(code, body)
	}
	var s Session
	json.Unmarshal([]byte(body), &s)
	return s
}

func (c client) want(code int, method, path, body string, headers ...string) string {
	c.t.Helper()
	got, text, _ := c.do(method, path, body, headers...)
	if got != code {
		c.t.Fatalf("%s %s：得到 %d，应为 %d\n%s", method, path, got, code, text)
	}
	return text
}

func contains(t *testing.T, text string, parts ...string) {
	t.Helper()
	for _, p := range parts {
		if !strings.Contains(text, p) {
			t.Fatalf("缺少 %q：\n%s", p, text)
		}
	}
}

func lacks(t *testing.T, text string, parts ...string) {
	t.Helper()
	for _, p := range parts {
		if strings.Contains(text, p) {
			t.Fatalf("不该有 %q：\n%s", p, text)
		}
	}
}

func cells(kind, id, stamp string, fields map[string]any) string {
	var out []string
	for f, v := range fields {
		raw, _ := json.Marshal(v)
		out = append(out, `{"k":"`+kind+`","i":"`+id+`","f":"`+f+`","v":`+string(raw)+`,"s":"`+stamp+`"}`)
	}
	return `{"since":0,"cells":[` + strings.Join(out, ",") + `]}`
}

func TestAccounts(t *testing.T) {
	c := newClient(t)
	contains(t, c.want(200, "GET", "/api/health", ""), `"signup":"open"`)
	c.want(400, "POST", "/api/register", `{"name":"lile","password":"short"}`)
	c.want(400, "POST", "/api/register", `{"name":"has space","password":"correct horse"}`)
	me := c.register("lile", "correct horse")
	c.want(403, "POST", "/api/register", `{"name":"stranger","password":"let me in please"}`)
	auth := []string{"Authorization", "Bearer " + me.Token}
	contains(t, c.want(200, "GET", "/api/me", "", auth...), `"lile"`)
	c.want(401, "GET", "/api/me", "")
	c.want(401, "GET", "/api/me", "", "Authorization", "Bearer "+me.Feed)

	c.s.invite = "come-in"
	c.want(403, "POST", "/api/register", `{"name":"mom","password":"battery staple","invite":"nope"}`)
	c.want(400, "POST", "/api/register", `{"name":"LILE","password":"battery staple","invite":"come-in"}`)

	var other, changed Session
	json.Unmarshal([]byte(c.want(200, "POST", "/api/login", `{"name":"Lile","password":"correct horse"}`)), &other)
	json.Unmarshal([]byte(c.want(200, "POST", "/api/password", `{"name":"lile","password":"correct horse","new":"battery staple"}`)), &changed)
	c.want(401, "GET", "/api/me", "", "Authorization", "Bearer "+other.Token)
	c.want(200, "GET", "/api/me", "", "Authorization", "Bearer "+changed.Token)
	c.want(401, "POST", "/api/login", `{"name":"lile","password":"correct horse"}`)
	c.want(401, "GET", "/api/calendar.ics?key="+me.Feed, "")
	c.want(200, "GET", "/api/calendar.ics?key="+changed.Feed, "")
	c.want(200, "POST", "/api/logout", "", "Authorization", "Bearer "+changed.Token)
	c.want(401, "GET", "/api/me", "", "Authorization", "Bearer "+changed.Token)
}

func TestLockout(t *testing.T) {
	c := newClient(t)
	c.register("lile", "correct horse")
	now := time.Now()
	c.s.guard.now = func() time.Time { return now }
	for range maxFailed {
		c.want(401, "POST", "/api/login", `{"name":"lile","password":"wrong"}`, "X-Real-IP", "1.1.1.1")
	}
	// httptest 的来源地址是公网的示例地址，不信它报的 X-Real-IP
	c.want(429, "POST", "/api/login", `{"name":"LILE","password":"correct horse"}`)
	now = now.Add(lockFor + time.Second)
	c.want(200, "POST", "/api/login", `{"name":"lile","password":"correct horse"}`)
}

// 日历软件每个请求都带密码，验过的会记一会儿；但密码一换、账号一删，旧密码必须立刻失效。
func TestOldPasswordStopsAtOnce(t *testing.T) {
	c := newClient(t)
	c.register("lile", "correct horse")
	try := func(password string) int {
		code, _, _ := c.do("PROPFIND", "/dav/", "", "Authorization", basic("lile", password))
		return code
	}
	if try("correct horse") != 207 || try("correct horse") != 207 {
		t.Fatal("对的密码进不去")
	}
	if err := c.s.store.SetPassword(1, "battery staple"); err != nil {
		t.Fatal(err)
	}
	if try("correct horse") != 401 || try("battery staple") != 207 {
		t.Fatal("改密码后旧的还能用，或者新的不能用")
	}
	c.s.store.DeleteUser(1)
	if try("battery staple") != 401 {
		t.Fatal("账号删了还能用")
	}
}

func TestSync(t *testing.T) {
	c := newClient(t)
	c.s.invite = "x"
	lile, mom := c.register("lile", "correct horse"), c.register("mom", "battery staple")
	a, b := []string{"Authorization", "Bearer " + lile.Token}, []string{"Authorization", "Bearer " + mom.Token}
	c.want(401, "POST", "/api/sync", `{"since":0,"cells":[]}`)
	for _, bad := range []string{`不是 json`, `{"since":0}`, `{"cells":[]}`, `{"since":0,"cells":[{"k":"task"}]}`, `{"since":0,"cells":[{"k":"task","i":"1","f":"x","v":{},"s":"1"}]}`} {
		c.want(400, "POST", "/api/sync", bad, a...)
	}
	type answer struct {
		Cells  []Cell
		Cursor int64
	}
	push := func(body string, auth []string) (r answer) {
		json.Unmarshal([]byte(c.want(200, "POST", "/api/sync", body, auth...)), &r)
		return
	}
	first := push(cells("task", "t1", "0000000000100:0000:a", map[string]any{"title": "买牛奶"}), a)
	if first.Cursor != 1 || len(first.Cells) != 1 {
		t.Fatal(first)
	}
	if r := push(cells("task", "t1", "0000000000050:0000:b", map[string]any{"title": "旧的"}), a); string(r.Cells[0].Value) != `"买牛奶"` || r.Cursor != 1 {
		t.Fatal("旧戳盖掉了新的", r)
	}
	if r := push(cells("task", "t1", "0000000000200:0000:b", map[string]any{"title": "买酸奶"}), a); string(r.Cells[0].Value) != `"买酸奶"` || r.Cursor != 2 {
		t.Fatal(r)
	}
	if r := push(`{"since":2,"cells":[]}`, a); len(r.Cells) != 0 || r.Cursor != 2 {
		t.Fatal(r)
	}
	if r := push(`{"since":0,"cells":[]}`, b); len(r.Cells) != 0 {
		t.Fatal("看到了别人的数据", r)
	}
}

const (
	tomorrow = "2026-12-29T15:00"
	weekly   = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Apple Inc.//iOS 27//EN\r\nBEGIN:VTIMEZONE\r\nTZID:Asia/Shanghai\r\nBEGIN:STANDARD\r\nTZOFFSETFROM:+0800\r\nTZOFFSETTO:+0800\r\nDTSTART:19910915T000000\r\nEND:STANDARD\r\nEND:VTIMEZONE\r\nBEGIN:VEVENT\r\nUID:ABC-123\r\nDTSTAMP:20261228T000000Z\r\nDTSTART;TZID=Asia/Shanghai:20261230T093000\r\nDTEND;TZID=Asia/Shanghai:20261230T100000\r\nSUMMARY:组会\\, 每周\r\nRRULE:FREQ=WEEKLY\r\nBEGIN:VALARM\r\nACTION:DISPLAY\r\nTRIGGER:-PT15M\r\nDESCRIPTION:提醒\r\nEND:VALARM\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
)

func basic(name, password string) string {
	return "Basic " + base64.StdEncoding.EncodeToString([]byte(name+":"+password))
}

func TestCalDAV(t *testing.T) {
	c := newClient(t)
	me := c.register("lile", "correct horse")
	auth, dav := []string{"Authorization", "Bearer " + me.Token}, []string{"Authorization", basic("lile", "correct horse")}
	with := func(h ...string) []string { return append(append([]string{}, dav...), h...) }
	pull := func(id, field string) any {
		r, _, err := c.s.store.Records(1, "task")
		if err != nil || r[id] == nil {
			t.Fatal("没有任务", id, err)
		}
		return r[id].Fields[field]
	}

	// 发现：未登录 401，.well-known 跳转，再到日历列表
	code, _, h := c.do("PROPFIND", "/dav/", "")
	if code != 401 || h.Get("WWW-Authenticate") == "" {
		t.Fatal(code, h)
	}
	c.want(301, "PROPFIND", "/.well-known/caldav", "")
	contains(t, c.want(207, "PROPFIND", "/", `<propfind xmlns="DAV:"><prop><current-user-principal/><x xmlns="urn:none"/></prop></propfind>`, with("Depth", "0")...), "<d:href>/dav/me/</d:href>", "404 Not Found")
	contains(t, c.want(207, "PROPFIND", "/dav/me/", "", with("Depth", "0")...), "<c:calendar-home-set><d:href>/dav/cal/</d:href>")
	home := c.want(207, "PROPFIND", "/dav/cal/", "", with("Depth", "1")...)
	contains(t, home, "/dav/cal/personal/", "/dav/cal/work/", "/dav/cal/family/", "<d:displayname>公司</d:displayname>", "#3D5A99FF")

	// 应用里的任务出现在对应的日历里：时间块和截止各一条
	c.want(200, "POST", "/api/sync", cells("task", "t1", "0000000000100:0000:a", map[string]any{"title": "过预算; Q1", "space": "work", "bucket": "calendar", "status": "todo", "created": "2026-12-28T09:00", "start": tomorrow, "end": "2026-12-29T16:00", "due": "2026-12-31"}), auth...)
	list := c.want(207, "PROPFIND", "/dav/cal/work/", "", with("Depth", "1")...)
	contains(t, list, "/dav/cal/work/t1.ics", "/dav/cal/work/t1-due.ics")
	lacks(t, c.want(207, "PROPFIND", "/dav/cal/personal/", "", with("Depth", "1")...), "t1.ics")
	_, body, h := c.do("GET", "/dav/cal/work/t1.ics", "", dav...)
	contains(t, body, "DTSTART:20261229T150000", "DTEND:20261229T160000", `SUMMARY:过预算\; Q1`, "UID:t1@machine-heart")
	contains(t, c.want(200, "GET", "/dav/cal/work/t1-due.ics", "", dav...), "DTSTART;VALUE=DATE:20261231", "DTEND;VALUE=DATE:20270101", "SUMMARY:截止：过预算")
	tag := h.Get("ETag")

	// 日历里改时间：版本对不上拒绝，对上了落到任务上
	moved := strings.Replace(strings.Replace(body, "20261229T150000", "20261229T170000", 1), "20261229T160000", "20261229T180000", 1)
	c.want(412, "PUT", "/dav/cal/work/t1.ics", moved, with("If-Match", `"old"`)...)
	c.want(412, "PUT", "/dav/cal/work/t1.ics", moved, with("If-None-Match", `*`)...)
	c.want(204, "PUT", "/dav/cal/work/t1.ics", moved, with("If-Match", tag)...)
	if got := pull("t1", "start"); got != "2026-12-29T17:00" {
		t.Fatal(got)
	}
	if got := pull("t1", "title"); got != "过预算; Q1" {
		t.Fatal(got)
	}
	// 戳比设备上写的新，设备同步时才会采纳
	r, seq, _ := c.s.store.Records(1, "task")
	if r["t1"].stamps["start"] <= "0000000000100:0000:a" {
		t.Fatal(r["t1"].stamps)
	}

	// 日历里新建重复事件：原文原样留着
	sync := func(token string) string {
		return c.want(207, "REPORT", "/dav/cal/work/", `<d:sync-collection xmlns:d="DAV:"><d:sync-token>`+token+`</d:sync-token><d:prop><d:getetag/></d:prop></d:sync-collection>`, dav...)
	}
	tokenOf := func(s string) string {
		_, rest, _ := strings.Cut(s, "<d:sync-token>")
		v, _, _ := strings.Cut(rest, "<")
		return v
	}
	before := tokenOf(sync(""))
	if !strings.HasSuffix(before, ":"+json.Number(jsonInt(seq)).String()) {
		t.Fatal(before, seq)
	}
	c.want(201, "PUT", "/dav/cal/work/ABC%20123.ics", weekly, with("If-None-Match", "*")...)
	id := idForUID("ABC-123")
	for f, want := range map[string]any{"title": "组会, 每周", "start": "2026-12-30T09:30", "end": "2026-12-30T10:00", "rrule": "FREQ=WEEKLY", "space": "work", "bucket": "calendar"} {
		if got := pull(id, f); got != want {
			t.Fatalf("%s = %v，应为 %v", f, got, want)
		}
	}
	if got := c.want(200, "GET", "/dav/cal/work/ABC%20123.ics", "", dav...); got != weekly {
		t.Fatalf("没有原样返回：\n%s", got)
	}
	changes := sync(before)
	contains(t, changes, "/dav/cal/work/ABC%20123.ics")
	lacks(t, changes, "/dav/cal/work/t1.ics", "-due")

	// 应用里改标题和时间：只换那几行，提醒、重复、时区都在
	c.want(200, "POST", "/api/sync", cells("task", id, "9000000000000:0000:a", map[string]any{"title": "周会", "start": "2026-12-30T10:30", "end": "2026-12-30T11:00"}), auth...)
	body = c.want(200, "GET", "/dav/cal/work/ABC%20123.ics", "", dav...)
	contains(t, body, "DTSTART;TZID=Asia/Shanghai:20261230T103000", "SUMMARY:周会", "RRULE:FREQ=WEEKLY", "TRIGGER:-PT15M", "BEGIN:VTIMEZONE")
	lacks(t, body, "组会", "T093000")

	// 查询：按范围、按地址
	query := func(from, to string) string {
		return c.want(207, "REPORT", "/dav/cal/work/", `<c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:prop><d:getetag/><c:calendar-data/></d:prop><c:filter><c:comp-filter name="VCALENDAR"><c:comp-filter name="VEVENT"><c:time-range start="`+from+`" end="`+to+`"/></c:comp-filter></c:comp-filter></c:filter></c:calendar-query>`, dav...)
	}
	got := query("20261229T080000Z", "20261229T100000Z") // 当地 16 点到 18 点
	contains(t, got, "t1.ics", "SUMMARY:过预算")
	lacks(t, got, "t1-due.ics")
	lacks(t, query("20261229T100000Z", "20261229T120000Z"), "/t1.ics")
	got = c.want(207, "REPORT", "/dav/cal/work/", `<c:calendar-multiget xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:prop><c:calendar-data/></d:prop><d:href>/dav/cal/work/ABC%20123.ics</d:href><d:href>/dav/cal/work/none.ics</d:href></c:calendar-multiget>`, dav...)
	contains(t, got, "SUMMARY:周会", "404 Not Found")

	// 挪到别的日历：原来的日历里算删掉
	before = tokenOf(sync(""))
	c.want(201, "PUT", "/dav/cal/family/ABC-123.ics", body, dav...)
	if pull(id, "space") != "family" {
		t.Fatal("没有换空间")
	}
	contains(t, sync(before), "404 Not Found")
	contains(t, c.want(207, "PROPFIND", "/dav/cal/family/", "", with("Depth", "1")...), "ABC-123.ics")

	// 删除：时间块进回收箱，截止只清掉期限
	c.want(204, "DELETE", "/dav/cal/family/ABC-123.ics", "", dav...)
	if pull(id, "bucket") != "trash" {
		t.Fatal("没有进回收箱")
	}
	c.want(204, "DELETE", "/dav/cal/work/t1-due.ics", "", dav...)
	if pull("t1", "due") != nil || pull("t1", "bucket") != "calendar" {
		t.Fatal("清截止时动了别的")
	}
	c.want(404, "GET", "/dav/cal/work/t1-due.ics", "", dav...)

	// 新建日历就是新建空间；改名就是空间改名；坏请求不会弄坏东西
	c.want(201, "MKCALENDAR", "/dav/cal/NEW-1/", `<c:mkcalendar xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:set><d:prop><d:displayname>副业</d:displayname></d:prop></d:set></c:mkcalendar>`, dav...)
	c.want(207, "PROPPATCH", "/dav/cal/NEW-1/", `<d:propertyupdate xmlns:d="DAV:"><d:set><d:prop><d:displayname>小店</d:displayname></d:prop></d:set></d:propertyupdate>`, dav...)
	contains(t, c.want(207, "PROPFIND", "/dav/cal/", "", with("Depth", "1")...), "<d:displayname>小店</d:displayname>")
	c.want(415, "PUT", "/dav/cal/work/bad.ics", "hello", dav...)
	c.want(409, "PUT", "/dav/cal/nope/x.ics", weekly, dav...)
	c.want(403, "REPORT", "/dav/cal/work/", `<d:sync-collection xmlns:d="DAV:"><d:sync-token>http://别处的</d:sync-token></d:sync-collection>`, dav...)
}

func jsonInt(v int64) string { b, _ := json.Marshal(v); return string(b) }

func TestReadEvents(t *testing.T) {
	local, _ := time.LoadLocation("Asia/Shanghai")
	event := func(lines ...string) string {
		return "BEGIN:VCALENDAR\r\nBEGIN:VTIMEZONE\r\nTZID:自定义\r\nBEGIN:STANDARD\r\nTZOFFSETTO:+0900\r\nEND:STANDARD\r\nEND:VTIMEZONE\r\nBEGIN:VEVENT\r\nSUMMARY:x\r\n" + strings.Join(lines, "\r\n") + "\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
	}
	for _, x := range []struct {
		lines      []string
		start, end any
	}{
		{[]string{"DTSTART:20261229T070000Z", "DTEND:20261229T080000Z"}, "2026-12-29T15:00", "2026-12-29T16:00"},
		{[]string{"DTSTART;TZID=America/New_York:20260701T090000", "DURATION:PT1H30M"}, "2026-07-01T21:00", "2026-07-01T22:30"},
		{[]string{"DTSTART;TZID=自定义:20261229T160000"}, "2026-12-29T15:00", nil},
		{[]string{"DTSTART;VALUE=DATE:20261229", "DTEND;VALUE=DATE:20261230"}, "2026-12-29", nil},
		{[]string{"DTSTART;VALUE=DATE:20261229", "DTEND;VALUE=DATE:20270101"}, "2026-12-29", "2026-12-31"},
	} {
		cal, err := parseICS(event(x.lines...))
		if err != nil {
			t.Fatal(err)
		}
		f, err := eventFields(cal, local)
		if err != nil || f["start"] != x.start || f["end"] != x.end {
			t.Errorf("%v → %v %v %v", x.lines, f["start"], f["end"], err)
		}
	}
	for _, line := range strings.Split(dueEvent(&Record{ID: "x", Fields: map[string]any{"title": strings.Repeat("很长的标题", 30), "due": "2026-12-29"}}, local), "\r\n") {
		if len(line) > 75 {
			t.Error("没有折行", line)
		}
	}
}

func TestStatic(t *testing.T) {
	c, dir := newClient(t), t.TempDir()
	os.WriteFile(filepath.Join(dir, "index.html"), []byte("<p>机心</p>"), 0o644)
	os.WriteFile(filepath.Join(dir, "index.html.br"), []byte("压过的"), 0o644)
	c.s.static = newStatic(dir, "")
	contains(t, c.want(200, "GET", "/", ""), "机心")
	_, body, h := c.do("GET", "/", "", "Accept-Encoding", "gzip, br")
	if body != "压过的" || h.Get("Content-Encoding") != "br" {
		t.Fatal(body, h)
	}
	c.want(304, "GET", "/", "", "Accept-Encoding", "gzip, br", "If-None-Match", h.Get("ETag"))
	c.want(404, "GET", "/index.html.br", "")
	c.want(404, "GET", "/../../etc/passwd", "")
	c.want(302, "GET", "/fonts-fallback/a.woff2", "")
	c.want(404, "GET", "/api/nope", "")
	c.want(405, "GET", "/api/sync", "")
}
