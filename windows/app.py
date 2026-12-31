# -*- coding: utf-8 -*-
r"""MeiCodexHelper Windows 单文件主程序 (现代深浅色 GUI + 托盘浮窗 + 白盒流量监测 + 全部内核服务同进程)

形态: 一个 exe 携带一切 ——
  定制深浅色主窗口 (1080x700) + 右下角无边框托盘弹出面板 + Relay/tlsproxy 线程内嵌运行
  + 内置安装器(证书信任/自启动注册表/~.codex 接入) + 看门狗定时器 + ChatGPT 更新护航。
运行目录: 引导器自解压到 %LOCALAPPDATA%\MeiCodexHelper\runtime (build.py RUNTIME_TMPDIR),
退出自动清除 —— 运行期强依赖的文件不放 %TEMP% (长驻期间会被清理工具扫空)。
"""
import json
import os
import re
import socket
import subprocess
import sys
import threading
import time
import tkinter as tk
from tkinter import ttk, messagebox, filedialog
import tkinter.simpledialog as sd

IS_FROZEN = getattr(sys, 'frozen', False)


def _core_dir():
    if IS_FROZEN:
        return os.path.join(sys._MEIPASS, 'core')
    return os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'core')


def _asset(rel):
    if IS_FROZEN:
        return os.path.join(sys._MEIPASS, 'assets', rel)
    return os.path.join(os.path.dirname(os.path.abspath(__file__)), 'assets', rel)


sys.path.insert(0, _core_dir())
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import paths              # noqa: E402
import certs as certs_mod  # noqa: E402
import engine_core as ec  # noqa: E402
import traffic as traffic_mod  # noqa: E402
from ui_theme import (    # noqa: E402
    DARK, LIGHT, FONT_UI, FONT_UI_BOLD, FONT_TITLE, FONT_SUB, FONT_MONO, FONT_MONO_SM,
    enable_dpi_awareness, apply_dwm_titlebar, draw_brand_icon, make_vector_icon, FlatButton,
)
from traffic_view import TrafficView  # noqa: E402
from tray_popover import TrayPopover  # noqa: E402
from logs_view import VisualLogsView  # noqa: E402

FIELDS = [
    ('proxy_socks_host', '上游 SOCKS 主机', 'str'),
    ('proxy_socks_port', '上游 SOCKS 端口', 'int'),
    ('relay_tls_port', '中继 HTTPS 端口', 'int'),
    ('relay_plain_port', '中继明文端口', 'int'),
    ('connect_proxy_port', 'CONNECT 代理端口', 'int'),
    ('upstream_host', '上游域名', 'str'),
]
IMPERSONATES = ['safari17_0', 'safari18_0', 'edge101']
CA_CN = 'MeiCodexHelper Local CA'
CREATE_NO_WINDOW = 0x08000000 if sys.platform == 'win32' else 0

SVC_META = {
    'relay':      ('Relay 中继 · HTTPS', 'TLS 指纹伪装主通道', True),
    'relayplain': ('Relay 中继 · 明文', '本地明文回环监听', True),
    'connect':    ('CONNECT 代理', 'HTTPS / WS 隧道桥接', True),
    'proxy':      ('上游 SOCKS 代理', '外部 Clash / Surge 出口', False),
    'chatgpt':    ('ChatGPT 桌面端', '增强参数注入状态', False),
    'daemon':     ('远程控制通道', '受控端长连接守护', False),
}


# ============================================================ 服务宿主 (线程)

class ServiceHost:
    """同进程托管 relay + tlsproxy; 支持启停与线程死亡自愈。"""

    def __init__(self):
        import relay  # noqa: F401 预热
        import tlsproxy  # noqa: F401
        self.relay_mod = None
        self.proxy_mod = None
        self.relay_srvs = None
        self.proxy_sock = None
        self._lock = threading.Lock()

    def _load(self):
        import importlib
        self.relay_mod = importlib.import_module('relay')
        self.proxy_mod = importlib.import_module('tlsproxy')

    def start(self):
        with self._lock:
            self._load()
            self.relay_srvs = self.relay_mod.start_servers()
            threading.Thread(target=self.relay_srvs[0].serve_forever, daemon=True).start()
            threading.Thread(target=self.relay_srvs[1].serve_forever, daemon=True).start()
            self.proxy_sock = self.proxy_mod.start_listener()
            threading.Thread(target=self.proxy_mod.accept_loop, args=(self.proxy_sock,), daemon=True).start()

    def stop(self):
        with self._lock:
            if self.relay_srvs:
                for s in self.relay_srvs:
                    try:
                        s.shutdown(); s.server_close()
                    except Exception:
                        pass
                self.relay_srvs = None
            if self.proxy_sock:
                try:
                    self.proxy_sock.close()
                except Exception:
                    pass
                self.proxy_sock = None

    def heal_if_dead(self, status=None):
        try:
            if status is None:
                status = ec.collect_status()
            ok = {s['id']: s['state'] == 'ok' for s in status}
            if not ok.get('relay') or not ok.get('connect'):
                self.stop(); time.sleep(0.5); self.start()
        except Exception:
            pass

    def restart_with_new_config(self):
        self.stop()
        sys.modules.pop('relay', None)
        sys.modules.pop('tlsproxy', None)
        sys.modules.pop('paths', None)
        sys.path.insert(0, _core_dir())
        import paths as _p
        globals()['paths'] = _p
        ec.paths = _p
        time.sleep(0.5)
        self.start()


# ============================================================ 安装器 (纯 Python)

