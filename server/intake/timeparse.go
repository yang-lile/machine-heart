package intake

import (
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

// 把模型圈出来的时间片段换算成具体时间（规则，不用模型）。

const num = `(\d+|[零一二两三四五六七八九十]+)`

var (
	digit   = map[rune]int{'零': 0, '一': 1, '二': 2, '两': 2, '三': 3, '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9}
	weekday = map[string]int{"一": 0, "二": 1, "三": 2, "四": 3, "五": 4, "六": 5, "日": 6, "天": 6}

	reYear           = regexp.MustCompile(`明年|来年|后年|(20\d\d)年`)
	reMonthOnly      = regexp.MustCompile(num + `\s*月(份?底)?`)
	reMonthEdge      = regexp.MustCompile(num + `\s*月份?(初|底)`)
	reMonthDay       = regexp.MustCompile(num + `\s*[月./]\s*` + num + `[号日]?`)
	reNextMonthDay   = regexp.MustCompile(`下个?月` + num + `[号日]`)
	reNextMonthStart = regexp.MustCompile(`下个?月初`)
	reDay            = regexp.MustCompile(num + `[号日]`)
	reWeekday        = regexp.MustCompile(`(下下|下|这|本)?个?(?:周|星期|礼拜)([一二三四五六日天])`)
	reWeekend        = regexp.MustCompile(`(下|这|本)?个?周末`)
	reDaysLater      = regexp.MustCompile(num + `\s*天(?:以)?后`)
	reWeeksLater     = regexp.MustCompile(num + `\s*(?:周|个星期|星期)(?:以)?后`)
	reOnlyPart       = regexp.MustCompile(`^\s*(上午|下午|晚上|早上|中午|傍晚)\s*$`)
	rePart           = regexp.MustCompile(`(上午|下午|晚上|早上|中午|傍晚|凌晨|今晚|明晚|明早|今早)`)
	reHM             = regexp.MustCompile(`(\d{1,2})[:：](\d{2})`)
	reClock          = regexp.MustCompile(num + `\s*点\s*(半|一刻|三刻|钟|整|` + num + `分?)?`)
	reRelative       = regexp.MustCompile(`(半|` + num + `)\s*个?\s*(小时|分钟)(?:以)?后`)
	afternoon        = []string{"下午", "晚上", "傍晚", "今晚", "明晚"}
	dayWords         = []struct {
		word string
		off  int
	}{{"大后天", 3}, {"后天", 2}, {"明天", 1}, {"明早", 1}, {"明晚", 1}, {"明儿", 1}, {"今天", 0}, {"今晚", 0}, {"今早", 0}, {"今儿", 0}}
)

func toInt(s string) int {
	if n, err := strconv.Atoi(s); err == nil {
		return n
	}
	digits := func(s string) int {
		n := 0
		for _, r := range s {
			n = n*10 + digit[r]
		}
		return n
	}
	if a, b, ok := strings.Cut(s, "十"); ok {
		tens := 1
		if a != "" {
			tens = digits(a)
		}
		return tens*10 + digits(b)
	}
	return digits(s)
}

// 日期一律用 UTC 的零点表示，只借它做年月日运算。月、日不合法时返回零值。
func day(y, m, d int) time.Time {
	t := time.Date(y, time.Month(m), d, 0, 0, 0, 0, time.UTC)
	if int(t.Month()) != m || t.Day() != d {
		return time.Time{}
	}
	return t
}

func monthEnd(y, m int) time.Time { return time.Date(y, time.Month(m+1), 0, 0, 0, 0, 0, time.UTC) }

func yearDate(y int, s string) time.Time {
	if m := reMonthDay.FindStringSubmatch(s); m != nil {
		return day(y, toInt(m[1]), toInt(m[2]))
	}
	if m := reMonthOnly.FindStringSubmatch(s); m != nil {
		mo := toInt(m[1])
		switch {
		case mo < 1 || mo > 12:
			return time.Time{}
		case m[2] != "":
			return monthEnd(y, mo)
		}
		return day(y, mo, 1)
	}
	if strings.Contains(s, "底") {
		return day(y, 12, 31)
	}
	if strings.Contains(s, "初") || strings.Contains(s, "元旦") {
		return day(y, 1, 1)
	}
	return time.Time{}
}

// parseDate 找日期。没有命中任何模式、或日期不合法，返回零值。
func parseDate(s string, today time.Time) time.Time {
	y, mo, d := today.Year(), int(today.Month()), today.Day()
	ny, nm := y, mo+1
	if mo == 12 {
		ny, nm = y+1, 1
	}
	if at := reYear.FindStringSubmatchIndex(s); at != nil {
		word := s[at[0]:at[1]]
		year := y + 1
		if at[2] >= 0 {
			year = toInt(s[at[2]:at[3]])
		} else if word == "后年" {
			year = y + 2
		}
		return yearDate(year, s[:at[0]]+s[at[1]:])
	}
	if m := reMonthEdge.FindStringSubmatch(s); m != nil {
		if a := toInt(m[1]); a >= 1 && a <= 12 {
			for _, year := range []int{y, y + 1} {
				t := monthEnd(year, a)
				if m[2] == "初" {
					t = day(year, a, 1)
				}
				if !t.Before(today) {
					return t
				}
			}
		}
	}
	if m := reMonthDay.FindStringSubmatch(s); m != nil {
		if a, b := toInt(m[1]), toInt(m[2]); a >= 1 && a <= 12 && b >= 1 && b <= 31 {
			if a > mo || a == mo && b >= d {
				return day(y, a, b)
			}
			return day(y+1, a, b)
		}
	}
	if m := reNextMonthDay.FindStringSubmatch(s); m != nil {
		return day(ny, nm, toInt(m[1]))
	}
	if reNextMonthStart.MatchString(s) {
		return day(ny, nm, 1)
	}
	for _, at := range reDay.FindAllStringSubmatchIndex(s, -1) {
		if strings.HasPrefix(s[at[1]:], "后") { // 「3 日后」不是 3 号
			continue
		}
		if b := toInt(s[at[2]:at[3]]); b >= 1 && b <= 31 {
			if b >= d {
				return day(y, mo, b)
			}
			return day(ny, nm, b)
		}
		break
	}
	for _, w := range dayWords {
		if strings.Contains(s, w.word) {
			return today.AddDate(0, 0, w.off)
		}
	}
	dow := (int(today.Weekday()) + 6) % 7 // 周一 = 0
	if m := reWeekday.FindStringSubmatch(s); m != nil {
		w := weekday[m[2]]
		switch m[1] {
		case "这", "本":
			return today.AddDate(0, 0, w-dow)
		case "下":
			return today.AddDate(0, 0, 7+w-dow)
		case "下下":
			return today.AddDate(0, 0, 14+w-dow)
		}
		return today.AddDate(0, 0, (w-dow+7)%7)
	}
	if m := reWeekend.FindStringSubmatch(s); m != nil {
		off := (5 - dow + 7) % 7
		if m[1] == "下" {
			off += 7
		}
		return today.AddDate(0, 0, off)
	}
	switch {
	case strings.Contains(s, "月底"):
		return monthEnd(y, mo)
	case strings.Contains(s, "年底"):
		return day(y, 12, 31)
	case strings.Contains(s, "元旦"):
		return day(y+1, 1, 1)
	}
	if m := reDaysLater.FindStringSubmatch(s); m != nil {
		return today.AddDate(0, 0, toInt(m[1]))
	}
	if strings.Contains(s, "过两天") {
		return today.AddDate(0, 0, 2)
	}
	if m := reWeeksLater.FindStringSubmatch(s); m != nil {
		return today.AddDate(0, 0, 7*toInt(m[1]))
	}
	if reOnlyPart.MatchString(s) {
		return today
	}
	return time.Time{}
}

func parseClock(s string) (h, mi int, ok bool) {
	part := rePart.FindString(s)
	if m := reHM.FindStringSubmatch(s); m != nil {
		h, mi = toInt(m[1]), toInt(m[2])
	} else {
		m := reClock.FindStringSubmatch(s)
		if m == nil {
			return 0, 0, false
		}
		h = toInt(m[1])
		switch tail := m[2]; tail {
		case "半":
			mi = 30
		case "一刻":
			mi = 15
		case "三刻":
			mi = 45
		case "", "钟", "整":
		default:
			mi = toInt(strings.TrimRight(tail, "分"))
		}
		if part == "" && h >= 1 && h <= 6 { // 没说上下午的「四点半」按下午算
			h += 12
		}
	}
	if slices.Contains(afternoon, part) && h < 12 {
		h += 12
	}
	if part == "中午" && h < 11 {
		h += 12
	}
	return h, mi, h <= 23 && mi <= 59
}

const (
	dateLayout = "2006-01-02"
	timeLayout = "2006-01-02T15:04"
)

// parseTime 换算一个时间片段。只有日期返回 2006-01-02，说不清的返回空串。now 只取年月日时分。
func parseTime(text string, now time.Time) string {
	s := strings.TrimFunc(text, isSpace)
	now = time.Date(now.Year(), now.Month(), now.Day(), now.Hour(), now.Minute(), 0, 0, time.UTC)
	today := day(now.Year(), int(now.Month()), now.Day())
	if m := reRelative.FindStringSubmatch(s); m != nil {
		unit := time.Minute
		if m[3] == "小时" {
			unit = time.Hour
		}
		wait := unit / 2
		if m[1] != "半" {
			wait = time.Duration(toInt(m[2])) * unit
		}
		return now.Add(wait).Format(timeLayout)
	}
	d := parseDate(s, today)
	if h, mi, ok := parseClock(s); ok {
		if d.IsZero() {
			d = today
			if h < now.Hour() || h == now.Hour() && mi < now.Minute() {
				d = d.AddDate(0, 0, 1)
			}
		}
		return d.Add(time.Duration(h)*time.Hour + time.Duration(mi)*time.Minute).Format(timeLayout)
	}
	if d.IsZero() && rePart.MatchString(s) {
		d = today
	}
	if d.IsZero() {
		return ""
	}
	return d.Format(dateLayout)
}
