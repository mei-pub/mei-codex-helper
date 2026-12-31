#!/usr/bin/env python3
"""ChatGPT China Helper — TLS 自适应 CONNECT 代理 (默认 8944)
解决 codex 环境代理机制强制改写 HTTPS_PROXY scheme (https://) 的兼容问题:
首字节嗅探 — 0x16(TLS) 则先用本地受信证书做 TLS 剥离再按 HTTP CONNECT 处理; 否则纯 HTTP 代理。
CONNECT 上游经 SOCKS5 隧道到目标; 回环目标直连。参数见 config.json。"""
import socket, ssl, threading, json, os, time, re as _re

import sys as _sys
_sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import paths  # noqa: E402  (core 层共享路径模块)

AS_DIR = paths.AS_DIR
try:
    _c = json.load(open(os.path.join(AS_DIR, 'config.json')))
except Exception:
    _c = {}

LISTEN_PORT = int(_c.get('connect_proxy_port', 8944))
SOCKS_HOST = _c.get('proxy_socks_host', _c.get('clash_socks_host', '127.0.0.1'))
SOCKS_PORT = int(_c.get('proxy_socks_port', _c.get('clash_socks_port', 7890)))
SOCKS = (SOCKS_HOST, SOCKS_PORT)
MITM_HOSTS = set()
MITM_UP_HOST = _c.get('upstream_host', 'chatgpt.com')
MITM_IMPERSONATE = _c.get('impersonate', 'safari17_0')
MITM_ENABLED = bool(_c.get('mitm_upstream', True))
RELAY_TLS_PORT = int(_c.get('relay_tls_port', 8943))
MITM_DIRECT_PORT = int(_c.get('mitm_direct_port', 8946))
if MITM_ENABLED:
    MITM_HOSTS.add(MITM_UP_HOST)
CERTS = os.path.join(AS_DIR, 'certs')
CERT = os.path.join(CERTS, 'cert.pem')
KEY = os.path.join(CERTS, 'key.pem')
LOG = os.path.join(AS_DIR, 'logs', 'tlsproxy.log')
LISTEN = ('127.0.0.1', LISTEN_PORT)
WS_HANDSHAKE_TIMEOUT = 30   # 秒; 仅用于读上游 WS 握手响应, 之后转阻塞透传


# ---------- MITM (chatgpt.com 专用) ----------
# 目的: 让 codex base_url 直接使用 https://chatgpt.com (真实 origin, 满足
# 远程控制注册挑战的 origin 绑定), 流量经本代理解密后以 Safari 指纹转发,
# 绕过 CF 对机房 IP 非浏览器指纹的拦截。证书由本地 CA 现场签发
# (客户端经 SSL_CERT_FILE/CODEX_CA_CERTIFICATE 信任该 CA)。
_mitm_lock = threading.Lock()
_mitm_cache = {}            # host -> (certfile, keyfile)


def _mitm_cert_usable(cert_p, ca_cert):
    """缓存的 MITM 证书须由当前 CA 签发且带 SKI/AKI: rustls(codex) 严格校验会拒绝
    缺 AKI 的叶证书 (同 certs.py), CA 重新生成后旧缓存也必须重签。"""
    try:
        from cryptography import x509 as _x
        from cryptography.hazmat.primitives.asymmetric import padding as _pad
        from cryptography.x509.oid import ExtensionOID as _eo
        cert = _x.load_pem_x509_certificate(open(cert_p, 'rb').read())
        for oid in (_eo.SUBJECT_KEY_IDENTIFIER, _eo.AUTHORITY_KEY_IDENTIFIER):
            cert.extensions.get_extension_for_oid(oid)
        ca_cert.public_key().verify(cert.signature, cert.tbs_certificate_bytes,
                                    _pad.PKCS1v15(), cert.signature_hash_algorithm)
        return True
    except Exception:
        return False


