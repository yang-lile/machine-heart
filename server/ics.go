package main

import (
	"fmt"
	"regexp"
	"strings"
	"time"
	"unicode/utf8"
)

// iCalendar（RFC 5545）的读写。日历软件写进来的事件原样留一份，应用改了哪个字段就只换那几行，
// 重复规则、提醒、参与人这些我们用不到的东西都不会丢。

type prop struct {
	name   string
	params string // 名字和冒号之间的部分，含开头的分号
	value  string
}

type component struct {
	name  string
	props []prop
	subs  []*component
}

func (c *component) get(name string) *prop {
	for i := range c.props {
		if c.props[i].name == name {
			return &c.props[i]
		}
	}
	return nil
}

func (c *component) text(name string) string {
	if p := c.get(name); p != nil {
		return strings.TrimSpace(unescape(p.value))
	}
	return ""
}

func (c *component) drop(names ...string) {
	keep := c.props[:0]
	for _, p := range c.props {
		match := false
		for _, n := range names {
			match = match || p.name == n
		}
		if !match {
			keep = append(keep, p)
		}
	}
	c.props = keep
}

func (c *component) add(name, params, value string) {
	c.props = append(c.props, prop{name, params, value})
}

// param 取一个参数，比如 TZID。
func (p prop) param(name string) string {
	for _, kv := range strings.Split(p.params, ";") {
		if k, v, ok := strings.Cut(kv, "="); ok && strings.EqualFold(k, name) {
			return strings.Trim(v, `"`)
		}
	}
	return ""
}

func parseICS(text string) (*component, error) {
	text = strings.NewReplacer("\r\n ", "", "\r\n\t", "", "\n ", "", "\n\t", "").Replace(text)
	root := &component{}
	stack := []*component{root}
	for line := range strings.Lines(text) {
		line = strings.TrimRight(line, "\r\n")
		if line == "" {
			continue
		}
		at, quoted := -1, false
		for i, r := range line {
			if r == '"' {
				quoted = !quoted
			}
			if r == ':' && !quoted {
				at = i
				break
			}
		}
		if at < 0 {
			continue
		}
		head, value := line[:at], line[at+1:]
		name, params := head, ""
		if i := strings.IndexByte(head, ';'); i >= 0 {
			name, params = head[:i], head[i:]
		}
		name = strings.ToUpper(name)
		top := stack[len(stack)-1]
		switch name {
		case "BEGIN":
			c := &component{name: strings.ToUpper(value)}
			top.subs = append(top.subs, c)
			stack = append(stack, c)
		case "END":
			if len(stack) == 1 || top.name != strings.ToUpper(value) {
				return nil, fmt.Errorf("END:%s 对不上", value)
			}
			stack = stack[:len(stack)-1]
		default:
			top.props = append(top.props, prop{name, params, value})
		}
	}
	if len(stack) != 1 || len(root.subs) != 1 || root.subs[0].name != "VCALENDAR" {
		return nil, fmt.Errorf("不是一份完整的日历")
	}
	return root.subs[0], nil
}

func (c *component) write(b *strings.Builder) {
	b.WriteString("BEGIN:" + c.name + "\r\n")
	for _, p := range c.props {
		fold(b, p.name+p.params+":"+p.value)
	}
	for _, s := range c.subs {
		s.write(b)
	}
	b.WriteString("END:" + c.name + "\r\n")
}

func (c *component) String() string {
	var b strings.Builder
	c.write(&b)
	return b.String()
}

// 一行最多 75 个字节，超了折到下一行并以空格开头。
func fold(b *strings.Builder, line string) {
	width := 0
	for _, r := range line {
		n := utf8.RuneLen(r)
		if width+n > 75 {
			b.WriteString("\r\n ")
			width = 1
		}
		b.WriteRune(r)
		width += n
	}
	b.WriteString("\r\n")
}

