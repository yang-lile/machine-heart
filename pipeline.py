"""端到端演示：一句话 → 拆成几件事 → 每件事的字段 → 去哪个分区。

模型只负责分类和圈片段；时间换算（timeparse.py）和分区（clarify，GTD 的五问）都是规则。
输出的每一项就是一条可以直接入库的待办（或对已有待办的操作）。

用法：python pipeline.py "明天下午三点跟张总开会，然后把周报交了"
      python pipeline.py            （不带参数：跑一组内置例句）
      加 --onnx runs/v0/model.int8.onnx 用量化后的模型
"""
import argparse
import json
import re
import time
from datetime import datetime

import torch
from transformers import AutoTokenizer

from common import ACTS, CTXS, DOMAINS, ESTS, IMPS, INTENTS, IntakeModel
from timeparse import parse_time
from train import predict

LOW_CONF = 0.6
_EDGE = re.compile(r"^(?:[\s，,。；;、！!~…]|然后|还有|另外|顺便|以及|同时|对了|完了|再(?=[^见]))+|(?:[\s，,。；;、！!~…]|然后|还有|另外|顺便|以及|同时|对了还要|对了|还要|完了|再|面完)+$")
_LEAD = re.compile(r"^(?:嗯+|那个|对了|哦对了|呃|诶|话说|帮我记一下|记一下|提醒我|记得|别忘了|待办[:：]?|todo)[\s，,：:]*", re.I)


class OnnxModel:
    """让 ONNX 模型长得和 torch 模型一样，复用同一套解码。"""

    def __init__(self, path, threads=0):
        import onnxruntime as ort
        so = ort.SessionOptions()
        if threads:
            so.intra_op_num_threads = threads
        self.sess = ort.InferenceSession(path, so, providers=["CPUExecutionProvider"])

    def eval(self):
        return self

    def __call__(self, ids, mask):
        cls, tok = self.sess.run(["cls", "tok"], {"input_ids": ids.numpy(), "attention_mask": mask.numpy()})
        return torch.from_numpy(cls), torch.from_numpy(tok)


def load(run="runs/v0", onnx=None):
    tok = AutoTokenizer.from_pretrained(run)
    if onnx:
        return OnnxModel(onnx), tok, "cpu"
    meta = json.load(open(f"{run}/meta.json"))
    model = IntakeModel(meta["base"])
    model.load_state_dict(torch.load(f"{run}/model.pt", map_location="cpu"))
    return model.eval(), tok, "cpu"


def clarify(actionable, non_actionable, single, two, mine, waiting_for, spec, due):
    """五问 → 分区。按 GTD 五问的顺序。"""
    if not actionable:
        return non_actionable, [f"① 不可行动 → {non_actionable}"]
    trail = ["① 可行动"]
    if not single:
        return "project", trail + ["② 一步搞不定 → 项目清单"]
    trail.append("② 一步能搞定")
    if two:
        return "next", trail + ["③ 2 分钟内能搞定 → 立即做"]
    trail.append("③ 超过 2 分钟")
    if not mine:
        return "waiting", trail + [f"④ 不该我做（{waiting_for or '对方'}）→ 等待清单"]
    trail.append("④ 我来做")
    if spec:
        if due:
            return "calendar", trail + ["⑤ 有特定时间 → 日历"]
        return "next", trail + ["⑤ 说有特定时间但没给出时间，先放执行清单"]
    return "next", trail + ["⑤ 没有特定时间 → 执行清单"]


def _title(text, spans):
    """标题：优先用模型圈出的片段（里面嵌着时间就挖掉）；没圈出来就用原话去掉时间和口头语。"""
    times = [(a, b) for a, b, t in spans if t == "TIME"]
    titles = [(a, b) for a, b, t in spans if t == "TITLE"]
    if titles:
        a, b = max(titles, key=lambda s: s[1] - s[0])
        chars = [c for i, c in enumerate(text[a:b], a) if not any(x <= i < y for x, y in times)]
        t = "".join(chars).strip(" ，,")
        if len(t) >= 2:
            return t
    chars = [c for i, c in enumerate(text) if not any(x <= i < y for x, y in times)]
    return _LEAD.sub("", "".join(chars)).strip(" ，,。前之") or text


_PLACE_END = "房店馆院站厅所园场室楼"
_PLACE_STOP = "去到在从回往来的了要和跟给把先再"


def _whole_place(text, spans):
    """模型有时只圈出地点的最后一个字（「健身房」的「房」），往左补成完整的词，碰到介词、标点、时间就停。"""
    out = []
    for a, b, t in spans:
        if t == "LOC" and b - a == 1 and text[a] in _PLACE_END:
            busy = {i for x, y, u in spans if u != "TITLE" and (x, y) != (a, b) for i in range(x, y)}
            while a > 0 and b - a < 5 and "\u4e00" <= text[a - 1] <= "\u9fff" and text[a - 1] not in _PLACE_STOP and a - 1 not in busy:
                a -= 1
        out.append((a, b, t))
    return out