def _mitm_cert_paths(host):
    with _mitm_lock:
        if host in _mitm_cache:
            return _mitm_cache[host]
        cdir = os.path.join(AS_DIR, 'certs')
        cert_p = os.path.join(cdir, f'mitm-{host}.pem')
        key_p = os.path.join(cdir, f'mitm-{host}.key')
        import datetime
        from cryptography import x509 as _x
        ca_cert = _x.load_pem_x509_certificate(open(os.path.join(cdir, 'ca.pem'), 'rb').read())
        if not (os.path.exists(cert_p) and os.path.exists(key_p) and _mitm_cert_usable(cert_p, ca_cert)):
            from cryptography.hazmat.primitives import hashes as _h, serialization as _s
            from cryptography.hazmat.primitives.asymmetric import rsa as _rsa
            from cryptography.x509.oid import NameOID as _n
            from cryptography.hazmat.primitives.serialization import load_pem_private_key
            ca_priv = load_pem_private_key(open(os.path.join(cdir, 'ca.key'), 'rb').read(), password=None)
            key = _rsa.generate_private_key(public_exponent=65537, key_size=2048)
            now = datetime.datetime.now(datetime.timezone.utc)
            cert = (_x.CertificateBuilder()
                    .subject_name(_x.Name([_x.NameAttribute(_n.COMMON_NAME, host)]))
                    .issuer_name(ca_cert.subject)
                    .public_key(key.public_key())
                    .serial_number(_x.random_serial_number())
                    .not_valid_before(now - datetime.timedelta(days=1))
                    .not_valid_after(now + datetime.timedelta(days=3650))
                    .add_extension(_x.BasicConstraints(ca=False, path_length=None), critical=True)
                    .add_extension(_x.KeyUsage(digital_signature=True, key_cert_sign=False, crl_sign=False,
                                               content_commitment=False, key_encipherment=True,
                                               data_encipherment=False, key_agreement=False,
                                               encipher_only=False, decipher_only=False), critical=True)
                    .add_extension(_x.ExtendedKeyUsage([_x.oid.ExtendedKeyUsageOID.SERVER_AUTH]),
                                   critical=False)
                    .add_extension(_x.SubjectKeyIdentifier.from_public_key(key.public_key()),
                                   critical=False)
                    .add_extension(_x.AuthorityKeyIdentifier.from_issuer_public_key(ca_cert.public_key()),
                                   critical=False)
                    .add_extension(_x.SubjectAlternativeName([_x.DNSName(host)]), critical=False)
                    .sign(ca_priv, _h.SHA256()))
            open(cert_p, 'wb').write(cert.public_bytes(_s.Encoding.PEM))
            open(key_p, 'wb').write(key.private_bytes(_s.Encoding.PEM, _s.PrivateFormat.TraditionalOpenSSL,
                                                       _s.NoEncryption()))
        _mitm_cache[host] = (cert_p, key_p)
        return _mitm_cache[host]


def _mitm_upstream_request(method, path, headers_lines, body):
    """解密后的明文请求 -> 本地 relay(连接池+Safari) -> 真实上游 -> (status, headers, body)
    直接经 socks 的路径保留为回退(出口新握手可用时)。
    curl_cffi 的 Session 非线程安全 (见 relay.py 会话池注释): 每请求独占一个 Session, 用完即关。"""
    from curl_cffi import requests as _cr
    hs = {'Host': MITM_UP_HOST}
    for l in headers_lines:
        if ':' not in l:
            continue
        k, v = l.split(':', 1)
        k = k.strip()
        if k.lower() in ('host', 'connection', 'proxy-connection', 'content-length', 'transfer-encoding',
                         'accept-encoding'):
            continue
        hs[k] = v.strip()
    ca = os.path.join(AS_DIR, 'certs', 'ca.pem')
    sess = _cr.Session()
    try:
        try:
            r = sess.request(method, f'https://127.0.0.1:{RELAY_TLS_PORT}{path}', headers=hs, data=body,
                             verify=ca, allow_redirects=False, timeout=300)
        except Exception:
            # 回退: 出口直连(新握手可用时)
            r = sess.request(method, f'https://{MITM_UP_HOST}{path}', headers=hs, data=body,
                             proxies={'http': f'socks5h://{SOCKS[0]}:{SOCKS[1]}',
                                      'https': f'socks5h://{SOCKS[0]}:{SOCKS[1]}'},
                             impersonate=MITM_IMPERSONATE, allow_redirects=False, timeout=300)
        return r.status_code, list(r.headers.items()), r.content or b''
    finally:
        sess.close()


