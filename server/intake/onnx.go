// Package intake 是录入模型：读模型文件、跑前向计算、把输出解码成待办条目。
//
// 和 packages/intake_core（Dart）、根目录的 Python 版逐步对应，用同一份夹具逐字段对拍。
package intake

import (
	"encoding/binary"
	"errors"
	"fmt"
	"math"
	"os"
	"strings"
)

// matrix 是按行存的矩阵，一维的权重 cols 为 1。
type matrix struct {
	rows, cols int
	data       []float32
}

// readWeights 从 ONNX 文件里只取权重（计算图是固定的，写死在 model.go 里）。
// 权重名由 export_onnx.py 换成了 PyTorch 里的名字，转置过的带 .T 后缀。
func readWeights(path string) (map[string]matrix, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	out := map[string]matrix{}
	err = fields(raw, func(num int, model []byte) error { // ModelProto
		if num != 7 {
			return nil
		}
		return fields(model, func(num int, tensor []byte) error { // GraphProto
			if num != 5 {
				return nil
			}
			var dims []int
			var name string
			var data []byte
			float := false
			err := walk(tensor, func(num int, v uint64, b []byte) error { // TensorProto
				switch num {
				case 1:
					if b == nil {
						dims = append(dims, int(v))
					}
					for len(b) > 0 {
						d, n := binary.Uvarint(b)
						if n <= 0 {
							return errBroken
						}
						dims, b = append(dims, int(d)), b[n:]
					}
				case 2:
					float = v == 1
				case 8:
					name = string(b)
				case 9:
					data = b
				}
				return nil
			})
			if err != nil || !float || len(dims) == 0 || len(dims) > 2 {
				return err
			}
			m := matrix{rows: dims[0], cols: 1}
			if len(dims) == 2 {
				m.cols = dims[1]
			}
			if len(data) != m.rows*m.cols*4 {
				return fmt.Errorf("权重 %s 的长度不对", name)
			}
			m.data = make([]float32, m.rows*m.cols)
			for i := range m.data {
				m.data[i] = math.Float32frombits(binary.LittleEndian.Uint32(data[i*4:]))
			}
			out[strings.TrimPrefix(name, "model.")] = m
			return nil
		})
	})
	return out, err
}

var errBroken = errors.New("模型文件损坏")

// walk 逐个读 protobuf 字段。变长整数给 v（b 为 nil），带长度的给 b。
func walk(p []byte, f func(num int, v uint64, b []byte) error) error {
	for len(p) > 0 {
		tag, n := binary.Uvarint(p)
		if n <= 0 {
			return errBroken
		}
		p = p[n:]
		var v uint64
		var b []byte
		switch tag & 7 {
		case 0:
			if v, n = binary.Uvarint(p); n <= 0 {
				return errBroken
			}
		case 1:
			n = 8
		case 5:
			n = 4
		case 2:
			size, k := binary.Uvarint(p)
			if k <= 0 || size > uint64(len(p)-k) {
				return errBroken
			}
			b, n = p[k:k+int(size)], k+int(size)
		default:
			return errBroken
		}
		if n > len(p) {
			return errBroken
		}
		p = p[n:]
		if err := f(int(tag>>3), v, b); err != nil {
			return err
		}
	}
	return nil
}

func fields(p []byte, f func(num int, b []byte) error) error {
	return walk(p, func(num int, _ uint64, b []byte) error {
		if b == nil {
			return nil
		}
		return f(num, b)
	})
}
