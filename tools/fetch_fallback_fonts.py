#!/usr/bin/env python3
"""下载 Flutter Web 缺字兜底用的 Noto 字体分片，放到自己的服务器上（替代默认的 fonts.gstatic.com）。

Flutter Web（skwasm / CanvasKit）自己用 Skia 画字，读不到系统字体。界面字体是常用字子集，遇到子集里没有的字，
引擎会按 Unicode 分段去下载对应的 Noto 分片；默认地址 fonts.gstatic.com 在国内连不上，就会显示方框。
这里按当前 Flutter 引擎的分片清单（font_fallback_data.dart）把要用的家族下载下来，路径和引擎请求的一致，
部署时传到服务器的 fonts/ 目录，前端用 fontFallbackBaseUrl='/fonts-fallback/' 指过来。

用法：python3 tools/fetch_fallback_fonts.py [输出目录，默认 app/build/fallback-fonts]
已下载的文件会跳过；Flutter 升级后分片版本变了会下新的。
"""
import concurrent.futures as cf
import json
import pathlib
import re
import subprocess
import sys
import time
import urllib.request

# 要兜底的家族：简体中文、繁体中文 / 异体字（TC、JP 覆盖 SC 没有的扩展区汉字，如 𠮷）、emoji、符号、数学、拉丁 / 希腊 / 西里尔扩展
FAMILIES = ['Noto Sans SC', 'Noto Sans TC', 'Noto Sans JP', 'Noto Color Emoji', 'Noto Sans Symbols', 'Noto Sans Symbols 2', 'Noto Sans Math', 'Noto Sans']
BASE = 'https://fonts.gstatic.com/s/'

root = pathlib.Path(__file__).resolve().parent.parent
out = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else root / 'app/build/fallback-fonts'

info = json.loads(subprocess.run(['fvm', 'flutter', '--version', '--machine'], cwd=root / 'app', capture_output=True, text=True, check=True).stdout)
data = pathlib.Path(info['flutterRoot']) / 'bin/cache/flutter_web_sdk/lib/ui/src/engine/font_fallback_data.dart'
src = data.read_text(encoding='utf-8')
pairs = re.findall(r"'([^']+)',\s*\n\s*'([a-z0-9]+/v\d+/[^']+\.(?:woff2|ttf|otf))'", src)
paths = sorted({p for name, p in pairs if re.sub(r' \d+$', '', name) in FAMILIES})
if not paths:
    sys.exit(f'在 {data} 里没找到分片清单，引擎格式可能变了')
# 引擎启动时还会无条件加载默认字体 Roboto（也拼在 fontFallbackBaseUrl 后面，不在上面的分片清单里），一并下载
roboto = re.findall(r"fontFallbackBaseUrl\}(roboto/v\d+/[^']+\.woff2)'", (data.parent / 'canvaskit/fonts.dart').read_text(encoding='utf-8'))
if not roboto:
    sys.exit('在引擎源码里没找到 Roboto 的地址，引擎格式可能变了')
paths = sorted(set(paths) | set(roboto))


def fetch(p: str) -> int:
    dst = out / p
    if dst.exists() and dst.stat().st_size > 0:
        return dst.stat().st_size
    dst.parent.mkdir(parents=True, exist_ok=True)
    for attempt in range(4):
        try:
            with urllib.request.urlopen(BASE + p, timeout=60) as r:
                body = r.read()
            tmp = dst.with_suffix(dst.suffix + '.part')
            tmp.write_bytes(body)
            tmp.rename(dst)
            return len(body)
        except Exception as e:  # noqa: BLE001
            if attempt == 3:
                raise RuntimeError(f'{p}: {e}') from e
            time.sleep(2 * (attempt + 1))
    return 0


with cf.ThreadPoolExecutor(6) as ex:
    sizes = list(ex.map(fetch, paths))
# 清掉不在清单里的旧版本分片（Flutter 升级后）
wanted = {out / p for p in paths}
for f in out.rglob('*'):
    if f.is_file() and f not in wanted:
        f.unlink()
print(f'{len(paths)} 个分片，共 {sum(sizes) / 1048576:.1f} MB → {out}', file=sys.stderr)
