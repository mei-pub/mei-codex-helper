# -*- coding: utf-8 -*-
"""Windows 白盒「流量监测」可视化页面 (用户视角语义 + 30fps 贝塞尔粒子流画布)。"""
import time
import tkinter as tk
from ui_theme import (
    FONT_UI, FONT_UI_BOLD, FONT_SUB, FONT_MONO, FONT_MONO_SM,
    draw_rounded_rect, FlatButton,
)

CAT_STYLE = {
    'chat':   ('#818CF8', 'AI 会话'),
    'codex':  ('#38BDF8', 'Codex 编程'),
    'image':  ('#C084FC', '生图 / 媒体'),
    'remote': ('#34D399', '远程控制'),
    'retry':  ('#FBBF24', '自动自愈'),
    'tunnel': ('#94A3B8', '安全隧道'),
}

SRC_NODE_IDX = {'chat': 0, 'codex': 1, 'remote': 2}
MID_NODE_IDX = {'relay': 3, 'mitm': 4}


def _bezier(p0, p1, t):
    cx1 = p0[0] + (p1[0] - p0[0]) * 0.52
    cx2 = p1[0] - (p1[0] - p0[0]) * 0.52
    mt = 1.0 - t
    x = mt**3 * p0[0] + 3 * mt**2 * t * cx1 + 3 * mt * t**2 * cx2 + t**3 * p1[0]
    y = mt**3 * p0[1] + 3 * mt**2 * t * p0[1] + 3 * mt * t**2 * p1[1] + t**3 * p1[1]
    return x, y