class Installer:
    @staticmethod
    def ensure_dirs():
        for d in (paths.AS_DIR, paths.LOGS_DIR, paths.CERTS_DIR, paths.PROFILES_DIR):
            os.makedirs(d, exist_ok=True)

    @staticmethod
    def ensure_config():
        if not os.path.exists(paths.CFG_PATH):
            with open(paths.CFG_PATH, 'w', encoding='utf-8') as f:
                json.dump(paths.DEFAULT_CONFIG, f, ensure_ascii=False, indent=2)
            return True
        return False

    @staticmethod
    def ensure_certs():
        if not os.path.exists(os.path.join(paths.CERTS_DIR, 'ca.pem')):
            certs_mod.gen()

    @staticmethod
    def trust_ca():
        ca = os.path.join(paths.CERTS_DIR, 'ca.pem')
        if not os.path.exists(ca):
            return False
        r = subprocess.run(['certutil', '-user', '-addstore', 'Root', ca],
                           capture_output=True, creationflags=CREATE_NO_WINDOW)
        return r.returncode == 0

    @staticmethod
    def patch_codex():
        ct = os.path.join(paths.codex_home(), 'config.toml')
        if not os.path.isdir(paths.codex_home()):
            return '未找到 ~/.codex (请先安装 ChatGPT 桌面端)'
        cfg = paths.load_config()
        tls_port = cfg['relay_tls_port']
        raw = open(ct, encoding='utf-8', errors='replace').read() if os.path.exists(ct) else ''
        if os.path.exists(ct):
            import shutil
            shutil.copy2(ct, ct + '.bak-cnhelper')
        if re.search(r'(?m)^chatgpt_base_url', raw):
            raw = re.sub(r'(?m)^chatgpt_base_url\s*=.*$',
                         f'chatgpt_base_url = "https://127.0.0.1:{tls_port}"', raw)
        else:
            raw = f'chatgpt_base_url = "https://127.0.0.1:{tls_port}"\n\n' + raw
        with open(ct, 'w', encoding='utf-8', newline='') as f:
            f.write(raw)
        cp = f"http://127.0.0.1:{cfg['connect_proxy_port']}"
        socks = f"socks5://{cfg['proxy_socks_host']}:{cfg['proxy_socks_port']}"
        ca_abs = os.path.join(paths.CERTS_DIR, 'ca.pem').replace('\\', '/')
        envf = os.path.join(paths.codex_home(), '.env')
        if os.path.exists(envf):
            import shutil
            shutil.copy2(envf, envf + '.bak-cnhelper')
        with open(envf, 'w', encoding='ascii', newline='') as f:
            f.write(
                f'# Managed by MeiCodexHelper\n'
                f'HTTP_PROXY={cp}\nHTTPS_PROXY={cp}\nALL_PROXY={socks}\n'
                f'WS_PROXY={cp}\nWSS_PROXY={cp}\nNO_PROXY=localhost,127.0.0.1,::1\n'
                f'CODEX_HTTP_PROXY={cp}\nCODEX_ALL_PROXY={cp}\n'
                f'CODEX_NO_PROXY=localhost,127.0.0.1,::1\n'
                f'SSL_CERT_FILE={ca_abs}\nCODEX_CA_CERTIFICATE={ca_abs}\n'
            )
        return 'codex 已接入'

    @staticmethod
    def set_autostart():
        try:
            import winreg
            key = winreg.OpenKey(winreg.HKEY_CURRENT_USER,
                                 r'Software\Microsoft\Windows\CurrentVersion\Run',
                                 0, winreg.KEY_SET_VALUE)
            winreg.SetValueEx(key, 'MeiCodexHelper', 0, winreg.REG_SZ, f'"{sys.executable}"')
            winreg.CloseKey(key)
            return True
        except Exception:
            return False

    @staticmethod
    def remove_autostart():
        try:
            import winreg
            key = winreg.OpenKey(winreg.HKEY_CURRENT_USER,
                                 r'Software\Microsoft\Windows\CurrentVersion\Run',
                                 0, winreg.KEY_SET_VALUE)
            winreg.DeleteValue(key, 'MeiCodexHelper')
            winreg.CloseKey(key)
        except Exception:
            pass

    @classmethod
    def install(cls):
        cls.ensure_dirs()
        cls.ensure_config()
        cls.ensure_certs()
        trusted = cls.trust_ca()
        codex_msg = cls.patch_codex()
        auto = cls.set_autostart()
        return f'证书信任: {"OK" if trusted else "失败"}\n{codex_msg}\n开机自启: {"OK" if auto else "失败"}'

    @classmethod
    def uninstall(cls):
        cls.remove_autostart()
        clean_stale_runtime()
        subprocess.run(['certutil', '-user', '-delstore', 'Root', CA_CN],
                       capture_output=True, creationflags=CREATE_NO_WINDOW)
        ct = os.path.join(paths.codex_home(), 'config.toml')
        if os.path.exists(ct):
            raw = open(ct, encoding='utf-8', errors='replace').read()
            raw = '\n'.join(l for l in raw.splitlines() if not l.startswith('chatgpt_base_url'))
            with open(ct, 'w', encoding='utf-8', newline='') as f:
                f.write(raw)
        envf = os.path.join(paths.codex_home(), '.env')
        if os.path.exists(envf + '.bak-cnhelper'):
            import shutil
            shutil.copy2(envf + '.bak-cnhelper', envf)
        return '已卸载 (还原 .codex 配置/移除自启/移除证书信任; 数据目录保留)'


# ============================================================ ChatGPT 启动 / 真正重启 / 注入检测

def find_chatgpt():
    cfg = paths.load_config()
    p = cfg.get('chatgpt_path', '')
    if p and os.path.exists(p):
        return p
    cands = [
        os.path.join(os.environ.get('LOCALAPPDATA', ''), 'Programs', 'ChatGPT', 'ChatGPT.exe'),
        os.path.join(os.environ.get('LOCALAPPDATA', ''), 'ChatGPT', 'ChatGPT.exe'),
        r'C:\Program Files\ChatGPT\ChatGPT.exe',
        r'C:\Program Files (x86)\ChatGPT\ChatGPT.exe',
    ]
    for c in cands:
        if c and os.path.exists(c):
            return c
    return None


def _spawn_chatgpt_enhanced(exe, cfg):
    cp = f"http://127.0.0.1:{cfg['connect_proxy_port']}"
    socks = f"socks5://{cfg['proxy_socks_host']}:{cfg['proxy_socks_port']}"
    ca = os.path.join(paths.CERTS_DIR, 'ca.pem')
    env = dict(os.environ)
    env.update({
        'HTTPS_PROXY': cp, 'https_proxy': cp, 'ALL_PROXY': socks,
        'NO_PROXY': 'localhost,127.0.0.1,::1',
        'NODE_USE_ENV_PROXY': '1',
        'SSL_CERT_FILE': ca, 'CODEX_CA_CERTIFICATE': ca, 'NODE_EXTRA_CA_CERTS': ca,
        'WS_PROXY': cp, 'WSS_PROXY': cp,
    })
    subprocess.Popen([exe, f'--proxy-server={socks}'], env=env)


def launch_chatgpt():
    cfg = paths.load_config()
    configured = cfg.get('chatgpt_path', '')
    if configured and not os.path.exists(configured):
        return f'配置的 ChatGPT 路径不存在: {configured}'
    exe = find_chatgpt()
    if not exe:
        return '未找到 ChatGPT.exe'
    if ec._proc_running(os.path.basename(exe)):
        return restart_chatgpt()
    _spawn_chatgpt_enhanced(exe, cfg)
    return 'ChatGPT 已带增强参数冷启动'


def restart_chatgpt():
    """优雅退出运行中的 ChatGPT (超时强杀), 再带增强参数冷启动。"""
    cfg = paths.load_config()
    configured = cfg.get('chatgpt_path', '')
    if configured and not os.path.exists(configured):
        return f'配置的 ChatGPT 路径不存在: {configured}'
    exe = find_chatgpt()
    if not exe:
        return '未找到 ChatGPT.exe'
    img = os.path.basename(exe)
    if ec._proc_running(img):
        subprocess.run(['taskkill', '/IM', img, '/T'], capture_output=True, creationflags=CREATE_NO_WINDOW)
        for _ in range(10):
            if not ec._proc_running(img):
                break
            time.sleep(0.5)
        if ec._proc_running(img):
            subprocess.run(['taskkill', '/IM', img, '/T', '/F'], capture_output=True, creationflags=CREATE_NO_WINDOW)
            time.sleep(0.6)
    _spawn_chatgpt_enhanced(exe, cfg)
    return 'ChatGPT 已重启并重新注入增强参数'


def inspect_chatgpt_process():
    """返回 {'running': bool, 'injected': bool} 供更新护航检测无注入新进程。"""
    exe = find_chatgpt()
    img = os.path.basename(exe) if exe else 'ChatGPT.exe'
    if not ec._proc_running(img):
        return {'running': False, 'injected': False}
    if sys.platform != 'win32':
        return {'running': True, 'injected': True}
    try:
        cmd = (
            f"Get-CimInstance Win32_Process -Filter \"Name='{img}'\" "
            '| Select-Object -ExpandProperty CommandLine'
        )
        out = subprocess.run(
            ['powershell.exe', '-NoProfile', '-Command', cmd],
            capture_output=True, text=True, timeout=8, errors='replace',
            creationflags=CREATE_NO_WINDOW,
        ).stdout or ''
        return {'running': True, 'injected': '--proxy-server=' in out}
    except Exception:
        return {'running': True, 'injected': True}


# ============================================================ 现代深浅色 GUI

