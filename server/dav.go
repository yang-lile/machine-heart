package main

import (
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"log"
	"maps"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"time"
)

// CalDAV（RFC 4791，加上 RFC 6578 的增量同步）：每个空间是一个日历，有时间块的任务是事件，截止时间是单独一条「截止：…」。
// iPhone、Mac 的日历直接添加账户就能用，Android 用 DAVx⁵。用户名和密码就是机心的账号。

const (
	nsDAV    = "DAV:"
	nsCal    = "urn:ietf:params:xml:ns:caldav"
	nsCS     = "http://calendarserver.org/ns/"
	nsApple  = "http://apple.com/ns/ical/"
	davRoot  = "/dav/"
	davMe    = "/dav/me/"
	davHome  = "/dav/cal/"
	maxEvent = 256 << 10
)

// 应用里空间的六种颜色，见 app/lib/ui/common.dart。
var spaceColors = []string{"#2F6F4F", "#3D5A99", "#B0562B", "#7B4FA3", "#8A7A1F", "#1F7A8C"}

type node struct {
	XMLName xml.Name
	Attrs   []xml.Attr `xml:",any,attr"`
	Nodes   []node     `xml:",any"`
	Text    string     `xml:",chardata"`
}

func (n *node) find(ns, name string) *node {
	for i := range n.Nodes {
		if n.Nodes[i].XMLName == (xml.Name{Space: ns, Local: name}) {
			return &n.Nodes[i]
		}
	}
	return nil
}

func (n *node) attr(name string) string {
	for _, a := range n.Attrs {
		if a.Name.Local == name {
			return a.Value
		}
	}
	return ""
}

func esc(s string) string {
	var b strings.Builder
	xml.EscapeText(&b, []byte(s))
	return b.String()
}

func href(path string) string {
	return "<d:href>" + esc((&url.URL{Path: path}).EscapedPath()) + "</d:href>"
}

type props map[xml.Name]string // 属性 → 内层 XML

func dav(name string) xml.Name  { return xml.Name{Space: nsDAV, Local: name} }
func cdav(name string) xml.Name { return xml.Name{Space: nsCal, Local: name} }

var prefixes = map[string]string{nsDAV: "d", nsCal: "c", nsCS: "cs", nsApple: "ic"}

func element(n xml.Name, inner string) string {
	p, known := prefixes[n.Space]
	tag, open := p+":"+n.Local, ""
	if !known {
		tag, open = "x:"+n.Local, ` xmlns:x="`+esc(n.Space)+`"`
	}
	if inner == "" {
		return "<" + tag + open + "/>"
	}
	return "<" + tag + open + ">" + inner + "</" + tag + ">"
}

// multi 攒一份 207 应答。
type multi struct {
	b    strings.Builder
	want []xml.Name // 请求里点名要的属性；nil 是全要
}

func (m *multi) add(path string, have props) {
	m.b.WriteString("<d:response>" + href(path))
	want := m.want
	if want == nil {
		want = slices.SortedFunc(maps.Keys(have), func(a, b xml.Name) int { return strings.Compare(a.Space+a.Local, b.Space+b.Local) })
	}
	var ok, missing strings.Builder
	for _, n := range want {
		if inner, found := have[n]; found {
			ok.WriteString(element(n, inner))
		} else {
			missing.WriteString(element(n, ""))
		}
	}
	for _, part := range []struct{ props, status string }{{ok.String(), "200 OK"}, {missing.String(), "404 Not Found"}} {
		if part.props != "" {
			m.b.WriteString("<d:propstat><d:prop>" + part.props + "</d:prop><d:status>HTTP/1.1 " + part.status + "</d:status></d:propstat>")
		}
	}
	m.b.WriteString("</d:response>")
}

func (m *multi) gone(path string) {
	m.b.WriteString("<d:response>" + href(path) + "<d:status>HTTP/1.1 404 Not Found</d:status></d:response>")
}

func writeXML(w http.ResponseWriter, status int, body string) {
	w.Header().Set("Content-Type", "application/xml; charset=utf-8")
	w.WriteHeader(status)
	io.WriteString(w, `<?xml version="1.0" encoding="utf-8"?>`+body)
}

