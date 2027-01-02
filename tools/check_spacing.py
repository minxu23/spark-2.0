#!/usr/bin/env python3
"""界面文字和生成的文字里，数字和汉字之间不加空格。

直接运行列出写回了空格的地方；加 --fix 改掉。靠文字识别的旧写法列在 KEPT 里。
引擎的提示词和输出（SparkCore/Research、各 Prompt 文件）、多行字符串和服务端代码不在检查范围。
"""
import collections
import os
import re
import sys

H='[\u4e00-\u9fff]'
ROOTS=['clients/apple/Shared/Sources','clients/apple/iOS','clients/apple/macOS/Sources','clients/web','web','server']
def files():
    for r in ROOTS:
        for root,_,fs in os.walk(r):
            if any(x in root for x in ['/.build','/build','Tests','node_modules','/vendor','katex','__pycache__','/tests']): continue
            for f in fs:
                if f.endswith(('.swift','.js','.html','.py','.mjs')) and not f.endswith('.min.js') and not f.startswith('test'):
                    yield os.path.join(root,f)
interp=r'\\\((?:[^()]|\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))*\)|\$\{(?:[^{}]|\{[^{}]*\})*\}|%d|%lld|\{[a-z_]*\}'
pat=re.compile(rf'(\d|{interp}) (?={H})|(?<={H}) (?=\d|{interp})')
import re,os,sys,collections
# 这些插入的是名称一类的文字，两侧的空格不动。其余按数字处理。
words=re.compile(r'[Nn]ame|[Tt]itle|[Mm]odel\b|[Mm]odel\)|[Mm]odel\.|[Ss]ervice|description|[Ll]abel|target|provider|[Zz]one|\bfile\b|[Ff]ileLabel|author|\bhost\b|\.host|source\)|\bsource\b(?!\.)|\.source\b|shownModel|topic|preamble|currency|\.unit\b|section|\.path\b|actor|short\(|member\b|maskedMember|\bid\b|\.prefix\(|\btex\b|joined\(|\.join\(|\.title|person\(|[Cc]hange\(|\.form\b|basis|choices|\.asOf|external|providers|ticket\.|\.digits')
it=re.compile(interp)
TAGGED=re.compile(r'(?:(?<=[\u4e00-\u9fff])(?P<before> ))?<(?P<tag>strong|b)\b[^<>]*>(?P<token>\d+|\$\{[^{}]*\})</(?P=tag)>(?:(?P<after> )(?=[\u4e00-\u9fff]))?')
skipfile=re.compile(r'Prompt|SparkCore/Research|SparkCore/Brain|Brain[A-Za-z]*Index|WindowAudit|WindowCheck|/server/|^server')


def isnum(token):
    if token[0].isdigit() or token in ('%d', '%lld'):
        return True
    return bool(re.search(r'count\b|Count\b|\.length\b|\.size\b', token)) or not words.search(token)


def interpolations(s):
    """每一处插入，嵌套在里面的也算。"""
    for start in re.finditer(r'\\\(|\$\{', s):
        depth, opener = 0, s[start.end() - 1]
        closer = ')' if opener == '(' else '}'
        for end in range(start.end() - 1, len(s)):
            depth += (s[end] == opener) - (s[end] == closer)
            if depth == 0:
                yield start.start(), end + 1, s[start.start():end + 1]
                break
    for match in re.finditer(r'%d|%lld|\{[a-z_]*\}(?!\})', s):
        if match.start() == 0 or s[match.start() - 1] != '$':
            yield match.start(), match.end(), match.group()


def convert(s):
    drop = {m.start() for m in re.finditer(r'(?<=\d) (?=[\u4e00-\u9fff])|(?<=[\u4e00-\u9fff]) (?=\d)', s)}
    for a, b, token in interpolations(s):
        if isnum(token):
            if re.match(r' [\u4e00-\u9fff]', s[b:b + 2]):
                drop.add(b)
            if a >= 2 and re.match(r'[\u4e00-\u9fff] ', s[a - 2:a]):
                drop.add(a - 1)
    # 数字包在标记里时（已选 <strong>${n}</strong> 条），标记两侧的空格也不要。
    for m in TAGGED.finditer(s):
        if isnum(m.group('token')):
            drop.update(m.start(g) for g in ('before', 'after') if m.group(g))
    return ''.join(c for i, c in enumerate(s) if i not in drop), len(drop)


def code_end(l):
    q=False;i=0
    while i<len(l)-1:
        c=l[i]
        if c=='\\': i+=2; continue
        if c in '"`': q=not q
        elif not q and c=='/' and l[i+1]=='/': return i
        i+=1
    return len(l)

# 已发出的服务端只认带空格的图片占位；另两处用来识别旧内容。
KEPT = ("覆盖首尾，限 600 字", "［图片 ", "/\\(day) 信息简报.md", "篇，每类列出最近 30 篇", r'result == "新增 \(rows.count) 篇"')


def check(fix=False):
    found = []
    for path in files():
        if skipfile.search(path):
            continue
        with open(path, encoding="utf-8") as handle:
            lines = handle.read().split("\n")
        block = False
        changed = False
        for number, line in enumerate(lines):
            quotes = line.count('"""')
            inside = block or quotes
            if quotes % 2:
                block = not block
            if inside or "=====" in line or line.lstrip().startswith(("//", "*", "/*")):
                continue
            end = code_end(line)
            # 保留的写法先换成记号，行里其余部分照常检查。
            body = line[:end]
            for index, kept in enumerate(KEPT):
                body = body.replace(kept, f"\x00{index}\x00")
            new, dropped = convert(body)
            for index, kept in enumerate(KEPT):
                new = new.replace(f"\x00{index}\x00", kept)
            if dropped:
                found.append(f"{path}:{number + 1}: {line.strip()[:120]}")
                lines[number] = new + line[end:]
                changed = True
        if fix and changed:
            with open(path, "w", encoding="utf-8") as handle:
                handle.write("\n".join(lines))
    return found


if __name__ == "__main__":
    os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    found = check(fix="--fix" in sys.argv[1:])
    print("\n".join(found) or "没有发现数字和汉字之间的空格")
    sys.exit(1 if found and "--fix" not in sys.argv[1:] else 0)