def _item(p, now):
    text, lab, spans = p["text"], p["labels"], _whole_place(p["text"], p["spans"])
    first = lambda ty: next((text[a:b] for a, b, t in sorted(spans) if t == ty), None)
    intent = INTENTS[lab["intent"]]
    time_text = first("TIME")
    if time_text:  # 年份常被漏在片段外面，紧挨着的就并进来
        at = min(a for a, b, t in spans if t == "TIME")
        m = re.search(r"(?:20\d\d|明|来|后)年$", text[:at])
        time_text = (m.group() if m else "") + time_text
    due = parse_time(time_text, now) if time_text else None
    item = dict(原话=text, 意图=intent, 标题=_title(text, spans))
    used = ["intent"]
    if intent in ("done", "cancel"):
        item["操作"] = {"done": "找到这件事，标成完成", "cancel": "找到这件事，放进回收箱"}[intent]
    elif intent == "reschedule":
        item.update(操作="找到这件事，改时间", 新时间=due, 时间原文=time_text)
    elif intent == "query":
        item["操作"] = "这是提问，交给大模型回答"
        if time_text:
            item["问的时间"] = due or time_text
    else:
        act = ACTS[lab["act"]] if intent == "add" else ("reference" if "http" not in text and lab["act"] == 1 else "someday")
        used.append("act")
        if intent == "mark":
            item["收藏"] = True
            m = re.search(r"https?://\S+", text)
            if m:
                item["链接"] = m.group()
        if act != "actionable":
            bucket, trail = clarify(False, act, 0, 0, 1, None, 0, None)
        else:
            mine = bool(lab["mine"])
            who = None if mine else first("PER")
            single, two, spec = bool(lab["single"]), bool(lab["single"] and lab["two"]), bool(lab["spec"])
            used += ["single", "two", "mine", "spec", "ctx", "est", "domain"]
            bucket, trail = clarify(True, None, single, two, mine, who, spec and mine, due)
            item.update(时间=None if not mine else due, 时间原文=time_text, 情境=CTXS[lab["ctx"]], 预估分钟=ESTS[lab["est"]],
                        领域=DOMAINS[lab["domain"]], 重要度=IMPS[lab["imp"]])
            if not mine:
                item.update(等谁=who or "对方", 什么时候确认=due)
            if first("LOC"):
                item["地点"] = first("LOC")
        item.update(分区=bucket, 依据=trail)
    conf = min(p["conf"][h] for h in used)
    item["置信度"] = round(conf, 2)
    if conf < LOW_CONF:
        item["提示"] = "把握不大，建议交给大模型或留在收集箱"
    return {k: v for k, v in item.items() if v is not None}


def analyze(text, model, tok, dev="cpu", now=None):
    now = now or datetime.now()
    first = predict(model, tok, [text], dev)[0]
    cuts = first["seg"] + [len(text)]
    if len(cuts) == 2:
        return [_item(first, now)]
    pieces = [_EDGE.sub("", text[a:b]) for a, b in zip(cuts, cuts[1:])]
    pieces = [p for p in pieces if p]
    return [_item(p, now) for p in predict(model, tok, pieces, dev)]


EXAMPLES = [
    "明天下午三点跟张总过一下Q1预算",
    "周五前把竞品分析写完，老板催了",
    "买牛奶，取快递，给妈妈打电话",
    "设计稿已经催过小周了，她说周五给",
    "明年想把整个后台重构一遍",
    "公司wifi密码是 abcd1234",
    "以后有机会想学一下冲浪",
    "mark一下《漫长的季节》",
    "周报已经发了",
    "周会改到明天上午十点",
    "今天还有啥要做的",
    "先给李经理回邮件，再把合同发给法务，另外提醒我四点开会",
    "下周二下午四点去洗牙，然后顺便把体检报告取了，对了房租这周日之前要转给房东",
]

if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("text", nargs="*")
    ap.add_argument("--run", default="runs/v1")
    ap.add_argument("--onnx")
    a = ap.parse_args()
    model, tok, dev = load(a.run, a.onnx)
    now = datetime(2026, 12, 24, 10, 0)
    for text in a.text or EXAMPLES:
        t0 = time.perf_counter()
        items = analyze(text, model, tok, dev, now)
        ms = (time.perf_counter() - t0) * 1000
        print(f"\n▶ {text}   （{ms:.0f} ms）")
        for it in items:
            head = f"  · [{it['意图']}] {it['标题']}"
            if "分区" in it:
                head += f"  → {it['分区']}"
            print(head)
            print("    " + "  ".join(f"{k}={v}" for k, v in it.items() if k not in ("原话", "意图", "标题", "分区", "依据")))
            if "依据" in it:
                print("    " + "；".join(it["依据"]))