func (m *multi) send(w http.ResponseWriter, tail string) {
	writeXML(w, http.StatusMultiStatus, `<d:multistatus xmlns:d="DAV:" xmlns:c="`+nsCal+`" xmlns:cs="`+nsCS+`" xmlns:ic="`+nsApple+`">`+m.b.String()+tail+`</d:multistatus>`)
}

// calendars 是一个账号眼下的全部日历。
type calendars struct {
	user   User
	spaces []*Record
	tasks  map[string]*Record
	seq    int64
	local  *time.Location
}

func (s *Server) calendars(u User) (*calendars, error) {
	spaces, _, err := s.store.Records(u.ID, "space")
	if err != nil {
		return nil, err
	}
	c := &calendars{user: u, local: s.local}
	// 内置的三个空间：客户端没改过名字时不会同步上来，这里补上，和 heart_core 里的种子一致。
	for i, seed := range [][2]string{{"personal", "个人"}, {"work", "公司"}, {"family", "家庭"}} {
		r := spaces[seed[0]]
		if r == nil {
			r = &Record{ID: seed[0], Fields: map[string]any{}, stamps: map[string]string{}}
			spaces[seed[0]] = r
		}
		for f, v := range map[string]any{"name": seed[1], "color": float64(i), "order": float64(i)} {
			if _, ok := r.Fields[f]; !ok {
				r.Fields[f] = v
			}
		}
	}
	for _, r := range spaces {
		if !r.deleted() {
			c.spaces = append(c.spaces, r)
		}
	}
	slices.SortFunc(c.spaces, func(a, b *Record) int {
		if a.num("order") != b.num("order") {
			return a.num("order") - b.num("order")
		}
		return strings.Compare(a.ID, b.ID)
	})
	c.tasks, c.seq, err = s.store.Records(u.ID, "task")
	return c, err
}

func (c *calendars) space(id string) *Record {
	for _, s := range c.spaces {
		if s.ID == id {
			return s
		}
	}
	return nil
}

// 没有空间（或空间删掉了）的任务算在第一个日历里，不然在日历软件里就找不到了。
func (c *calendars) homeOf(t *Record) string {
	if s := t.str("space"); c.space(s) != nil {
		return s
	}
	if len(c.spaces) == 0 {
		return ""
	}
	return c.spaces[0].ID
}

// event 是日历里的一个资源：某条任务的时间块或截止。
type event struct {
	task *Record
	due  bool
}

// 日历软件自己起的文件名要记住，它之后按这个名字来取。
func (e event) name() string {
	if e.due {
		return e.task.ID + dueSuffix + ".ics"
	}
	if h := e.task.str("href"); h != "" {
		return h
	}
	return e.task.ID + ".ics"
}

func (e event) exists() bool {
	if e.due {
		return hasDue(e.task)
	}
	return onCalendar(e.task)
}

// 有没有设过时间。从来没有过的，不用告诉客户端它被删了。
func (e event) everExisted() bool {
	field := "start"
	if e.due {
		field = "due"
	}
	_, ok := e.task.Fields[field]
	return ok
}

func (e event) body(local *time.Location) string {
	if e.due {
		return dueEvent(e.task, local)
	}
	return taskEvent(e.task, local)
}

func etag(body string) string { return `"` + digest(body)[:24] + `"` }

func (c *calendars) events(space string) []event {
	var out []event
	for _, id := range slices.Sorted(maps.Keys(c.tasks)) {
		t := c.tasks[id]
		if c.homeOf(t) != space {
			continue
		}
		for _, e := range []event{{t, false}, {t, true}} {
			if e.exists() {
				out = append(out, e)
			}
		}
	}
	return out
}

func (c *calendars) find(space, name string) (event, bool) {
	for _, e := range c.events(space) {
		if e.name() == name {
			return e, true
		}
	}
	return event{}, false
}

func (c *calendars) token() string { return "urn:machine-heart:sync:" + strconv.FormatInt(c.seq, 10) }

