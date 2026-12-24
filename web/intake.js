// 录入模型的浏览器端推理：分词、解码、时间换算、分区。和 Python 版（train.predict + pipeline.py + timeparse.py）逐步对应，
// 改这里时要跑 `node check.mjs` 确认两边输出一致。本文件不依赖任何推理库：调用方传入 run(ids, mask) 即可。

const INTENTS = ["add", "done", "cancel", "reschedule", "query", "mark"];
const ACTS = ["actionable", "reference", "someday"];
const CTXS = ["无", "电脑", "电话", "外出", "家里"];
const ESTS = [2, 10, 30, 60, 120, 240];
const DOMAINS = ["work", "life"];
const IMPS = ["low", "normal", "high"];
const HEADS = [["intent", 6], ["act", 3], ["single", 2], ["two", 2], ["mine", 2], ["spec", 2], ["ctx", 5], ["est", 6], ["domain", 2], ["imp", 3]];
const N_CLS = 33, N_TITLE = 3, N_ENT = 7, N_TOK = 12;
const ENT_TYPES = ["TIME", "PER", "LOC"];
const MAX_LEN = 128, CLS_ID = 101, SEP_ID = 102, UNK_ID = 100;
const LOW_CONF = 0.6;

// ---------- 分词（BERT：汉字逐字、标点单独、其余按空白切词再做 WordPiece），位置按码点算 ----------