class App:
    def __init__(self, host: ServiceHost):
        self.host = host
        enable_dpi_awareness()
        self.root = tk.Tk()
        self.root.title('MeiCodexHelper')
        self.root.geometry('1080x700')
        self.root.minsize(960, 640)
        self.theme = DARK
        self.current_tab = 'dashboard'
        self.status = []
        self.log_src = tk.StringVar(value='relay')
        self.log_filter = tk.StringVar(value='')
        self.log_auto = tk.BooleanVar(value=True)
        self.profiles, self.active, self.draft, self.var = [], '默认', {}, {}
        self.tray = None
        self._tray_sig = ''
        self.popover = TrayPopover(self)
        self.tailer = traffic_mod.TrafficTailer(paths.LOGS_DIR)
        self.traffic_view = None

        # 更新护航状态
        self.escort_active = False
        self._escort_deadline = 0.0
        self._escort_reinjecting = False
        self._toast_after = None

        self._apply_window_icon()
        self._build_shell()
        self.reload_profiles()
        self._loop()
        self.root.protocol('WM_DELETE_WINDOW', self.root.withdraw)

    def _apply_window_icon(self):
        ico = _asset('icon.ico')
        if os.path.exists(ico):
            try:
                self.root.iconbitmap(ico)
            except Exception:
                pass
        apply_dwm_titlebar(self.root, dark=(self.theme['name'] == 'dark'))

    def toggle_theme(self):
        self.theme = LIGHT if self.theme['name'] == 'dark' else DARK
        apply_dwm_titlebar(self.root, dark=(self.theme['name'] == 'dark'))
        if self.traffic_view is not None:
            self.traffic_view.stop()
            self.traffic_view = None
        for w in self.root.winfo_children():
            w.destroy()
        self._build_shell()
        self.reload_profiles()
        self._render_status()
        self.switch_tab(self.current_tab)

    # ---- 主壳体 (左侧导航 + 右侧四页内容 + Toast) ----
    def _build_shell(self):
        t = self.theme
        self.root.configure(bg=t['bg'])

        shell = tk.Frame(self.root, bg=t['bg'])
        shell.pack(fill='both', expand=True)

        # 左侧导航栏 (210px)
        sidebar = tk.Frame(shell, width=210, bg=t['sidebar'])
        sidebar.pack(side='left', fill='y')
        sidebar.pack_propagate(False)
        tk.Frame(shell, width=1, bg=t['border']).pack(side='left', fill='y')

        # 品牌头
        brand = tk.Frame(sidebar, bg=t['sidebar'], padx=14, pady=16)
        brand.pack(fill='x')
        ic = tk.Canvas(brand, width=36, height=36, bg=t['sidebar'], highlightthickness=0)
        ic.pack(side='left')
        draw_brand_icon(ic, 36)
        btxt = tk.Frame(brand, bg=t['sidebar'])
        btxt.pack(side='left', padx=(10, 0), fill='x', expand=True)
        tk.Label(btxt, text='MeiCodexHelper', bg=t['sidebar'], fg=t['text'], font=FONT_UI_BOLD, anchor='w').pack(fill='x')
        self.sb_profile_var = tk.StringVar(value=self.active)
        tk.Label(btxt, textvariable=self.sb_profile_var, bg=t['sidebar'], fg=t['text_sec'], font=FONT_SUB, anchor='w').pack(fill='x')

        # 4 个页面导航项
        nav_wrap = tk.Frame(sidebar, bg=t['sidebar'], padx=10)
        nav_wrap.pack(fill='x', pady=(4, 0))
        self.nav_btns = {}
        self.nav_badge_var = tk.StringVar(value='--/--')
        for key, label in (('dashboard', '概览'), ('traffic', '流量监测'), ('logs', '实时日志'), ('settings', '配置方案')):
            row = tk.Frame(nav_wrap, bg=t['sidebar'], cursor='hand2', padx=10, pady=8)
            row.pack(fill='x', pady=2)
            icon_c = make_vector_icon(row, key, t['text_sec'], t['sidebar'], 16)
            icon_c.pack(side='left')
            lbl = tk.Label(row, text=label, bg=t['sidebar'], fg=t['text_sec'], font=FONT_UI, anchor='w')
            lbl.pack(side='left', padx=(10, 0), fill='x', expand=True)
            badge = None
            if key == 'dashboard':
                badge = tk.Label(row, textvariable=self.nav_badge_var, bg=t['ok_soft'], fg=t['ok'],
                                 font=FONT_MONO_SM, padx=6, pady=1)
                badge.pack(side='right')
            for w in (row, icon_c, lbl):
                w.bind('<Button-1>', lambda e, k=key: self.switch_tab(k))
            self.nav_btns[key] = (row, icon_c, lbl, badge)

        # 左下角工具区 (纯矢量图标, 零 emoji)
        util_wrap = tk.Frame(sidebar, bg=t['sidebar'], padx=10, pady=12)
        util_wrap.pack(side='bottom', fill='x')
        tk.Frame(util_wrap, height=1, bg=t['border']).pack(fill='x', pady=(0, 10))

        for kind, title, cmd in (
            ('theme', '切换浅色模式' if t['name'] == 'dark' else '切换深色模式', self.toggle_theme),
            ('doctor', '诊断检查', self.a_doctor),
            ('folder', '打开日志目录', self.a_logs),
            ('more', '维护与卸载', self._popup_maintenance_menu),
        ):
            r = tk.Frame(util_wrap, bg=t['sidebar'], cursor='hand2', padx=10, pady=6)
            r.pack(fill='x', pady=1)
            ic_u = make_vector_icon(r, kind, t['text_sec'], t['sidebar'], 15)
            ic_u.pack(side='left')
            lb_u = tk.Label(r, text=title, bg=t['sidebar'], fg=t['text_sec'], font=FONT_SUB, anchor='w')
            lb_u.pack(side='left', padx=(9, 0), fill='x', expand=True)
            for w in (r, ic_u, lb_u):
                w.bind('<Button-1>', lambda e, fn=cmd: fn())

        # 右侧主内容区
        self.content = tk.Frame(shell, bg=t['bg'])
        self.content.pack(side='left', fill='both', expand=True)

        self.pages = {}
        self._build_dashboard_page()
        self._build_traffic_page()
        self._build_logs_page()
        self._build_settings_page()

        # 右下角浮动 Toast
        self.toast_frame = tk.Frame(self.content, bg=t['accent'], bd=0)
        self.toast_lbl = tk.Label(self.toast_frame, text='', bg=t['surface'], fg=t['text'],
                                  font=FONT_UI, padx=14, pady=8)
        self.toast_lbl.pack(padx=1, pady=1)

        self.switch_tab(self.current_tab)

    def switch_tab(self, key):
        self.current_tab = key
        t = self.theme
        for k, frame in self.pages.items():
            if k == key:
                frame.pack(fill='both', expand=True)
            else:
                frame.pack_forget()
        for k, (row, icon_c, lbl, _badge) in self.nav_btns.items():
            active = (k == key)
            bg = t['accent_soft'] if active else t['sidebar']
            fg = t['accent'] if active else t['text_sec']
            row.configure(bg=bg)
            lbl.configure(bg=bg, fg=fg, font=FONT_UI_BOLD if active else FONT_UI)
            icon_c.destroy()
            new_ic = make_vector_icon(row, k, fg, bg, 16)
            new_ic.pack(side='left', before=lbl)
            new_ic.bind('<Button-1>', lambda e, kk=k: self.switch_tab(kk))
            self.nav_btns[k] = (row, new_ic, lbl, _badge)
        if key == 'logs':
            self.refresh_log()

    def show_toast(self, msg):
        self.toast_lbl.configure(text=msg)
        self.toast_frame.place(relx=1.0, rely=1.0, x=-20, y=-18, anchor='se')
        self.toast_frame.lift()
        if self._toast_after:
            try:
                self.root.after_cancel(self._toast_after)
            except Exception:
                pass
        self._toast_after = self.root.after(3200, self.toast_frame.place_forget)

    def _popup_maintenance_menu(self):
        t = self.theme
        m = tk.Menu(self.root, tearoff=0, bg=t['surface'], fg=t['text'],
                    activebackground=t['accent_soft'], activeforeground=t['accent'])
        m.add_command(label='安装 / 修复环境', command=self.a_install)
        m.add_command(label='停止全部服务…', command=self.a_stop)
        m.add_separator()
        m.add_command(label='卸载并还原配置…', command=self.a_uninstall)
        try:
            m.tk_popup(self.root.winfo_pointerx(), self.root.winfo_pointery())
        finally:
            m.grab_release()

    # ---- 页面 1: 概览 ----
    def _build_dashboard_page(self):
        t = self.theme
        page = tk.Frame(self.content, bg=t['bg'])
        self.pages['dashboard'] = page
        pad = tk.Frame(page, bg=t['bg'])
        pad.pack(fill='both', expand=True, padx=24, pady=20)

        # Hero 状态横幅
        hero_b = tk.Frame(pad, bg=t['border'])
        hero_b.pack(fill='x', pady=(0, 14))
        hero = tk.Frame(hero_b, bg=t['surface'], padx=18, pady=16)
        hero.pack(fill='x', padx=1, pady=1)

        left = tk.Frame(hero, bg=t['surface'])
        left.pack(side='left', fill='x', expand=True)
        top_l = tk.Frame(left, bg=t['surface'])
        top_l.pack(fill='x')
        self.hero_dot = tk.Canvas(top_l, width=12, height=12, bg=t['surface'], highlightthickness=0)
        self.hero_dot.pack(side='left', padx=(0, 8))
        self.hero_title = tk.StringVar(value='正在检测服务状态…')
        tk.Label(top_l, textvariable=self.hero_title, bg=t['surface'], fg=t['text'], font=FONT_TITLE).pack(side='left')
        self.hero_pill_var = tk.StringVar(value='-- / --')
        self.hero_pill = tk.Label(top_l, textvariable=self.hero_pill_var, bg=t['ok_soft'], fg=t['ok'],
                                  font=FONT_MONO_SM, padx=8, pady=2)
        self.hero_pill.pack(side='left', padx=(10, 0))

        self.hero_sub = tk.StringVar(value='')
        tk.Label(left, textvariable=self.hero_sub, bg=t['surface'], fg=t['text_sec'], font=FONT_SUB, anchor='w').pack(fill='x', pady=(6, 0))

        # 右侧单行不换行按钮组
        btns = tk.Frame(hero, bg=t['surface'])
        btns.pack(side='right')
        FlatButton(btns, '重启服务', self.a_restart,
                   bg=t['surface_hover'], fg=t['text'], hover_bg=t['border'], border=t['border_strong'],
                   font=FONT_UI, padx=12, pady=7).pack(side='left', padx=(0, 8))
        FlatButton(btns, '更新 ChatGPT', self.start_update_escort,
                   bg=t['cyan_soft'], fg=t['cyan'], hover_bg=t['surface_hover'], border=t['cyan'],
                   font=FONT_UI, padx=12, pady=7).pack(side='left', padx=(0, 8))
        self.hero_cgpt_btn = FlatButton(btns, '启动 ChatGPT', self.a_launch_or_restart_chatgpt,
                                        bg=t['accent'], fg='#FFFFFF', hover_bg=t['accent_hover'],
                                        font=FONT_UI_BOLD, padx=14, pady=7)
        self.hero_cgpt_btn.pack(side='left')

        # 更新护航进行中横幅 (默认隐藏)
        self.escort_banner_b = tk.Frame(pad, bg=t['cyan'])
        escort_in = tk.Frame(self.escort_banner_b, bg=t['cyan_soft'], padx=14, pady=9)
        escort_in.pack(fill='x', padx=1, pady=1)
        tk.Label(escort_in,
                 text='更新护航进行中：请在 ChatGPT 桌面端完成更新并重启，MeiCodexHelper 将自动识别新进程并重新注入增强参数。',
                 bg=t['cyan_soft'], fg=t['text'], font=FONT_SUB).pack(side='left')
        FlatButton(escort_in, '结束护航', self.stop_update_escort,
                   bg=t['cyan_soft'], fg=t['cyan'], hover_bg=t['surface_hover'],
                   font=FONT_SUB, padx=8, pady=2).pack(side='right')

        # 标题行
        sh = tk.Frame(pad, bg=t['bg'])
        sh.pack(fill='x', pady=(4, 10))
        tk.Label(sh, text='核心组件状态', bg=t['bg'], fg=t['text_sec'], font=FONT_UI_BOLD).pack(side='left')
        tk.Label(sh, text='每 5 秒自动巡检 · 单卡可独立操作', bg=t['bg'], fg=t['text_muted'], font=FONT_SUB).pack(side='right')

        # 2x3 服务卡片容器
        self.svc_grid = tk.Frame(pad, bg=t['bg'])
        self.svc_grid.pack(fill='x')
        self.svc_grid.columnconfigure(0, weight=1, uniform='svccard')
        self.svc_grid.columnconfigure(1, weight=1, uniform='svccard')

        # 底部实时护航动态面板 (填充底部空间, 与 macOS 概览页保持一致)
        bot_row = tk.Frame(pad, bg=t['bg'])
        bot_row.pack(fill='both', expand=True, pady=(14, 0))
        bot_row.columnconfigure(0, weight=5)
        bot_row.columnconfigure(1, weight=3)

        act_b = tk.Frame(bot_row, bg=t['border'])
        act_b.grid(row=0, column=0, sticky='nsew', padx=(0, 7))
        act = tk.Frame(act_b, bg=t['surface'], padx=14, pady=12)
        act.pack(fill='both', expand=True, padx=1, pady=1)
        ah = tk.Frame(act, bg=t['surface'])
        ah.pack(fill='x', pady=(0, 8))
        tk.Label(ah, text='LIVE', bg=t['ok_soft'], fg=t['ok'], font=FONT_MONO_SM, padx=6, pady=2).pack(side='left')
        tk.Label(ah, text='最近实时护航动态', bg=t['surface'], fg=t['text'], font=FONT_UI_BOLD).pack(side='left', padx=(8, 0))
        l2 = tk.Label(ah, text='日志分析 →', bg=t['surface'], fg=t['accent'], font=FONT_SUB, cursor='hand2')
        l2.pack(side='right')
        l2.bind('<Button-1>', lambda e: self.switch_tab('logs'))
        l1 = tk.Label(ah, text='流量监测 →', bg=t['surface'], fg=t['cyan'], font=FONT_SUB, cursor='hand2')
        l1.pack(side='right', padx=(0, 12))
        l1.bind('<Button-1>', lambda e: self.switch_tab('traffic'))
        tk.Frame(act, height=1, bg=t['border']).pack(fill='x', pady=(0, 8))
        self.live_strip_var = tk.StringVar(value='待机护航中 · 等待智能体发起会话或远程控制连接')
        tk.Label(act, textvariable=self.live_strip_var, bg=t['surface'], fg=t['text_sec'],
                 font=FONT_UI, anchor='nw', justify='left').pack(fill='both', expand=True)

        sum_b = tk.Frame(bot_row, bg=t['border'])
        sum_b.grid(row=0, column=1, sticky='nsew', padx=(7, 0))
        sum_f = tk.Frame(sum_b, bg=t['surface'], padx=14, pady=12)
        sum_f.pack(fill='both', expand=True, padx=1, pady=1)
        tk.Label(sum_f, text='护航运行摘要', bg=t['surface'], fg=t['text'], font=FONT_UI_BOLD).pack(anchor='w', pady=(0, 8))
        tk.Frame(sum_f, height=1, bg=t['border']).pack(fill='x', pady=(0, 8))
        self.sum_vars = {}
        for key, title, init in (
            ('reqs', '本次护航请求', '0 次 · 就绪'),
            ('rc', '远程控制隧道', '待机等待连接'),
            ('retry', '波动无感自愈', '0 次自动重试'),
            ('lat', '最近模型响应', '等待请求'),
        ):
            r = tk.Frame(sum_f, bg=t['surface'])
            r.pack(fill='x', pady=3)
            tk.Label(r, text=title, bg=t['surface'], fg=t['text_sec'], font=FONT_SUB).pack(side='left')
            v = tk.StringVar(value=init)
            tk.Label(r, textvariable=v, bg=t['surface'], fg=t['text'], font=FONT_MONO_SM).pack(side='right')
            self.sum_vars[key] = v

    # ---- 页面 2: 流量监测 ----
    def _build_traffic_page(self):
        self.traffic_view = TrafficView(self.content, self.theme, self.tailer, paths.load_config)
        self.pages['traffic'] = self.traffic_view

    # ---- 页面 3: 可视化实时日志 ----
    def _build_logs_page(self):
        self.logs_view = VisualLogsView(self.content, self.theme, ec.tail_log, self.show_toast)
        self.pages['logs'] = self.logs_view

    # ---- 页面 4: 配置方案 ----
    def _build_settings_page(self):
        t = self.theme
        page = tk.Frame(self.content, bg=t['bg'])
        self.pages['settings'] = page

        body = tk.Frame(page, bg=t['bg'])
        body.pack(fill='both', expand=True)

        # 左列方案列表
        left = tk.Frame(body, width=210, bg=t['bg'], padx=14, pady=16)
        left.pack(side='left', fill='y')
        left.pack_propagate(False)
        tk.Frame(body, width=1, bg=t['border']).pack(side='left', fill='y')

        lh = tk.Frame(left, bg=t['bg'])
        lh.pack(fill='x', pady=(0, 8))
        tk.Label(lh, text='配置方案', bg=t['bg'], fg=t['text_sec'], font=FONT_UI_BOLD).pack(side='left')
        add_l = tk.Label(lh, text='+ 新建', bg=t['bg'], fg=t['accent'], font=FONT_SUB, cursor='hand2')
        add_l.pack(side='right')
        add_l.bind('<Button-1>', lambda e: self.p_new())

        self.plist = tk.Listbox(left, bg=t['surface'], fg=t['text'], selectbackground=t['accent_soft'],
                                selectforeground=t['accent'], bd=0, highlightthickness=1,
                                highlightbackground=t['border'], font=FONT_UI, exportselection=False)
        self.plist.pack(fill='both', expand=True)
        self.plist.bind('<<ListboxSelect>>', lambda e: self._on_select())

        lbtns = tk.Frame(left, bg=t['bg'])
        lbtns.pack(fill='x', pady=(10, 0))
        lbtns.columnconfigure(0, weight=1)
        lbtns.columnconfigure(1, weight=1)
        FlatButton(lbtns, '复制', self.p_dup, bg=t['surface'], fg=t['text'], hover_bg=t['surface_hover'],
                   border=t['border'], font=FONT_SUB, padx=6, pady=5).grid(row=0, column=0, sticky='ew', padx=(0, 4))
        FlatButton(lbtns, '删除', self.p_del, bg=t['surface'], fg=t['err'], hover_bg=t['surface_hover'],
                   border=t['border'], font=FONT_SUB, padx=6, pady=5).grid(row=0, column=1, sticky='ew', padx=(4, 0))

        # 右列表单 + 吸底保存栏
        right = tk.Frame(body, bg=t['bg'])
        right.pack(side='left', fill='both', expand=True)
        self.form_wrap = tk.Frame(right, bg=t['bg'], padx=24, pady=18)
        self.form_wrap.pack(fill='both', expand=True)

        tk.Frame(right, height=1, bg=t['border']).pack(fill='x')
        foot = tk.Frame(right, bg=t['sidebar'], padx=24, pady=12)
        foot.pack(fill='x')
        tk.Label(foot, text='保存并启用后将自动重载并重启本地服务', bg=t['sidebar'], fg=t['text_muted'], font=FONT_SUB).pack(side='left')
        FlatButton(foot, '保存并启用', self.p_apply, bg=t['accent'], fg='#FFFFFF', hover_bg=t['accent_hover'],
                   font=FONT_UI_BOLD, padx=14, pady=6).pack(side='right')
        FlatButton(foot, '仅保存', self.p_save, bg=t['surface'], fg=t['text'], hover_bg=t['surface_hover'],
                   border=t['border_strong'], font=FONT_UI, padx=12, pady=6).pack(side='right', padx=(0, 8))

    def _rebuild_form(self):
        t = self.theme
        for w in self.form_wrap.winfo_children():
            w.destroy()
        cfg = self.draft if self.draft else dict(paths.DEFAULT_CONFIG)
        self.var.clear()

        def card(title):
            outer = tk.Frame(self.form_wrap, bg=t['border'])
            outer.pack(fill='x', pady=(0, 14))
            inner = tk.Frame(outer, bg=t['surface'], padx=16, pady=14)
            inner.pack(fill='x', padx=1, pady=1)
            tk.Label(inner, text=title, bg=t['surface'], fg=t['text'], font=FONT_UI_BOLD).pack(anchor='w', pady=(0, 10))
            grid = tk.Frame(inner, bg=t['surface'])
            grid.pack(fill='x')
            return grid

        def field(parent, col, label, key, kind, default='', width=20):
            box = tk.Frame(parent, bg=t['surface'])
            box.grid(row=0, column=col, sticky='ew', padx=(0 if col == 0 else 10, 0))
            parent.columnconfigure(col, weight=1)
            tk.Label(box, text=label, bg=t['surface'], fg=t['text_sec'], font=FONT_SUB).pack(anchor='w', pady=(0, 4))
            v = tk.StringVar(value=str(cfg.get(key, default)))
            e = tk.Entry(box, textvariable=v, bg=t['input'], fg=t['text'], insertbackground=t['text'],
                         relief='flat', font=FONT_MONO, width=width)
            e.pack(fill='x', ipady=5)
            self.var[key] = (v, kind)

        g1 = card('上游代理出口')
        field(g1, 0, '上游 SOCKS 主机', 'proxy_socks_host', 'str', '127.0.0.1')
        field(g1, 1, '上游 SOCKS 端口', 'proxy_socks_port', 'int', 7890, width=12)
        field(g1, 2, '上游域名', 'upstream_host', 'str', 'chatgpt.com')

        g2 = card('本地监听端口')
        field(g2, 0, '中继 HTTPS 端口', 'relay_tls_port', 'int', 8943, width=12)
        field(g2, 1, '中继明文端口', 'relay_plain_port', 'int', 8945, width=12)
        field(g2, 2, 'CONNECT 代理端口', 'connect_proxy_port', 'int', 8944, width=12)

        g3 = card('高级与 ChatGPT 路径')
        # Row 0: 指纹 + 看门狗 + 远程控制
        f_imp = tk.Frame(g3, bg=t['surface'])
        f_imp.grid(row=0, column=0, sticky='ew')
        g3.columnconfigure(0, weight=1)
        tk.Label(f_imp, text='TLS 指纹伪装', bg=t['surface'], fg=t['text_sec'], font=FONT_SUB).pack(anchor='w', pady=(0, 4))
        imp = tk.StringVar(value=cfg.get('impersonate', 'safari17_0'))
        ttk.Combobox(f_imp, textvariable=imp, values=IMPERSONATES, state='readonly').pack(fill='x')
        self.var['impersonate'] = (imp, 'str')

        f_wi = tk.Frame(g3, bg=t['surface'])
        f_wi.grid(row=0, column=1, sticky='ew', padx=(10, 0))
        g3.columnconfigure(1, weight=1)
        tk.Label(f_wi, text='看门狗周期 (秒)', bg=t['surface'], fg=t['text_sec'], font=FONT_SUB).pack(anchor='w', pady=(0, 4))
        wi = tk.StringVar(value=str(cfg.get('watch_interval_sec', 60)))
        tk.Entry(f_wi, textvariable=wi, bg=t['input'], fg=t['text'], insertbackground=t['text'],
                 relief='flat', font=FONT_MONO).pack(fill='x', ipady=5)
        self.var['watch_interval_sec'] = (wi, 'int')

        f_rc = tk.Frame(g3, bg=t['surface'])
        f_rc.grid(row=0, column=2, sticky='sw', padx=(12, 0))
        rc = tk.BooleanVar(value=bool(cfg.get('remote_control', True)))
        tk.Checkbutton(f_rc, text='启用远程控制支持', variable=rc, bg=t['surface'], fg=t['text'],
                       selectcolor=t['input'], activebackground=t['surface'], font=FONT_UI).pack(anchor='w', pady=4)
        self.var['remote_control'] = (rc, 'bool')

        # Row 1: ChatGPT 路径
        f_gp = tk.Frame(g3, bg=t['surface'])
        f_gp.grid(row=1, column=0, columnspan=3, sticky='ew', pady=(12, 0))
        tk.Label(f_gp, text='ChatGPT 程序路径 (Windows)', bg=t['surface'], fg=t['text_sec'], font=FONT_SUB).pack(anchor='w', pady=(0, 4))
        gp_row = tk.Frame(f_gp, bg=t['surface'])
        gp_row.pack(fill='x')
        gp = tk.StringVar(value=str(cfg.get('chatgpt_path', '')))
        tk.Entry(gp_row, textvariable=gp, bg=t['input'], fg=t['text'], insertbackground=t['text'],
                 relief='flat', font=FONT_MONO).pack(side='left', fill='x', expand=True, ipady=5)
        FlatButton(gp_row, '浏览…', self.b_pick_chatgpt, bg=t['surface_hover'], fg=t['text'],
                   hover_bg=t['border'], border=t['border_strong'], font=FONT_SUB, padx=10, pady=5).pack(side='left', padx=(8, 0))
        self.var['chatgpt_path'] = (gp, 'str')

    # ---- 后台循环: 状态 + 看门狗 + 日志 + 托盘刷新 ----
    def _loop(self):
        def work():
            while True:
                try:
                    self.status = ec.collect_status()
                    self.host.heal_if_dead(self.status)
                    self.root.after(0, self._render_status)
                    if self.current_tab == 'logs' and hasattr(self, 'logs_view') and self.logs_view.auto_var.get():
                        self.root.after(0, self.refresh_log)
                    self.refresh_tray()
                except Exception:
                    pass
                time.sleep(5)
        threading.Thread(target=work, daemon=True).start()

    def _render_status(self):
        try:
            t = self.theme
            statuses = self.status or []
            ok_n = sum(1 for s in statuses if s.get('state') == 'ok')
            all_ok = bool(statuses) and ok_n == len(statuses)
            cgpt_ok = any(s.get('id') == 'chatgpt' and s.get('state') == 'ok' for s in statuses)

            self.nav_badge_var.set(f'{ok_n}/{len(statuses)}')
            self.hero_dot.delete('all')
            self.hero_dot.create_oval(1, 1, 11, 11, fill=t['ok'] if all_ok else t['warn'], outline='')
            self.hero_title.set('全部服务运行正常' if all_ok else f'有 {len(statuses) - ok_n} 项组件未运行')
            self.hero_pill_var.set(f'{ok_n} / {len(statuses)} 在线')
            self.hero_pill.configure(bg=t['ok_soft'] if all_ok else t['warn_soft'],
                                     fg=t['ok'] if all_ok else t['warn'])
            cfg = paths.load_config()
            self.hero_sub.set(
                f"上游 SOCKS {cfg['proxy_socks_host']}:{cfg['proxy_socks_port']} · "
                f"指纹 {cfg.get('impersonate', 'safari17_0')} · 看门狗 {cfg.get('watch_interval_sec', 60)}s"
            )
            self.hero_cgpt_btn.set_text('重启 ChatGPT' if cgpt_ok else '启动 ChatGPT')
            self.live_strip_var.set(self.tailer.last_story)

            for w in self.svc_grid.winfo_children():
                w.destroy()
            for idx, st in enumerate(statuses):
                ok = st['state'] == 'ok'
                sid = st['id']
                title, desc, can_restart = SVC_META.get(sid, (st['name'], '核心组件', False))
                raw_port = re.match(r'\d+', st['name'].split(':')[-1]) if ':' in st['name'] else None
                port_badge = (':' + raw_port.group(0)) if raw_port else ('进程' if sid == 'chatgpt' else 'WS 隧道')
                r, c = divmod(idx, 2)
                outer = tk.Frame(self.svc_grid, bg=t['border'] if ok else t['err'])
                outer.grid(row=r, column=c, sticky='ew', padx=(0 if c == 0 else 7, 7 if c == 0 else 0), pady=6)
                card = tk.Frame(outer, bg=t['surface'], padx=14, pady=12)
                card.pack(fill='both', expand=True, padx=1, pady=1)

                left = tk.Frame(card, bg=t['surface'])
                left.pack(side='left', fill='x', expand=True)
                row1 = tk.Frame(left, bg=t['surface'])
                row1.pack(fill='x')
                d = tk.Canvas(row1, width=9, height=9, bg=t['surface'], highlightthickness=0)
                d.create_oval(1, 1, 8, 8, fill=t['ok'] if ok else t['err'], outline='')
                d.pack(side='left', padx=(0, 8))
                tk.Label(row1, text=title, bg=t['surface'], fg=t['text'], font=FONT_UI_BOLD).pack(side='left')

                row2 = tk.Frame(left, bg=t['surface'])
                row2.pack(fill='x', pady=(6, 0), padx=(16, 0))
                tk.Label(row2, text=port_badge, bg=t['bg'], fg=t['text_sec'], font=FONT_MONO_SM, padx=6, pady=1).pack(side='left')
                tk.Label(row2, text=desc, bg=t['surface'], fg=t['text_muted'], font=FONT_SUB).pack(side='left', padx=(8, 0))

                right = tk.Frame(card, bg=t['surface'])
                right.pack(side='right')
                tk.Label(right, text='运行中' if ok else '已停止',
                         bg=t['ok_soft'] if ok else t['err_soft'],
                         fg=t['ok'] if ok else t['err'],
                         font=FONT_SUB, padx=8, pady=2).pack(side='left', padx=(0, 8))
                if sid == 'chatgpt':
                    FlatButton(right, '重启' if ok else '启动', self.a_launch_or_restart_chatgpt,
                               bg=t['accent'], fg='#FFFFFF', hover_bg=t['accent_hover'],
                               font=FONT_SUB, padx=10, pady=4).pack(side='left')
                elif can_restart:
                    FlatButton(right, '重启', self.a_restart,
                               bg=t['bg'] if ok else t['err_soft'],
                               fg=t['text_sec'] if ok else t['err'],
                               hover_bg=t['surface_hover'], border=t['border'],
                               font=FONT_SUB, padx=10, pady=4).pack(side='left')
        except Exception:
            pass

    # ---- ChatGPT 智能启停/重启 + 更新护航 ----
    def a_launch_or_restart_chatgpt(self):
        cgpt_ok = any(s.get('id') == 'chatgpt' and s.get('state') == 'ok' for s in self.status)
        self.show_toast('正在重启 ChatGPT 并重新注入参数…' if cgpt_ok else '正在带增强参数冷启动 ChatGPT…')

        def work():
            msg = restart_chatgpt() if cgpt_ok else launch_chatgpt()
            self.root.after(0, lambda: self.show_toast(msg))
            if '未找到' in msg or '不存在' in msg:
                self.root.after(0, self._offer_pick_and_launch)
        threading.Thread(target=work, daemon=True).start()

    def start_update_escort(self):
        if self.escort_active:
            self.show_toast('更新护航已开启，请在 ChatGPT 内检查并安装更新')
            return
        self.escort_active = True
        self._escort_deadline = time.time() + 300
        self._escort_reinjecting = False
        self.escort_banner_b.pack(fill='x', pady=(0, 12), before=self.svc_grid)
        self.show_toast('更新护航已开启：App 内更新重启后将自动补注增强参数')

        def watch():
            info = inspect_chatgpt_process()
            if not info['running']:
                launch_chatgpt()
            while self.escort_active and time.time() < self._escort_deadline:
                time.sleep(2.0)
                if not self.escort_active or self._escort_reinjecting:
                    continue
                st = inspect_chatgpt_process()
                if st['running'] and not st['injected']:
                    self._escort_reinjecting = True
                    self.root.after(0, lambda: self.show_toast('检测到 ChatGPT 更新重启，正在自动重新注入增强参数…'))
                    restart_chatgpt()
                    self.root.after(0, self.stop_update_escort)
                    self.root.after(0, lambda: self.show_toast('ChatGPT 更新护航完成，已重新注入增强参数'))
                    return
            if self.escort_active:
                self.root.after(0, self.stop_update_escort)
                self.root.after(0, lambda: self.show_toast('更新护航已超时自动结束'))

        threading.Thread(target=watch, daemon=True).start()

    def stop_update_escort(self):
        self.escort_active = False
        self._escort_reinjecting = False
        try:
            self.escort_banner_b.pack_forget()
        except Exception:
            pass

    def pick_chatgpt_path(self):
        init = os.path.join(os.environ.get('LOCALAPPDATA', ''), 'Programs')
        p = filedialog.askopenfilename(
            parent=self.root, title='选择 ChatGPT 程序 (ChatGPT.exe)',
            initialdir=init if os.path.isdir(init) else '/',
            filetypes=[('ChatGPT', 'ChatGPT.exe'), ('可执行文件', '*.exe')])
        return p or None

    @staticmethod
    def _set_chatgpt_path(p):
        cfg = paths.load_config()
        cfg['chatgpt_path'] = p
        with open(paths.CFG_PATH, 'w', encoding='utf-8') as f:
            json.dump(cfg, f, ensure_ascii=False, indent=2)

    def b_pick_chatgpt(self):
        p = self.pick_chatgpt_path()
        if not p:
            return
        self._set_chatgpt_path(p)
        if 'chatgpt_path' in self.var:
            self.var['chatgpt_path'][0].set(p)
        self.show_toast('ChatGPT 路径已保存')

    def _offer_pick_and_launch(self):
        if messagebox.askyesno('启动 ChatGPT', '未找到 ChatGPT.exe。\n是否手动选择程序位置?', parent=self.root):
            p = self.pick_chatgpt_path()
            if p:
                self._set_chatgpt_path(p)
                if 'chatgpt_path' in self.var:
                    self.var['chatgpt_path'][0].set(p)
                self.a_launch_or_restart_chatgpt()

    # ---- 其他动作 ----
    def a_restart(self):
        self.show_toast('正在重启全部本地服务…')
        self.t_restart()

    def a_stop(self):
        if messagebox.askyesno('停止服务', '停止全部增强服务？ChatGPT 将无法经代理访问。', parent=self.root):
            threading.Thread(target=self.host.stop, daemon=True).start()
            self.show_toast('本地服务已停止')

    def a_install(self):
        self.t_install()

    def a_doctor(self):
        self.t_doctor()

    def a_uninstall(self):
        if messagebox.askyesno('卸载', '卸载将还原 .codex 配置、移除自启与证书信任。继续?', parent=self.root):
            def work():
                msg = Installer.uninstall()
                self.root.after(0, lambda: self.show_toast(msg))
            threading.Thread(target=work, daemon=True).start()

    def a_logs(self):
        os.makedirs(paths.LOGS_DIR, exist_ok=True)
        if sys.platform == 'win32':
            subprocess.Popen(['explorer.exe', paths.LOGS_DIR])

    def _show_doctor_modal(self, text):
        t = self.theme
        win = tk.Toplevel(self.root)
        win.title('诊断报告')
        win.geometry('580x420')
        win.configure(bg=t['bg'])
        apply_dwm_titlebar(win, dark=(t['name'] == 'dark'))
        hdr = tk.Frame(win, bg=t['bg'], padx=18, pady=12)
        hdr.pack(fill='x')
        tk.Label(hdr, text='诊断报告', bg=t['bg'], fg=t['text'], font=FONT_TITLE).pack(side='left')
        FlatButton(hdr, '完成', win.destroy, bg=t['accent'], fg='#FFFFFF', hover_bg=t['accent_hover'],
                   font=FONT_UI_BOLD, padx=12, pady=5).pack(side='right')
        FlatButton(hdr, '复制报告', lambda: (self.root.clipboard_clear(), self.root.clipboard_append(text), self.show_toast('诊断报告已复制')),
                   bg=t['surface'], fg=t['text'], hover_bg=t['surface_hover'], border=t['border_strong'],
                   font=FONT_UI, padx=10, pady=5).pack(side='right', padx=(0, 8))
        box = tk.Text(win, bg=t['log_bg'], fg=t['log_fg'], font=FONT_MONO, bd=0, padx=14, pady=12)
        box.pack(fill='both', expand=True, padx=18, pady=(0, 18))
        box.insert('1.0', text)
        box.configure(state='disabled')

    # ---- 日志 ----
    def refresh_log(self):
        if hasattr(self, 'logs_view') and self.logs_view is not None:
            self.logs_view.refresh()

    # ---- 托盘 (左键弹出 TrayPopover 浮窗, 右键保留系统兜底菜单) ----
    def _tray_menu(self):
        from pystray import Menu, MenuItem
        SEP = Menu.SEPARATOR
        ok = sum(1 for s in self.status if s['state'] == 'ok')
        head = f'MeiCodexHelper · {ok}/{len(self.status)} 正常' if self.status else 'MeiCodexHelper · 加载中…'
        cgpt_ok = any(s.get('id') == 'chatgpt' and s.get('state') == 'ok' for s in self.status)
        items = [
            MenuItem('快捷状态面板', lambda *_: self.t_toggle_popover(), default=True),
            MenuItem(head, None, enabled=False),
            SEP,
            MenuItem('打开主窗口', lambda *_: self.t_open('dashboard')),
            MenuItem('流量监测', lambda *_: self.t_open('traffic')),
            MenuItem('配置方案…', lambda *_: self.t_open('settings')),
            SEP,
            MenuItem('重启 ChatGPT' if cgpt_ok else '启动 ChatGPT', lambda *_: self.root.after(0, self.a_launch_or_restart_chatgpt)),
            MenuItem('更新护航 ChatGPT', lambda *_: self.root.after(0, self.start_update_escort)),
            MenuItem('重启服务', lambda *_: self.t_restart()),
            SEP,
            MenuItem('安装 / 修复', lambda *_: self.t_install()),
            MenuItem('诊断', lambda *_: self.t_doctor()),
            MenuItem('日志文件夹', lambda *_: self.a_logs()),
            SEP,
            MenuItem('退出', lambda *_: self.t_quit()),
        ]
        return Menu(*items)

    def refresh_tray(self):
        tray = self.tray
        if tray is None:
            return
        try:
            sig = ';'.join(f"{s['id']}:{s['state']}" for s in self.status)
            if sig != self._tray_sig:
                self._tray_sig = sig
                tray.menu = self._tray_menu()
            ok = sum(1 for s in self.status if s['state'] == 'ok')
            title = f'MeiCodexHelper · {ok}/{len(self.status)} 正常' if self.status else 'MeiCodexHelper'
            if tray.title != title:
                tray.title = title
        except Exception:
            pass

    def no_tray(self):
        self.tray = None
        self.root.protocol('WM_DELETE_WINDOW', self.root.destroy)

    def t_toggle_popover(self):
        self.root.after(0, self.popover.toggle)

    def t_open(self, tab=None):
        def go():
            if tab:
                self.switch_tab(tab)
            self.root.deiconify(); self.root.lift(); self.root.focus_force()
        self.root.after(0, go)

    def t_restart(self):
        def work():
            self.host.restart_with_new_config()
            self.root.after(0, lambda: self.show_toast('本地服务已重启'))
        threading.Thread(target=work, daemon=True).start()

    def t_install(self):
        def work():
            msg = Installer.install()
            self.root.after(0, lambda: self._show_doctor_modal('[安装 / 修复]\n' + msg))
        threading.Thread(target=work, daemon=True).start()

    def t_doctor(self):
        def work():
            lines = ['== MeiCodexHelper 诊断报告 ==']
            for st in ec.collect_status():
                lines.append(f"[{'OK' if st['state'] == 'ok' else 'DOWN'}] {st['name']}")
            cfg = paths.load_config()
            import ssl as ssl_mod
            import urllib.request as ur
            try:
                ctx = ssl_mod.create_default_context()
                ctx.load_verify_locations(os.path.join(paths.CERTS_DIR, 'ca.pem'))
                r = ur.urlopen(ur.Request(
                    f"https://127.0.0.1:{cfg['relay_tls_port']}/api/codex/accounts/check"),
                    timeout=6, context=ctx)
                lines.append(f'[OK] Relay HTTPS 自检: HTTP {r.status}')
            except ur.error.HTTPError as e:
                lines.append(f'[OK] Relay HTTPS 自检: HTTP {e.code} (401/403=链路通)')
            except Exception as e:
                lines.append(f'[ERR] Relay HTTPS 自检: 失败 {e}')
            out = '\n'.join(lines)
            self.root.after(0, lambda: self._show_doctor_modal(out))
        threading.Thread(target=work, daemon=True).start()

    def t_quit(self):
        self.root.after(0, self.root.destroy)

    # ---- 配置方案 ----
    def reload_profiles(self):
        os.makedirs(paths.PROFILES_DIR, exist_ok=True)
        self.profiles = sorted(os.path.splitext(f)[0] for f in os.listdir(paths.PROFILES_DIR)
                               if f.endswith('.json'))
        if not self.profiles:
            seed = dict(paths.DEFAULT_CONFIG); seed['name'] = '默认'
            with open(os.path.join(paths.PROFILES_DIR, '默认.json'), 'w', encoding='utf-8') as f:
                json.dump(seed, f, ensure_ascii=False, indent=2)
            self.profiles = ['默认']
        act = os.path.join(paths.AS_DIR, 'active_profile')
        self.active = open(act, encoding='utf-8').read().strip() if os.path.exists(act) else self.profiles[0]
        self.sb_profile_var.set(self.active)
        self.plist.delete(0, 'end')
        for p in self.profiles:
            self.plist.insert('end', ('● ' if p == self.active else '   ') + p)
        sel = self.profiles.index(self.active) if self.active in self.profiles else 0
        self.plist.selection_set(sel)
        self._load_draft(self.profiles[sel])

    def _on_select(self):
        sel = self.plist.curselection()
        if sel:
            self._load_draft(self.profiles[sel[0]])

    def _load_draft(self, name):
        p = os.path.join(paths.PROFILES_DIR, name + '.json')
        self.draft = json.load(open(p, encoding='utf-8')) if os.path.exists(p) else dict(paths.DEFAULT_CONFIG)
        self.draft.setdefault('name', name)
        self._rebuild_form()

    def _collect(self):
        out = dict(self.draft)
        for key, (v, kind) in self.var.items():
            raw = v.get()
            if kind == 'int':
                n = int(raw); assert 1 <= n <= 65535, f'{key} 端口越界'
                out[key] = n
            elif kind == 'bool':
                out[key] = bool(v.get())
            else:
                out[key] = raw
        return out

    def p_save(self):
        try:
            data = self._collect()
        except Exception as e:
            messagebox.showerror('校验失败', str(e), parent=self.root); return
        name = data.get('name') or '默认'
        data['name'] = name
        with open(os.path.join(paths.PROFILES_DIR, name + '.json'), 'w', encoding='utf-8') as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
        self.reload_profiles()
        self.show_toast(f'已保存配置「{name}」')

    def p_apply(self):
        try:
            data = self._collect()
        except Exception as e:
            messagebox.showerror('校验失败', str(e), parent=self.root); return
        name = data.get('name') or '默认'
        if not messagebox.askyesno('应用配置', f'启用「{name}」并重启服务?', parent=self.root):
            return
        with open(os.path.join(paths.PROFILES_DIR, name + '.json'), 'w', encoding='utf-8') as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
        cfg_data = dict(data); cfg_data.pop('name', None)
        with open(paths.CFG_PATH, 'w', encoding='utf-8') as f:
            json.dump(cfg_data, f, ensure_ascii=False, indent=2)
        with open(os.path.join(paths.AS_DIR, 'active_profile'), 'w', encoding='utf-8') as f:
            f.write(name)
        self.reload_profiles()
        self.a_restart()

    def p_new(self):
        name = sd.askstring('新建配置方案', '请输入方案名称', parent=self.root)
        if not name:
            return
        data = dict(paths.DEFAULT_CONFIG); data['name'] = name
        with open(os.path.join(paths.PROFILES_DIR, name + '.json'), 'w', encoding='utf-8') as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
        self.reload_profiles()

    def p_dup(self):
        sel = self.plist.curselection()
        if not sel:
            return
        src = self.profiles[sel[0]]
        data = json.load(open(os.path.join(paths.PROFILES_DIR, src + '.json'), encoding='utf-8'))
        data['name'] = src + ' 副本'
        with open(os.path.join(paths.PROFILES_DIR, data['name'] + '.json'), 'w', encoding='utf-8') as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
        self.reload_profiles()

    def p_del(self):
        sel = self.plist.curselection()
        if not sel or len(self.profiles) <= 1:
            return
        name = self.profiles[sel[0]]
        if messagebox.askyesno('删除配置', f'删除「{name}」?', parent=self.root):
            os.remove(os.path.join(paths.PROFILES_DIR, name + '.json'))
            self.reload_profiles()