func (c *calendars) calendarProps(s *Record) props {
	color := spaceColors[((s.num("color")%len(spaceColors))+len(spaceColors))%len(spaceColors)]
	report := ""
	for _, r := range []xml.Name{cdav("calendar-query"), cdav("calendar-multiget"), dav("sync-collection")} {
		report += "<d:supported-report><d:report>" + element(r, "") + "</d:report></d:supported-report>"
	}
	return props{
		dav("resourcetype"):                       "<d:collection/><c:calendar/>",
		dav("displayname"):                        esc(s.str("name")),
		dav("owner"):                              href(davMe),
		dav("current-user-principal"):             href(davMe),
		dav("current-user-privilege-set"):         "<d:privilege><d:read/></d:privilege><d:privilege><d:write/></d:privilege><d:privilege><d:write-content/></d:privilege><d:privilege><d:bind/></d:privilege><d:privilege><d:unbind/></d:privilege>",
		dav("supported-report-set"):               report,
		dav("sync-token"):                         c.token(),
		{Space: nsCS, Local: "getctag"}:           c.token(),
		cdav("supported-calendar-component-set"):  `<c:comp name="VEVENT"/>`,
		cdav("max-resource-size"):                 strconv.Itoa(maxEvent),
		{Space: nsApple, Local: "calendar-color"}: color + "FF",
		{Space: nsApple, Local: "calendar-order"}: strconv.Itoa(s.num("order") + 1),
	}
}

func (c *calendars) eventProps(e event, data bool) props {
	body := e.body(c.local)
	p := props{
		dav("getetag"):          esc(etag(body)),
		dav("getcontenttype"):   "text/calendar; charset=utf-8; component=VEVENT",
		dav("getcontentlength"): strconv.Itoa(len(body)),
		dav("resourcetype"):     "",
	}
	if data {
		p[cdav("calendar-data")] = esc(body)
	}
	return p
}

func (c *calendars) rootProps(path string) props {
	p := props{
		dav("resourcetype"):               "<d:collection/>",
		dav("displayname"):                "机心",
		dav("current-user-principal"):     href(davMe),
		dav("principal-URL"):              href(davMe),
		dav("owner"):                      href(davMe),
		dav("principal-collection-set"):   href(davRoot),
		cdav("calendar-home-set"):         href(davHome),
		cdav("calendar-user-address-set"): href(davMe),
		dav("current-user-privilege-set"): "<d:privilege><d:read/></d:privilege><d:privilege><d:bind/></d:privilege><d:privilege><d:unbind/></d:privilege>",
	}
	if path == davMe {
		p[dav("resourcetype")] = "<d:collection/><d:principal/>"
		p[dav("displayname")] = esc(c.user.Name)
	}
	return p
}

func readXML(r *http.Request) (*node, error) {
	raw, err := io.ReadAll(io.LimitReader(r.Body, 4<<20))
	if err != nil {
		return nil, err
	}
	var n node
	if len(strings.TrimSpace(string(raw))) == 0 {
		return &n, nil
	}
	return &n, xml.Unmarshal(raw, &n)
}

func wanted(n *node) []xml.Name {
	p := n.find(nsDAV, "prop")
	if p == nil {
		return nil
	}
	out := []xml.Name{}
	for _, x := range p.Nodes {
		out = append(out, x.XMLName)
	}
	return out
}

