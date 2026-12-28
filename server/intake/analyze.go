package intake

import (
	"bytes"
	"encoding/json"
	"math"
	"os"
	"regexp"
	"slices"
	"strings"
	"time"
)

// 各分类头的选项，顺序和训练时一致。
var (
	Intents     = []string{"add", "done", "cancel", "reschedule", "query", "mark"}
	acts        = []string{"actionable", "reference", "someday"}
	contexts    = []string{"无", "电脑", "电话", "外出", "家里"}
	estimates   = []int{2, 10, 30, 60, 120, 240}
	domains     = []string{"work", "life"}
	importances = []string{"low", "normal", "high"}
	clsHeads    = []struct {
		name  string
		width int
	}{{"intent", 6}, {"act", 3}, {"single", 2}, {"two", 2}, {"mine", 2}, {"spec", 2}, {"ctx", 5}, {"est", 6}, {"domain", 2}, {"imp", 3}}
	entKinds = []string{"TIME", "PER", "LOC"}
)

const (
	titleWidth    = 3
	entWidth      = 7
	lowConfidence = 0.6
)

// Item 是一条有序的「字段名 → 值」，字段名和 Python、Dart 版一致。
type Item struct {
	keys   []string
	values map[string]any
}

func (it *Item) set(k string, v any) {
	if v == nil || v == "" {
		return
	}
	if it.values == nil {
		it.values = map[string]any{}
	}
	if _, ok := it.values[k]; !ok {
		it.keys = append(it.keys, k)
	}
	it.values[k] = v
}

func (it Item) MarshalJSON() ([]byte, error) {
	var b bytes.Buffer
	e := json.NewEncoder(&b)
	e.SetEscapeHTML(false)
	b.WriteByte('{')
	for i, k := range it.keys {
		if i > 0 {
			b.WriteByte(',')
		}
		if err := e.Encode(k); err != nil {
			return nil, err
		}
		b.WriteByte(':')
		if err := e.Encode(it.values[k]); err != nil {
			return nil, err
		}
	}
	b.WriteByte('}')
	return b.Bytes(), nil
}

type Analyzer struct {
	vocab map[string]int
	run   func(ids []int) Output
}

// NewAnalyzer 从目录里加载模型和词表。
func NewAnalyzer(model, vocab string) (*Analyzer, error) {
	raw, err := os.ReadFile(vocab)
	if err != nil {
		return nil, err
	}
	var list []string
	if err := json.Unmarshal(raw, &list); err != nil {
		return nil, err
	}
	m, err := Load(model)
	if err != nil {
		return nil, err
	}
	a := &Analyzer{vocab: make(map[string]int, len(list)), run: m.Run}
	for i, w := range list {
		a.vocab[w] = i
	}
	return a, nil
}

type prediction struct {
	chars  []rune
	labels map[string]int
	conf   map[string]float64
	spans  []span
	starts []int
	emb    []float32
}

func argmax(x []float32) int {
	best := 0
	for i, v := range x {
		if v > x[best] {
			best = i
		}
	}
	return best
}

func confidence(x []float32) float64 {
	top, sum := float64(x[argmax(x)]), 0.0
	for _, v := range x {
		sum += math.Exp(float64(v) - top)
	}
	return 1 / sum
}

func spansFromBIO(tags []int, offsets [][2]int, kinds []string) []span {
	var out []span
	cur := span{}
	for i, t := range tags {
		a, b := offsets[i][0], offsets[i][1]
		if a == b {
			continue
		}
		kind := ""
		if t > 0 {
			kind = kinds[(t-1)/2]
		}
		if cur.kind != "" && (kind != cur.kind || t > 0 && (t-1)%2 == 0) {
			out = append(out, cur)
			cur = span{}
		}
		if kind != "" {
			if cur.kind == "" {
				cur = span{a, b, kind}
			} else {
				cur.to = b
			}
		}
	}
	if cur.kind != "" {
		out = append(out, cur)
	}
	return out
}

func (a *Analyzer) predict(text string) prediction {
	e := tokenize(text, a.vocab)
	out := a.run(e.ids)
	p := prediction{chars: e.chars, labels: map[string]int{}, conf: map[string]float64{}, starts: []int{0}, emb: out.emb}
	at := 0
	for _, h := range clsHeads {
		part := out.cls[at : at+h.width]
		p.labels[h.name], p.conf[h.name] = argmax(part), confidence(part)
		at += h.width
	}
	n := len(e.ids)
	title, ent := make([]int, n), make([]int, n)
	for i := range n {
		row := out.tok[i*tokWidth : (i+1)*tokWidth]
		title[i], ent[i] = argmax(row[:titleWidth]), argmax(row[titleWidth:titleWidth+entWidth])
		if o := e.offsets[i]; o[0] != o[1] && argmax(row[titleWidth+entWidth:]) == 1 {
			p.starts = append(p.starts, o[0])
		}
	}
	slices.Sort(p.starts)
	p.starts = slices.Compact(p.starts)
	if ts := spansFromBIO(title, e.offsets, []string{"TITLE"}); len(ts) > 0 {
		// 标题被打断成几截时，取首尾合成一段
		p.spans = append(p.spans, span{ts[0].from, ts[len(ts)-1].to, "TITLE"})
	}
	p.spans = append(p.spans, spansFromBIO(ent, e.offsets, entKinds)...)
	return p
}

