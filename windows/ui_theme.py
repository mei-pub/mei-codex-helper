# -*- coding: utf-8 -*-
"""Windows 现代深浅色主题、高 DPI、Win11 DWM 标题栏与纯矢量图标绘制。"""
import sys
import tkinter as tk

DARK = {
    'name': 'dark',
    'bg': '#101218',
    'sidebar': '#151822',
    'surface': '#1A1E2B',
    'surface_hover': '#212636',
    'input': '#11141D',
    'border': '#252A3A',
    'border_strong': '#333A4F',
    'text': '#F3F4F6',
    'text_sec': '#9CA3AF',
    'text_muted': '#6B7280',
    'accent': '#6366F1',
    'accent_hover': '#5558E6',
    'accent_soft': '#202446',
    'cyan': '#38BDF8',
    'cyan_soft': '#12293B',
    'ok': '#10B981',
    'ok_soft': '#112B26',
    'warn': '#F59E0B',
    'warn_soft': '#2E2414',
    'err': '#EF4444',
    'err_soft': '#2E171C',
    'pink': '#C084FC',
    'log_bg': '#0A0C12',
    'log_fg': '#D1D5DB',
}

LIGHT = {
    'name': 'light',
    'bg': '#F5F7FA',
    'sidebar': '#ECEFF4',
    'surface': '#FFFFFF',
    'surface_hover': '#F8FAFC',
    'input': '#F8FAFC',
    'border': '#E2E8F0',
    'border_strong': '#CBD5E1',
    'text': '#0F172A',
    'text_sec': '#475569',
    'text_muted': '#94A3B8',
    'accent': '#4F46E5',
    'accent_hover': '#4338CA',
    'accent_soft': '#EEF2FF',
    'cyan': '#0284C7',
    'cyan_soft': '#E0F2FE',
    'ok': '#059669',
    'ok_soft': '#ECFDF5',
    'warn': '#D97706',
    'warn_soft': '#FFFBEB',
    'err': '#DC2626',
    'err_soft': '#FEF2F2',
    'pink': '#9333EA',
    'log_bg': '#0F1219',
    'log_fg': '#D1D5DB',
}

FONT_UI = ('Microsoft YaHei UI', 9)
FONT_UI_BOLD = ('Microsoft YaHei UI', 9, 'bold')
FONT_TITLE = ('Microsoft YaHei UI', 12, 'bold')
FONT_SUB = ('Microsoft YaHei UI', 8)
FONT_MONO = ('Consolas', 9)
FONT_MONO_SM = ('Consolas', 8)


def enable_dpi_awareness():
    if sys.platform != 'win32':
        return
    try:
        import ctypes
        ctypes.windll.shcore.SetProcessDpiAwareness(1)
    except Exception:
        try:
            import ctypes
            ctypes.windll.user32.SetProcessDPIAware()
        except Exception:
            pass


def apply_dwm_titlebar(window, dark=True):
    """为 Windows 10/11 原生标题栏应用深色/浅色 DWM 属性。"""
    if sys.platform != 'win32':
        return
    try:
        import ctypes
        window.update_idletasks()
        hwnd = ctypes.windll.user32.GetParent(window.winfo_id())
        val = ctypes.c_int(1 if dark else 0)
        for attr in (20, 19):  # DWMWA_USE_IMMERSIVE_DARK_MODE
            ctypes.windll.dwmapi.DwmSetWindowAttribute(
                hwnd, attr, ctypes.byref(val), ctypes.sizeof(val)
            )
    except Exception:
        pass


def draw_rounded_rect(canvas, x1, y1, x2, y2, r=10, **kwargs):
    pts = [
        x1 + r, y1, x2 - r, y1, x2, y1, x2, y1 + r,
        x2, y2 - r, x2, y2, x2 - r, y2, x1 + r, y2,
        x1, y2, x1, y2 - r, x1, y1 + r, x1, y1,
    ]
    return canvas.create_polygon(pts, smooth=True, **kwargs)


def draw_brand_icon(canvas, size=32):
    """在 Tkinter Canvas 上绘制「破云领航」品牌矢量图标。"""
    canvas.delete('all')
    k = size / 100.0
    draw_rounded_rect(canvas, 2 * k, 2 * k, 98 * k, 98 * k, r=22 * k, fill='#4F46E5', outline='#6366F1', width=1)
    # 柔光尾迹
    canvas.create_line(23 * k, 76 * k, 45 * k, 57 * k, fill='#67E8F9', width=max(1.5, 3.6 * k), capstyle='round')
    canvas.create_line(31 * k, 80 * k, 47 * k, 67 * k, fill='#A5B4FC', width=max(1.0, 2.2 * k), capstyle='round')
    # 折纸领航翼
    canvas.create_polygon(
        74 * k, 25 * k, 24 * k, 47 * k, 45 * k, 54 * k, 52 * k, 75 * k,
        fill='#F8FAFC', outline='#FFFFFF', width=1,
    )
    canvas.create_polygon(
        74 * k, 25 * k, 45 * k, 54 * k, 52 * k, 75 * k,
        fill='#C7D2FE', outline='',
    )
    # 左上青色 AI 四芒星
    canvas.create_polygon(
        32 * k, 23 * k, 34.4 * k, 29.1 * k, 40.5 * k, 31.5 * k, 34.4 * k, 33.9 * k,
        32 * k, 40 * k, 29.6 * k, 33.9 * k, 23.5 * k, 31.5 * k, 29.6 * k, 29.1 * k,
        fill='#67E8F9', outline='',
    )
    # 右下翠绿在线点
    canvas.create_oval(68.8 * k, 66.8 * k, 75.2 * k, 73.2 * k, fill='#34D399', outline='')