func (s *Server) dav(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("DAV", "1, 3, calendar-access")
	if r.Method == http.MethodOptions {
		w.Header().Set("Allow", "OPTIONS, PROPFIND, PROPPATCH, REPORT, GET, HEAD, PUT, DELETE, MKCALENDAR")
		return
	}
	name, password, ok := r.BasicAuth()
	var user User
	if ok {
		var status int
		user, status = s.guard.check(s.store, name, password, clientIP(r))
		if status == http.StatusTooManyRequests {
			http.Error(w, "输错次数太多，过一分钟再试", status)
			return
		}
		ok = status == http.StatusOK
	}
	if !ok {
		w.Header().Set("WWW-Authenticate", `Basic realm="machine heart", charset="UTF-8"`)
		http.Error(w, "用户名或密码不对", http.StatusUnauthorized)
		return
	}
	c, err := s.calendars(user)
	if err != nil {
		serverError(w, err)
		return
	}
	path := r.URL.Path
	if path == "/" { // 有的客户端不认 /.well-known，直接从根上问起
		path = davRoot
	}
	space, file, inHome := "", "", strings.HasPrefix(path, davHome)
	if inHome {
		space, file, _ = strings.Cut(strings.TrimPrefix(path, davHome), "/")
	}
	switch r.Method {
	case "PROPFIND":
		s.propfind(w, r, c, path, space, file)
	case "REPORT":
		s.report(w, r, c, space)
	case http.MethodGet, http.MethodHead:
		e, ok := c.find(space, file)
		if !ok {
			http.NotFound(w, r)
			return
		}
		body := e.body(c.local)
		w.Header().Set("Content-Type", "text/calendar; charset=utf-8")
		w.Header().Set("ETag", etag(body))
		if r.Method == http.MethodGet {
			io.WriteString(w, body)
		}
	case http.MethodPut:
		s.putEvent(w, r, c, space, file)
	case http.MethodDelete:
		s.deleteEvent(w, r, c, space, file)
	case "MKCALENDAR":
		s.makeCalendar(w, r, c, space, file)
	case "PROPPATCH":
		s.proppatch(w, r, c, path, space, file)
	default:
		http.Error(w, "不支持", http.StatusMethodNotAllowed)
	}
}

func (s *Server) propfind(w http.ResponseWriter, r *http.Request, c *calendars, path, space, file string) {
	body, err := readXML(r)
	if err != nil {
		http.Error(w, "看不懂请求", http.StatusBadRequest)
		return
	}
	m := &multi{want: wanted(body)}
	deep := r.Header.Get("Depth") != "0"
	if !strings.HasSuffix(path, "/") && file == "" {
		path += "/"
	}
	switch {
	case path == davRoot || path == davMe:
		m.add(path, c.rootProps(path))
	case path == davHome:
		m.add(path, c.rootProps(path))
		if deep {
			for _, sp := range c.spaces {
				m.add(davHome+sp.ID+"/", c.calendarProps(sp))
			}
		}
	case c.space(space) == nil:
		http.NotFound(w, r)
		return
	case file == "":
		m.add(path, c.calendarProps(c.space(space)))
		if deep {
			for _, e := range c.events(space) {
				m.add(path+e.name(), c.eventProps(e, false))
			}
		}
	default:
		e, ok := c.find(space, file)
		if !ok {
			http.NotFound(w, r)
			return
		}
		m.add(path, c.eventProps(e, false))
	}
	m.send(w, "")
}

// overlaps 判断事件是否落在查询的时间范围里。重复的事件一律给出，由客户端自己展开。
func overlaps(t event, from, to time.Time, local *time.Location) bool {
	start, end := t.task.str("start"), t.task.str("end")
	if t.due {
		start, end = t.task.str("due"), ""
	} else if t.task.str("rrule") != "" {
		return true
	}
	parse := func(w string) time.Time {
		layout := dateLayout
		if hasTime(w) {
			layout = timeLayout
		}
		v, _ := time.ParseInLocation(layout, w, local)
		return v
	}
	a := parse(start)
	b := a.Add(time.Hour)
	if end != "" {
		b = parse(end)
	}
	if !hasTime(start) {
		b = parse(max(start, end)).AddDate(0, 0, 1)
	}
	return (to.IsZero() || a.Before(to)) && (from.IsZero() || b.After(from))
}

