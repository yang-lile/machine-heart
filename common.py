"""标签空间、编码、模型结构、解码。训练、评估、导出、演示共用。"""
import json
from pathlib import Path

import torch
from torch import nn
from transformers import AutoModel

from gen_data import ACTS, CTXS, DOMAINS, ESTS, IMPS, INTENTS

BASE = "uer/chinese_roberta_L-4_H-256"
HEADS = dict(intent=len(INTENTS), act=len(ACTS), single=2, two=2, mine=2, spec=2, ctx=len(CTXS), est=len(ESTS), domain=len(DOMAINS), imp=len(IMPS))
HEAD_NAMES = list(HEADS)
ENT_TYPES = ["TIME", "PER", "LOC"]
N_TITLE, N_ENT, N_SEG = 3, 1 + 2 * len(ENT_TYPES), 2  # BIO、BIO×3 类、是否一件事的起点
MAX_LEN = 128


def read_jsonl(path):
    rows = [json.loads(x) for x in Path(path).read_text().splitlines() if x.strip()]
    for r in rows:  # 意图在数据文件里是文字，统一成编号
        if isinstance(r["labels"].get("intent"), str):
            r["labels"]["intent"] = INTENTS.index(r["labels"]["intent"])
    return rows


def _bio(offsets, spans, types):
    """按字符片段给每个 token 打 BIO 标签。特殊 token（offset 为空）记 -100。"""
    out = []
    for a, b in offsets:
        if a == b:
            out.append(-100)
            continue
        lab = 0
        for s, e, ty in spans:
            if ty in types and a < e and b > s:
                lab = 1 + 2 * types.index(ty) + (0 if a <= s else 1)
                break
        out.append(lab)
    return out


def encode(tok, row, max_len=MAX_LEN):
    enc = tok(row["text"], truncation=True, max_length=max_len, return_offsets_mapping=True)
    off = enc["offset_mapping"]
    seg_starts = set(row.get("seg") or [0])
    seg = [-100 if a == b else int(a in seg_starts) for a, b in off]
    lab = dict(row["labels"])
    if isinstance(lab.get("intent"), str):
        lab["intent"] = INTENTS.index(lab["intent"])
    row["labels"] = lab
    return dict(
        input_ids=enc["input_ids"],
        cls=[-100 if lab.get(h) is None else int(lab[h]) for h in HEAD_NAMES],
        title=[-100] * len(off) if row.get("no_spans") or row.get("has_title") is False else _bio(off, row["spans"], ["TITLE"]),
        ent=[-100] * len(off) if row.get("no_spans") or row.get("no_ent") else _bio(off, row["spans"], ENT_TYPES),
        seg=seg,
    )


def collate(batch, pad_id=0):
    n = max(len(b["input_ids"]) for b in batch)

    def pad(key, fill):
        return torch.tensor([b[key] + [fill] * (n - len(b[key])) for b in batch])

    ids = pad("input_ids", pad_id)
    return dict(input_ids=ids, attention_mask=(ids != pad_id).long(), cls=torch.tensor([b["cls"] for b in batch]),
                title=pad("title", -100), ent=pad("ent", -100), seg=pad("seg", -100))


class IntakeModel(nn.Module):
    """小编码器 + 句级分类头（取 [CLS]）+ 字级标注头。输出两个张量，方便导出 ONNX。"""

    def __init__(self, base=BASE):
        super().__init__()
        self.enc = AutoModel.from_pretrained(base, add_pooling_layer=False)
        h = self.enc.config.hidden_size
        self.drop = nn.Dropout(0.1)
        self.pool = nn.Sequential(nn.Linear(h, h), nn.Tanh())
        self.cls = nn.Linear(h, sum(HEADS.values()))
        self.tok = nn.Linear(h, N_TITLE + N_ENT + N_SEG)

    def forward(self, input_ids, attention_mask):
        h = self.drop(self.enc(input_ids=input_ids, attention_mask=attention_mask).last_hidden_state)
        return self.cls(self.drop(self.pool(h[:, 0]))), self.tok(h)


class EmbHead(nn.Module):
    """句向量头：词向量、第 2 层、最后一层拼起来，逐词过一个小网络，再按学到的权重平均成一个单位向量。由 distill_emb.py 训练。"""

    LAYERS = (0, 2, 4)
    DIM = 128

    def __init__(self, h):
        super().__init__()
        self.norm = nn.LayerNorm(h * len(self.LAYERS), elementwise_affine=False)
        self.up = nn.Linear(h * len(self.LAYERS), 256)
        self.out = nn.Linear(256, self.DIM)
        self.gate = nn.Linear(256, 1)

    def forward(self, hidden_states, attention_mask):
        x = self.norm(torch.cat([hidden_states[i] for i in self.LAYERS], -1))
        x = torch.tanh(self.up(x))
        w = (self.gate(x) + (attention_mask[..., None] - 1) * 1e4).softmax(1)
        v = (self.out(x) * w).sum(1)
        return v / (v * v).sum(-1, keepdim=True).sqrt()


