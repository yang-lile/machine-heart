package intake

import (
	"strings"
	"unicode"
)

const (
	maxTokens = 128
	unkID     = 100
	clsID     = 101
	sepID     = 102
)

type span struct {
	from, to int
	kind     string
}

type encoded struct {
	ids     []int
	offsets [][2]int // 每个词对应原文的 [起, 止)，按码点；特殊词为 {0, 0}
	chars   []rune
}

func isCJK(r rune) bool {
	return r >= 0x4e00 && r <= 0x9fff || r >= 0x3400 && r <= 0x4dbf || r >= 0x20000 && r <= 0x2a6df || r >= 0x2a700 && r <= 0x2b73f ||
		r >= 0x2b740 && r <= 0x2b81f || r >= 0x2b820 && r <= 0x2ceaf || r >= 0xf900 && r <= 0xfaff || r >= 0x2f800 && r <= 0x2fa1f
}

func isPunct(r rune) bool {
	return r >= '!' && r <= '/' || r >= ':' && r <= '@' || r >= '[' && r <= '`' || r >= '{' && r <= '~' || unicode.Is(unicode.P, r)
}

func isSpace(r rune) bool { return unicode.IsSpace(r) || r == 0xfeff }

// tokenize 是 BERT 分词：汉字逐字、标点单独成词、其余按空白切词后做 WordPiece。
func tokenize(text string, vocab map[string]int) encoded {
	chars := []rune(text)
	var words [][2]int
	start := -1
	flush := func(i int) {
		if start >= 0 {
			words = append(words, [2]int{start, i})
			start = -1
		}
	}
	for i, c := range chars {
		switch {
		case c == 0 || c == 0xfffd || isSpace(c) || unicode.Is(unicode.C, c):
			flush(i)
		case isCJK(c) || isPunct(c):
			flush(i)
			words = append(words, [2]int{i, i + 1})
		case start < 0:
			start = i
		}
	}
	flush(len(chars))

	e := encoded{ids: []int{clsID}, offsets: [][2]int{{}}, chars: chars}
	for _, w := range words {
		a, b := w[0], w[1]
		var ids []int
		var offsets [][2]int
		bad := b-a > 100
		for i := a; i < b && !bad; {
			j, id, ok := b, 0, false
			for ; j > i; j-- {
				piece := string(chars[i:j])
				if i > a {
					piece = "##" + piece
				}
				if id, ok = vocab[piece]; ok {
					break
				}
			}
			if bad = !ok; ok {
				ids, offsets, i = append(ids, id), append(offsets, [2]int{i, j}), j
			}
		}
		if bad {
			ids, offsets = []int{unkID}, [][2]int{w}
		}
		e.ids, e.offsets = append(e.ids, ids...), append(e.offsets, offsets...)
	}
	if len(e.ids) > maxTokens-1 {
		e.ids, e.offsets = e.ids[:maxTokens-1], e.offsets[:maxTokens-1]
	}
	e.ids, e.offsets = append(e.ids, sepID), append(e.offsets, [2]int{})
	return e
}

// 去掉首尾属于 set 的字。
func strip(s, set string) string { return strings.Trim(s, set) }
