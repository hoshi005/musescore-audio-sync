#!/usr/bin/env python3
"""Phase 0 スパイク用テストサーバ（使い捨て）。

- 127.0.0.1:9873 で待ち受け、全リクエストを ms 精度のタイムスタンプ付きで stdout に出力する
- /click は macOS のシステム音（Tink）を即時再生する（体感レイテンシ確認用）
- レスポンスは全エンドポイント共通の JSON
"""
import json
import subprocess
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import urlparse

PORT = 9873
CLICK_SOUND = "/System/Library/Sounds/Tink.aiff"


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        now = time.time()
        parsed = urlparse(self.path)

        if parsed.path == "/click":
            subprocess.Popen(["afplay", CLICK_SOUND])

        local = time.localtime(now)
        ms = int(now * 1000) % 1000
        print(f"[{time.strftime('%H:%M:%S', local)}.{ms:03d}] {self.path}", flush=True)

        body = json.dumps({"ok": True, "serverTimeMs": int(now * 1000), "path": parsed.path}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):  # 標準のアクセスログは抑制（print で出すため）
        pass


if __name__ == "__main__":
    print(f"spike server listening on 127.0.0.1:{PORT}", flush=True)
    HTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