var (
	escaper   = strings.NewReplacer(`\`, `\\`, ";", `\;`, ",", `\,`, "\r\n", `\n`, "\n", `\n`)
	reEscaped = regexp.MustCompile(`\\(.)`)
)

func unescape(s string) string {
	return reEscaped.ReplaceAllStringFunc(s, func(m string) string {
		if m[1:] == "n" || m[1:] == "N" {
			return "\n"
		}
		return m[1:]
	})
}

// 库里的时间：只有日期，或者用户本地时间，精确到分钟。
const (
	dateLayout = "2006-01-02"
	timeLayout = "2006-01-02T15:04"
)

func hasTime(when string) bool { return strings.Contains(when, "T") }

// zoneOf 找 TZID 对应的时区：先查时区库，查不到就用日历里自带的标准偏移，都没有就当是用户本地时间。
func zoneOf(cal *component, id string, local *time.Location) *time.Location {
	if id == "" {
		return local
	}
	if z, err := time.LoadLocation(id); err == nil {
		return z
	}
	for _, tz := range cal.subs {
		if tz.name != "VTIMEZONE" || tz.text("TZID") != id {
			continue
		}
		for _, s := range tz.subs {
			if t, err := time.Parse("-0700", s.text("TZOFFSETTO")); s.name == "STANDARD" && err == nil {
				return t.Location()
			}
		}
	}
	return local
}

// readWhen 把 DTSTART 这类属性换成库里的写法。
func readWhen(cal *component, p prop, value string, local *time.Location) (string, bool) {
	value = strings.TrimSpace(value)
	if t, err := time.Parse("20060102", value); err == nil {
		return t.Format(dateLayout), true
	}
	if t, err := time.Parse("20060102T150405Z", value); err == nil {
		return t.In(local).Format(timeLayout), true
	}
	if t, err := time.ParseInLocation("20060102T150405", value, zoneOf(cal, p.param("TZID"), local)); err == nil {
		return t.In(local).Format(timeLayout), true
	}
	return "", false
}

var reDuration = regexp.MustCompile(`^\+?P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:\d+S)?)?$`)

func shift(when string, add func(time.Time) time.Time) string {
	layout := dateLayout
	if hasTime(when) {
		layout = timeLayout
	}
	t, err := time.Parse(layout, when)
	if err != nil {
		return when
	}
	return add(t).Format(layout)
}

// mainEvent 是事件本身；同一份里带 RECURRENCE-ID 的是某一次的例外。
func mainEvent(cal *component) *component {
	var first *component
	for _, s := range cal.subs {
		if s.name != "VEVENT" {
			continue
		}
		if s.get("RECURRENCE-ID") == nil {
			return s
		}
		if first == nil {
			first = s
		}
	}
	return first
}

// eventFields 从事件里取出任务用得到的字段。
func eventFields(cal *component, local *time.Location) (map[string]any, error) {
	e := mainEvent(cal)
	if e == nil || e.get("DTSTART") == nil {
		return nil, fmt.Errorf("没有事件，或者事件没有开始时间")
	}
	p := *e.get("DTSTART")
	start, ok := readWhen(cal, p, p.value, local)
	if !ok {
		return nil, fmt.Errorf("看不懂开始时间 %q", p.value)
	}
	end := ""
	if q := e.get("DTEND"); q != nil {
		end, _ = readWhen(cal, *q, q.value, local)
	} else if q := e.get("DURATION"); q != nil {
		if m := reDuration.FindStringSubmatch(strings.TrimSpace(q.value)); m != nil {
			n := func(i int) time.Duration { var v int; fmt.Sscan(m[i], &v); return time.Duration(v) }
			d := n(1)*7*24*time.Hour + n(2)*24*time.Hour + n(3)*time.Hour + n(4)*time.Minute
			end = shift(start, func(t time.Time) time.Time { return t.Add(d) })
		}
	}
	if !hasTime(start) && end != "" {
		// 整天事件的结束日期是「后一天」，换回最后一天
		end = shift(end, func(t time.Time) time.Time { return t.AddDate(0, 0, -1) })
	}
	if end <= start || hasTime(end) != hasTime(start) {
		end = ""
	}
	title := e.text("SUMMARY")
	if title == "" {
		title = "（没有标题）"
	}
	var skipped []string
	for _, x := range e.props {
		if x.name == "EXDATE" {
			for _, v := range strings.Split(x.value, ",") {
				if w, ok := readWhen(cal, x, v, local); ok {
					skipped = append(skipped, w)
				}
			}
		}
	}
	out := map[string]any{"title": title, "start": start}
	optional := map[string]string{"end": end, "location": e.text("LOCATION"), "notes": e.text("DESCRIPTION"), "exdate": strings.Join(skipped, ",")}
	optional["rrule"] = ""
	if r := e.get("RRULE"); r != nil {
		optional["rrule"] = strings.TrimSpace(r.value)
	}
	for k, v := range optional {
		out[k] = nil
		if v != "" {
			out[k] = v
		}
	}
	return out, nil
}

func compact(when string) string {
	s := strings.NewReplacer("-", "", ":", "").Replace(when)
	if hasTime(when) {
		s += "00"
	}
	return s
}

// setTimes 写起止时间。原来带时区的继续用那个时区，否则写成浮动时间：哪台设备打开就按哪台的本地时间。
func setTimes(cal, e *component, start, end string, local *time.Location) {
	zone, param := local, ""
	if p := e.get("DTSTART"); p != nil && p.param("TZID") != "" {
		if z, err := time.LoadLocation(p.param("TZID")); err == nil {
			zone, param = z, ";TZID="+p.param("TZID")
		}
	}
	e.drop("DTSTART", "DTEND", "DURATION")
	if !hasTime(start) {
		if end == "" || hasTime(end) {
			end = start
		}
		after := shift(end, func(t time.Time) time.Time { return t.AddDate(0, 0, 1) })
		e.add("DTSTART", ";VALUE=DATE", compact(start))
		e.add("DTEND", ";VALUE=DATE", compact(after))
		return
	}
	if end <= start || !hasTime(end) {
		end = shift(start, func(t time.Time) time.Time { return t.Add(time.Hour) })
	}
	for _, x := range [][2]string{{"DTSTART", start}, {"DTEND", end}} {
		t, _ := time.ParseInLocation(timeLayout, x[1], local)
		e.add(x[0], param, t.In(zone).Format("20060102T150405"))
	}
}

func setText(e *component, name, value string) {
	if e.text(name) == value {
		return
	}
	e.drop(name)
	if value != "" {
		e.add(name, "", escaper.Replace(value))
	}
}

func newCalendar() *component {
	return &component{name: "VCALENDAR", props: []prop{{"VERSION", "", "2.0"}, {"PRODID", "", "-//machine-heart//CN"}, {"CALSCALE", "", "GREGORIAN"}}}
}

// 任务的全局编号。应用导出 .ics 时也用同一个，两边对得上。
func uidOf(t *Record) string {
	if u := t.str("uid"); u != "" {
		return u
	}
	return t.ID + "@machine-heart"
}

// taskEvent 把任务的时间块写成一份日历。原来是日历软件写的，就在原文上改。
func taskEvent(t *Record, local *time.Location) string {
	raw := t.str("ics")
	cal, err := parseICS(raw)
	if raw == "" || err != nil || mainEvent(cal) == nil {
		cal = newCalendar()
		cal.subs = []*component{{name: "VEVENT", props: []prop{{"UID", "", uidOf(t)}, {"DTSTAMP", "", stampOf(t)}}}}
	} else {
		was, err := eventFields(cal, local)
		same := err == nil
		for k, v := range was {
			same = same && (t.Fields[k] == v || v == nil && t.str(k) == "")
		}
		if same {
			return raw
		}
	}
	e := mainEvent(cal)
	setTimes(cal, e, t.str("start"), t.str("end"), local)
	setText(e, "SUMMARY", t.str("title"))
	setText(e, "LOCATION", t.str("location"))
	setText(e, "DESCRIPTION", t.str("notes"))
	e.drop("RRULE")
	if r := t.str("rrule"); r != "" {
		e.add("RRULE", "", r)
	}
	return cal.String()
}

const dueSuffix = "-due"

// dueEvent 把截止时间写成一份日历。
func dueEvent(t *Record, local *time.Location) string {
	cal := newCalendar()
	e := &component{name: "VEVENT", props: []prop{{"UID", "", uidOf(t) + dueSuffix}, {"DTSTAMP", "", stampOf(t)}}}
	cal.subs = []*component{e}
	setTimes(cal, e, t.str("due"), "", local)
	setText(e, "SUMMARY", "截止："+t.str("title"))
	e.add("TRANSP", "", "TRANSPARENT") // 只是个期限，不占时间
	return cal.String()
}

// DTSTAMP 取最近一次改动的时刻，内容没变时输出也不变。
func stampOf(t *Record) string {
	newest := ""
	for _, s := range t.stamps {
		newest = max(newest, s)
	}
	var ms int64
	fmt.Sscanf(strings.SplitN(newest, ":", 2)[0], "%d", &ms)
	return time.UnixMilli(ms).UTC().Format("20060102T150405Z")
}

// feed 是给日历软件订阅的一整份日历：时间块，和没有时间块的截止。只列没做完的。
func feed(tasks []*Record, name string, local *time.Location) string {
	out := newCalendar()
	out.add("METHOD", "", "PUBLISH")
	out.add("X-WR-CALNAME", "", escaper.Replace(name))
	for _, t := range tasks {
		if t.str("status") == "done" {
			continue
		}
		text := ""
		if onCalendar(t) {
			text = taskEvent(t, local)
		} else if hasDue(t) {
			text = dueEvent(t, local)
		} else {
			continue
		}
		if cal, err := parseICS(text); err == nil {
			out.subs = append(out.subs, cal.subs...)
		}
	}
	return out.String()
}

func alive(t *Record) bool      { return !t.deleted() && t.str("bucket") != "trash" }
func onCalendar(t *Record) bool { return alive(t) && t.str("start") != "" }
func hasDue(t *Record) bool     { return alive(t) && t.str("due") != "" }

// 外来事件的任务编号由 UID 算出来，和应用导入 .ics 时的算法一致：同一个事件从哪条路进来都是同一条任务。
func idForUID(uid string) string {
	h1, h2 := uint32(0x811c9dc5), uint32(0x01000193)
	for _, b := range []byte(uid) {
		h1 = (h1 ^ uint32(b)) * 0x01000193
		h2 = (h2 + uint32(b)) * 0x85ebca6b
	}
	return fmt.Sprintf("ics%08x%08x", h1, h2)
}