var (
	joiners  = []string{"然后", "还有", "另外", "顺便", "以及", "同时", "对了", "完了"}
	reTail   = regexp.MustCompile(`(?:[\s\p{Z}，,。；;、！!~…]|然后|还有|另外|顺便|以及|同时|对了还要|对了|还要|完了|再|面完)+$`)
	reLead   = regexp.MustCompile(`(?i)^(?:嗯+|那个|对了|哦对了|呃|诶|话说|帮我记一下|记一下|提醒我|记得|别忘了|待办[:：]?|todo)[\s\p{Z}，,：:]*`)
	reURL    = regexp.MustCompile(`https?://\S+`)
	reYearAt = regexp.MustCompile(`(?:20\d\d|明|来|后)年$`)
)

// 切开多件事之后，去掉每段首尾的连接词和标点。
func trimPiece(s string) string {
head:
	for s != "" {
		r := []rune(s)
		if isSpace(r[0]) || strings.ContainsRune("，,。；;、！!~…", r[0]) || r[0] == '再' && len(r) > 1 && r[1] != '见' {
			s = string(r[1:])
			continue
		}
		for _, w := range joiners {
			if strings.HasPrefix(s, w) {
				s = s[len(w):]
				continue head
			}
		}
		break
	}
	return reTail.ReplaceAllString(s, "")
}

func inside(spans []span, kind string, i int) bool {
	return slices.ContainsFunc(spans, func(s span) bool { return s.kind == kind && s.from <= i && i < s.to })
}

func makeTitle(chars []rune, spans []span) string {
	pick := func(from, to int) string {
		var out []rune
		for i := from; i < to; i++ {
			if !inside(spans, "TIME", i) {
				out = append(out, chars[i])
			}
		}
		return string(out)
	}
	for _, s := range spans {
		if s.kind == "TITLE" {
			if t := strip(pick(s.from, s.to), " ，,"); len([]rune(t)) >= 2 {
				return t
			}
		}
	}
	if t := strip(reLead.ReplaceAllString(pick(0, len(chars)), ""), " ，,。前之"); t != "" {
		return t
	}
	return string(chars)
}

// 模型有时只圈出地点的最后一个字（「健身房」的「房」），往左补成完整的词，碰到介词、标点、时间就停。
func wholePlace(chars []rune, spans []span) []span {
	out := slices.Clone(spans)
	for i, s := range spans {
		if s.kind != "LOC" || s.to-s.from != 1 || !strings.ContainsRune("房店馆院站厅所园场室楼", chars[s.from]) {
			continue
		}
		for s.from > 0 && s.to-s.from < 5 {
			c := chars[s.from-1]
			busy := slices.ContainsFunc(spans, func(o span) bool {
				return o.kind != "TITLE" && o != spans[i] && o.from <= s.from-1 && s.from-1 < o.to
			})
			if c < 0x4e00 || c > 0x9fff || strings.ContainsRune("去到在从回往来的了要和跟给把先再", c) || busy {
				break
			}
			s.from--
		}
		out[i] = s
	}
	return out
}

// clarify 按 GTD 五问的顺序分区。
func clarify(act string, single, two, mine bool, waitingFor string, spec bool, due string) (string, []string) {
	if act != "actionable" {
		return act, []string{"① 不可行动 → " + act}
	}
	trail := []string{"① 可行动"}
	if !single {
		return "project", append(trail, "② 一步搞不定 → 项目清单")
	}
	trail = append(trail, "② 一步能搞定")
	if two {
		return "next", append(trail, "③ 2 分钟内能搞定 → 立即做")
	}
	trail = append(trail, "③ 超过 2 分钟")
	if !mine {
		if waitingFor == "" {
			waitingFor = "对方"
		}
		return "waiting", append(trail, "④ 不该我做（"+waitingFor+"）→ 等待清单")
	}
	trail = append(trail, "④ 我来做")
	switch {
	case spec && due != "":
		return "calendar", append(trail, "⑤ 有特定时间 → 日历")
	case spec:
		return "next", append(trail, "⑤ 说有特定时间但没给出时间，先放执行清单")
	}
	return "next", append(trail, "⑤ 没有特定时间 → 执行清单")
}

