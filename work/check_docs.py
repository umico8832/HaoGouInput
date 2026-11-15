#!/usr/bin/env python3
"""Check local Markdown links, document navigation and entry-page limits."""

import html
import re
import sys
from pathlib import Path
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parent.parent
ALLOWED_STATUS = {'当前版本', '进行中', '验收缺口', '待讨论', '已知限制', '下一步'}
LINK = re.compile(r'!?\[[^\]\n]*\]\(\s*(<[^>]+>|(?:[^\s()]|\([^()]*\))+)'
                  r'(?:\s+["\'][^\n]*?["\'])?\s*\)')
REFERENCE = re.compile(r'^ {0,3}\[([^\]]+)\]:\s*<?([^\s>]+)>?', re.M)


def prose(text):
    lines, fence = [], None
    for line in text.splitlines():
        marker = re.match(r'^ {0,3}(`{3,}|~{3,})(.*)$', line)
        if marker:
            run, tail = marker.groups()
            if fence is None:
                fence = run
            elif run[0] == fence[0] and len(run) >= len(fence) and not tail.strip():
                fence = None
            lines.append('')
        else:
            lines.append('' if fence else line)
    return '\n'.join(lines)


def headings(text):
    lines = prose(text).splitlines()
    for index, line in enumerate(lines):
        atx = re.match(r'^ {0,3}(#{1,6})(?:\s+|$)(.*)$', line)
        if atx:
            yield len(atx[1]), re.sub(r'\s+#+\s*$', '', atx[2]).strip()
        elif index and re.fullmatch(r' {0,3}(=+|-+)\s*', line) and lines[index - 1].strip():
            yield (1 if line.strip()[0] == '=' else 2), lines[index - 1].strip()


def anchors(text):
    used = set()
    for _, title in headings(text):
        title = re.sub(r'!?\[([^\]]+)\]\([^)]*\)', r'\1', title)
        title = re.sub(r'(?<!\w)_{1,3}(.+?)_{1,3}(?!\w)', r'\1', title)
        title = html.unescape(re.sub(r'<[^>]*>', '', title)).lower()
        base = re.sub(r'[^\w\- ]', '', title).replace(' ', '-')
        slug, suffix = base, 0
        while slug in used:
            suffix += 1
            slug = f'{base}-{suffix}'
        used.add(slug)
    return used


def links(text):
    text = prose(text)
    definitions = {re.sub(r'\s+', ' ', key).casefold(): value
                   for key, value in REFERENCE.findall(text)}
    text = REFERENCE.sub('', text)
    text = re.sub(r'(`+).*?\1', '', text)
    yield from (match[1].strip('<>') for match in LINK.finditer(text))
    for match in re.finditer(r'\[([^\]\n]+)\](?:\[([^\]\n]*)\])?(?!\()', text):
        key = re.sub(r'\s+', ' ', match[2] or match[1]).casefold()
        if key in definitions:
            yield definitions[key]
    yield from re.findall(r'(?:href|src)=["\']([^"\']+)["\']', text)


def local_target(source, value):
    value = html.unescape(value)
    url = urlsplit(value)
    if url.scheme or url.netloc or url.path.startswith('/'):
        return None
    target = (source.parent / unquote(url.path)).resolve() if url.path else source
    return target, unquote(url.fragment)


def check(root):
    errors, outgoing, cached = [], {}, {}
    files = [root / 'AGENTS.md', root / 'README.md', *sorted((root / 'docs').rglob('*.md'))]
    for source in files:
        label = source.relative_to(root).as_posix()
        if not source.is_file():
            errors.append(f'{label}: 文件不存在')
            continue
        text = source.read_text(encoding='utf-8')
        cached[source] = text
        outgoing[source] = set()
        for value in links(text):
            result = local_target(source, value)
            if result is None:
                continue
            target, fragment = result
            outgoing[source].add(target)
            if not target.is_file():
                errors.append(f'{label}: 链接文件不存在: {value}')
            elif fragment and target.suffix.lower() == '.md':
                if not target.is_relative_to(root) or 'private' in target.relative_to(root).parts:
                    errors.append(f'{label}: 锚点目标超出公开源码范围: {value}')
                else:
                    target_text = cached.setdefault(target, target.read_text(encoding='utf-8'))
                    if fragment not in anchors(target_text):
                        errors.append(f'{label}: 标题锚点不存在: {value}')
    entries = outgoing.get(root / 'AGENTS.md', set()) | outgoing.get(root / 'docs/index.md', set())
    history = outgoing.get(root / 'docs/project/history.md', set())
    for path in sorted((root / 'docs').rglob('*.md')):
        relative = path.relative_to(root / 'docs')
        if relative.parts[0] in {'releases', 'acceptance'}:
            if path not in history:
                errors.append(f'{path.relative_to(root)}: 未被 history.md 链接')
        elif relative.parts[0] not in {'archive', 'research'}:
            if path not in entries:
                errors.append(f'{path.relative_to(root)}: 未被 AGENTS.md 或 docs/index.md 一跳链接')
    for name, limit in [('AGENTS.md', 5000), ('docs/project/status.md', 4000)]:
        path = root / name
        if not path.is_file():
            errors.append(f'{name}: 文件不存在')
        elif path.stat().st_size > limit:
            errors.append(f'{name}: {path.stat().st_size} 字节，超过 {limit} 字节')
    for level, title in headings(cached.get(root / 'docs/project/status.md', '')):
        if level == 2 and title not in ALLOWED_STATUS:
            errors.append(f'docs/project/status.md: 不允许的二级标题: {title}')
    return errors


def main():
    errors = check(ROOT)
    for error in errors:
        print('ERROR: ' + error)
    print(f'文档检查失败：{len(errors)} 项问题' if errors else '文档检查通过：链接、导航、体积与状态标题均符合要求。')
    return bool(errors)


if __name__ == '__main__':
    sys.exit(main())
