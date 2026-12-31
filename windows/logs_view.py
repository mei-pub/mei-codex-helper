# -*- coding: utf-8 -*-
"""Windows 可视化日志分析器 (状态分布彩条 + 级别/场景筛选 + 请求/响应配对结构化视图)。"""
import re
import tkinter as tk
from ui_theme import (
    FONT_UI, FONT_UI_BOLD, FONT_SUB, FONT_MONO, FONT_MONO_SM,
    FlatButton,
)

_TS_RE = re.compile(r'^(\d{2}:\d{2}:\d{2})\s+(.*)$')
_CODE_RE = re.compile(r'->\s*(?:HTTP/\S+\s+)?(\d{3})\b')
_IMAGE_HINTS = ('/estuary/content', '/files/', '/dalle', '/images', 'oaiusercontent', 'image_gen', '.png', '.webp')


def parse_logs(source, raw_text):
    entries = []
    for raw_line in (raw_text or '').splitlines():
        s = raw_line.strip()
        if not s:
            continue
        m = _TS_RE.match(s)
        ts, body = (m.group(1), m.group(2).strip()) if m else ('', s)

        if body.startswith('resp '):
            if entries:
                resp = body[5:].strip()
                prev = entries[-1]['resp']
                entries[-1]['resp'] = (prev + '\n' + resp) if prev else resp
            continue
        if not ts and entries and entries[-1]['resp'] is not None:
            entries[-1]['resp'] += '\n' + s
            continue

        entries.append(_build_entry(len(entries), source, ts, body, s))
    return entries


def _build_entry(idx, source, ts, body, raw_line):
    low = body.lower()
    method, path = 'SYS', body
    for p in ('MITM WS ', 'MITM POST ', 'MITM GET ', 'POST ', 'GET ', 'PUT ', 'DELETE ', 'PATCH ', 'WS ', 'CONNECT '):
        if body.startswith(p):
            method = p.strip()
            rest = body[len(p):]
            path = rest.split(' ', 1)[0]
            break

    status_badge, level = 'INFO', 'ok'
    cm = _CODE_RE.search(body)
    if cm:
        code = int(cm.group(1))
        status_badge = str(code)
        level = 'error' if code >= 500 else ('warn' if code >= 400 else 'ok')
    elif '101' in body:
        status_badge, level = '101', 'ok'
    elif '重试成功' in body:
        status_badge, level = '重试', 'warn'
    elif '熔断' in body or '隧道结束' in body:
        status_badge = '熔断' if '熔断' in body else '关闭'
        level = 'warn'
    elif '失败' in body or '异常' in body:
        status_badge, level = 'ERR', 'error'
    elif '[MITM]' in body:
        status_badge, level = 'MITM', 'ok'

    if '/wham/remote/control' in low or 'WS' in method:
        scene = 'remote'
        if '101' in body:
            title = '支撑远程控制连接 · 实时隧道已建立'
        elif 'refresh' in low:
            title = '刷新远程控制受控端会话凭证'
        elif '隧道结束' in body:
            title = '远程控制隧道断开（等待自动重连）'
        else:
            title = '远程控制通道通信'
    elif any(h in low for h in _IMAGE_HINTS):
        scene = 'image'
        title = '拉取生图 / 媒体资源失败' if level == 'error' else '响应生图 / 媒体资源结果'
    elif '/codex' in low:
        scene = 'codex'
        if 'accounts/check' in low:
            title = 'Codex 账号状态探活（未携凭证 401）' if status_badge == '401' else '校验 Codex 账号与权限'
        elif 'models' in low:
            title = '拉取 Codex 可用模型列表'
        elif '重试成功' in body:
            title = 'Codex 上游波动 · 已自动无感重试'
        else:
            title = 'Codex 编程请求异常' if level == 'error' else '响应 Codex 编程模型结果'
    elif method == 'CONNECT' or source == 'tlsproxy':
        scene = 'tunnel'
        title = '建立本地安全隧道（MITM 接管）' if '[MITM]' in body else ('安全隧道连接失败' if level == 'error' else '安全隧道代理转发')
    elif '/conversation' in low or '/responses' in low or '/backend-api/' in low:
        scene = 'chat'
        title = 'AI 会话请求受阻' if level == 'error' else '接收会话请求 · 响应模型处理结果'
    else:
        scene = 'chat'
        title = 'Relay 指纹中继启动就绪' if body.startswith('relay TLS') else '本地引擎事件'

    return {
        'id': idx, 'ts': ts, 'method': method, 'path': path,
        'status': status_badge, 'level': level, 'scene': scene,
        'title': title, 'raw': raw_line, 'resp': None,
    }