func makeItem(p prediction, now time.Time, force string) Item {
	chars, lab, text := p.chars, p.labels, string(p.chars)
	spans := wholePlace(chars, p.spans)
	sorted := slices.Clone(spans)
	slices.SortStableFunc(sorted, func(a, b span) int {
		if a.from != b.from {
			return a.from - b.from
		}
		return a.to - b.to
	})
	first := func(kind string) (string, int) {
		for _, s := range sorted {
			if s.kind == kind {
				return string(chars[s.from:s.to]), s.from
			}
		}
		return "", 0
	}
	used := []string{}
	intent := force
	if force == "" {
		intent, used = Intents[lab["intent"]], []string{"intent"}
	}
	timeText, at := first("TIME")
	due := ""
	if timeText != "" {
		// 年份常被漏在片段外面，紧挨着的就并进来
		timeText = reYearAt.FindString(string(chars[:at])) + timeText
		due = parseTime(timeText, now)
	}
	var it Item
	it.set("原话", text)
	it.set("意图", intent)
	it.set("标题", makeTitle(chars, spans))
	switch intent {
	case "done":
		it.set("操作", "找到这件事，标成完成")
	case "cancel":
		it.set("操作", "找到这件事，放进回收箱")
	case "reschedule":
		it.set("操作", "找到这件事，改时间")
		it.set("新时间", due)
		it.set("时间原文", timeText)
	case "query":
		it.set("操作", "这是提问，交给大模型回答")
		if due != "" {
			it.set("问的时间", due)
		} else {
			it.set("问的时间", timeText)
		}
	default:
		act := "someday"
		if intent == "add" {
			act = acts[lab["act"]]
		} else if !strings.Contains(text, "http") && lab["act"] == 1 {
			act = "reference"
		}
		used = append(used, "act")
		if intent == "mark" {
			it.set("收藏", true)
			it.set("链接", reURL.FindString(text))
		}
		if act != "actionable" {
			bucket, trail := clarify(act, false, false, true, "", false, "")
			it.set("分区", bucket)
			it.set("依据", trail)
			break
		}
		mine, single := lab["mine"] == 1, lab["single"] == 1
		who := ""
		if !mine {
			who, _ = first("PER")
		}
		used = append(used, "single", "two", "mine", "spec", "ctx", "est", "domain")
		bucket, trail := clarify(act, single, single && lab["two"] == 1, mine, who, lab["spec"] == 1 && mine, due)
		if mine {
			it.set("时间", due)
		}
		it.set("时间原文", timeText)
		it.set("情境", contexts[lab["ctx"]])
		it.set("预估分钟", estimates[lab["est"]])
		it.set("领域", domains[lab["domain"]])
		it.set("重要度", importances[lab["imp"]])
		if !mine {
			if who == "" {
				who = "对方"
			}
			it.set("等谁", who)
			it.set("什么时候确认", due)
		}
		loc, _ := first("LOC")
		it.set("地点", loc)
		it.set("分区", bucket)
		it.set("依据", trail)
	}
	sure := 1.0
	for _, h := range used {
		sure = min(sure, p.conf[h])
	}
	it.set("置信度", math.Round(sure*100)/100)
	if sure < lowConfidence {
		it.set("提示", "把握不大，建议交给大模型或留在收集箱")
	}
	return it
}

// Options 是分析时用户指定的东西，零值表示都由模型判断。
type Options struct {
	Now    time.Time // 用户那边的本地时间，用来换算「明天」
	Cuts   []int     // 每件事从第几个字开始；非 nil 时不用模型切
	Intent string    // 指定意图
	Detail bool      // 多给「起点」和「向量」（句向量乘 127 取整）
}

// Analyze 分析一句话。
func (a *Analyzer) Analyze(text string, o Options) []Item {
	first := a.predict(text)
	n := len(first.chars)
	starts := first.starts
	if o.Cuts != nil {
		starts = []int{0}
		for _, c := range o.Cuts {
			if c > 0 && c < n {
				starts = append(starts, c)
			}
		}
		slices.Sort(starts)
		starts = slices.Compact(starts)
	}
	one := func(p prediction, start int) Item {
		it := makeItem(p, o.Now, o.Intent)
		if o.Detail {
			it.set("起点", start)
			it.set("向量", quantize(p.emb))
		}
		return it
	}
	if len(starts) == 1 {
		return []Item{one(first, 0)}
	}
	out := []Item{}
	for i, from := range starts {
		to := n
		if i+1 < len(starts) {
			to = starts[i+1]
		}
		if piece := trimPiece(string(first.chars[from:to])); piece != "" {
			out = append(out, one(a.predict(piece), from))
		}
	}
	return out
}

func quantize(v []float32) []int {
	out := make([]int, len(v))
	for i, x := range v {
		out[i] = int(math.Round(float64(x) * 127))
	}
	return out
}

// Embed 算句向量，乘 127 取整。
func (a *Analyzer) Embed(text string) []int { return quantize(a.run(tokenize(text, a.vocab).ids).emb) }