def _api_path(path):
    """与 relay.map_path 同构: 把裸 API 路径规整到 /backend-api 前缀。
    base_url 用真实域时, 客户端发出的是 /wham/… 这类裸路径 —— HTTP 请求经 relay 会被补前缀,
    而 WS 握手是原样转发: 不补就落到网页前端, 上游回 200 而非 101
    (受控端注册 WS 因此握手失败、refresh→重连循环)。"""
    if path.startswith('/api/'):
        path = path[4:]
    if not path.startswith('/.well-known') and not path.startswith('/backend-api'):
        path = '/backend-api' + path
    return path


def _mitm_serve(conn, host):
    """MITM 主循环: TLS 解密 -> HTTP 请求转发; WebSocket 升级则转原始隧道"""
    cert_p, key_p = _mitm_cert_paths(host)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(cert_p, key_p)
    try:
        tls = ctx.wrap_socket(conn, server_side=True)
    except ssl.SSLEOFError:
        return  # 连接即断 (探测/客户端放弃), 非握手错误
    except (ssl.SSLError, OSError) as e:
        log(f'MITM {host} 握手失败: {type(e).__name__} {str(e)[:70]}')  # 客户端拒绝本地 CA 签发的证书等
        return
    # 升级为 WS 的 CONNECT 命中 MITM 时: 转原始隧道 (Safari 无法承载 WS)
    def _maybe_ws(first_req):
        return _re.search(rb'(?i)^upgrade:\s*websocket', first_req, _re.M) is not None

    buf = b''
    while True:
        # 读一个完整请求头
        while b'\r\n\r\n' not in buf:
            d = tls.recv(65536)
            if not d:
                return
            buf += d
            if len(buf) > (1 << 20):
                return
        head, rest = buf.split(b'\r\n\r\n', 1)
        lines = head.decode('latin1').split('\r\n')
        parts = lines[0].split()
        if len(parts) < 3:
            return
        method, path = parts[0], parts[1]
        # body (Content-Length)
        clen = 0
        for l in lines[1:]:
            if l.lower().startswith('content-length:'):
                clen = int(l.split(':', 1)[1])
        body = rest
        while len(body) < clen:
            d = tls.recv(65536)
            if not d:
                break
            body += d
        buf = body[clen:]
        if _maybe_ws(head):
            # WS: 桥接到真实 host 的 TLS, 原样转发握手, 101 及后续帧双向透传
            # (仅请求行的路径按 _api_path 规整, 其余头部不动)
            up_head = ('\r\n'.join([f'{method} {_api_path(path)} {parts[2]}'] + lines[1:])).encode('latin1')
            t0 = time.time()
            try:
                up = socks5_connect(host, 443)
                uptls = ssl.create_default_context().wrap_socket(up, server_hostname=host)
                uptls.sendall(up_head + b'\r\n\r\n' + body[:clen])
                # 握手响应先限时读到状态行再转透传 (对齐 relay 的 "WS … -> 101"):
                # 远程控制等连接失败时, 日志里能看到上游的真实回应 (401/403/429…) 而非只有"隧道结束"
                uptls.settimeout(WS_HANDSHAKE_TIMEOUT)
                rbuf = b''
                while b'\r\n\r\n' not in rbuf:
                    d = uptls.recv(65536)
                    if not d:
                        raise OSError('上游在握手响应前断开')
                    rbuf += d
            except OSError as e:
                # socket.timeout / SSLError 均为 OSError 子类; 给客户端一个明确的 502 而非直接断开
                try:
                    tls.sendall(b'HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
                except OSError:
                    pass
                log(f'MITM WS {path} -> 上游失败 {type(e).__name__}: {str(e)[:70]} '
                    f'[{int((time.time() - t0) * 1000)}ms]')
                return
            status_line = rbuf.split(b'\r\n', 1)[0].decode('latin1', 'replace')[:40]
            log(f'MITM WS {path} -> {status_line} [{int((time.time() - t0) * 1000)}ms]')
            # 长连接桥须全程阻塞: CONNECT 入口处 handle() 的 20s 读超时仍挂在 tls 上
            # (其 settimeout(None) 排在本函数返回之后, 到不了这里), 静默 20s 即被掐断
            tls.settimeout(None)
            uptls.settimeout(None)
            try:
                tls.sendall(rbuf)
            except OSError:
                return  # 客户端在等握手响应期间已放弃
            ended = []      # 先结束的一侧: client=本地客户端先断(超时放弃/退出), upstream=上游或代理链路先断
            _lk = threading.Lock()

            def _p(a, b, side):
                reason = 'eof'
                try:
                    while True:
                        d = a.recv(65536)
                        if not d:
                            break
                        b.sendall(d)
                except OSError as e:
                    reason = type(e).__name__
                finally:
                    with _lk:
                        ended.append(f'{side}({reason})')
                    try:
                        b.shutdown(socket.SHUT_WR)
                    except OSError:
                        pass
            t1 = threading.Thread(target=_p, args=(tls, uptls, 'client'), daemon=True)
            t2 = threading.Thread(target=_p, args=(uptls, tls, 'upstream'), daemon=True)
            t1.start(); t2.start(); t1.join(); t2.join()
            log(f'MITM WS {path} 隧道结束 {int(time.time() - t0)}s 先断={ended[0] if ended else "?"}')
            return
        # 普通请求: Safari 指纹转发
        try:
            status, rheaders, rbody = _mitm_upstream_request(method, path, lines[1:], body[:clen])
        except Exception as e:
            tls.sendall(b'HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
            log(f'MITM {method} {path} 失败: {e}')
            return
        reason = {200: 'OK', 204: 'No Content', 301: 'Moved Permanently', 302: 'Found',
                  304: 'Not Modified', 400: 'Bad Request', 401: 'Unauthorized', 403: 'Forbidden',
                  404: 'Not Found', 405: 'Method Not Allowed', 409: 'Conflict', 429: 'Too Many Requests',
                  500: 'Internal Server Error', 502: 'Bad Gateway', 503: 'Service Unavailable'}.get(status, 'X')
        out = [f'HTTP/1.1 {status} {reason}']
        skip = {'connection', 'transfer-encoding', 'content-length', 'content-encoding', 'keep-alive', 'upgrade'}
        for k, v in rheaders:
            if k.lower() in skip:
                continue
            out.append(f'{k}: {v}')
        resp = ('\r\n'.join(out) + f'\r\nContent-Length: {len(rbody)}\r\nConnection: close\r\n\r\n').encode('latin1') + rbody
        tls.sendall(resp)
        log(f'MITM {method} {path} -> {status}')
        return  # Connection: close 语义, 单请求单连接 (客户端会重连)


def log(m):
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        with open(LOG, 'a', encoding='utf-8') as f:
            f.write(time.strftime('%H:%M:%S ') + m + '\n')
    except OSError:
        pass


def socks5_connect(host, port, timeout=15):
    if host in ('127.0.0.1', 'localhost', '::1'):   # 回环直连(如 8943 relay 自身)
        s = socket.create_connection((host, port), timeout)
        s.settimeout(None)
        return s
    s = socket.create_connection(SOCKS, timeout)
    s.settimeout(timeout)
    s.sendall(b'\x05\x01\x00')
    r = s.recv(2)
    if r != b'\x05\x00':
        raise OSError('socks greeting failed: ' + repr(r))
    hb = host.encode()
    s.sendall(b'\x05\x01\x00\x03' + bytes([len(hb)]) + hb + port.to_bytes(2, 'big'))
    hdr = s.recv(4)
    if len(hdr) < 4 or hdr[1] != 0:
        raise OSError('socks connect failed: ' + repr(hdr))
    atyp = hdr[3]
    skip = {1: 4, 4: 16}.get(atyp, 0)
    if atyp == 3:
        skip = 1 + s.recv(1)[0]
    while skip > 0:
        d = s.recv(skip)
        if not d:
            break
        skip -= len(d)
    s.recv(2)
    s.settimeout(None)
    return s


def pump(a, b):
    try:
        while True:
            d = a.recv(65536)
            if not d:
                break
            b.sendall(d)
    except OSError:
        pass
    finally:
        for x in (a, b):
            try:
                x.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


def handle(conn):
    try:
        conn.settimeout(20)
        first = conn.recv(1, socket.MSG_PEEK)
        if first == b'\x16':
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            ctx.load_cert_chain(CERT, KEY)
            try:
                conn = ctx.wrap_socket(conn, server_side=True)
            except (ssl.SSLError, OSError) as e:
                log(f'TLS握手失败: {str(e)[:60]}')
                return
        elif first == b'':
            return
        head = b''
        while b'\r\n\r\n' not in head:
            d = conn.recv(65536)
            if not d:
                return
            head += d
            if len(head) > 16384:
                return
        line = head.split(b'\r\n', 1)[0].decode('latin1')
        parts = line.split()
        if len(parts) < 2 or parts[0].upper() != 'CONNECT':
            conn.sendall(b'HTTP/1.1 405 Only CONNECT\r\nContent-Length: 0\r\n\r\n')
            return
        host, _, port = parts[1].rpartition(':')
        port = int(port or 443)
        try:
            up = socks5_connect(host, port)
        except OSError as e:
            log(f'CONNECT {host}:{port} 失败 {e}')
            conn.sendall(b'HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n')
            return
        conn.sendall(b'HTTP/1.1 200 Connection Established\r\n\r\n')
        if MITM_ENABLED and host in MITM_HOSTS and port == 443:
            try:
                nxt = conn.recv(1, socket.MSG_PEEK)
            except OSError:
                nxt = b''
            if nxt == bytes([0x16]):   # 隧道内 TLS: 走 MITM
                log(f'CONNECT {host}:{port} [MITM]')
                try:
                    up.close()  # MITM 自建上游: 立即释放上面为普通隧道预拨的连接 (长连接期间不再白占代理链路)
                except OSError:
                    pass
                _mitm_serve(conn, host)
                return
        log(f'CONNECT {host}:{port} ({"TLS" if first == bytes([0x16]) else "plain"})')
        conn.settimeout(None)  # 隧道为长连接: 静默期(上传/生图/长轮询)不因 20s 读超时被掐断
        t1 = threading.Thread(target=pump, args=(conn, up), daemon=True)
        t2 = threading.Thread(target=pump, args=(up, conn), daemon=True)
        t1.start(); t2.start(); t1.join(); t2.join()
    except OSError:
        pass
    finally:
        try:
            conn.close()
        except OSError:
            pass


def start_listener():
    """创建监听 socket (CLI main 与宿主 GUI 线程共用); 关闭 socket 即停止服务。"""
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(LISTEN)
    srv.listen(128)
    log(f'tls-adaptive connect proxy on {LISTEN} via socks5 {SOCKS}')
    return srv


def accept_loop(srv):
    while True:
        try:
            c, _ = srv.accept()
        except OSError:
            return  # listener 关闭
        threading.Thread(target=handle, args=(c,), daemon=True).start()


def _mitm_direct_loop(direct):
    while True:
        c, _ = direct.accept()
        threading.Thread(target=_mitm_serve, args=(c, MITM_UP_HOST), daemon=True).start()


def main():
    # 直连 MITM 监听: hosts+pf(443->本端口) 钉住后, 不认代理的 Node 客户端直达
    try:
        direct = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        direct.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        direct.bind(('127.0.0.1', MITM_DIRECT_PORT))
        direct.listen(64)
        threading.Thread(target=_mitm_direct_loop, args=(direct,), daemon=True).start()
        log(f'MITM direct TLS listener on 127.0.0.1:{MITM_DIRECT_PORT} (for {MITM_UP_HOST})')
    except OSError as e:
        log(f'MITM direct listener 绑定失败 :{MITM_DIRECT_PORT}: {e}')
    accept_loop(start_listener())


if __name__ == '__main__':
    main()