class VisualLogsView(tk.Frame):
    def __init__(self, parent, theme, log_fetcher, toast_cb):
        super().__init__(parent, bg=theme['bg'])
        self.t = theme
        self.log_fetcher = log_fetcher
        self.toast = toast_cb
        self.source = 'relay'
        self.level = 'all'
        self.scene = 'all'
        self.mode = 'visual'  # visual / raw
        self.auto_var = tk.BooleanVar(value=True)
        self.query_var = tk.StringVar(value='')
        self.raw_text = ''
        self.entries = []
        self.filtered = []
        self.selected_idx = None
        self._build()

    def _build(self):
        t = self.t
        pad = tk.Frame(self, bg=t['bg'])
        pad.pack(fill='both', expand=True, padx=22, pady=18)

        # 1. 顶部工具栏
        bar = tk.Frame(pad, bg=t['bg'])
        bar.pack(fill='x', pady=(0, 10))

        self.src_btns = {}
        for label, val in (('Relay 中继', 'relay'), ('TLS 代理', 'tlsproxy')):
            b = FlatButton(bar, label, lambda v=val: self._set_source(v),
                           bg=t['surface'], fg=t['text_sec'], hover_bg=t['surface_hover'], border=t['border'],
                           font=FONT_UI, padx=10, pady=5)
            b.pack(side='left', padx=(0, 6))
            self.src_btns[val] = b

        ent = tk.Entry(bar, textvariable=self.query_var, bg=t['input'], fg=t['text'],
                       insertbackground=t['text'], relief='flat', font=FONT_UI, width=26)
        ent.pack(side='left', padx=(8, 10), ipady=4)
        self.query_var.trace_add('write', lambda *_: self._apply_filters())

        self.mode_btn = FlatButton(bar, '切换原文本', self._toggle_mode,
                                   bg=t['surface'], fg=t['text_sec'], hover_bg=t['surface_hover'], border=t['border'],
                                   font=FONT_SUB, padx=10, pady=5)
        self.mode_btn.pack(side='left', padx=(0, 10))

        tk.Checkbutton(bar, text='自动刷新', variable=self.auto_var, bg=t['bg'], fg=t['text_sec'],
                       selectcolor=t['surface'], activebackground=t['bg'], font=FONT_SUB).pack(side='left')

        FlatButton(bar, '复制筛选', self._copy_filtered,
                   bg=t['surface'], fg=t['text'], hover_bg=t['surface_hover'], border=t['border'],
                   font=FONT_SUB, padx=10, pady=5).pack(side='right')
        FlatButton(bar, '刷新', self.refresh,
                   bg=t['surface'], fg=t['text'], hover_bg=t['surface_hover'], border=t['border'],
                   font=FONT_SUB, padx=10, pady=5).pack(side='right', padx=(0, 6))

        # 2. 状态分布可视化彩条 + 级别筛选胶囊
        dist_b = tk.Frame(pad, bg=t['border'])
        dist_b.pack(fill='x', pady=(0, 8))
        dist = tk.Frame(dist_b, bg=t['surface'], padx=12, pady=9)
        dist.pack(fill='x', padx=1, pady=1)

        pill_row = tk.Frame(dist, bg=t['surface'])
        pill_row.pack(fill='x', pady=(0, 8))
        self.lvl_btns = {}
        for key, label, col in (('all', '全部', t['accent']), ('ok', '正常', t['ok']),
                                ('warn', '警告', t['warn']), ('error', '错误', t['err'])):
            b = FlatButton(pill_row, f'{label} 0', lambda k=key: self._set_level(k),
                           bg=t['bg'], fg=col, hover_bg=t['surface_hover'], border=t['border'],
                           font=FONT_SUB, padx=9, pady=3)
            b.pack(side='left', padx=(0, 6))
            self.lvl_btns[key] = (b, label, col)

        self.match_var = tk.StringVar(value='0 / 0 条')
        tk.Label(pill_row, textvariable=self.match_var, bg=t['surface'], fg=t['text_sec'], font=FONT_MONO_SM).pack(side='right')

        self.dist_canvas = tk.Canvas(dist, height=6, bg=t['bg'], highlightthickness=0, bd=0)
        self.dist_canvas.pack(fill='x')

        # 3. 场景筛选胶囊
        sc_row = tk.Frame(pad, bg=t['bg'])
        sc_row.pack(fill='x', pady=(0, 10))
        self.scene_btns = {}
        for key, label in (('all', '全部场景'), ('chat', 'AI 会话'), ('codex', 'Codex'),
                           ('remote', '远程控制'), ('image', '生图/媒体'), ('tunnel', '安全隧道')):
            b = FlatButton(sc_row, label, lambda k=key: self._set_scene(k),
                           bg=t['bg'], fg=t['text_sec'], hover_bg=t['surface_hover'], border=t['border'],
                           font=FONT_SUB, padx=9, pady=3)
            b.pack(side='left', padx=(0, 6))
            self.scene_btns[key] = b

        # 4. 可视化列表 + 底部详情预览面板
        self.visual_wrap = tk.Frame(pad, bg=t['bg'])
        self.visual_wrap.pack(fill='both', expand=True)

        list_b = tk.Frame(self.visual_wrap, bg=t['border'])
        list_b.pack(fill='both', expand=True)
        self.listbox = tk.Listbox(
            list_b, bg=t['surface'], fg=t['text'], selectbackground=t['accent_soft'],
            selectforeground=t['accent'], bd=0, highlightthickness=0, font=FONT_MONO_SM,
            activestyle='none',
        )
        self.listbox.pack(fill='both', expand=True, padx=1, pady=1)
        self.listbox.bind('<<ListboxSelect>>', lambda e: self._on_select())

        det_b = tk.Frame(self.visual_wrap, bg=t['border'])
        det_b.pack(fill='x', pady=(10, 0))
        det = tk.Frame(det_b, bg=t['log_bg'], padx=12, pady=8)
        det.pack(fill='x', padx=1, pady=1)
        tk.Label(det, text='选中记录详情（请求与响应体配对）', bg=t['log_bg'], fg='#94A3B8', font=FONT_SUB).pack(anchor='w', pady=(0, 4))
        self.detail_txt = tk.Text(det, height=5, bg=t['log_bg'], fg='#CBD5E1', font=FONT_MONO_SM,
                                  bd=0, highlightthickness=0, state='disabled', wrap='word')
        self.detail_txt.pack(fill='x')

        # 5. 原始文本视图 (隐藏备用)
        self.raw_wrap = tk.Frame(pad, bg=t['border'])
        self.raw_w = tk.Text(self.raw_wrap, bg=t['log_bg'], fg=t['log_fg'], font=FONT_MONO,
                             bd=0, highlightthickness=0, state='disabled', wrap='none', padx=12, pady=10)
        self.raw_w.pack(fill='both', expand=True, padx=1, pady=1)

        self._style_filters()

    def _set_source(self, val):
        self.source = val
        self._style_filters()
        self.refresh()

    def _set_level(self, lvl):
        self.level = lvl
        self._style_filters()
        self._apply_filters()

    def _set_scene(self, sc):
        self.scene = sc
        self._style_filters()
        self._apply_filters()

    def _toggle_mode(self):
        self.mode = 'raw' if self.mode == 'visual' else 'visual'
        self.mode_btn.set_text('切换可视化' if self.mode == 'raw' else '切换原文本')
        if self.mode == 'raw':
            self.visual_wrap.pack_forget()
            self.raw_wrap.pack(fill='both', expand=True)
        else:
            self.raw_wrap.pack_forget()
            self.visual_wrap.pack(fill='both', expand=True)

    def _style_filters(self):
        t = self.t
        for v, b in self.src_btns.items():
            act = (v == self.source)
            b._bg = t['accent_soft'] if act else t['surface']
            b.lbl.configure(bg=b._bg, fg=t['accent'] if act else t['text_sec'])
        for k, (b, _lbl, col) in self.lvl_btns.items():
            act = (k == self.level)
            b._bg = t['surface_hover'] if act else t['bg']
            b.lbl.configure(bg=b._bg, fg=col if act else t['text_sec'])
        for k, b in self.scene_btns.items():
            act = (k == self.scene)
            b._bg = t['accent_soft'] if act else t['bg']
            b.lbl.configure(bg=b._bg, fg=t['accent'] if act else t['text_sec'])

    def refresh(self):
        try:
            self.raw_text = self.log_fetcher(self.source, 350)
            self.entries = parse_logs(self.source, self.raw_text)
            self.raw_w.configure(state='normal')
            self.raw_w.delete('1.0', 'end')
            self.raw_w.insert('1.0', self.raw_text or '暂无日志')
            self.raw_w.see('end')
            self.raw_w.configure(state='disabled')
            self._apply_filters()
        except Exception:
            pass

    def _apply_filters(self):
        t = self.t
        ok_n = sum(1 for e in self.entries if e['level'] == 'ok')
        warn_n = sum(1 for e in self.entries if e['level'] == 'warn')
        err_n = sum(1 for e in self.entries if e['level'] == 'error')
        counts = {'all': len(self.entries), 'ok': ok_n, 'warn': warn_n, 'error': err_n}
        for k, (b, lbl, _col) in self.lvl_btns.items():
            b.set_text(f'{lbl} {counts[k]}')

        # 绘制比例彩条
        self.dist_canvas.delete('all')
        w = max(200, self.dist_canvas.winfo_width())
        tot = max(1, len(self.entries))
        x = 0
        for n, col in ((ok_n, t['ok']), (warn_n, t['warn']), (err_n, t['err'])):
            if n > 0:
                seg_w = max(4, int(w * n / tot))
                self.dist_canvas.create_rectangle(x, 0, x + seg_w, 6, fill=col, outline='')
                x += seg_w + 1

        q = self.query_var.get().strip().lower()
        res = []
        for e in self.entries:
            if self.level != 'all' and e['level'] != self.level:
                continue
            if self.scene != 'all' and e['scene'] != self.scene:
                continue
            if q and q not in f"{e['ts']} {e['method']} {e['path']} {e['title']} {e['raw']} {e['resp'] or ''}".lower():
                continue
            res.append(e)
        self.filtered = list(reversed(res))
        self.match_var.set(f'{len(self.filtered)} / {len(self.entries)} 条')

        self.listbox.delete(0, 'end')
        for idx, e in enumerate(self.filtered):
            resp_tag = ' [RESP]' if e['resp'] else ''
            line = f" {e['ts'] or '--:--:--'}  [{e['method']:<7}] [{e['status']:<4}]  {e['title']}  —  {e['path'][:46]}{resp_tag}"
            self.listbox.insert('end', line)
            fg = t['err'] if e['level'] == 'error' else (t['warn'] if e['level'] == 'warn' else t['ok'])
            try:
                self.listbox.itemconfig(idx, foreground=fg)
            except Exception:
                pass

    def _on_select(self):
        sel = self.listbox.curselection()
        if not sel:
            return
        e = self.filtered[sel[0]]
        self.detail_txt.configure(state='normal')
        self.detail_txt.delete('1.0', 'end')
        self.detail_txt.insert('end', f"场景：{e['title']}\n原始：{e['raw']}\n")
        if e['resp']:
            self.detail_txt.insert('end', f"响应：{e['resp']}\n")
        self.detail_txt.configure(state='disabled')

    def _copy_filtered(self):
        txt = '\n'.join(
            f"{e['raw']}\n    resp {e['resp']}" if e['resp'] else e['raw']
            for e in self.filtered
        )
        self.winfo_toplevel().clipboard_clear()
        self.winfo_toplevel().clipboard_append(txt)
        self.toast(f'已复制 {len(self.filtered)} 条筛选日志')
