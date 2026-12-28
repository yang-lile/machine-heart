"""导出设备上重训输出头要用的东西。在仓库根目录运行：python tools/dump_training.py [run 目录]

- app/assets/model/heads.bin：出厂的输出头，小端 float32，依次是 cls 权重（33×256）、cls 偏置、tok 权重（12×256）、tok 偏置。
- app/assets/model/replay.json：回放样本。重训时和用户的纠正混在一起，免得学了新的忘了旧的。
"""
import json
import random
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, ".")
from common import HEAD_NAMES, load_hand, read_jsonl  # noqa: E402
from pipeline import load  # noqa: E402

run = sys.argv[1] if len(sys.argv) > 1 else "runs/v1"
model, _, _ = load(run)
out = Path("app/assets/model")
np.concatenate([t.detach().numpy().astype("<f4").ravel() for t in (model.cls.weight, model.cls.bias, model.tok.weight, model.tok.bias)]).tofile(out / "heads.bin")

random.seed(1)
natural = sum((load_hand(f"data/llm/{f}") for f in ("info_mark.txt", "ops_query.txt", "multi.txt")), [])
template = [r for r in read_jsonl("data/train.jsonl") if len(r["seg"]) < 2]
pick = random.sample(template, 300) + random.sample([r for r in natural if len(r["seg"]) < 2], 150) + random.sample([r for r in natural if len(r["seg"]) > 1], 150)
rows = []
for r in pick:
    row = dict(x=r["text"], s=sorted(r["seg"]))
    labels = {h: r["labels"][h] for h in HEAD_NAMES if r["labels"].get(h) is not None}
    if labels:
        row["c"] = labels
    if not r.get("no_spans") and r.get("has_title") is not False:
        row["t"] = next(([a, b] for a, b, ty in r["spans"] if ty == "TITLE"), [0, 0])
    rows.append(row)
(out / "replay.json").write_text(json.dumps(rows, ensure_ascii=False, separators=(",", ":")))
print(len(rows), "条回放样本")

# 测试用：把盲测句当成某个人的纠正，看设备上的重训程序能不能学到、会不会忘。只用于测试，不参与出厂模型的训练。
lessons = []
for r in load_hand("data/llm/blind_test.txt"):
    title = next(([a, b] for a, b, ty in r["spans"] if ty == "TITLE"), None)
    lessons.append(dict(x=r["text"], s=sorted(r["seg"]), c={h: v for h, v in r["labels"].items() if v is not None}, **({"t": title} if title else {})))
random.Random(3).shuffle(lessons)
Path("packages/intake_core/test/lessons.json").write_text(json.dumps(lessons, ensure_ascii=False, separators=(",", ":")))