def make_vector_icon(parent, kind, color, bg, size=16):
    """创建 16x16 单色矢量图标 Canvas (用于侧边栏与左下角工具区, 零 emoji)。"""
    c = tk.Canvas(parent, width=size, height=size, bg=bg, highlightthickness=0, bd=0)
    k = size / 16.0
    if kind == 'dashboard':
        for x, y in ((2, 2), (9, 2), (2, 9), (9, 9)):
            c.create_rectangle(x * k, y * k, (x + 5) * k, (y + 5) * k, outline=color, width=1.4)
    elif kind == 'traffic':
        c.create_line(1.5 * k, 9 * k, 4.5 * k, 9 * k, 6.5 * k, 3.5 * k, 9.5 * k, 12.5 * k, 11.5 * k, 8 * k, 14.5 * k, 8 * k,
                      fill=color, width=1.6, capstyle='round', joinstyle='round')
    elif kind == 'logs':
        c.create_rectangle(2 * k, 2.5 * k, 14 * k, 13.5 * k, outline=color, width=1.4)
        c.create_line(4.5 * k, 6 * k, 6.8 * k, 8 * k, 4.5 * k, 10 * k, fill=color, width=1.4, capstyle='round')
        c.create_line(8.2 * k, 10 * k, 11.5 * k, 10 * k, fill=color, width=1.4, capstyle='round')
    elif kind == 'settings':
        for y, cx in ((4, 6), (8, 11), (12, 5)):
            c.create_line(2 * k, y * k, 14 * k, y * k, fill=color, width=1.4, capstyle='round')
            c.create_oval((cx - 1.7) * k, (y - 1.7) * k, (cx + 1.7) * k, (y + 1.7) * k, fill=bg, outline=color, width=1.4)
    elif kind == 'doctor':
        c.create_oval(2.5 * k, 2.5 * k, 13.5 * k, 13.5 * k, outline=color, width=1.4)
        c.create_line(8 * k, 5 * k, 8 * k, 11 * k, fill=color, width=1.5, capstyle='round')
        c.create_line(5 * k, 8 * k, 11 * k, 8 * k, fill=color, width=1.5, capstyle='round')
    elif kind == 'folder':
        c.create_polygon(
            2 * k, 4 * k, 6.5 * k, 4 * k, 8 * k, 5.8 * k, 14 * k, 5.8 * k,
            14 * k, 13 * k, 2 * k, 13 * k,
            fill='', outline=color, width=1.4, joinstyle='round',
        )
    elif kind == 'more':
        c.create_oval(2 * k, 2 * k, 14 * k, 14 * k, outline=color, width=1.3)
        for cx in (5.2, 8.0, 10.8):
            c.create_oval((cx - 0.9) * k, 7.1 * k, (cx + 0.9) * k, 8.9 * k, fill=color, outline='')
    elif kind == 'theme':
        c.create_oval(4 * k, 4 * k, 12 * k, 12 * k, outline=color, width=1.4)
        c.create_arc(4 * k, 4 * k, 12 * k, 12 * k, start=90, extent=180, fill=color, outline=color)
    return c


class FlatButton(tk.Frame):
    """现代圆感扁平按钮 (无原生 ttk 灰边, 悬停高亮, 永不换行)。"""

    def __init__(self, parent, text, command, bg, fg, hover_bg=None, border=None,
                 font=FONT_UI_BOLD, padx=12, pady=6):
        super().__init__(parent, bg=border or bg, bd=0, highlightthickness=0)
        self._bg = bg
        self._hover = hover_bg or bg
        self._cmd = command
        self.lbl = tk.Label(self, text=text, bg=bg, fg=fg, font=font, padx=padx, pady=pady, cursor='hand2')
        self.lbl.pack(fill='both', expand=True, padx=1 if border else 0, pady=1 if border else 0)
        for w in (self, self.lbl):
            w.bind('<Button-1>', lambda e: self._on_click())
            w.bind('<Enter>', lambda e: self.lbl.configure(bg=self._hover))
            w.bind('<Leave>', lambda e: self.lbl.configure(bg=self._bg))

    def _on_click(self):
        if callable(self._cmd):
            self._cmd()

    def set_text(self, text):
        self.lbl.configure(text=text)