# ============================================================ 入口

def single_instance_lock():
    s = socket.socket()
    try:
        s.bind(('127.0.0.1', 8951))
        return s
    except OSError:
        return None


def clean_stale_runtime():
    if not IS_FROZEN or not os.path.basename(sys._MEIPASS).startswith('_MEI'):
        return
    import shutil
    root = os.path.dirname(sys._MEIPASS)
    mine = os.path.basename(sys._MEIPASS)
    cutoff = time.time() - 600
    try:
        names = os.listdir(root)
    except OSError:
        return
    for n in names:
        p = os.path.join(root, n)
        try:
            if n.startswith('_MEI') and n != mine and os.path.getmtime(p) < cutoff:
                shutil.rmtree(p, ignore_errors=True)
        except OSError:
            pass


def main():
    lock = single_instance_lock()
    if lock is None:
        root = tk.Tk(); root.withdraw()
        messagebox.showinfo('MeiCodexHelper', '已在运行 (见系统托盘)')
        return
    clean_stale_runtime()
    Installer.ensure_dirs()
    first_run = Installer.ensure_config()
    Installer.ensure_certs()
    host = ServiceHost()
    try:
        host.start()
    except Exception:
        pass
    app = App(host)
    if first_run:
        threading.Thread(target=lambda: app.root.after(0, lambda: app.show_toast('首次运行初始化完成')),
                         daemon=True).start()
        threading.Thread(target=Installer.install, daemon=True).start()
    try:
        from pystray import Icon as TrayIcon
        from PIL import Image
        img_path = _asset('tray.png')
        image = Image.open(img_path) if os.path.exists(img_path) else Image.new('RGB', (64, 64), '#4F46E5')
        app.tray = TrayIcon('MeiCodexHelper', image, 'MeiCodexHelper', app._tray_menu())
        threading.Thread(target=app.tray.run, daemon=True).start()
    except Exception as e:
        app.no_tray()
        app.root.after(0, lambda: app.show_toast(f'托盘初始化失败({e})，已切换为关窗即退出'))
    app.root.mainloop()


if __name__ == '__main__':
    main()
