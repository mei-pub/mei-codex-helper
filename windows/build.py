# -*- coding: utf-8 -*-
"""MeiCodexHelper Windows 单文件构建 (纯 Python, 替代 build.ps1)
产物: dist/MeiCodexHelper-<版本>-windows.zip (内含单个 MeiCodexHelper.exe + README)
"""
import os
import subprocess
import sys
import zipfile

# Windows 控制台默认 cp1252: 进程内强制 UTF-8 (PYTHONIOENCODING 启动后才设无效)
for _s in (sys.stdout, sys.stderr):
    try:
        _s.reconfigure(encoding='utf-8')
    except Exception:
        pass

ROOT = os.path.dirname(os.path.abspath(__file__))
VERSION = sys.argv[1] if len(sys.argv) > 1 else '0.0.0-dev'
os.chdir(ROOT)
os.environ['PYTHONIOENCODING'] = 'utf-8'


def run(cmd):
    r = subprocess.run(cmd)
    if r.returncode != 0:
        raise SystemExit(f'失败: {" ".join(cmd)}')


# 依赖
run([sys.executable, '-m', 'pip', 'install', '-q', '-r', 'requirements-build.txt'])

# 图标 (Pillow 绘制, 输出 assets/)
os.makedirs('assets', exist_ok=True)
from PIL import Image, ImageDraw  # noqa: E402


def draw(size):
    """4x 超采样绘制「破云领航」图标 (与 macOS gen-icon.swift 对齐)。"""
    scale = 4
    S = size * scale
    k = S / 100.0
    img = Image.new('RGBA', (S, S), (0, 0, 0, 0))

    # 1. 圆角渐变底座 (#3730A3 -> #4F46E5 -> #0284C7)
    grad = Image.new('RGBA', (S, S), (0, 0, 0, 0))
    gp = grad.load()
    c0, c1, c2 = (55, 48, 163), (79, 70, 229), (2, 132, 199)
    for y in range(S):
        ty = y / max(1, S - 1)
        for x in range(S):
            t = 0.45 * (x / max(1, S - 1)) + 0.55 * ty
            if t < 0.55:
                u = t / 0.55
                r = int(c0[0] + (c1[0] - c0[0]) * u)
                g = int(c0[1] + (c1[1] - c0[1]) * u)
                b = int(c0[2] + (c1[2] - c0[2]) * u)
            else:
                u = (t - 0.55) / 0.45
                r = int(c1[0] + (c2[0] - c1[0]) * u)
                g = int(c1[1] + (c2[1] - c1[1]) * u)
                b = int(c1[2] + (c2[2] - c1[2]) * u)
            gp[x, y] = (r, g, b, 255)

    mask = Image.new('L', (S, S), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        [2 * k, 2 * k, 98 * k, 98 * k], radius=22 * k, fill=255
    )
    img.paste(grad, (0, 0), mask)
    d = ImageDraw.Draw(img, 'RGBA')

    # 2. 细腻白色内描边
    d.rounded_rectangle(
        [3 * k, 3 * k, 97 * k, 97 * k],
        radius=21 * k,
        outline=(255, 255, 255, 56),
        width=max(1, int(1.5 * k)),
    )

    # 3. 柔光尾迹
    d.line([(23 * k, 76 * k), (45 * k, 57 * k)], fill=(103, 232, 249, 150), width=max(2, int(4.0 * k)))
    d.line([(31 * k, 80 * k), (47 * k, 67 * k)], fill=(165, 180, 252, 115), width=max(1, int(2.6 * k)))

    # 4. 折纸领航翼 + 折痕阴影
    wing = [(74 * k, 25 * k), (24 * k, 47 * k), (45 * k, 54 * k), (52 * k, 75 * k)]
    d.polygon(wing, fill=(248, 250, 252, 252))
    fold = [(74 * k, 25 * k), (45 * k, 54 * k), (52 * k, 75 * k)]
    d.polygon(fold, fill=(199, 210, 254, 155))

    # 5. 左上青色 AI 四芒星芒
    star = [
        (32 * k, 23 * k), (34.4 * k, 29.1 * k),
        (40.5 * k, 31.5 * k), (34.4 * k, 33.9 * k),
        (32 * k, 40 * k), (29.6 * k, 33.9 * k),
        (23.5 * k, 31.5 * k), (29.6 * k, 29.1 * k),
    ]
    d.polygon(star, fill=(103, 232, 249, 255))

    # 6. 右下翠绿在线光点
    d.ellipse([68.8 * k, 66.8 * k, 75.2 * k, 73.2 * k], fill=(52, 211, 153, 255))

    return img.resize((size, size), Image.LANCZOS)


ico = draw(256)
ico.save('assets/icon.ico', sizes=[(16, 16), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
ico.resize((64, 64)).save('assets/tray.png')
print('icons ok')

# 单文件 exe 的自解压运行目录: 持久的用户目录, 而非引导器默认的 %TEMP%。
# 运行期强依赖 (certifi 根证书/core 源码/Tk 脚本库/assets/DLL) 全部在这里; 长驻进程
# 存活期间 %TEMP% 会被系统/清理工具扫空, 未锁定的数据文件先丢 -> 之后新的上游 TLS
# 握手全部 curl (77)、内核无法重载、Tk 对话框缺脚本。引导器自行展开 %VAR% 并建目录树;
# 强杀/断电残留的 _MEI* 引导器不回收, 由 app.py 启动时清理
RUNTIME_TMPDIR = r'%LOCALAPPDATA%\MeiCodexHelper\runtime'

# 单文件 exe: GUI + 内核(core 以数据打包, 运行时 _MEIPASS/core 导入)
# core/*.py 不参与 PyInstaller 静态分析, 其依赖 (含 http.server 等按需打包的标准库) 须逐一声明
sep = ';' if os.name == 'nt' else ':'
hidden = [
    'curl_cffi',
    'cryptography', 'cryptography.x509',
    'cryptography.hazmat.primitives.hashes',
    'cryptography.hazmat.primitives.serialization',
    'cryptography.hazmat.primitives.asymmetric.rsa',
    'http.server', 'queue', 'datetime', 'ipaddress',
]
cmd = [sys.executable, '-m', 'PyInstaller', '--onefile', '--windowed', '--noconfirm', '--clean',
       '--name', 'MeiCodexHelper', '--icon', 'assets/icon.ico',
       '--runtime-tmpdir', RUNTIME_TMPDIR,
       f'--add-data', f'..{os.sep}core{sep}core',
       f'--add-data', f'assets{sep}assets']
for m in hidden:
    cmd += ['--hidden-import', m]
run(cmd + ['app.py'])

# 分发包: 单 exe + README
zipname = f'dist/MeiCodexHelper-{VERSION}-windows.zip'
readme = os.path.join(ROOT, '..', 'README.md')
with zipfile.ZipFile(zipname, 'w', zipfile.ZIP_DEFLATED) as z:
    z.write('dist/MeiCodexHelper.exe', 'MeiCodexHelper/MeiCodexHelper.exe')
    if os.path.exists(readme):
        z.write(readme, 'MeiCodexHelper/README.md')
print(f'构建完成: {zipname}')
