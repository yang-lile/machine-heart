package intake

import (
	"fmt"
	"math"
	"runtime"

	"gonum.org/v1/gonum/blas"
	"gonum.org/v1/gonum/blas/blas32"
)

const (
	hidden   = 256
	heads    = 4
	layers   = 4
	clsWidth = 33
	tokWidth = 12
	embWidth = 128
)

// dense 是一个线性层。
type dense struct {
	w    matrix
	bias []float32
	flip bool // 权重按 输出×输入 存（没转置过）
}

type layerNorm struct{ scale, shift []float32 }

type encoderLayer struct {
	query, key, value, mix, wide, narrow dense
	norm1, norm2                         layerNorm
}

// Model 是加载好的模型，可以并发使用。
type Model struct {
	words, positions, kinds matrix
	norm                    layerNorm
	layers                  [layers]encoderLayer
	pool, cls, tok          dense
	up, down, gate          dense // 句向量头
	slots                   chan struct{}
}

// Output 是一次前向的结果：cls 长 clsWidth，tok 长 词数×tokWidth，emb 是单位句向量。
type Output struct{ cls, tok, emb []float32 }

// Load 读模型文件。
func Load(path string) (*Model, error) {
	w, err := readWeights(path)
	if err != nil {
		return nil, err
	}
	var missing []string
	get := func(name string) matrix {
		m, ok := w[name]
		if !ok {
			missing = append(missing, name)
		}
		return m
	}
	line := func(name string) dense {
		if m, ok := w[name+".weight.T"]; ok {
			return dense{w: m, bias: get(name + ".bias").data}
		}
		return dense{w: get(name + ".weight"), bias: get(name + ".bias").data, flip: true}
	}
	norm := func(name string) layerNorm { return layerNorm{get(name + ".weight").data, get(name + ".bias").data} }
	const e = "enc.embeddings."
	m := &Model{
		words: get(e + "word_embeddings.weight"), positions: get(e + "position_embeddings.weight"), kinds: get(e + "token_type_embeddings.weight"),
		norm: norm(e + "LayerNorm"), pool: line("pool.0"), cls: line("cls"), tok: line("tok"),
		up: line("emb.up"), down: line("emb.out"), gate: line("emb.gate"),
		slots: make(chan struct{}, runtime.GOMAXPROCS(0)),
	}
	for i := range m.layers {
		p := fmt.Sprintf("enc.encoder.layer.%d.", i)
		m.layers[i] = encoderLayer{
			query: line(p + "attention.self.query"), key: line(p + "attention.self.key"), value: line(p + "attention.self.value"),
			mix: line(p + "attention.output.dense"), wide: line(p + "intermediate.dense"), narrow: line(p + "output.dense"),
			norm1: norm(p + "attention.output.LayerNorm"), norm2: norm(p + "output.LayerNorm"),
		}
	}
	if len(missing) > 0 {
		return nil, fmt.Errorf("模型文件缺少权重：%v", missing)
	}
	return m, nil
}

func general(d []float32, rows, cols, stride int) blas32.General {
	return blas32.General{Rows: rows, Cols: cols, Stride: stride, Data: d}
}

// apply 对 n 行输入各算一遍 x·W+b。
func (l dense) apply(x []float32, n int) []float32 {
	in, out, t := l.w.rows, l.w.cols, blas.NoTrans
	if l.flip {
		in, out, t = out, in, blas.Trans
	}
	y := make([]float32, n*out)
	for i := 0; i < n; i++ {
		copy(y[i*out:], l.bias)
	}
	blas32.Gemm(blas.NoTrans, t, 1, general(x, n, in, in), general(l.w.data, l.w.rows, l.w.cols, l.w.cols), 1, general(y, n, out, out))
	return y
}

func (l layerNorm) apply(x []float32) { normalize(x, len(l.scale), 1e-12, l.scale, l.shift) }

