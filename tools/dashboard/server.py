"""Read-only Spark project dashboard. No external dependencies."""
import json
import re
import subprocess
import sys
import webbrowser
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote, urlsplit

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
DOCS = ROOT / 'docs'
PLAN = DOCS / '开发排期.md'
PORT = 18763
HOST = f'127.0.0.1:{PORT}'


def plain(value):
    return re.sub(r'\[([^\]]+)\]\([^)]+\)', r'\1', value).replace('**', '').replace('`', '').strip()


def table(text, header):
    rows = []
    for line in text.splitlines():
        if line.startswith('|'):
            cells = [plain(cell) for cell in line.strip('|').split('|')]
            if cells[:2] == header:
                rows = [cells]
            elif rows and not re.match(r'^:?-+', cells[0]):
                if len(cells) != len(rows[0]):
                    raise ValueError('排期表格列数有误')
                rows.append(cells)
        elif rows:
            break
    return rows[1:]


def parse(text):
    live = text.split('## 原任务清单与历史验收')[0]
    heading = re.search(r'^## 当前进度(.*)\n+([^\n]+)', live, re.M)
    statuses = table(live, ['阶段', '当前状态'])
    plan = table(live, ['阶段', '工作'])
    tasks = table(live, ['优先级', '任务'])
    if not (heading and statuses and plan and tasks):
        raise ValueError('未找到当前进度、正式计划或执行顺序表')
    summary = plain(heading[2])
    version = re.search(r'\b\d+\.\d+\.\d+\b', summary)
    current = re.search(r'(?:下一项|当前阶段|下一主线)[为是： ]*(\d+[A-Z]?)', summary)
    stages = []
    for number, title, goal in plan:
        match = None
        for key, status, detail in statuses:
            bounds = re.match(r'(\d+)(?:[–—至-](\d+))?', key)
            if bounds and int(bounds[1]) <= int(number) <= int(bounds[2] or bounds[1]):
                match = status, detail
                break
        stages.append([number, title, goal, *(match or ('未标注', ''))])
    return dict(date=heading[1].strip(' ·'), summary=summary, version=version[0] if version else '',
                current=current[1] if current else '', stages=stages, tasks=tasks,
                mobile=table(live, ['阶段', '交付与验收']))


def git(*args):
    return subprocess.check_output(['git', '--no-optional-locks', *args], cwd=ROOT,
                                   stderr=subprocess.DEVNULL, timeout=6).decode(errors='replace')


def repo():
    try:
        lines = git('status', '--porcelain=v1', '-z', '--untracked-files=normal').split('\0')
        tracked = untracked = 0
        records = iter(lines)
        for entry in records:
            if not entry:
                continue
            if entry.startswith('??'):
                untracked += 1
            else:
                tracked += 1
                if set(entry[:2]) & set('RC'):
                    next(records, None)
        return dict(branch=git('rev-parse', '--abbrev-ref', 'HEAD').strip(),
                    commit=git('log', '-1', '--format=%h%n%cs%n%s').strip().split('\n'),
                    tracked=tracked, untracked=untracked)
    except (OSError, subprocess.SubprocessError):
        return None


def files():
    return {p.name: p for p in DOCS.rglob('*.md') if p.is_file() and not p.is_symlink()}


def snapshot():
    docs = sorted(files().values(), key=lambda p: p.stat().st_mtime, reverse=True)
    data = parse(files()[PLAN.name].read_text(encoding='utf8'))
    data['docs'] = [[p.name, datetime.fromtimestamp(p.stat().st_mtime).strftime('%Y-%m-%d %H:%M')] for p in docs]
    data.update(repo=repo(), refreshed=datetime.now().strftime('%Y-%m-%d %H:%M:%S'))
    return data


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.headers.get('Host') != HOST or self.headers.get('Sec-Fetch-Site') == 'cross-site':
            return self.send_error(403)
        path = unquote(urlsplit(self.path).path)
        try:
            if path == '/':
                kind, body = 'text/html', (HERE / 'index.html').read_bytes()
            elif path == '/progress':
                kind, body = 'application/json', json.dumps(snapshot()).encode()
            elif path == '/spark.svg':
                kind, body = 'image/svg+xml', (ROOT / 'design/system/icons/spark.svg').read_bytes()
            elif path.startswith('/docs/') and path[6:] in files():
                kind, body = 'text/plain', files()[path[6:]].read_bytes()
            else:
                return self.send_error(404)
        except (KeyError, ValueError, OSError):
            return self.send_error(503)
        self.send_response(200)
        self.send_header('Content-Type', kind + '; charset=utf-8')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Content-Security-Policy', "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; frame-ancestors 'none'")
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == '__main__':
    url = 'http://' + HOST + '/'
    try:
        server = ThreadingHTTPServer(('127.0.0.1', PORT), Handler)
    except OSError:
        import urllib.request
        try:
            with urllib.request.urlopen(url + 'progress', timeout=8) as response:
                if not {'stages', 'refreshed', 'tasks'} <= json.load(response).keys():
                    raise ValueError()
        except Exception:
            sys.exit('端口 18763 不可用，请检查占用情况。')
        webbrowser.open(url)
        sys.exit()
    print(url, '按 Control+C 停止', flush=True)
    if '--no-open' not in sys.argv:
        webbrowser.open(url)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        server.server_close()
