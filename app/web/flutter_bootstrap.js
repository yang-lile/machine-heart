{{flutter_js}}
{{flutter_build_config}}

// 网页自己画字，读不到系统字体；没有的字按需下载 Noto 字体分片。默认从 fonts.gstatic.com 下载，
// 国内连不上会显示方框，所以改成从自己的服务器取（见 tools/fetch_fallback_fonts.py）。
_flutter.loader.load({
  config: {
    fontFallbackBaseUrl: '/fonts-fallback/',
  },
});