class ExportModel(nn.Module):
    """导出用的外壳：在 cls、tok 之外多给三个输出。

    emb 是句向量，用来找相近的句子；pool、hid 是两组输出头的输入，设备上用它们重训输出头。
    """

    OUTPUTS = ["cls", "tok", "emb", "pool", "hid"]

    def __init__(self, model, emb):
        super().__init__()
        self.model, self.emb = model, emb

    def forward(self, input_ids, attention_mask):
        hs = self.model.enc(input_ids=input_ids, attention_mask=attention_mask, output_hidden_states=True).hidden_states
        pool = self.model.pool(hs[-1][:, 0])
        return self.model.cls(pool), self.model.tok(hs[-1]), self.emb(hs, attention_mask), pool, hs[-1]


def split_cls(logits):
    out, i = {}, 0
    for name, n in HEADS.items():
        out[name] = logits[..., i:i + n]
        i += n
    return out


def split_tok(logits):
    return logits[..., :N_TITLE], logits[..., N_TITLE:N_TITLE + N_ENT], logits[..., N_TITLE + N_ENT:]


def spans_from_bio(tags, offsets, types):
    """BIO 标签序列 → [(start, end, type)]（字符位置）。"""
    out, cur = [], None
    for t, (a, b) in zip(tags, offsets):
        if a == b:
            continue
        ty = types[(t - 1) // 2] if t > 0 else None
        begin = t > 0 and (t - 1) % 2 == 0
        if cur and (ty != cur[2] or begin):
            out.append(tuple(cur))
            cur = None
        if ty:
            if cur:
                cur[1] = b
            else:
                cur = [a, b, ty]
    if cur:
        out.append(tuple(cur))
    return out


def parse_line(line, key=None):
    """标注文件的一行 → 一条样本（格式见 data/GUIDE.md）。格式不对时抛 ValueError / KeyError。"""
    key = dict(a=("act", ACTS), c=("ctx", CTXS), d=("domain", DOMAINS), i=("imp", IMPS))
    parts = [p.strip() for p in line.split("::")]
    if parts[1] == "multi":
        text, seg = "", [0]
        for i, piece in enumerate(parts[0].split("¦")):
            if i:
                seg.append(len(text))
            text += piece
        if len(seg) < 2 or len(set(seg)) != len(seg):
            raise ValueError("multi 行至少要有一个 ¦，且不能放在开头或连着放")
        return dict(text=text, labels={h: None for h in HEAD_NAMES}, spans=[], seg=seg, multi=True, due=None, has_title=False, no_spans=True)
    if len(parts) != 4:
        raise ValueError(f"应该有 4 栏，实际 {len(parts)} 栏")
    text, head, spans_s, due = parts
    toks = head.split()
    lab = {h: None for h in HEAD_NAMES}
    lab["intent"] = INTENTS.index(toks[0])
    for kv in toks[1:]:
        k, v = kv.split("=")
        if k in key:
            lab[key[k][0]] = key[k][1].index(v)
        elif k == "e":
            lab["est"] = ESTS.index(int(v))
        else:
            lab[dict(s="single", q="two", m="mine", p="spec")[k]] = int(v)
    if lab["intent"] in (0, 5) and lab["act"] is None:
        raise ValueError("add / mark 要写 a=")
    if lab["intent"] == 0 and lab["act"] == 0 and any(lab[h] is None for h in HEAD_NAMES):
        raise ValueError("a=actionable 要写全 s q m p c e d i 八个键")
    spans = []
    for kv in filter(None, (x.strip() for x in spans_s.split(";"))):
        ty, val = kv.split("=", 1)
        if ty not in ("TITLE", "TIME", "PER", "LOC"):
            raise ValueError(f"片段类型不认识：{ty}")
        if val not in text:
            raise ValueError(f"片段不是原话的子串：{val}")
        at = text.index(val)
        spans.append([at, at + len(val), ty])
    return dict(text=text, labels=lab, spans=spans, seg=[0], multi=False, due=None if due == "-" else due,
                has_title=any(s[2] == "TITLE" for s in spans))


def load_hand(path="data/test_hand.txt"):
    """标注文件 → 与训练数据同样的结构，另带 due（期望时间）、has_title（标题是否有标注）、multi。"""
    return [parse_line(x) for x in Path(path).read_text().splitlines() if x.strip() and not x.startswith(("#", "```"))]
