"""给 Dart 侧生成对拍夹具。在仓库根目录运行：python tools/dump_fixture.py [run 目录]

- packages/intake_core/test/fixture.json：句子、模型原始输出（按词编号索引）、Python 版的最终结果。
  核心包的测试用它在不加载模型的情况下验证分词、解码、时间换算、分区。
- app/assets/selftest.json：句子和期望结果。应用里的「自检」用真实模型跑一遍再比对，用来验证各平台的推理。
- 同时把未量化模型和词表拷到 app/assets/model/（应用和服务端都从这里读）。

用未量化模型：量化模型在不同运行时上数值不完全一样，没法逐字段对拍。
"""
import json
import shutil
import sys
from datetime import datetime
from pathlib import Path

import torch

sys.path.insert(0, ".")
from common import load_hand  # noqa: E402
from pipeline import EXAMPLES, OnnxModel, analyze, load  # noqa: E402

run = sys.argv[1] if len(sys.argv) > 1 else "runs/v1"
_, tok, dev = load(run, f"{run}/model.onnx")


class Recorder(OnnxModel):
    """记下每次前向里每一句（去掉补齐部分）的输出。"""

    calls = {}

    def __call__(self, ids, mask):
        cls, tk = super().__call__(ids, mask)
        for i in range(ids.shape[0]):
            n = int(mask[i].sum())
            key = " ".join(map(str, ids[i, :n].tolist()))
            self.calls[key] = dict(cls=[round(x, 5) for x in cls[i].tolist()], tok=[round(x, 5) for row in tk[i, :n].tolist() for x in row])
        return cls, tk


model = Recorder(f"{run}/model.onnx")
now = datetime(2026, 12, 24, 10, 0)
hand = [r["text"] for r in load_hand("data/test_hand.txt")]
multi = [r["text"] for r in load_hand("data/llm/multi.txt")][:40]
blind = [r["text"] for r in load_hand("data/llm/blind_test.txt")][:40]
edge = ["Review一下PR #123，then deploy到staging", "🎉 周五晚上7:30团建，地点待定", "半小时后叫我", "3月5号交报告 ASAP", "ＡＢＣ全角ｔｅｓｔ　空格",
        "mark https://example.com/post/1 这篇讲缓存的", "下个月3号去体检", "大后天晚上八点一刻看电影", "月底前把报销交了", "两周后复诊",
        "明年3月5号护照到期", "明年三月去体检", "明年年底前还清车贷", "3月底交房租", "后年初搬家", "明年想学潜水", "下班去健身房练背", "2028年1月2号续签", "11月初回趟老家"]
texts = list(dict.fromkeys(list(EXAMPLES) + hand + multi + blind + edge))
with torch.no_grad():
    rows = [dict(text=t, items=analyze(t, model, tok, dev, now)) for t in texts]
stamp = now.strftime("%Y-%m-%dT%H:%M")
Path("packages/intake_core/test/fixture.json").write_text(json.dumps(dict(now=stamp, rows=rows, calls=Recorder.calls), ensure_ascii=False, separators=(",", ":")))
Path("app/assets/selftest.json").write_text(json.dumps(dict(now=stamp, rows=rows), ensure_ascii=False, separators=(",", ":")))
vocab = json.load(open(f"{run}/tokenizer.json"))["model"]["vocab"]
Path("app/assets/model/vocab.json").write_text(json.dumps(sorted(vocab, key=vocab.get), ensure_ascii=False, separators=(",", ":")))
shutil.copy(f"{run}/model.onnx", "app/assets/model/intake.onnx")
print(len(rows), "句，", len(Recorder.calls), "次前向")
