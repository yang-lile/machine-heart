# 早期实验：浏览器里直接跑模型

纯静态页面，浏览器把模型下载下来用 wasm 运行。它和 `app/` 的网页端是两回事（那边模型留在服务器上），保留在这里是因为 `intake.js` 是一份不依赖任何框架的参照实现。

```bash
npm install && node prepare.mjs            # 从 ../runs/v1 取模型和词表（要先训练并导出）
python3 -m http.server 8765                # 打开 http://localhost:8765
```

对拍：在仓库根目录 `python web/dump_ref.py`，再 `node check.mjs`。