func normalize(x []float32, width int, eps float64, scale, shift []float32) {
	for i := 0; i < len(x); i += width {
		row := x[i : i+width]
		var mean, spread float64
		for _, v := range row {
			mean += float64(v)
		}
		mean /= float64(width)
		for _, v := range row {
			spread += (float64(v) - mean) * (float64(v) - mean)
		}
		k := 1 / math.Sqrt(spread/float64(width)+eps)
		for j, v := range row {
			row[j] = float32((float64(v) - mean) * k)
			if scale != nil {
				row[j] = row[j]*scale[j] + shift[j]
			}
		}
	}
}

func softmax(row []float32) {
	top := row[0]
	for _, v := range row {
		top = max(top, v)
	}
	var sum float32
	for i, v := range row {
		row[i] = float32(math.Exp(float64(v - top)))
		sum += row[i]
	}
	for i := range row {
		row[i] /= sum
	}
}

func add(a, b []float32) {
	for i, v := range b {
		a[i] += v
	}
}

func (l *encoderLayer) apply(x []float32, n int) []float32 {
	const part = hidden / heads
	q, k, v := l.query.apply(x, n), l.key.apply(x, n), l.value.apply(x, n)
	seen, score := make([]float32, n*hidden), make([]float32, n*n)
	for h := range heads {
		block := func(d []float32) blas32.General { return general(d[h*part:], n, part, hidden) }
		blas32.Gemm(blas.NoTrans, blas.Trans, float32(1/math.Sqrt(part)), block(q), block(k), 0, general(score, n, n, n))
		for i := 0; i < n; i++ {
			softmax(score[i*n : i*n+n])
		}
		blas32.Gemm(blas.NoTrans, blas.NoTrans, 1, general(score, n, n, n), block(v), 0, block(seen))
	}
	mid := l.mix.apply(seen, n)
	add(mid, x)
	l.norm1.apply(mid)
	wide := l.wide.apply(mid, n)
	for i, z := range wide { // GELU
		wide[i] = float32(0.5 * float64(z) * (1 + math.Erf(float64(z)/math.Sqrt2)))
	}
	out := l.narrow.apply(wide, n)
	add(out, mid)
	l.norm2.apply(out)
	return out
}

func tanh(x []float32) {
	for i, v := range x {
		x[i] = float32(math.Tanh(float64(v)))
	}
}

// Run 跑一次前向。ids 是含 [CLS]、[SEP] 的词编号。
func (m *Model) Run(ids []int) Output {
	m.slots <- struct{}{} // 同时算的句子数不超过 CPU 数，多了只会互相拖慢
	defer func() { <-m.slots }()
	n := len(ids)
	x := make([]float32, n*hidden)
	for i, id := range ids {
		for j := range hidden {
			x[i*hidden+j] = m.words.data[id*hidden+j] + m.positions.data[i*hidden+j] + m.kinds.data[j]
		}
	}
	m.norm.apply(x)
	states := [][]float32{x}
	for i := range m.layers {
		x = m.layers[i].apply(x, n)
		states = append(states, x)
	}
	pool := m.pool.apply(x[:hidden], 1)
	tanh(pool)

	// 句向量：词向量、第 2 层、最后一层拼起来过一个小网络，再按学到的权重平均
	joined := make([]float32, 0, n*hidden*3)
	for i := range n {
		for _, k := range []int{0, 2, 4} {
			joined = append(joined, states[k][i*hidden:(i+1)*hidden]...)
		}
	}
	normalize(joined, hidden*3, 1e-5, nil, nil)
	up := m.up.apply(joined, n)
	tanh(up)
	weight, parts := m.gate.apply(up, n), m.down.apply(up, n)
	softmax(weight)
	emb := make([]float32, embWidth)
	var size float64
	for d := range emb {
		for i := range n {
			emb[d] += parts[i*embWidth+d] * weight[i]
		}
		size += float64(emb[d]) * float64(emb[d])
	}
	for d := range emb {
		emb[d] /= float32(math.Sqrt(size))
	}
	return Output{cls: m.cls.apply(pool, 1), tok: m.tok.apply(x, n), emb: emb}
}
