"""把模型圈出来的时间片段换算成具体时间（规则，不用模型）。

parse_time("明天下午三点", now) → "2026-12-25T15:00"；只有日期就返回 "YYYY-MM-DD"；说不清的（下个月、只说「明年」、睡前）返回 None。
"""
import calendar
import re
from datetime import datetime, timedelta

_D = {c: i for i, c in enumerate("零一二三四五六七八九")}
_D["两"] = 2
NUM = r"(\d+|[零一二两三四五六七八九十]+)"
WD = {c: i for i, c in enumerate("一二三四五六日")}
WD["天"] = 6
PM = ("下午", "晚上", "傍晚", "今晚", "明晚", "晚")
PART = r"(上午|下午|晚上|早上|中午|傍晚|凌晨|今晚|明晚|明早|今早)"


def num(s):
    if s.isdigit():
        return int(s)
    if "十" in s:
        a, _, b = s.partition("十")
        return (_D[a] if a else 1) * 10 + (_D[b] if b else 0)
    n = 0
    for c in s:
        n = n * 10 + _D[c]
    return n


def _year_date(y, s):
    """已经知道是哪一年：几月几号、几月初 / 底、年初 / 底。只说了年份返回 None。"""
    m = re.search(NUM + r"\s*[月./]\s*" + NUM + r"[号日]?", s)
    if m:
        return _safe(y, num(m.group(1)), num(m.group(2)))
    m = re.search(NUM + r"\s*月(份?底)?", s)
    if m:
        mo = num(m.group(1))
        if not 1 <= mo <= 12:
            return None
        return _safe(y, mo, calendar.monthrange(y, mo)[1] if m.group(2) else 1)
    if "底" in s:
        return _safe(y, 12, 31)
    if "初" in s or "元旦" in s:
        return _safe(y, 1, 1)
    return None


def _date(s, now):
    today = now.date()
    m = re.search(r"明年|来年|后年|(20\d\d)年", s)
    if m:
        y = int(m.group(1)) if m.group(1) else today.year + (2 if m.group() == "后年" else 1)
        return _year_date(y, s[:m.start()] + s[m.end():])
    m = re.search(NUM + r"\s*月份?(初|底)", s)
    if m and 1 <= num(m.group(1)) <= 12:
        mo = num(m.group(1))
        for y in (today.year, today.year + 1):
            d = _safe(y, mo, 1 if m.group(2) == "初" else calendar.monthrange(y, mo)[1])
            if d >= today:
                return d
    m = re.search(NUM + r"\s*[月./]\s*" + NUM + r"[号日]?", s)
    if m:
        mo, d = num(m.group(1)), num(m.group(2))
        if 1 <= mo <= 12 and 1 <= d <= 31:
            y = today.year if (mo, d) >= (today.month, today.day) else today.year + 1
            return _safe(y, mo, d)
    m = re.search(r"下个?月" + NUM + r"[号日]", s)
    if m:
        y, mo = (today.year, today.month + 1) if today.month < 12 else (today.year + 1, 1)
        return _safe(y, mo, num(m.group(1)))
    if re.search(r"下个?月初", s):
        y, mo = (today.year, today.month + 1) if today.month < 12 else (today.year + 1, 1)
        return _safe(y, mo, 1)
    m = re.search(NUM + r"[号日](?!后)", s)
    if m and 1 <= num(m.group(1)) <= 31:
        d = num(m.group(1))
        if d >= today.day:
            return _safe(today.year, today.month, d)
        y, mo = (today.year, today.month + 1) if today.month < 12 else (today.year + 1, 1)
        return _safe(y, mo, d)
    for word, off in (("大后天", 3), ("后天", 2), ("明天", 1), ("明早", 1), ("明晚", 1), ("明儿", 1), ("今天", 0), ("今晚", 0), ("今早", 0), ("今儿", 0)):
        if word in s:
            return today + timedelta(days=off)
    m = re.search(r"(下下|下|这|本)?个?(?:周|星期|礼拜)([一二三四五六日天])", s)
    if m:
        pre, w = m.group(1), WD[m.group(2)]
        monday = today - timedelta(days=today.weekday())
        if pre in ("这", "本"):
            return monday + timedelta(days=w)
        if pre == "下":
            return monday + timedelta(days=7 + w)
        if pre == "下下":
            return monday + timedelta(days=14 + w)
        return today + timedelta(days=(w - today.weekday()) % 7)
    m = re.search(r"(下|这|本)?个?周末", s)
    if m:
        sat = today + timedelta(days=(5 - today.weekday()) % 7)
        return sat + timedelta(days=7 if m.group(1) == "下" else 0)
    if "月底" in s:
        return today.replace(day=calendar.monthrange(today.year, today.month)[1])
    if "年底" in s:
        return today.replace(month=12, day=31)
    if "元旦" in s:
        return today.replace(year=today.year + 1, month=1, day=1)
    m = re.search(NUM + r"\s*天(?:以)?后", s)
    if m:
        return today + timedelta(days=num(m.group(1)))
    if "过两天" in s:
        return today + timedelta(days=2)
    m = re.search(NUM + r"\s*(?:周|个星期|星期)(?:以)?后", s)
    if m:
        return today + timedelta(days=7 * num(m.group(1)))
    if re.fullmatch(r"\s*(上午|下午|晚上|早上|中午|傍晚)\s*", s):
        return today
    return None


def _safe(y, mo, d):
    try:
        return datetime(y, mo, d).date()
    except ValueError:
        return None


def _clock(s):
    m = re.search(r"(\d{1,2})[:：](\d{2})", s)
    part = re.search(PART, s)
    part = part.group(1) if part else ""
    if m:
        h, mi = int(m.group(1)), int(m.group(2))
    else:
        m = re.search(NUM + r"\s*点\s*(半|一刻|三刻|钟|整|" + NUM + r"分?)?", s)
        if not m:
            return None
        h = num(m.group(1))
        tail = m.group(2) or ""
        mi = 30 if tail == "半" else 15 if tail == "一刻" else 45 if tail == "三刻" else 0 if tail in ("", "钟", "整") else num(tail.rstrip("分"))
        if not part and 1 <= h <= 6:  # 没说上下午的「四点半」按下午算
            h += 12
    if part in PM and h < 12:
        h += 12
    if part == "中午" and h < 11:
        h += 12
    if h > 23 or mi > 59:
        return None
    return h, mi


def parse_time(s, now):
    s = s.strip()
    m = re.search(r"(半|" + NUM + r")\s*个?\s*(小时|分钟)(?:以)?后", s)
    if m:
        n = 0.5 if m.group(1) == "半" else num(m.group(2))
        t = now + (timedelta(hours=n) if m.group(3) == "小时" else timedelta(minutes=n))
        return t.strftime("%Y-%m-%dT%H:%M")
    d = _date(s, now)
    c = _clock(s)
    if c:
        if d is None:
            d = now.date()
            if (c[0], c[1]) < (now.hour, now.minute):
                d += timedelta(days=1)
        return f"{d.isoformat()}T{c[0]:02d}:{c[1]:02d}"
    if d is None and re.search(PART, s):
        d = now.date()
    return d.isoformat() if d else None
