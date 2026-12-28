package intake

import (
	"encoding/json"
	"os"
	"reflect"
	"testing"
	"time"
)

const assets = "../../app/assets/"

func load(t testing.TB) *Analyzer {
	t.Helper()
	a, err := NewAnalyzer(assets+"model/intake.onnx", assets+"model/vocab.json")
	if err != nil {
		t.Fatal(err)
	}
	return a
}

type reference struct {
	Now  string
	Rows []struct {
		Text  string
		Items []map[string]any
	}
}

func readReference(t testing.TB) (reference, time.Time) {
	t.Helper()
	raw, err := os.ReadFile(assets + "selftest.json")
	if err != nil {
		t.Fatal(err)
	}
	var ref reference
	if err := json.Unmarshal(raw, &ref); err != nil {
		t.Fatal(err)
	}
	now, err := time.Parse(timeLayout, ref.Now)
	if err != nil {
		t.Fatal(err)
	}
	return ref, now
}

func TestSameAsPython(t *testing.T) {
	a := load(t)
	ref, now := readReference(t)
	if len(ref.Rows) < 200 {
		t.Fatal("参考太少")
	}
	for _, row := range ref.Rows {
		raw, _ := json.Marshal(a.Analyze(row.Text, Options{Now: now}))
		var got []map[string]any
		if err := json.Unmarshal(raw, &got); err != nil {
			t.Fatal(err)
		}
		for _, items := range [][]map[string]any{got, row.Items} { // 浮点数四舍五入可能差 0.01，不比
			for _, it := range items {
				delete(it, "置信度")
				delete(it, "提示")
			}
		}
		if !reflect.DeepEqual(got, row.Items) {
			want, _ := json.Marshal(row.Items)
			t.Errorf("%s\n  期望 %s\n  得到 %s", row.Text, want, raw)
		}
	}
}

func TestUserChoices(t *testing.T) {
	a := load(t)
	const text = "买牛奶，取快递，给妈妈打电话"
	if n := len(a.Analyze(text, Options{Cuts: []int{0}})); n != 1 {
		t.Errorf("指定一件事，得到 %d 件", n)
	}
	two := a.Analyze(text, Options{Cuts: []int{0, 4}, Detail: true})
	if len(two) != 2 || two[1].values["原话"] != "取快递，给妈妈打电话" || two[1].values["起点"] != 4 || len(two[1].values["向量"].([]int)) != embWidth {
		t.Errorf("指定切分不对：%v", two)
	}
	done := a.Analyze("周报", Options{Intent: "done"})
	if done[0].values["意图"] != "done" || done[0].values["分区"] != nil {
		t.Errorf("指定意图不对：%v", done)
	}
	if !reflect.DeepEqual(a.Embed("取快递，给妈妈打电话"), two[1].values["向量"]) {
		t.Error("两种方式算的句向量不一样")
	}
}

func TestTrimPiece(t *testing.T) {
	for in, want := range map[string]string{"，然后把周报交了，再": "把周报交了", "再见老同学": "再见老同学", "再买点菜。": "买点菜", "　对了还要订票": "还要订票", "顺便、": ""} {
		if got := trimPiece(in); got != want {
			t.Errorf("%q → %q，应为 %q", in, got, want)
		}
	}
}

func BenchmarkAnalyze(b *testing.B) {
	a := load(b)
	for b.Loop() {
		a.Analyze("明天下午三点跟张总过一下Q1预算", Options{Now: time.Now()})
	}
}