class TrafficView(tk.Frame):
    def __init__(self, parent, theme, tailer, cfg_getter):
        super().__init__(parent, bg=theme['bg'])
        self.t = theme
        self.tailer = tailer
        self.cfg_getter = cfg_getter
        self.particles = []
        self.events = []
        self.remote_live = False
        self._anim_id = None
        self._poll_id = None
        self._build()
        self._start_loops()

    def _build(self):
        t = self.t
        pad = tk.Frame(self, bg=t['bg'])
        pad.pack(fill='both', expand=True, padx=22, pady=18)

        # 1. 顶部 4 格用户视角 KPI 卡片
        kpi_row = tk.Frame(pad, bg=t['bg'])
        kpi_row.pack(fill='x', pady=(0, 14))
        for i in range(4):
            kpi_row.columnconfigure(i, weight=1, uniform='kpi')

        self.kpi_vars = {}
        specs = [
            ('total', '本次护航请求', '0', '100% 就绪', t['ok']),
            ('latency', '模型 / 编码响应', '待机中', 'safari17_0', t['accent']),
            ('remote', '远程控制支撑', '待机中', '等待客户端', t['text_sec']),
            ('retry', '波动无感自愈', '0 次', '自动重试兜底', t['warn']),
        ]
        for idx, (key, title, val, sub, color) in enumerate(specs):
            card = tk.Frame(kpi_row, bg=t['border'], bd=0)
            card.grid(row=0, column=idx, sticky='nsew', padx=(0 if idx == 0 else 6, 0 if idx == 3 else 6))
            inner = tk.Frame(card, bg=t['surface'], padx=12, pady=10)
            inner.pack(fill='both', expand=True, padx=1, pady=1)
            tk.Label(inner, text=title, bg=t['surface'], fg=t['text_muted'], font=FONT_SUB).pack(anchor='w')
            row = tk.Frame(inner, bg=t['surface'])
            row.pack(fill='x', pady=(4, 0))
            v_val = tk.StringVar(value=val)
            v_sub = tk.StringVar(value=sub)
            lbl_v = tk.Label(row, textvariable=v_val, bg=t['surface'], fg=t['text'], font=('Consolas', 14, 'bold'))
            lbl_v.pack(side='left')
            lbl_s = tk.Label(row, textvariable=v_sub, bg=t['surface'], fg=color, font=FONT_SUB)
            lbl_s.pack(side='left', padx=(8, 0))
            self.kpi_vars[key] = (v_val, v_sub, lbl_s)

        # 2. 白盒动态粒子流画布卡片
        topo_outer = tk.Frame(pad, bg=t['border_strong'])
        topo_outer.pack(fill='x', pady=(0, 14))
        topo_box = tk.Frame(topo_outer, bg=t['log_bg'])
        topo_box.pack(fill='both', expand=True, padx=1, pady=1)

        header = tk.Frame(topo_box, bg='#121622', padx=14, pady=8)
        header.pack(fill='x')
        tk.Label(header, text='实时护航播报', bg='#121622', fg='#F3F4F6', font=FONT_UI_BOLD).pack(side='left')
        self.story_var = tk.StringVar(value='待机护航中 · 等待智能体发起会话、生图或远程控制连接')
        tk.Label(header, textvariable=self.story_var, bg='#121622', fg='#CBD5E1', font=FONT_UI).pack(side='left', padx=(10, 0))

        # 右侧预览按钮
        demo_bar = tk.Frame(header, bg='#121622')
        demo_bar.pack(side='right')
        for label, cat in (('会话', 'chat'), ('Codex', 'codex'), ('生图', 'image'), ('远程控制', 'remote')):
            col = CAT_STYLE[cat][0]
            FlatButton(
                demo_bar, label, lambda c=cat: self.emit_preview(c),
                bg='#1A2033', fg=col, hover_bg='#242C44', border=col,
                font=FONT_SUB, padx=8, pady=2,
            ).pack(side='left', padx=3)

        self.canvas = tk.Canvas(topo_box, height=285, bg=t['log_bg'], highlightthickness=0, bd=0)
        self.canvas.pack(fill='x', expand=False)

        # 3. 底部用户视角护航记录流
        feed_outer = tk.Frame(pad, bg=t['border'])
        feed_outer.pack(fill='both', expand=True)
        feed_box = tk.Frame(feed_outer, bg=t['surface'], padx=14, pady=10)
        feed_box.pack(fill='both', expand=True, padx=1, pady=1)

        fh = tk.Frame(feed_box, bg=t['surface'])
        fh.pack(fill='x', pady=(0, 6))
        tk.Label(fh, text='最近护航记录（用户视角）', bg=t['surface'], fg=t['text'], font=FONT_UI_BOLD).pack(side='left')
        leg = tk.Frame(fh, bg=t['surface'])
        leg.pack(side='right')
        for cat in ('chat', 'codex', 'image', 'remote', 'retry'):
            col, name = CAT_STYLE[cat]
            tk.Label(leg, text='● ' + name, bg=t['surface'], fg=col, font=FONT_SUB).pack(side='left', padx=6)

        self.feed_list = tk.Text(
            feed_box, height=7, bg=t['surface'], fg=t['text'],
            font=FONT_MONO_SM, bd=0, highlightthickness=0, state='disabled', wrap='none',
        )
        self.feed_list.pack(fill='both', expand=True)
        for cat, (col, _) in CAT_STYLE.items():
            self.feed_list.tag_configure(cat, foreground=col, font=('Microsoft YaHei UI', 8, 'bold'))
        self.feed_list.tag_configure('ts', foreground=t['text_muted'])
        self.feed_list.tag_configure('story', foreground=t['text'], font=FONT_UI)
        self.feed_list.tag_configure('detail', foreground=t['text_muted'], font=FONT_MONO_SM)

    def emit_preview(self, cat):
        now = time.monotonic()
        path = [0, 3, 5, 6]
        if cat == 'codex':
            path = [1, 3, 5, 6]
        elif cat == 'remote':
            path = [2, 4, 5, 6]
        self.particles.append({'cat': cat, 'path': path, 'born': now, 'dur': 1.85})

    def _start_loops(self):
        self._poll()
        self._animate()

    def stop(self):
        if self._anim_id:
            try:
                self.after_cancel(self._anim_id)
            except Exception:
                pass
        if self._poll_id:
            try:
                self.after_cancel(self._poll_id)
            except Exception:
                pass

    def _poll(self):
        try:
            snap = self.tailer.poll()
            stats = snap['stats']
            cfg = self.cfg_getter()
            total = stats['total']
            pct = f"{(stats['ok'] / total * 100.0):.1f}% 通畅" if total else '100% 就绪'
            self.kpi_vars['total'][0].set(str(total))
            self.kpi_vars['total'][1].set(pct)

            lat = stats['last_latency_ms']
            self.kpi_vars['latency'][0].set(f'{lat} ms' if lat is not None else '待机中')
            self.kpi_vars['latency'][1].set(cfg.get('impersonate', 'safari17_0'))

            self.remote_live = stats['remote_live']
            self.kpi_vars['remote'][0].set('已连接' if self.remote_live else '待机中')
            self.kpi_vars['remote'][1].set('WS 101 实时在线' if self.remote_live else '等待客户端')
            self.kpi_vars['remote'][2].configure(fg=self.t['ok'] if self.remote_live else self.t['text_sec'])

            self.kpi_vars['retry'][0].set(f"{stats['retries']} 次")
            self.story_var.set(stats['last_story'])

            new_events = snap['events']
            if new_events:
                now = time.monotonic()
                for idx, ev in enumerate(new_events[-6:]):
                    src = SRC_NODE_IDX.get(ev['source_node'], 0)
                    mid = MID_NODE_IDX.get(ev['mid_node'], 3)
                    self.particles.append({
                        'cat': ev['category'],
                        'path': [src, mid, 5, 6],
                        'born': now + idx * 0.14,
                        'dur': 1.9,
                    })
                for ev in new_events:
                    self.events.insert(0, ev)
                self.events = self.events[:36]
                self._render_feed()
        except Exception:
            pass
        self._poll_id = self.after(1000, self._poll)

    def _render_feed(self):
        self.feed_list.configure(state='normal')
        self.feed_list.delete('1.0', 'end')
        for ev in self.events[:14]:
            ts = ev['ts'] or '--:--:--'
            cat = ev['category']
            lbl = CAT_STYLE.get(cat, ('#94A3B8', '通道'))[1]
            self.feed_list.insert('end', f'{ts}  ', 'ts')
            self.feed_list.insert('end', f'[{lbl}]  ', cat)
            self.feed_list.insert('end', f"{ev['story']}   ", 'story')
            self.feed_list.insert('end', f"{ev['detail']}\n", 'detail')
        self.feed_list.configure(state='disabled')

    def _nodes(self, w, h):
        cfg = self.cfg_getter()
        return [
            (w * 0.13, h * 0.21, 'ChatGPT 对话与生图', '会话 · 生图 · 附件', '#818CF8'),
            (w * 0.13, h * 0.50, 'Codex 编程助手', '~/.codex 本地接入', '#38BDF8'),
            (w * 0.13, h * 0.79, '远程控制连接', '受控端实时 WS', '#34D399'),
            (w * 0.43, h * 0.34, '智能指纹中继', f":{cfg.get('relay_tls_port', 8943)} · {cfg.get('impersonate', 'safari17_0')}", '#6366F1'),
            (w * 0.43, h * 0.72, '安全隧道桥接', f":{cfg.get('connect_proxy_port', 8944)} · MITM WS", '#10B981'),
            (w * 0.70, h * 0.50, '出口代理', f"{cfg.get('proxy_socks_host', '127.0.0.1')}:{cfg.get('proxy_socks_port', 7890)}", '#F59E0B'),
            (w * 0.90, h * 0.50, 'OpenAI 云端', cfg.get('upstream_host', 'chatgpt.com'), '#38BDF8'),
        ]

    def _animate(self):
        try:
            c = self.canvas
            w = max(620, c.winfo_width())
            h = max(260, c.winfo_height())
            c.delete('all')

            # 背景微网格
            for gx in range(32, w, 40):
                c.create_line(gx, 0, gx, h, fill='#141824')
            for gy in range(24, h, 40):
                c.create_line(0, gy, w, gy, fill='#141824')

            ns = self._nodes(w, h)
            edges = ((0, 3), (1, 3), (2, 4), (3, 5), (4, 5), (5, 6))
            for a, b in edges:
                p0, p1 = (ns[a][0], ns[a][1]), (ns[b][0], ns[b][1])
                pts = []
                for step in range(17):
                    pts.extend(_bezier(p0, p1, step / 16.0))
                c.create_line(*pts, fill='#252C3F', width=2, smooth=True)

            now = time.monotonic()
            # 远程控制常驻心跳
            if self.remote_live:
                phase = (now % 2.6) / 2.6
                rc_path = (2, 4, 5, 6)
                scaled = phase * 3.0
                seg = min(int(scaled), 2)
                t = scaled - seg
                px, py = _bezier((ns[rc_path[seg]][0], ns[rc_path[seg]][1]),
                                 (ns[rc_path[seg + 1]][0], ns[rc_path[seg + 1]][1]), t)
                c.create_oval(px - 3, py - 3, px + 3, py + 3, fill='#34D399', outline='')

            # 实时粒子流
            alive = []
            for p in self.particles:
                el = now - p['born']
                if el > p['dur']:
                    continue
                alive.append(p)
                if el < 0:
                    continue
                prog = el / p['dur']
                segs = len(p['path']) - 1
                scaled = prog * segs
                seg = min(int(scaled), segs - 1)
                t = scaled - seg
                p0 = (ns[p['path'][seg]][0], ns[p['path'][seg]][1])
                p1 = (ns[p['path'][seg + 1]][0], ns[p['path'][seg + 1]][1])
                hx, hy = _bezier(p0, p1, t)
                tx, ty = _bezier(p0, p1, max(0.0, t - 0.16))
                col = CAT_STYLE.get(p['cat'], ('#818CF8', ''))[0]
                c.create_line(tx, ty, hx, hy, fill=col, width=3.2, capstyle='round')
                c.create_oval(hx - 6, hy - 6, hx + 6, hy + 6, fill='', outline=col, width=1.5)
                c.create_oval(hx - 3.2, hy - 3.2, hx + 3.2, hy + 3.2, fill='#FFFFFF', outline='')
            self.particles = alive

            # 节点卡片
            cw, ch = 138, 46
            for x, y, title, sub, col in ns:
                x1, y1, x2, y2 = x - cw / 2, y - ch / 2, x + cw / 2, y + ch / 2
                draw_rounded_rect(c, x1, y1, x2, y2, r=10, fill='#151925', outline=col, width=1.2)
                c.create_oval(x1 + 9, y1 + 12, x1 + 15, y1 + 18, fill=col, outline='')
                c.create_text(x1 + 21, y1 + 15, text=title, fill='#F3F4F6', font=('Microsoft YaHei UI', 8, 'bold'), anchor='w')
                c.create_text(x1 + 10, y1 + 33, text=sub, fill='#94A3B8', font=('Consolas', 8), anchor='w')
        except Exception:
            pass
        self._anim_id = self.after(33, self._animate)
