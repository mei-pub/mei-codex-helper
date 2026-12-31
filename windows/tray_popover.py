# -*- coding: utf-8 -*-
"""Windows 右下角系统托盘弹出面板 (332px 无边框浮窗, 与 macOS 菜单栏面板 1:1 对齐)。"""
import sys
import tkinter as tk
from ui_theme import (
    FONT_UI, FONT_UI_BOLD, FONT_SUB, FONT_MONO_SM,
    draw_brand_icon, FlatButton,
)

SHORT_NAMES = {
    'relay': 'Relay HTTPS',
    'relayplain': 'Relay 明文',
    'connect': 'CONNECT 代理',
    'proxy': '上游 SOCKS',
    'chatgpt': 'ChatGPT',
    'daemon': '远程控制',
}


def _work_area(root):
    """获取 Windows 屏幕可用工作区 (扣除任务栏高度), 失败时退化到屏幕尺寸。"""
    sw = root.winfo_screenwidth()
    sh = root.winfo_screenheight()
    if sys.platform == 'win32':
        try:
            import ctypes
            from ctypes import wintypes
            rect = wintypes.RECT()
            if ctypes.windll.user32.SystemParametersInfoW(0x0030, 0, ctypes.byref(rect), 0):
                return rect.left, rect.top, rect.right, rect.bottom
        except Exception:
            pass
    return 0, 0, sw, max(200, sh - 48)