const isSpace = (c) => /\s/u.test(c);
const isControl = (c) => c !== "\t" && c !== "\n" && c !== "\r" && /\p{C}/u.test(c);
const isPunct = (c) => /[!-\/:-@\[-`{-~]/.test(c) || /\p{P}/u.test(c);
function isCjk(c) {
  const p = c.codePointAt(0);
  return (p >= 0x4e00 && p <= 0x9fff) || (p >= 0x3400 && p <= 0x4dbf) || (p >= 0x20000 && p <= 0x2a6df) || (p >= 0x2a700 && p <= 0x2b73f) ||
    (p >= 0x2b740 && p <= 0x2b81f) || (p >= 0x2b820 && p <= 0x2ceaf) || (p >= 0xf900 && p <= 0xfaff) || (p >= 0x2f800 && p <= 0x2fa1f);
}

export function tokenize(text, vocab) {
  const chars = Array.from(text);
  const words = []; // [起, 止)
  let start = -1;
  const flush = (i) => { if (start >= 0) { words.push([start, i]); start = -1; } };
  chars.forEach((c, i) => {
    if (c === "\0" || c === "\ufffd" || isControl(c) || isSpace(c)) flush(i);
    else if (isCjk(c) || isPunct(c)) { flush(i); words.push([i, i + 1]); }
    else if (start < 0) start = i;
  });
  flush(chars.length);
  const ids = [CLS_ID], offsets = [[0, 0]];
  for (const [a, b] of words) {
    const piece = [];
    let i = a, bad = b - a > 100;
    while (i < b && !bad) {
      let j = b, id;
      for (; j > i; j--) {
        id = vocab.get((i > a ? "##" : "") + chars.slice(i, j).join(""));
        if (id !== undefined) break;
      }
      if (j === i) bad = true;
      else { piece.push([id, i, j]); i = j; }
    }
    if (bad) { ids.push(UNK_ID); offsets.push([a, b]); }
    else for (const [id, x, y] of piece) { ids.push(id); offsets.push([x, y]); }
  }
  ids.length = Math.min(ids.length, MAX_LEN - 1);
  offsets.length = ids.length;
  ids.push(SEP_ID);
  offsets.push([0, 0]);
  return { ids, offsets, chars };
}

// ---------- 模型输出解码 ----------

function argmax(arr, from, n) {
  let best = 0;
  for (let k = 1; k < n; k++) if (arr[from + k] > arr[from + best]) best = k;
  return best;
}

function softmaxMax(arr, from, n) {
  let m = -Infinity, sum = 0;
  for (let k = 0; k < n; k++) m = Math.max(m, arr[from + k]);
  for (let k = 0; k < n; k++) sum += Math.exp(arr[from + k] - m);
  return 1 / sum;
}

function spansFromBio(tags, offsets, types) {
  const out = [];
  let cur = null;
  tags.forEach((t, i) => {
    const [a, b] = offsets[i];
    if (a === b) return;
    const ty = t > 0 ? types[(t - 1) >> 1] : null;
    const begin = t > 0 && (t - 1) % 2 === 0;
    if (cur && (ty !== cur[2] || begin)) { out.push(cur); cur = null; }
    if (ty) { if (cur) cur[1] = b; else cur = [a, b, ty]; }
  });
  if (cur) out.push(cur);
  return out;
}

async function predict(text, vocab, run) {
  const { ids, offsets, chars } = tokenize(text, vocab);
  const { cls, tok } = await run(ids);
  const labels = {}, conf = {};
  let at = 0;
  for (const [name, n] of HEADS) {
    labels[name] = argmax(cls, at, n);
    conf[name] = softmaxMax(cls, at, n);
    at += n;
  }
  const title = [], ent = [], seg = [];
  for (let i = 0; i < ids.length; i++) {
    title.push(argmax(tok, i * N_TOK, N_TITLE));
    ent.push(argmax(tok, i * N_TOK + N_TITLE, N_ENT));
    seg.push(argmax(tok, i * N_TOK + N_TITLE + N_ENT, 2));
  }
  let ts = spansFromBio(title, offsets, ["TITLE"]);
  if (ts.length > 1) ts = [[Math.min(...ts.map((s) => s[0])), Math.max(...ts.map((s) => s[1])), "TITLE"]];
  const starts = new Set([0]);
  offsets.forEach(([a, b], i) => { if (a !== b && seg[i] === 1) starts.add(a); });
  return { chars, labels, conf, spans: ts.concat(spansFromBio(ent, offsets, ENT_TYPES)), seg: [...starts].sort((x, y) => x - y) };
}

// ---------- 时间换算（规则） ----------

const DIG = { 零: 0, 一: 1, 二: 2, 两: 2, 三: 3, 四: 4, 五: 5, 六: 6, 七: 7, 八: 8, 九: 9 };
const NUM = "(\\d+|[零一二两三四五六七八九十]+)";
const WD = { 一: 0, 二: 1, 三: 2, 四: 3, 五: 4, 六: 5, 日: 6, 天: 6 };
const PM = ["下午", "晚上", "傍晚", "今晚", "明晚", "晚"];
const PART = "(上午|下午|晚上|早上|中午|傍晚|凌晨|今晚|明晚|明早|今早)";

function num(s) {
  if (/^\d+$/.test(s)) return parseInt(s, 10);
  if (s.includes("十")) {
    const k = s.indexOf("十"), a = s.slice(0, k), b = s.slice(k + 1);
    return (a ? DIG[a] : 1) * 10 + (b ? DIG[b] : 0);
  }
  let n = 0;
  for (const c of s) n = n * 10 + DIG[c];
  return n;
}

// 日期一律用「把本地年月日塞进 UTC」的 Date 表示，避免时区和夏令时干扰
const mk = (y, m, d) => new Date(Date.UTC(y, m - 1, d));
const addDays = (dt, n) => new Date(dt.getTime() + n * 86400000);
const weekday = (dt) => (dt.getUTCDay() + 6) % 7; // 周一 = 0
const iso = (dt) => dt.toISOString().slice(0, 10);
const pad = (n) => String(n).padStart(2, "0");

function safe(y, m, d) {
  const dt = mk(y, m, d);
  return dt.getUTCMonth() === m - 1 && dt.getUTCDate() === d ? dt : null;
}

function parseDate(s, today) {
  const Y = today.getUTCFullYear(), M = today.getUTCMonth() + 1, D = today.getUTCDate();
  const nextMonth = M < 12 ? [Y, M + 1] : [Y + 1, 1];
  let m = s.match(new RegExp(NUM + "\\s*[月./]\\s*" + NUM + "[号日]?"));
  if (m) {
    const mo = num(m[1]), d = num(m[2]);
    if (mo >= 1 && mo <= 12 && d >= 1 && d <= 31) return safe(mo > M || (mo === M && d >= D) ? Y : Y + 1, mo, d);
  }
  m = s.match(new RegExp("下个?月" + NUM + "[号日]"));
  if (m) return safe(nextMonth[0], nextMonth[1], num(m[1]));
  if (/下个?月初/.test(s)) return safe(nextMonth[0], nextMonth[1], 1);
  m = s.match(new RegExp(NUM + "[号日](?!后)"));
  if (m && num(m[1]) >= 1 && num(m[1]) <= 31) {
    const d = num(m[1]);
    return d >= D ? safe(Y, M, d) : safe(nextMonth[0], nextMonth[1], d);
  }
  for (const [word, off] of [["大后天", 3], ["后天", 2], ["明天", 1], ["明早", 1], ["明晚", 1], ["明儿", 1], ["今天", 0], ["今晚", 0], ["今早", 0], ["今儿", 0]]) {
    if (s.includes(word)) return addDays(today, off);
  }
  m = s.match(/(下下|下|这|本)?个?(?:周|星期|礼拜)([一二三四五六日天])/);
  if (m) {
    const w = WD[m[2]], monday = addDays(today, -weekday(today));
    if (m[1] === "这" || m[1] === "本") return addDays(monday, w);
    if (m[1] === "下") return addDays(monday, 7 + w);
    if (m[1] === "下下") return addDays(monday, 14 + w);
    return addDays(today, (((w - weekday(today)) % 7) + 7) % 7);
  }
  m = s.match(/(下|这|本)?个?周末/);
  if (m) return addDays(today, ((5 - weekday(today) + 7) % 7) + (m[1] === "下" ? 7 : 0));
  if (s.includes("月底")) return mk(Y, M + 1, 0);
  if (s.includes("年底")) return mk(Y, 12, 31);
  if (s.includes("元旦")) return mk(Y + 1, 1, 1);
  m = s.match(new RegExp(NUM + "\\s*天(?:以)?后"));
  if (m) return addDays(today, num(m[1]));
  if (s.includes("过两天")) return addDays(today, 2);
  m = s.match(new RegExp(NUM + "\\s*(?:周|个星期|星期)(?:以)?后"));
  if (m) return addDays(today, 7 * num(m[1]));
  if (/^\s*(上午|下午|晚上|早上|中午|傍晚)\s*$/.test(s)) return today;
  return null;
}

function parseClock(s) {
  const pm = s.match(new RegExp(PART));
  const part = pm ? pm[1] : "";
  let h, mi;
  let m = s.match(/(\d{1,2})[:：](\d{2})/);
  if (m) {
    h = parseInt(m[1], 10);
    mi = parseInt(m[2], 10);
  } else {
    m = s.match(new RegExp(NUM + "\\s*点\\s*(半|一刻|三刻|钟|整|" + NUM + "分?)?"));
    if (!m) return null;
    h = num(m[1]);
    const tail = m[2] || "";
    mi = tail === "半" ? 30 : tail === "一刻" ? 15 : tail === "三刻" ? 45 : tail === "" || tail === "钟" || tail === "整" ? 0 : num(tail.replace(/分+$/, ""));
    if (!part && h >= 1 && h <= 6) h += 12; // 没说上下午的「四点半」按下午算
  }
  if (PM.includes(part) && h < 12) h += 12;
  if (part === "中午" && h < 11) h += 12;
  return h > 23 || mi > 59 ? null : [h, mi];
}

// now：{y, m, d, h, mi}（本地时间）
export function parseTime(text, now) {
  const s = text.trim();
  const today = mk(now.y, now.m, now.d);
  const m = s.match(new RegExp("(半|" + NUM + ")\\s*个?\\s*(小时|分钟)(?:以)?后"));
  if (m) {
    const n = m[1] === "半" ? 0.5 : num(m[2]);
    const t = new Date(Date.UTC(now.y, now.m - 1, now.d, now.h, now.mi) + n * (m[3] === "小时" ? 3600000 : 60000));
    return `${iso(t)}T${pad(t.getUTCHours())}:${pad(t.getUTCMinutes())}`;
  }
  let d = parseDate(s, today);
  const c = parseClock(s);
  if (c) {
    if (!d) {
      d = today;
      if (c[0] < now.h || (c[0] === now.h && c[1] < now.mi)) d = addDays(d, 1);
    }
    return `${iso(d)}T${pad(c[0])}:${pad(c[1])}`;
  }
  if (!d && new RegExp(PART).test(s)) d = today;
  return d ? iso(d) : null;
}

// ---------- 五问 → 分区（按 GTD 五问的顺序） ----------

function clarify(actionable, nonActionable, single, two, mine, waitingFor, spec, due) {
  if (!actionable) return [nonActionable, [`① 不可行动 → ${nonActionable}`]];
  const trail = ["① 可行动"];
  if (!single) return ["project", [...trail, "② 一步搞不定 → 项目清单"]];
  trail.push("② 一步能搞定");
  if (two) return ["next", [...trail, "③ 2 分钟内能搞定 → 立即做"]];
  trail.push("③ 超过 2 分钟");
  if (!mine) return ["waiting", [...trail, `④ 不该我做（${waitingFor || "对方"}）→ 等待清单`]];
  trail.push("④ 我来做");
  if (spec) {
    if (due) return ["calendar", [...trail, "⑤ 有特定时间 → 日历"]];
    return ["next", [...trail, "⑤ 说有特定时间但没给出时间，先放执行清单"]];
  }
  return ["next", [...trail, "⑤ 没有特定时间 → 执行清单"]];
}

// ---------- 组装结果 ----------

const EDGE = /^(?:[\s，,。；;、！!~…]|然后|还有|另外|顺便|以及|同时|对了|完了|再(?=[^见]))+|(?:[\s，,。；;、！!~…]|然后|还有|另外|顺便|以及|同时|对了还要|对了|还要|完了|再|面完)+$/g;
const LEAD = /^(?:嗯+|那个|对了|哦对了|呃|诶|话说|帮我记一下|记一下|提醒我|记得|别忘了|待办[:：]?|todo)[\s，,：:]*/i;

function strip(s, set) {
  let a = 0, b = s.length;
  while (a < b && set.includes(s[a])) a++;
  while (b > a && set.includes(s[b - 1])) b--;
  return s.slice(a, b);
}

function titleOf(chars, spans) {
  const times = spans.filter((s) => s[2] === "TIME");
  const inTime = (i) => times.some(([x, y]) => x <= i && i < y);
  const titles = spans.filter((s) => s[2] === "TITLE");
  if (titles.length) {
    let best = titles[0];
    for (const s of titles) if (s[1] - s[0] > best[1] - best[0]) best = s;
    const t = strip(chars.slice(best[0], best[1]).filter((_, k) => !inTime(best[0] + k)).join(""), " ，,");
    if (Array.from(t).length >= 2) return t;
  }
  const rest = chars.filter((_, i) => !inTime(i)).join("");
  return strip(rest.replace(LEAD, ""), " ，,。前之") || chars.join("");
}

function itemOf(p, now) {
  const { chars, labels: lab, spans } = p;
  const text = chars.join("");
  const sorted = [...spans].sort((x, y) => x[0] - y[0] || x[1] - y[1]);
  const first = (ty) => { const s = sorted.find((x) => x[2] === ty); return s ? chars.slice(s[0], s[1]).join("") : null; };
  const intent = INTENTS[lab.intent];
  const timeText = first("TIME");
  const due = timeText ? parseTime(timeText, now) : null;
  const item = { 原话: text, 意图: intent, 标题: titleOf(chars, spans) };
  const used = ["intent"];
  if (intent === "done" || intent === "cancel") {
    item["操作"] = intent === "done" ? "找到这件事，标成完成" : "找到这件事，放进回收箱";
  } else if (intent === "reschedule") {
    Object.assign(item, { 操作: "找到这件事，改时间", 新时间: due, 时间原文: timeText });
  } else if (intent === "query") {
    item["操作"] = "这是提问，交给大模型回答";
    if (timeText) item["问的时间"] = due || timeText;
  } else {
    const act = intent === "add" ? ACTS[lab.act] : !text.includes("http") && lab.act === 1 ? "reference" : "someday";
    used.push("act");
    if (intent === "mark") {
      item["收藏"] = true;
      const m = text.match(/https?:\/\/\S+/);
      if (m) item["链接"] = m[0];
    }
    let bucket, trail;
    if (act !== "actionable") {
      [bucket, trail] = clarify(false, act, 0, 0, 1, null, 0, null);
    } else {
      const mine = !!lab.mine;
      const who = mine ? null : first("PER");
      const single = !!lab.single, two = !!(lab.single && lab.two), spec = !!lab.spec;
      used.push("single", "two", "mine", "spec", "ctx", "est", "domain");
      [bucket, trail] = clarify(true, null, single, two, mine, who, spec && mine, due);
      Object.assign(item, { 时间: mine ? due : null, 时间原文: timeText, 情境: CTXS[lab.ctx], 预估分钟: ESTS[lab.est], 领域: DOMAINS[lab.domain], 重要度: IMPS[lab.imp] });
      if (!mine) Object.assign(item, { 等谁: who || "对方", 什么时候确认: due });
      if (first("LOC")) item["地点"] = first("LOC");
    }
    Object.assign(item, { 分区: bucket, 依据: trail });
  }
  const conf = Math.min(...used.map((h) => p.conf[h]));
  item["置信度"] = Math.round(conf * 100) / 100;
  if (conf < LOW_CONF) item["提示"] = "把握不大，建议交给大模型或留在收集箱";
  for (const k of Object.keys(item)) if (item[k] === null || item[k] === undefined) delete item[k];
  return item;
}

/**
 * 一句话 → 若干条目。
 * vocab：Map<词, 编号>；run(ids: number[]) → Promise<{cls: Float32Array(33), tok: Float32Array(ids.length*12)}>；
 * now：{y, m, d, h, mi}，不传就取当前本地时间。
 */
export async function analyze(text, vocab, run, now) {
  if (!now) {
    const t = new Date();
    now = { y: t.getFullYear(), m: t.getMonth() + 1, d: t.getDate(), h: t.getHours(), mi: t.getMinutes() };
  }
  const first = await predict(text, vocab, run);
  const cuts = [...first.seg, first.chars.length];
  if (cuts.length === 2) return [itemOf(first, now)];
  const out = [];
  for (let i = 0; i + 1 < cuts.length; i++) {
    const piece = first.chars.slice(cuts[i], cuts[i + 1]).join("").replace(EDGE, "");
    if (piece) out.push(itemOf(await predict(piece, vocab, run), now));
  }
  return out;
}

/** 把 onnxruntime 的会话包成 analyze 要的 run。ort 由调用方传入（浏览器和 node 用的包不同）。 */
export function makeRunner(ort, session) {
  return async (ids) => {
    const n = ids.length;
    const feeds = {
      input_ids: new ort.Tensor("int64", BigInt64Array.from(ids, BigInt), [1, n]),
      attention_mask: new ort.Tensor("int64", new BigInt64Array(n).fill(1n), [1, n]),
    };
    const res = await session.run(feeds);
    const outs = session.outputNames.map((k) => res[k].data);
    const cls = outs.find((d) => d.length === N_CLS), tok = outs.find((d) => d !== cls);
    return { cls, tok };
  };
}