func (s *Server) report(w http.ResponseWriter, r *http.Request, c *calendars, space string) {
	body, err := readXML(r)
	if err != nil {
		http.Error(w, "看不懂请求", http.StatusBadRequest)
		return
	}
	if c.space(space) == nil {
		http.NotFound(w, r)
		return
	}
	base := davHome + space + "/"
	m := &multi{want: wanted(body)}
	data := slices.Contains(m.want, cdav("calendar-data"))
	switch body.XMLName {
	case cdav("calendar-query"):
		var from, to time.Time
		var ranges func(n *node)
		ranges = func(n *node) {
			if n.XMLName == cdav("time-range") {
				from, _ = time.Parse("20060102T150405Z", n.attr("start"))
				to, _ = time.Parse("20060102T150405Z", n.attr("end"))
			}
			for i := range n.Nodes {
				ranges(&n.Nodes[i])
			}
		}
		todo := false
		if f := body.find(nsCal, "filter"); f != nil {
			ranges(f)
			for _, cal := range f.Nodes {
				for _, comp := range cal.Nodes {
					todo = todo || comp.XMLName == cdav("comp-filter") && comp.attr("name") != "VEVENT"
				}
			}
		}
		for _, e := range c.events(space) {
			if !todo && overlaps(e, from, to, c.local) {
				m.add(base+e.name(), c.eventProps(e, data))
			}
		}
		m.send(w, "")
	case cdav("calendar-multiget"):
		for _, n := range body.Nodes {
			if n.XMLName != dav("href") {
				continue
			}
			u, err := url.Parse(strings.TrimSpace(n.Text))
			if err != nil {
				continue
			}
			if e, ok := c.find(space, strings.TrimPrefix(u.Path, base)); ok {
				m.add(u.Path, c.eventProps(e, data))
			} else {
				m.gone(u.Path)
			}
		}
		m.send(w, "")
	case dav("sync-collection"):
		since := int64(0)
		if t := body.find(nsDAV, "sync-token"); t != nil && strings.TrimSpace(t.Text) != "" {
			v, err := strconv.ParseInt(strings.TrimPrefix(strings.TrimSpace(t.Text), "urn:machine-heart:sync:"), 10, 64)
			if err != nil || v > c.seq {
				writeXML(w, http.StatusForbidden, `<d:error xmlns:d="DAV:"><d:valid-sync-token/></d:error>`)
				return
			}
			since = v
		}
		for _, id := range slices.Sorted(maps.Keys(c.tasks)) {
			t := c.tasks[id]
			if t.Seq <= since {
				continue
			}
			for _, e := range []event{{t, false}, {t, true}} {
				if e.exists() && c.homeOf(t) == space {
					m.add(base+e.name(), c.eventProps(e, data))
				} else if since > 0 && e.everExisted() { // 删掉了，或者挪去了别的日历
					m.gone(base + e.name())
				}
			}
		}
		m.send(w, "<d:sync-token>"+c.token()+"</d:sync-token>")
	default:
		writeXML(w, http.StatusForbidden, `<d:error xmlns:d="DAV:"><d:supported-report/></d:error>`)
	}
}

// 客户端带着它看到的版本来改；对不上说明别处先改过，让它重新取。
func precondition(r *http.Request, current string) bool {
	if m := r.Header.Get("If-Match"); m != "" && m != "*" && m != current {
		return false
	}
	if r.Header.Get("If-Match") == "*" && current == "" {
		return false
	}
	return r.Header.Get("If-None-Match") != "*" || current == ""
}

func (s *Server) putEvent(w http.ResponseWriter, r *http.Request, c *calendars, space, file string) {
	if c.space(space) == nil || file == "" || strings.Contains(file, "/") {
		http.Error(w, "没有这个日历", http.StatusConflict)
		return
	}
	raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxEvent))
	if err != nil {
		http.Error(w, "事件太大", http.StatusRequestEntityTooLarge)
		return
	}
	cal, err := parseICS(string(raw))
	var fields map[string]any
	if err == nil {
		fields, err = eventFields(cal, c.local)
	}
	if err != nil {
		http.Error(w, err.Error(), http.StatusUnsupportedMediaType)
		return
	}
	uid := mainEvent(cal).text("UID")
	e, found := c.find(space, file)
	current := ""
	if found {
		current = etag(e.body(c.local))
	}
	if !precondition(r, current) {
		http.Error(w, "已经在别处改过了", http.StatusPreconditionFailed)
		return
	}
	var t *Record
	if found && e.due {
		// 「截止：…」这条只能挪时间，标题归任务管
		t, fields = e.task, map[string]any{"due": fields["start"]}
	} else {
		if found {
			t = e.task
		}
		for _, x := range c.tasks { // 从别的日历挪过来的：同一个 UID，换个空间
			if t == nil && uid != "" && uidOf(x) == uid {
				t = x
			}
		}
		if t == nil {
			id := idForUID(uid)
			if uid == "" {
				id = "ics" + digest(randomKey())[:16]
			}
			if t = c.tasks[id]; t == nil {
				t = &Record{ID: id, Fields: map[string]any{}, stamps: map[string]string{}}
			}
		}
		if !alive(t) || t.str("created") == "" || t.str("start") == "" {
			fields["bucket"], fields["status"] = "calendar", "todo"
		}
		if t.str("created") == "" {
			fields["created"] = time.Now().In(c.local).Format(timeLayout)
		}
		fields["ics"], fields["uid"], fields["space"], fields["deleted"] = string(raw), uid, space, nil
		if file != t.ID+".ics" || t.str("href") != "" {
			fields["href"] = file
		}
	}
	if err := s.store.Update(c.user.ID, "task", t, fields); err != nil {
		serverError(w, err)
		return
	}
	if found {
		w.WriteHeader(http.StatusNoContent)
	} else {
		w.WriteHeader(http.StatusCreated)
	}
}