class TrayPopover:
    def __init__(self, app):
        self.app = app
        self.win = None

    def toggle(self):
        if self.win is not None and self.win.winfo_exists():
            self.hide()
            return
        self.show()

    def hide(self):
        if self.win is not None:
            try:
                self.win.destroy()
            except Exception:
                pass
            self.win = None

    def show(self):
        self.hide()
        t = self.app.theme
        w_px = 336

        win = tk.Toplevel(self.app.root)
        win.overrideredirect(True)
        win.attributes('-topmost', True)
        win.configure(bg=t['border_strong'])
        self.win = win

        body = tk.Frame(win, bg=t['bg'], padx=14, pady=14)
        body.pack(fill='both', expand=True, padx=1, pady=1)

        # 头部
        hdr = tk.Frame(body, bg=t['bg'])
        hdr.pack(fill='x', pady=(0, 10))
        ic = tk.Canvas(hdr, width=32, height=32, bg=t['bg'], highlightthickness=0)
        ic.pack(side='left')
        draw_brand_icon(ic, 32)

        statuses = self.app.status or []
        ok_n = sum(1 for s in statuses if s.get('state') == 'ok')
        all_ok = bool(statuses) and ok_n == len(statuses)
        cgpt_ok = any(s.get('id') == 'chatgpt' and s.get('state') == 'ok' for s in statuses)

        titles = tk.Frame(hdr, bg=t['bg'])
        titles.pack(side='left', padx=(10, 0), fill='x', expand=True)
        tk.Label(titles, text='MeiCodexHelper', bg=t['bg'], fg=t['text'], font=FONT_UI_BOLD, anchor='w').pack(fill='x')
        sub_txt = f"全部服务正常 · {self.app.active or '默认'}" if all_ok else f"有 {len(statuses) - ok_n} 项未运行"
        tk.Label(titles, text=sub_txt, bg=t['bg'], fg=t['ok'] if all_ok else t['warn'], font=FONT_SUB, anchor='w').pack(fill='x')

        badge_bg = t['ok_soft'] if all_ok else t['warn_soft']
        badge_fg = t['ok'] if all_ok else t['warn']
        tk.Label(hdr, text=f'{ok_n}/{len(statuses)}', bg=badge_bg, fg=badge_fg,
                 font=FONT_MONO_SM, padx=8, pady=3).pack(side='right')

        # 2×3 紧凑服务状态胶囊
        grid = tk.Frame(body, bg=t['bg'])
        grid.pack(fill='x', pady=(0, 10))
        grid.columnconfigure(0, weight=1, uniform='popsvc')
        grid.columnconfigure(1, weight=1, uniform='popsvc')
        for idx, svc in enumerate(statuses):
            ok = svc.get('state') == 'ok'
            r, c = divmod(idx, 2)
            bdr = t['border'] if ok else t['err']
            cell = tk.Frame(grid, bg=bdr)
            cell.grid(row=r, column=c, sticky='ew', padx=(0 if c == 0 else 3, 3 if c == 0 else 0), pady=3)
            inner = tk.Frame(cell, bg=t['surface'], padx=9, pady=6, cursor='hand2')
            inner.pack(fill='both', expand=True, padx=1, pady=1)
            name = SHORT_NAMES.get(svc.get('id', ''), svc.get('name', ''))
            lbl = tk.Label(inner, text=name, bg=t['surface'], fg=t['text'], font=FONT_SUB, anchor='w')
            lbl.pack(side='left', fill='x', expand=True)
            dot = tk.Canvas(inner, width=8, height=8, bg=t['surface'], highlightthickness=0)
            dot.create_oval(1, 1, 7, 7, fill=t['ok'] if ok else t['err'], outline='')
            dot.pack(side='right')

            def _click_svc(_e=None, sid=svc.get('id'), is_ok=ok):
                if sid == 'chatgpt':
                    self.app.a_launch_or_restart_chatgpt()
                    self.hide()
                elif not is_ok and sid in ('relay', 'relayplain', 'connect'):
                    self.app.t_restart()
                    self.hide()

            for w in (inner, lbl, dot):
                w.bind('<Button-1>', _click_svc)

        # 主操作行: 智能启动/重启 ChatGPT + 更新护航
        cta_row = tk.Frame(body, bg=t['bg'])
        cta_row.pack(fill='x', pady=(0, 8))
        cta_row.columnconfigure(0, weight=3, uniform='cta')
        cta_row.columnconfigure(1, weight=2, uniform='cta')

        FlatButton(
            cta_row,
            '重启 ChatGPT' if cgpt_ok else '启动 ChatGPT',
            lambda: (self.app.a_launch_or_restart_chatgpt(), self.hide()),
            bg=t['accent'], fg='#FFFFFF', hover_bg=t['accent_hover'],
            font=FONT_UI_BOLD, padx=10, pady=7,
        ).grid(row=0, column=0, sticky='ew', padx=(0, 4))

        FlatButton(
            cta_row,
            '更新护航',
            lambda: (self.app.start_update_escort(), self.app.t_open('dashboard'), self.hide()),
            bg=t['cyan_soft'], fg=t['cyan'], hover_bg=t['surface_hover'], border=t['cyan'],
            font=FONT_UI_BOLD, padx=8, pady=7,
        ).grid(row=0, column=1, sticky='ew', padx=(4, 0))

        # 次级 3 按钮行
        sec_row = tk.Frame(body, bg=t['bg'])
        sec_row.pack(fill='x', pady=(0, 10))
        for i in range(3):
            sec_row.columnconfigure(i, weight=1, uniform='sec')

        for i, (txt, fn) in enumerate((
            ('重启服务', lambda: (self.app.t_restart(), self.hide())),
            ('流量监测', lambda: (self.app.t_open('traffic'), self.hide())),
            ('诊断', lambda: (self.app.t_open('dashboard'), self.app.a_doctor(), self.hide())),
        )):
            FlatButton(
                sec_row, txt, fn,
                bg=t['surface'], fg=t['text'], hover_bg=t['surface_hover'], border=t['border'],
                font=FONT_SUB, padx=6, pady=5,
            ).grid(row=0, column=i, sticky='ew', padx=(0 if i == 0 else 3, 0 if i == 2 else 3))

        # 底部分割线 + 导航链接
        tk.Frame(body, bg=t['border'], height=1).pack(fill='x', pady=(0, 8))
        foot = tk.Frame(body, bg=t['bg'])
        foot.pack(fill='x')

        def _link(parent, text, cmd, side='left', fg=None, padx=(0, 14)):
            l = tk.Label(parent, text=text, bg=t['bg'], fg=fg or t['text_sec'], font=FONT_SUB, cursor='hand2')
            l.pack(side=side, padx=padx)
            l.bind('<Button-1>', lambda e: (cmd(), self.hide()))

        _link(foot, '主窗口', lambda: self.app.t_open('dashboard'))
        _link(foot, '配置方案', lambda: self.app.t_open('settings'))
        _link(foot, '退出', self.app.t_quit, side='right', fg=t['text_muted'], padx=(0, 0))

        # 计算右下角位置并钳制在工作区内
        win.update_idletasks()
        h_px = max(280, win.winfo_reqheight())
        left, top, right, bottom = _work_area(self.app.root)
        x = max(left + 8, right - w_px - 12)
        y = max(top + 8, bottom - h_px - 10)
        win.geometry(f'{w_px}x{h_px}+{x}+{y}')
        win.lift()
        win.focus_force()
        win.bind('<FocusOut>', lambda e: self._on_focus_out())
        win.bind('<Escape>', lambda e: self.hide())

    def _on_focus_out(self):
        if self.win is None:
            return
        try:
            focused = self.win.focus_get()
            if focused is None:
                self.win.after(120, self._maybe_hide)
        except Exception:
            self.hide()

    def _maybe_hide(self):
        if self.win is None:
            return
        try:
            if self.win.focus_get() is None:
                self.hide()
        except Exception:
            self.hide()
