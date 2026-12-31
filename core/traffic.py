# -*- coding: utf-8 -*-
"""MeiCodexHelper 流量语义解析器 (用户视角白盒监测数据源)

将 relay-access.log 与 tlsproxy.log 中的真实代理事件实时翻译为用户可感知的场景语义:
- chat:   接收会话请求 / 响应模型处理结果
- codex:  处理 Codex 编程请求 / 返回代码结果
- image:  响应生图 / 媒体资源结果
- remote: 支撑远程控制连接 (WS 隧道建立与保活)
- retry:  网络抖动自动无感重试
- tunnel: 安全隧道代理转发 (CONNECT / MITM)
"""
import os
import re

_TS_RE = re.compile(r'^(\d{2}:\d{2}:\d{2})\s+(.*)$')
_LAT_RE = re.compile(r'\[(\d+)ms\]|(\d+)ms\b')
_STATUS_RE = re.compile(r'->\s*(?:HTTP/\S+\s+)?(\d{3})\b')

_IMAGE_HINTS = (
    '/estuary/content',
    '/files/',
    '/dalle',
    '/images',
    'oaiusercontent',
    'image_gen',
    'file_img',
    '.png',
    '.webp',
    '.jpg',
)


def _extract_latency(body):
    m = _LAT_RE.search(body)
    if not m:
        return None
    val = m.group(1) or m.group(2)
    return int(val) if val else None


def _extract_status(body):
    m = _STATUS_RE.search(body)
    return int(m.group(1)) if m else None


def classify_line(source, line):
    """将单行日志解析为用户视角流量事件; 忽略启动横幅等非流量行。"""
    raw = (line or '').strip()
    if not raw:
        return None
    m = _TS_RE.match(raw)
    if m:
        ts, body = m.group(1), m.group(2).strip()
    else:
        ts, body = '', raw

    if not body or body.startswith('resp ') or body.startswith('relay TLS :') or body.startswith('tls-adaptive') or body.startswith('MITM direct'):
        return None

    low = body.lower()
    lat = _extract_latency(body)
    status = _extract_status(body)
    lat_tag = f' · {lat}ms' if lat is not None else ''

    # 1. 上游首连失败并自动重试成功
    if '重试成功' in body:
        return {
            'ts': ts,
            'category': 'retry',
            'label': '自动自愈',
            'story': '检测到上游瞬时波动，已自动重试恢复',
            'detail': body[:96],
            'source_node': 'codex' if '/codex' in low else 'chat',
            'mid_node': 'relay',
            'latency_ms': lat,
            'ok': True,
            'remote_open': False,
            'remote_close': False,
        }

    # 2. 远程控制 WS 隧道
    if '/wham/remote/control' in low or body.startswith('WS ') or body.startswith('MITM WS '):
        is_mitm = source == 'tlsproxy' or body.startswith('MITM ')
        is_open = ('101' in body) or (status == 101)
        is_close = '隧道结束' in body
        is_fail = '失败' in body
        if is_open:
            story = '支撑远程控制连接（实时隧道已建立）'
        elif is_close:
            story = '远程控制隧道已结束，等待客户端重连'
        elif is_fail:
            story = '远程控制连接建链受阻，正在重试'
        else:
            story = '支撑远程控制连接通道'
        return {
            'ts': ts,
            'category': 'remote',
            'label': '远程控制',
            'story': story + lat_tag,
            'detail': body[:96],
            'source_node': 'remote',
            'mid_node': 'mitm' if is_mitm else 'relay',
            'latency_ms': lat,
            'ok': not is_fail,
            'remote_open': is_open,
            'remote_close': is_close,
        }

    # 3. 生图 / 媒体附件结果
    if any(h in low for h in _IMAGE_HINTS):
        ok = (status is None or status < 400) and ('失败' not in body and '异常' not in body)
        story = ('响应生图 / 媒体资源结果' if ok else '拉取生图 / 媒体资源受阻') + lat_tag
        return {
            'ts': ts,
            'category': 'image',
            'label': '生图 / 媒体',
            'story': story,
            'detail': body[:96],
            'source_node': 'chat',
            'mid_node': 'mitm' if source == 'tlsproxy' else 'relay',
            'latency_ms': lat,
            'ok': ok,
            'remote_open': False,
            'remote_close': False,
        }

    # 4. Codex 编程助手请求与响应
    if '/codex' in low:
        ok = (status is None or status < 400) and ('失败' not in body and '异常' not in body)
        if 'accounts' in low:
            story = ('校验 Codex 账号与会话权限' if ok else 'Codex 账号状态校验异常') + lat_tag
        else:
            story = ('响应 Codex 模型编码处理结果' if ok else 'Codex 模型请求遇到上游异常') + lat_tag
        return {
            'ts': ts,
            'category': 'codex',
            'label': 'Codex 编程',
            'story': story,
            'detail': body[:96],
            'source_node': 'codex',
            'mid_node': 'relay',
            'latency_ms': lat,
            'ok': ok,
            'remote_open': False,
            'remote_close': False,
        }

    # 5. ChatGPT 会话请求与模型处理结果
    if '/conversation' in low or '/responses' in low or '/backend-api/' in low or body.startswith(('POST ', 'GET ', 'MITM POST ', 'MITM GET ')):
        ok = (status is None or status < 400) and ('失败' not in body and '异常' not in body)
        if '/conversation' in low or '/responses' in low:
            story = ('接收会话请求 · 响应模型处理结果' if ok else '会话请求上游响应异常') + lat_tag
        elif 'auth' in low or 'session' in low or 'me' in low:
            story = ('同步账号与会话登录状态' if ok else '账号状态同步异常') + lat_tag
        else:
            story = ('接收会话请求 · 已安全转发云端' if ok else '接口请求转发受阻') + lat_tag
        return {
            'ts': ts,
            'category': 'chat',
            'label': 'AI 会话',
            'story': story,
            'detail': body[:96],
            'source_node': 'chat',
            'mid_node': 'mitm' if source == 'tlsproxy' else 'relay',
            'latency_ms': lat,
            'ok': ok,
            'remote_open': False,
            'remote_close': False,
        }

    # 6. CONNECT 隧道代理
    if body.startswith('CONNECT '):
        ok = '失败' not in body
        is_mitm = '[MITM]' in body
        story = '建立安全隧道直连 OpenAI 服务' if (ok and is_mitm) else ('安全隧道代理转发' if ok else '安全隧道建立失败')
        return {
            'ts': ts,
            'category': 'tunnel',
            'label': '安全隧道',
            'story': story,
            'detail': body[:96],
            'source_node': 'chat',
            'mid_node': 'mitm',
            'latency_ms': lat,
            'ok': ok,
            'remote_open': False,
            'remote_close': False,
        }

    return None