func (s *Server) deleteEvent(w http.ResponseWriter, r *http.Request, c *calendars, space, file string) {
	e, ok := c.find(space, file)
	if !ok {
		if file == "" {
			http.Error(w, "空间请在机心里删", http.StatusForbidden)
			return
		}
		http.NotFound(w, r)
		return
	}
	if !precondition(r, etag(e.body(c.local))) {
		http.Error(w, "已经在别处改过了", http.StatusPreconditionFailed)
		return
	}
	// 放进回收箱而不是真删：日历里误删了还能在机心里找回来。
	fields := map[string]any{"bucket": "trash"}
	if e.due {
		fields = map[string]any{"due": nil}
	}
	if err := s.store.Update(c.user.ID, "task", e.task, fields); err != nil {
		serverError(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func displayName(n *node) string {
	for i := range n.Nodes {
		if n.Nodes[i].XMLName == dav("displayname") {
			return strings.TrimSpace(n.Nodes[i].Text)
		}
		if v := displayName(&n.Nodes[i]); v != "" {
			return v
		}
	}
	return ""
}

// 在日历软件里新建一个日历，就是新建一个空间。
func (s *Server) makeCalendar(w http.ResponseWriter, r *http.Request, c *calendars, space, file string) {
	if space == "" || strings.Trim(file, "/") != "" || c.space(space) != nil {
		http.Error(w, "已经有了", http.StatusMethodNotAllowed)
		return
	}
	body, err := readXML(r)
	if err != nil {
		http.Error(w, "看不懂请求", http.StatusBadRequest)
		return
	}
	name := displayName(body)
	if name == "" {
		name = "新日历"
	}
	order := 0
	for _, x := range c.spaces {
		order = max(order, x.num("order")+1)
	}
	rec := &Record{ID: space, Fields: map[string]any{}, stamps: map[string]string{}}
	if err := s.store.Update(c.user.ID, "space", rec, map[string]any{"name": name, "color": order, "order": order, "created": time.Now().In(c.local).Format(timeLayout)}); err != nil {
		serverError(w, err)
		return
	}
	w.WriteHeader(http.StatusCreated)
}

// 改日历的名字就是改空间的名字；颜色和顺序由应用管，应一声就行，不然有的客户端会反复重试。
func (s *Server) proppatch(w http.ResponseWriter, r *http.Request, c *calendars, path, space, file string) {
	body, err := readXML(r)
	if err != nil {
		http.Error(w, "看不懂请求", http.StatusBadRequest)
		return
	}
	if sp := c.space(space); sp != nil && file == "" {
		if name := displayName(body); name != "" {
			if err := s.store.Update(c.user.ID, "space", sp, map[string]any{"name": name}); err != nil {
				serverError(w, err)
				return
			}
		}
	}
	have := props{}
	m := &multi{want: []xml.Name{}}
	for _, set := range body.Nodes {
		if p := set.find(nsDAV, "prop"); p != nil {
			for _, x := range p.Nodes {
				m.want, have[x.XMLName] = append(m.want, x.XMLName), ""
			}
		}
	}
	m.add(path, have)
	m.send(w, "")
}

func serverError(w http.ResponseWriter, err error) {
	if !errors.Is(err, http.ErrAbortHandler) {
		log.Print("出错：", err)
	}
	http.Error(w, fmt.Sprint("服务器出错"), http.StatusInternalServerError)
}
