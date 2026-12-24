"""给 web/check.mjs 生成对拍用的参考输出：Python 版在一批句子上的结果。在仓库根目录运行。"""
import json
import sys
from datetime import datetime
from pathlib import Path

sys.path.insert(0, ".")
from common import load_hand  # noqa: E402
from pipeline import EXAMPLES, analyze, load  # noqa: E402

run = sys.argv[1] if len(sys.argv) > 1 else "runs/v1"
import os
ONNX = os.environ.get("ONNX", "model.onnx")  # 默认用未量化模型对拍：量化模型在不同运行时上数值不完全一样
model, tok, dev = load(run, f"{run}/{ONNX}")
now = datetime(2026, 12, 24, 10, 0)
texts = list(EXAMPLES) + [r["text"] for f in ("data/test_hand.txt", "data/llm/blind_test.txt", "data/llm/multi.txt") for r in load_hand(f)]
texts += ["Review一下PR #123，then deploy到staging", "🎉 周五晚上7:30团建，地点待定", "  ", "半小时后叫我", "3月5号交报告 ASAP", "ＡＢＣ全角ｔｅｓｔ　空格"]
rows = [dict(text=t, items=analyze(t, model, tok, dev, now)) for t in texts if t.strip()]
Path("web/ref.json").write_text(json.dumps(dict(now=dict(y=now.year, m=now.month, d=now.day, h=now.hour, mi=now.minute), rows=rows), ensure_ascii=False))
print(len(rows), "句")