class TrafficTailer:
    """增量读取 relay-access.log 与 tlsproxy.log, 返回新增用户视角事件与累计统计。"""

    def __init__(self, logs_dir, seed_bytes=16384):
        self.logs_dir = logs_dir
        self._seed_bytes = seed_bytes
        self._offsets = {}
        self.total = 0
        self.ok_count = 0
        self.retries = 0
        self.remote_live = False
        self.last_latency_ms = None
        self.last_story = '待机护航中 · 等待智能体发起会话或远程控制连接'

    def _read_new_lines(self, filename):
        path = os.path.join(self.logs_dir, filename)
        if not os.path.exists(path):
            return []
        try:
            size = os.path.getsize(path)
            off = self._offsets.get(filename)
            if off is None:
                # 首次读取只取尾部 seed_bytes, 避免历史大日志卡顿
                off = max(0, size - self._seed_bytes)
                drop_partial = off > 0
            elif size < off:
                # 日志轮转/截断: 从头重新读取
                off = 0
                drop_partial = False
            else:
                drop_partial = False

            with open(path, 'rb') as f:
                f.seek(off)
                data = f.read()
            if not data:
                self._offsets[filename] = off
                return []
            last_nl = data.rfind(b'\n')
            if last_nl == -1:
                return []
            chunk = data[:last_nl + 1]
            self._offsets[filename] = off + len(chunk)
            text = chunk.decode('utf-8', errors='replace')
            lines = text.splitlines()
            if drop_partial and lines:
                lines = lines[1:]
            return lines
        except OSError:
            return []

    def poll(self):
        new_events = []
        for source, fname in (('relay', 'relay-access.log'), ('tlsproxy', 'tlsproxy.log')):
            for line in self._read_new_lines(fname):
                ev = classify_line(source, line)
                if ev is None:
                    continue
                new_events.append(ev)
                self.total += 1
                if ev['ok']:
                    self.ok_count += 1
                if ev['category'] == 'retry':
                    self.retries += 1
                if ev['remote_open']:
                    self.remote_live = True
                elif ev['remote_close']:
                    self.remote_live = False
                if ev['latency_ms'] is not None:
                    self.last_latency_ms = ev['latency_ms']
                self.last_story = ev['story']

        return {
            'events': new_events,
            'stats': {
                'total': self.total,
                'ok': self.ok_count,
                'retries': self.retries,
                'remote_live': self.remote_live,
                'last_latency_ms': self.last_latency_ms,
                'last_story': self.last_story,
            },
        }
