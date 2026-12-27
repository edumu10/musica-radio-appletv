"""API de la app «Música y Radio» (Apple TV) dentro del panel de descargas del Mint.

Antes era el «Descargador» de Docker (ytdl, LXC dockge 192.168.8.165:8090). Ahora
app.py del panel lo arranca en el puerto 8090 del Mint, en el mismo proceso, y:

- lee y escribe directamente en las carpetas del Mint (disco del router montado en
  /mnt/nas/router, discos USB...), sin WebDAV, SMB ni contraseñas;
- manda las descargas de YouTube y Real-Debrid a las colas del panel: la tele y la
  página web comparten cola, historial, carpetas y token de Real-Debrid;
- Spotify y podcasts los baja él mismo y los apunta en el historial del panel.

Las rutas /api/... y sus respuestas son las mismas que ya usaba la app.
"""
import asyncio, hashlib, json, os, shutil, signal, subprocess, tempfile, posixpath, re, threading, time, unicodedata, uuid, urllib.request, urllib.parse, base64
import urllib.error
from datetime import datetime, timezone, timedelta
from email.utils import formatdate
from flask import Flask, request, jsonify, send_file, Response
import yt_dlp
import ytopts

app = Flask(__name__)
# Solo red de casa: fuera de la LAN/Tailscale, 403 (ver red_local.py).
try:
    import red_local as _red_local
    _red_local.registrar_guardia(app)
except Exception:
    pass
DATA = os.environ.get('YTDL_DATA') or os.path.join(os.path.dirname(os.path.abspath(__file__)), 'datos-tv')
CONF = os.path.join(DATA, 'config.json')
JOBS = {}
LOCK = threading.Lock()

# Lo que borra o cambia claves pide el usuario y la clave del panel, si están puestos.
# El resto (ver vídeos, buscar, descargar) sigue abierto dentro de casa.
RUTAS_CON_CLAVE = {'/api/videos/delete', '/api/rd/config', '/api/spotify/config'}

@app.before_request
def _pedir_clave():
    if request.method != 'POST' or request.path not in RUTAS_CON_CLAVE:
        return None
    from red_local import clave_correcta
    if clave_correcta(request.authorization, _ajustes()):
        return None
    return jsonify({'ok': False, 'error': 'Hace falta la clave del panel. En la tele: Ajustes → '
                    'Descargador → usuario y clave.'}), 401

# --- Enlace con el panel ----------------------------------------------------
# app.py llama a conectar() con: ajustes, historial, cola_yt (ColaYouTube),
# yt (Trabajo de YouTube), rd (GestorRD), actualizar() y ocupado().
# Sin panel (tests) el módulo funciona solo, con las carpetas por defecto.
PANEL = None

def conectar(panel):
    global PANEL
    PANEL = panel

def _ajustes():
    if PANEL is not None:
        try:
            return PANEL.ajustes.cargar()
        except Exception:
            return {}
    return {}

# Carpetas de la app (sección "tv" de ajustes.json; se pueden cambiar ahí).
TV_DIRS = {
    'videos': '/mnt/nas/router/Videos/Youtube',          # vídeos de YouTube que ve la tele
    'musica_youtube': '/mnt/nas/router/Musica/YouTube',  # YouTube «solo audio» (MP3)
    'podcasts': '/mnt/nas/router/Musica/Podcasts',       # episodios de podcasts
}

def tv_dir(clave):
    env = os.environ.get('TV_' + clave.upper())
    val = env or (_ajustes().get('tv') or {}).get(clave) or TV_DIRS[clave]
    return val.rstrip('/') or '/'

PANEL_URL = os.environ.get('PANEL_URL', 'http://192.168.8.113:8080')
NO_DISK = ('No encuentro la carpeta de vídeos del disco del router en el Mint. Mira en el panel '
           f'({PANEL_URL} → Ajustes) si el disco del router está montado (sudo mount -a).')

def local_url(path):
    """Carpeta local -> 'file:///ruta/' (el resto del código trabaja con URL de carpeta)."""
    return 'file://' + urllib.parse.quote(path.rstrip('/')) + '/'

def url_path(url):
    parts = urllib.parse.urlsplit(url)
    if parts.scheme != 'file':
        raise ValueError('ruta no local: ' + url[:80])
    return urllib.parse.unquote(parts.path)

def normalize_base(u):
    u = (u or '').strip()
    if u.startswith('/'): u = local_url(u)
    if u and not u.endswith('/'): u += '/'
    return u

def load_conf():
    try:
        c = json.load(open(CONF))
    except Exception:
        c = {}
    c['base'] = local_url(tv_dir('videos'))
    c['music_base'] = local_url(tv_dir('musica_youtube'))
    # Antes era el usuario del disco del router; ahora el disco es una carpeta del
    # Mint y no hay contraseñas. Se deja como marca de «disco configurado».
    c['user'] = 'mint'
    return c

def save_conf(c):
    os.makedirs(DATA, exist_ok=True)
    c = {k: v for k, v in c.items() if k not in ('base', 'music_base', 'user', 'password')}
    fd = os.open(CONF, os.O_WRONLY|os.O_CREAT|os.O_TRUNC, 0o600)
    with os.fdopen(fd,'w') as f: json.dump(c,f)

def _ydl(opts):
    """YoutubeDL con las opciones comunes del Mint (IPv4, Deno, cookies si las hay)."""
    return yt_dlp.YoutubeDL(ytopts.con_comunes(opts))

def ydl_opts(extra=None):
    o = {'quiet': True, 'no_warnings': True, 'skip_download': True}
    if extra: o.update(extra)
    return o


@app.route('/api/radio/search')
def radio_search():
    q = request.args.get('q','').strip()
    if not q: return jsonify([])
    params = urllib.parse.urlencode({'name': q, 'limit': 30, 'hidebroken': 'true',
                                     'order': 'clickcount', 'reverse': 'true'})
    last = None
    for host in ('de1.api.radio-browser.info', 'de2.api.radio-browser.info',
                 'all.api.radio-browser.info'):
        try:
            req = urllib.request.Request(
                f'https://{host}/json/stations/search?{params}',
                headers={'User-Agent': 'MusicaRadioTV/0.3 (descargador de casa)'})
            with urllib.request.urlopen(req, timeout=15) as r:
                arr = json.loads(r.read().decode())
            out = []
            for e in arr:
                url = e.get('url_resolved') or e.get('url') or ''
                name = (e.get('name') or '').strip()
                if not name or not url: continue
                country = e.get('country') or ''
                out.append({'name': f"{name} ({country})" if country else name, 'url': url})
            return jsonify(out)
        except Exception as ex:
            last = ex
    return jsonify({'error': str(last)[:300]}), 502

@app.route('/api/search')
def search():
    q = request.args.get('q','').strip()
    if not q: return jsonify([])
    try:
        with _ydl(ydl_opts({'extract_flat': True})) as y:
            info = y.extract_info(f'ytsearch20:{q}', download=False)
        out = []
        for e in info.get('entries') or []:
            if not e: continue
            out.append({'id': e.get('id'), 'title': e.get('title'),
                        'channel': e.get('channel') or e.get('uploader'), 'channel_id': e.get('channel_id'), 'channel_url': e.get('channel_url') or e.get('uploader_url'),
                        'duration': e.get('duration'),
                        'thumbnail': (e.get('thumbnails') or [{}])[-1].get('url') if e.get('thumbnails') else f"https://i.ytimg.com/vi/{e.get('id')}/hqdefault.jpg"})
        return jsonify(out)
    except Exception as ex:
        return jsonify({'error': str(ex)[:300]}), 502

@app.route('/api/info/<vid>')
def info(vid):
    try:
        with _ydl(ydl_opts()) as y:
            i = y.extract_info(f'https://www.youtube.com/watch?v={vid}', download=False)
        # Mejor progresivo mp4 <=1080p para AVPlayer
        fmts = [f for f in i.get('formats') or []
                if f.get('vcodec') not in (None,'none') and f.get('acodec') not in (None,'none')
                and (f.get('height') or 0) <= 1080 and f.get('url')]
        fmts.sort(key=lambda f: (f.get('height') or 0, f.get('tbr') or 0), reverse=True)
        stream = fmts[0]['url'] if fmts else i.get('url')
        return jsonify({'id': vid, 'title': i.get('title'), 'channel': i.get('channel') or i.get('uploader'),
                        'duration': i.get('duration'), 'stream': stream,
                        'height': fmts[0].get('height') if fmts else None})
    except Exception as ex:
        return jsonify({'error': str(ex)[:300]}), 502


CHAN = os.path.join(DATA, 'channels.json')
def load_channels():
    try: return json.load(open(CHAN))
    except Exception: return []
def save_channels(ch):
    os.makedirs(DATA, exist_ok=True)
    fd = os.open(CHAN, os.O_WRONLY|os.O_CREAT|os.O_TRUNC, 0o600)
    with os.fdopen(fd,'w') as f: json.dump(ch,f)

def channel_videos_url(url='', channel_id=''):
    if channel_id: return f'https://www.youtube.com/channel/{channel_id}/videos'
    u = (url or '').strip()
    if not u: return ''
    if not u.startswith('http'): u = 'https://www.youtube.com/' + u.lstrip('/')
    if '/videos' not in u and '/watch' not in u: u = u.rstrip('/') + '/videos'
    return u

def fetch_channel_videos(url, limit=20):
    with _ydl(ydl_opts({'extract_flat': True, 'playlistend': limit})) as y:
        info = y.extract_info(url, download=False)
    vids = []
    for e in info.get('entries') or []:
        if not e or not e.get('id'): continue
        vids.append({'id': e['id'], 'title': e.get('title') or '?',
                     'channel': e.get('channel') or e.get('uploader') or info.get('channel') or info.get('uploader') or info.get('title') or '',
                     'duration': e.get('duration') or 0,
                     'thumbnail': f"https://i.ytimg.com/vi/{e['id']}/hqdefault.jpg"})
    name = info.get('channel') or info.get('uploader') or info.get('title') or ''
    cid = info.get('channel_id') or info.get('id') or url
    return name, cid, vids

@app.route('/api/sponsorblock/<vid>')
def sponsorblock(vid):
    cats = json.dumps(['sponsor','selfpromo','interaction'])
    url = 'https://sponsor.ajay.app/api/skipSegments?' + urllib.parse.urlencode({'videoID': vid, 'categories': cats})
    try:
        req = urllib.request.Request(url, headers={'User-Agent': 'MusicaRadioTV/1.0'})
        with urllib.request.urlopen(req, timeout=15) as r:
            data = json.loads(r.read().decode())
        return jsonify([{'start': d['segment'][0], 'end': d['segment'][1], 'category': d.get('category','')}
                        for d in data if d.get('segment')])
    except Exception:
        return jsonify([])

@app.route('/api/channels', methods=['GET','POST'])
def channels():
    if request.method == 'GET':
        return jsonify(load_channels())
    body = request.get_json(force=True, silent=True) or {}
    url = channel_videos_url(body.get('url',''), body.get('channel_id',''))
    if not url: return jsonify({'error':'falta url o channel_id del canal'}), 400
    try:
        name, cid, vids = fetch_channel_videos(url)
    except Exception as ex:
        return jsonify({'error': str(ex)[:300]}), 502
    ch = load_channels()
    if any(c['id'] == cid for c in ch):
        return jsonify({'error':'ya sigues ese canal', 'channels': ch}), 409
    entry = {'id': cid, 'name': body.get('name') or name, 'url': url,
             'auto': bool(body.get('auto')), 'quality': body.get('quality') or '1080',
             'seen': [v['id'] for v in vids], 'new': [], 'last_check': int(time.time())}
    ch.append(entry); save_channels(ch)
    return jsonify(entry)

@app.route('/api/channels/unfollow', methods=['POST'])
def unfollow():
    body = request.get_json(force=True, silent=True) or {}
    ch = [c for c in load_channels() if c['id'] != body.get('id')]
    save_channels(ch); return jsonify(ch)

@app.route('/api/channels/auto', methods=['POST'])
def channel_auto():
    body = request.get_json(force=True, silent=True) or {}
    ch = load_channels()
    for c in ch:
        if c['id'] == body.get('id'):
            c['auto'] = bool(body.get('auto'))
            if body.get('quality'): c['quality'] = body['quality']
    save_channels(ch); return jsonify(ch)

@app.route('/api/channels/seen', methods=['POST'])
def channel_seen():
    body = request.get_json(force=True, silent=True) or {}
    ch = load_channels()
    for c in ch:
        if body.get('channel_id') and c['id'] != body['channel_id']: continue
        if body.get('video_id'):
            c['new'] = [v for v in c.get('new',[]) if v['id'] != body['video_id']]
            if body['video_id'] not in c['seen']: c['seen'].append(body['video_id'])
        else:
            c['seen'] += [v['id'] for v in c.get('new',[]) if v['id'] not in c['seen']]
            c['new'] = []
    save_channels(ch); return jsonify(ch)

def check_channels():
    ch = load_channels(); changed = False
    for c in ch:
        try:
            name, cid, vids = fetch_channel_videos(c['url'])
        except Exception:
            continue
        fresh = [v for v in vids if v['id'] not in c.get('seen',[]) and v['id'] not in [n['id'] for n in c.get('new',[])]]
        if fresh:
            c['new'] = fresh + c.get('new',[]); changed = True
            if c.get('auto'):
                for v in fresh:
                    queue_youtube(f"https://www.youtube.com/watch?v={v['id']}",
                                  c.get('quality', '1080'), False, False, v['title'])
                    c['seen'].append(v['id'])
                c['new'] = [v for v in c['new'] if v['id'] not in c['seen']]
        c['last_check'] = int(time.time()); changed = True
    if changed: save_channels(ch)
    return ch

@app.route('/api/channels/check', methods=['POST'])
def channels_check():
    return jsonify(check_channels())

def channels_loop():
    while True:
        time.sleep(6*3600)
        try: check_channels()
        except Exception: pass
threading.Thread(target=channels_loop, daemon=True).start()

# --- Disco: carpetas locales del Mint --------------------------------------
# Las funciones conservan el nombre y la forma de cuando el disco del router se
# leía por WebDAV (dav_*), para no tocar el resto del código: ahora todo son
# archivos locales y solo se permite tocar dentro de las carpetas de TV_DIRS.

def _sin_montar(path):
    try:
        from carpetas import nas_sin_montar
    except Exception:
        return None
    try:
        from pathlib import Path
        return nas_sin_montar(Path(path))
    except Exception:
        return None

def _local_target(url, borrar=False):
    path = os.path.realpath(url_path(url))
    claves = ('videos',) if borrar else tuple(TV_DIRS)
    for clave in claves:
        root = os.path.realpath(tv_dir(clave))
        if path == root or path.startswith(root.rstrip(os.sep) + os.sep):
            return path
    raise PermissionError('Fuera de las carpetas de la app: ' + path[:120])

class _LocalResp:
    """Respuesta tipo urllib para un archivo local (GET con Range)."""
    def __init__(self, status=200, fh=None, data=b'', headers=None, remaining=None):
        self.status = status
        self._fh = fh
        self._data = data
        self.headers = headers or {}
        self._left = remaining
    def read(self, n=-1):
        if self._fh is None:
            out, self._data = (self._data, b'') if n is None or n < 0 else (self._data[:n], self._data[n:])
            return out
        if self._left is not None:
            if self._left <= 0:
                return b''
            n = self._left if n is None or n < 0 else min(n, self._left)
        out = self._fh.read(n if n is not None else -1)
        if self._left is not None:
            self._left -= len(out)
        return out
    def close(self):
        if self._fh is not None:
            self._fh.close()
    def __enter__(self): return self
    def __exit__(self, *a): self.close()

def _http_error(url, code, msg):
    return urllib.error.HTTPError(url, code, msg, {}, None)

def _propfind_xml(path, depth):
    def entry(p):
        st = os.stat(p)
        is_dir = os.path.isdir(p)
        href = urllib.parse.quote(p.rstrip('/') + ('/' if is_dir else ''))
        props = ('<d:resourcetype><d:collection/></d:resourcetype>' if is_dir else
                 f'<d:resourcetype/><d:getcontentlength>{st.st_size}</d:getcontentlength>')
        props += f'<d:getlastmodified>{formatdate(st.st_mtime, usegmt=True)}</d:getlastmodified>'
        return props, href
    out = ['<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">']
    props, href = entry(path)
    if os.path.isdir(path):
        try:
            du = shutil.disk_usage(path)
            props += (f'<d:quota-available-bytes>{du.free}</d:quota-available-bytes>'
                      f'<d:quota-used-bytes>{du.total - du.free}</d:quota-used-bytes>')
        except OSError:
            pass
    out.append(f'<d:response><d:href>{href}</d:href><d:propstat><d:prop>{props}</d:prop></d:propstat></d:response>')
    if depth != '0' and os.path.isdir(path):
        for name in sorted(os.listdir(path)):
            if name.startswith('.'):
                continue
            try:
                props, href = entry(os.path.join(path, name))
            except OSError:
                continue
            out.append(f'<d:response><d:href>{href}</d:href><d:propstat><d:prop>{props}</d:prop></d:propstat></d:response>')
    out.append('</d:multistatus>')
    return '\n'.join(out).encode()

def dav_request(method, url, conf, data=None, headers=None):
    path = _local_target(url, borrar=(method == 'DELETE'))
    headers = headers or {}
    if method == 'GET':
        if not os.path.isfile(path):
            raise _http_error(url, 404, 'Not Found')
        size = os.path.getsize(path)
        m = re.match(r'bytes=(\d*)-(\d*)$', (headers.get('Range') or '').strip())
        fh = open(path, 'rb')
        if m and (m.group(1) or m.group(2)) and size:
            if m.group(1):
                start = int(m.group(1)); end = int(m.group(2)) if m.group(2) else size - 1
            else:
                start = max(0, size - int(m.group(2))); end = size - 1
            end = min(end, size - 1)
            if start > end:
                fh.close()
                raise _http_error(url, 416, 'Range Not Satisfiable')
            fh.seek(start)
            n = end - start + 1
            return _LocalResp(206, fh, headers={'Content-Length': str(n),
                              'Content-Range': f'bytes {start}-{end}/{size}'}, remaining=n)
        return _LocalResp(200, fh, headers={'Content-Length': str(size)}, remaining=size)
    if method == 'PROPFIND':
        if not os.path.exists(path):
            raise _http_error(url, 404, 'Not Found')
        return _LocalResp(207, data=_propfind_xml(path, headers.get('Depth', '1')))
    if method == 'PUT':
        os.makedirs(os.path.dirname(path), exist_ok=True)
        tmp = path + '.subiendo'
        with open(tmp, 'wb') as f:
            f.write(data or b'')
        os.replace(tmp, path)
        return _LocalResp(201)
    if method == 'MKCOL':
        os.makedirs(path, exist_ok=True)
        return _LocalResp(201)
    if method == 'DELETE':
        if not os.path.isfile(path):
            raise _http_error(url, 404, 'Not Found')
        os.remove(path)
        return _LocalResp(204)
    raise ValueError(method)

def dav_list(url, conf):
    with dav_request('PROPFIND', url, conf, headers={'Depth':'1'}) as r:
        body = r.read().decode('utf-8','ignore')
    names = re.findall(r'<[^>]*href[^>]*>([^<]+)</', body)
    return [urllib.parse.unquote(n) for n in names]

def dav_mkdir_p(url, conf):
    dav_request('MKCOL', url, conf)

def local_file(base, rel):
    """Ruta local de `rel` dentro de la carpeta `base` (o None si no es local)."""
    try:
        return _local_target(_dav_url(base, rel))
    except Exception:
        return None

def detect_base(conf):
    base = conf.get('base')
    if not base:
        return None
    try:
        path = url_path(base)
    except ValueError:
        return None
    if _sin_montar(path) or not os.path.isdir(path):
        return None
    return base

def sanitize(s):
    s = re.sub(r'[\\/:*?"<>|]', '', s or 'video').strip()
    return s[:120] or 'video'

def run_job(job_id, url, quality='1080', audio=False):
    job = JOBS[job_id]
    conf = load_conf()
    if not conf.get('user'):
        job.update(status='error', error=NO_DISK)
        return
    base = detect_base(conf)
    if audio and base:
        base = conf.get('music_base') or base.replace('Videos/Youtube', 'Musica/YouTube')
        if not base.endswith('/'): base += '/'
        dav_mkdir_p(base, conf)
    if not base:
        job.update(status='error', error=NO_DISK)
        return
    tmp = None
    try:
        job['status'] = 'descargando'
        tmp = '/tmp/ytdl-' + hashlib.sha1(url.encode()).hexdigest()[:12]  # estable: el .part sobrevive al reintento
        os.makedirs(tmp, exist_ok=True)
        def hook(d):
            if d.get('status') == 'downloading' and d.get('total_bytes'):
                job['progress'] = int(d['downloaded_bytes']*100/d['total_bytes'])
        if audio:
            opts = {'quiet': True, 'no_warnings': True, 'outtmpl': tmp + '/%(id)s.%(ext)s',
                    'format': 'bestaudio/best', 'writethumbnail': True, 'progress_hooks': [hook],
                    'postprocessors': [
                        {'key': 'FFmpegExtractAudio', 'preferredcodec': 'mp3', 'preferredquality': '192'},
                        {'key': 'FFmpegMetadata', 'add_metadata': True},
                        {'key': 'EmbedThumbnail'}]}
        else:
            h = {'720': 720, '1080': 1080}.get(str(quality))
            fmt = (f'bestvideo[height<={h}][vcodec^=avc1]+bestaudio[ext=m4a]/best[height<={h}][vcodec^=avc1]'
                   if h else 'bestvideo[ext=mp4]+bestaudio[ext=m4a]/bestvideo+bestaudio/best')
            opts = {'quiet': True, 'no_warnings': True, 'outtmpl': tmp + '/%(id)s.%(ext)s',
                    'format': fmt,
                    'merge_output_format': 'mp4', 'writethumbnail': True,
                    'writesubtitles': True, 'writeautomaticsub': True, 'subtitleslangs': ['es', 'en'],
                    'subtitlesformat': 'srt', 'progress_hooks': [hook], 'ignoreerrors': True,
                    'continuedl': True, 'retries': 10, 'fragment_retries': 10,
                    'writedescription': True}
        # Nunca más de lo que cabe dejando el margen libre (con fusión
        # vídeo+audio se usa hasta ~2× el tamaño: de ahí el /2).
        opts['max_filesize'] = room_left('/tmp') // 2
        with _ydl(opts) as y:
            i = y.extract_info(url, download=True)
        if not i or not any(f for f in os.listdir(tmp)
                            if f.endswith(('.mp4', '.mp3', '.mkv', '.webm', '.m4a'))):
            raise RuntimeError('No se descargó nada (¿vídeo demasiado grande '
                               'para el espacio libre del servicio?)')
        job['title'] = i.get('title'); job['channel'] = i.get('channel') or i.get('uploader')
        channel = sanitize(job['channel'])
        chan_url = base + urllib.parse.quote(channel) + '/' + ('' if audio else 'Season%2001/')
        try: existing = dav_list(chan_url, conf)
        except Exception:
            dav_mkdir_p(chan_url, conf)
            existing = []
        title_clean = sanitize(i.get('title'))
        if any(title_clean.lower() in urllib.parse.unquote(e).lower() for e in existing):
            job.update(status='ya existe', progress=100); return
        if audio:
            stem = title_clean
        else:
            nums = [int(m.group(1)) for e in existing for m in [re.search(r'S01E(\d+)', e)] if m]
            ep = (max(nums)+1) if nums else 1
            stem = f'{channel} - S01E{ep:03d} - {title_clean}'
        job['status'] = 'subiendo al disco'
        for f in sorted(os.listdir(tmp)):
            ext = os.path.splitext(f)[1].lower()
            if ext == '.mp4': name = stem + '.mp4'
            elif ext == '.mp3': name = stem + '.mp3'
            elif ext in ('.jpg','.webp','.png'):
                if audio: continue
                name = stem + '.jpg'
            elif f.endswith('.es.srt'): name = stem + '.es.srt'
            elif f.endswith('.en.srt'): name = stem + '.en.srt'
            elif ext == '.srt': name = stem + '.es.srt'
            else: continue
            with open(os.path.join(tmp,f),'rb') as fh: data = fh.read()
            dav_request('PUT', chan_url + urllib.parse.quote(name), conf, data=data)
        # La descripción sí se guarda, en el .txt junto al vídeo (la lee
        # el panel de detalle de la app). Los comentarios NO se descargan:
        # solo se ven en la ficha de la app vía /api/youtube/comments.
        desc = b'' if audio else (i.get('description') or '').encode()
        if not desc and not audio:
            for f in sorted(os.listdir(tmp)):
                if f.endswith('.description'):
                    with open(os.path.join(tmp, f), 'rb') as fh:
                        desc = fh.read()
                    break
        if desc: dav_request('PUT', chan_url + urllib.parse.quote(stem + '.txt'), conf, data=desc)
        job.update(status='hecho', progress=100, file=f"{channel}/{stem}.{'mp3' if audio else 'mp4'}")
    except Exception as ex:
        job.update(status='error', error=str(ex)[:300])
    finally:
        # Solo se limpia si terminó bien; si falló, el .part queda para
        # que el reintento continúe donde iba.
        if tmp and job.get('status') in ('hecho', 'ya existe'):
            shutil.rmtree(tmp, ignore_errors=True)

def run_playlist(job_id, url, quality, audio):
    job = JOBS[job_id]
    conf = load_conf()
    if not conf.get('user'):
        job.update(status='error', error=NO_DISK)
        return
    try:
        job['status'] = 'leyendo lista'
        with _ydl(ydl_opts({'extract_flat': True})) as y:
            info = y.extract_info(url, download=False)
        entries = [e for e in (info.get('entries') or []) if e and e.get('id')]
        job['total'] = min(len(entries), 100)
        if len(entries) > 100:
            job['warning'] = f'La lista tiene {len(entries)} vídeos; se descargan los 100 primeros.'
            entries = entries[:100]
        job['done'] = 0; job['status'] = 'descargando lista'
        for e in entries:
            sub_id = uuid.uuid4().hex[:8]
            JOBS[sub_id] = {'id': sub_id, 'url': f"https://www.youtube.com/watch?v={e['id']}",
                            'status': 'en cola', 'progress': 0, 'title': e.get('title',''), 'playlist': job_id}
            run_job(sub_id, JOBS[sub_id]['url'], quality, audio)
            job['done'] += 1
            job['progress'] = int(job['done']*100/max(job['total'],1))
            job['current'] = e.get('title','')
        job.update(status='hecho', progress=100)
    except Exception as ex:
        job.update(status='error', error=str(ex)[:300])

# Calidades de la app -> calidades del panel (youtube.CALIDADES)
YT_QUALITY = {'360': '360p', '480': '480p', '720': '720p', '1080': '1080p',
              '1440': '1440p', '2160': '2160p (4K)', 'best': 'Mejor disponible'}

def queue_youtube(url, quality='1080', audio=False, playlist=False, title=''):
    """Crea el trabajo que sigue la app. Con el panel conectado, la descarga va a
    la cola de YouTube del panel (la misma que la página web)."""
    quality = str(quality or '1080')
    job_id = uuid.uuid4().hex[:8]
    job = {'id': job_id, 'url': url, 'status': 'en cola', 'progress': 0,
           'title': title or '', 'quality': quality, 'audio': bool(audio),
           'type': 'playlist' if playlist else 'video', 'done': 0, 'total': 0}
    JOBS[job_id] = job
    if PANEL is not None:
        carpeta = tv_dir('musica_youtube') if audio else tv_dir('videos')
        job['cola_id'] = PANEL.cola_yt.anadir_ids(
            [url], carpeta, YT_QUALITY.get(quality, '1080p'), bool(playlist), not audio,
            audio=bool(audio), preguntar=False, origen='tele', titulo=title or '')[0]
    else:
        target = run_playlist if playlist else run_job
        threading.Thread(target=target, args=(job_id, url, quality, bool(audio)), daemon=True).start()
    return job

def _norm_titulo(s):
    s = unicodedata.normalize('NFKD', s or '')
    s = ''.join(c for c in s if not unicodedata.combining(c)).lower()
    return re.sub(r'[^a-z0-9]+', ' ', s).strip()

def find_duplicate(vid='', title='', audio=False):
    """Busca en el disco un vídeo ya descargado aunque tenga otro nombre:
    mismo ID de YouTube en el nombre o título normalizado contenido en el
    nombre del archivo. Devuelve la ruta relativa o None."""
    root = tv_dir('musica_youtube' if audio else 'videos')
    if not os.path.isdir(root):
        return None
    exts = ('.mp3',) if audio else ('.mp4', '.mkv', '.webm')
    titulo = _norm_titulo(title)
    for dirpath, _dirs, files in os.walk(root):
        for name in files:
            if not name.lower().endswith(exts):
                continue
            if vid and vid in name:
                return os.path.relpath(os.path.join(dirpath, name), root)
            if len(titulo) >= 8 and titulo in _norm_titulo(os.path.splitext(name)[0]):
                return os.path.relpath(os.path.join(dirpath, name), root)
    return None

@app.route('/api/download', methods=['POST'])
def download():
    body = request.get_json(force=True, silent=True) or {}
    url = body.get('url') or (f"https://www.youtube.com/watch?v={body['id']}" if body.get('id') else '')
    if not url: return jsonify({'error':'falta url o id'}), 400
    is_playlist = bool(body.get('playlist')) or ('list=' in url and 'watch' not in url) or '/playlist' in url
    if not is_playlist and not body.get('force'):
        m = re.search(r'[?&]v=([\w-]{6,})', url) or re.search(r'youtu\.be/([\w-]{6,})', url)
        dup = find_duplicate(body.get('id') or (m.group(1) if m else ''),
                             body.get('title', ''), bool(body.get('audio')))
        if dup:
            return jsonify({'duplicate': True, 'existing': dup,
                            'error': f'Ya está en el disco: {dup}'}), 409
    job = queue_youtube(url, body.get('quality') or '1080', bool(body.get('audio')),
                        is_playlist, body.get('title', ''))
    return jsonify({k: v for k, v in job.items() if k != 'cola_id'})

def _yt_state(item, job):
    """Copia en `job` (formato de la app) el estado de un enlace de la cola del panel."""
    est = item.get('estado')
    if est == 'descargando':
        t = PANEL.yt
        job['status'] = 'descargando'
        try: job['progress'] = int(t.progreso or 0)
        except Exception: job['progress'] = 0
        if t.estado: job['note'] = str(t.estado)[:160]
        if t.etiqueta:
            job['current'] = str(t.etiqueta)[:160]
            if not job.get('title'): job['title'] = job['current']
    elif est == 'hecho':
        job.update(status='hecho', progress=100, note=item.get('resultado') or '')
    elif est == 'en cola':
        job['status'] = 'en cola'
    else:  # error, cancelado
        job.update(status='error',
                   error=('Cancelado en el panel' if est == 'cancelado' else
                          item.get('resultado') or 'Error (mira el registro en el panel)'))
    return job

def _panel_jobs():
    """Trabajos del panel para /api/jobs: los de la tele y también los de la web."""
    out = []
    if PANEL is None:
        return out
    linked = set()
    for j in list(JOBS.values()):
        if j.get('cola_id'):
            linked.add(j['cola_id'])
            item = PANEL.cola_yt.buscar(j['cola_id'])
            if item is None:
                if j.get('status') not in ('hecho', 'error'):
                    j.update(status='error', error='Quitado de la cola en el panel')
            else:
                _yt_state(item, j)
    for item in list(PANEL.cola_yt.items)[-30:]:
        if item['id'] in linked:
            continue
        job = {'id': 'yt-' + item['id'], 'url': item.get('url'), 'title': item.get('titulo') or item.get('url'),
               'status': 'en cola', 'progress': 0, 'type': 'video', 'origin': item.get('origen') or 'web',
               'audio': bool(item.get('audio')), '_folder': item.get('carpeta')}
        out.append(_yt_state(item, job))
    out += _rd_jobs()
    return out

JOB_KINDS = {
    'youtube': ('YouTube', 'Disco del router · Videos/Youtube/<canal>'),
    'rd-pelis': ('Películas RD', 'Disco Pelis del Mint'),
    'rd-series': ('Series RD', 'Disco Series del Mint'),
    'rd-otra': ('Real-Debrid (otra)', 'Carpeta «Otra» del panel'),
    'spotify': ('Canciones Spotify', 'Música del Mint/<artista>/<álbum>'),
    'podcast': ('Podcasts', 'Disco del router · Musica/Podcasts/<podcast>'),
}
def job_kind(j):
    t = j.get('type') or ''
    if t == 'realdebrid':
        return 'rd-' + (j.get('destination') or 'pelis')
    if t in ('spotify', 'podcast'):
        return t
    return 'youtube'
def job_folder(j, conf):
    if j.get('_folder'):
        return j['_folder']
    kind = job_kind(j)
    if kind == 'youtube':
        return (tv_dir('musica_youtube') if j.get('audio') else tv_dir('videos')) + '/<canal>'
    if kind.startswith('rd-'):
        key = kind[3:]
        return (_ajustes().get('realdebrid') or {}).get(key) or JOB_KINDS[kind][1]
    if kind == 'spotify':
        return sp_conf()['dest'] + '/<artista>/<álbum>'
    return tv_dir('podcasts') + '/<podcast>'
@app.route('/api/jobs')
def jobs():
    conf = load_conf()
    out = []
    try:
        extra = _panel_jobs()
    except Exception:
        extra = []
    for j in list(JOBS.values())[-40:] + extra:
        d = {k: v for k, v in j.items() if k not in ('link', 'cola_id', '_folder')}
        d['kind'] = job_kind(j)
        d['kind_label'] = JOB_KINDS.get(d['kind'], (d['kind'], ''))[0]
        d['folder'] = job_folder(j, conf)
        if d.get('status') == 'error':
            hint = _ytdlp_error_hint(d.get('error') or d.get('note') or '')
            if hint:
                d['ytdlp_hint'] = hint
        out.append(d)
    return jsonify(out)

@app.route('/api/config', methods=['GET','POST'])
def config():
    # Ya no hay nada que configurar aquí: las carpetas son las del Mint
    # (sección "tv" de ajustes.json) y las claves se meten en el panel.
    c = load_conf()
    base = detect_base(c)
    return jsonify({'user': '', 'base': c['base'], 'detected_base': base,
                    'music_base': c['music_base'], 'configured': bool(base),
                    'carpetas': {k: tv_dir(k) for k in TV_DIRS}, 'panel': PANEL_URL})

@app.route('/')
def index():
    c = load_conf()
    base = detect_base(c)
    estado = (f'✔ Vídeos en {tv_dir("videos")}' if base else '✖ ' + NO_DISK)
    return f"""<!doctype html><html lang="es"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Descargador de la tele</title>
<link rel="icon" href="/icon.svg">
<style>
*{{box-sizing:border-box}} body{{font-family:system-ui,sans-serif;margin:0;background:#0b1220;color:#f3f4f6}}
main{{max-width:640px;margin:0 auto;padding:20px 16px 48px}} a{{color:#93c5fd}}
h1{{font-size:24px;margin:8px 0}} h2{{font-size:18px;margin:28px 0 10px}}
.card{{background:#151f33;border-radius:14px;padding:16px;margin:12px 0}}
button{{width:100%;padding:14px;font-size:17px;border-radius:10px;border:0;margin:6px 0;background:#334155;color:#f3f4f6;font-weight:700}}
.muted{{color:#94a3b8;font-size:14px}} .job{{padding:10px 0;border-bottom:1px solid #263449}}
</style></head><body><main>
<h1>📺 Descargador de la tele</h1>
<p class="muted">Lo que pide la app «Música y Radio» del Apple TV. Las descargas, el token de
Real-Debrid, las carpetas y el historial están en el <a href="{PANEL_URL}">panel de descargas del Mint</a>.</p>
<p class="muted">{estado}</p>
<h2>Trabajos</h2><div class="card" id="jobs"><p class="muted">Cargando…</p></div>
<h2>Autoprueba diaria y yt-dlp</h2><div class="card"><div id="autoprueba" class="muted">…</div>
<button id="apgo">Ejecutar autoprueba ahora</button></div>
<h2>Actualización desde GitHub</h2><div class="card"><div id="upd" class="muted">…</div>
<button id="updgo">Buscar actualización ahora</button></div>
<h2>Errores de la app</h2><div class="card" id="clientlog"><p class="muted">Cargando…</p></div>
<script>
const $=id=>document.getElementById(id);
function esc(s){{return String(s==null?'':s).replace(/[&<>"']/g,c=>({{'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}}[c]));}}
async function load(){{
  try{{const j=await (await fetch('/api/jobs')).json();
    $('jobs').innerHTML=j.length?j.slice().reverse().map(x=>'<div class="job"><b>'+esc(x.title||x.url||'')+'</b><br><span class="muted">'
      +esc(x.kind_label)+' · '+esc(x.status)+' '+(x.progress||0)+'%'+(x.error?' · '+esc(x.error):'')+'</span></div>').join('')
      :'<p class="muted">Nada en marcha.</p>';}}catch(e){{$('jobs').innerHTML='<p class="muted">No responde.</p>';}}
  try{{const a=await (await fetch('/api/autoprueba')).json();
    const y=await (await fetch('/api/ytdlp/status')).json();
    $('autoprueba').innerHTML=(a.ok?'✔ ':'✖ ')+esc(a.detail||'')
      +'<br>yt-dlp '+esc((y.yt_dlp||{{}}).installed||'?')
      +' · '+esc((y.yt_dlp||{{}}).message||'sin comprobar');}}catch(e){{}}
  try{{const u=await (await fetch('/api/self-update')).json();
    $('upd').innerHTML='Versión instalada: '+esc(u.deployed||'?')+'<br>'+(u.log||[]).map(esc).join('<br>');}}catch(e){{}}
  try{{const d=await (await fetch('/api/client-log?limit=20')).json();const rows=d.entries||[];
    $('clientlog').innerHTML=rows.length?rows.map(e=>'<div class="job"><b>'+esc(e.level||'error')+'</b> <span class="muted">'
      +esc(e.received_at||e.ts||'')+' · '+esc(e.tab||'sin pestaña')+(e.app_version?(' · app '+esc(e.app_version)):'')
      +'</span><br>'+esc(e.message||'')+'</div>').join(''):'<p class="muted">Sin errores registrados de la app.</p>';}}catch(e){{}}
}}
$('apgo').addEventListener('click',async()=>{{
  $('autoprueba').textContent='Autoprueba en marcha…';
  try{{await fetch('/api/autoprueba',{{method:'POST'}});}}catch(e){{}} setTimeout(load,5000);}});
$('updgo').addEventListener('click',async()=>{{$('upd').textContent='Buscando…';
  try{{await fetch('/api/self-update',{{method:'POST'}});}}catch(e){{}} setTimeout(load,3000);}});
load(); setInterval(load,5000);
</script></main></body></html>"""


# --- Estadísticas del disco, copia de configuración de la app e icono ---
BACKUP = os.path.join(DATA, 'app-backup.json')

@app.route('/icon.svg')
def icon():
    svg = ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">'
           '<rect width="100" height="100" rx="20" fill="#111827"/>'
           '<polygon points="38,28 76,50 38,72" fill="#ef4444"/>'
           '<path d="M50 84 L50 70 M42 78 L50 84 L58 78" stroke="#f9fafb" stroke-width="6" fill="none" stroke-linecap="round"/></svg>')
    return Response(svg, mimetype='image/svg+xml')

def dav_propfind(url, conf, depth='1'):
    body = (b'<?xml version="1.0"?><propfind xmlns="DAV:"><prop>'
            b'<resourcetype/><getcontentlength/><getlastmodified/>'
            b'<quota-available-bytes/><quota-used-bytes/>'
            b'</prop></propfind>')
    with dav_request('PROPFIND', url, conf, data=body,
                     headers={'Depth': depth, 'Content-Type': 'application/xml'}) as r:
        return r.read().decode('utf-8', 'ignore')

def parse_dav_entries(xml):
    entries = []
    for block in re.findall(r'<[^>]*response[^>]*>(.*?)</[^>]*response>', xml, re.S|re.I):
        m = re.search(r'<[^>]*href[^>]*>([^<]+)</', block, re.I)
        if not m: continue
        href = urllib.parse.unquote(m.group(1))
        is_dir = bool(re.search(r'<[^>]*collection', block, re.I))
        size_m = re.search(r'getcontentlength[^>]*>(\d+)<', block, re.I)
        mod_m = re.search(r'getlastmodified[^>]*>([^<]+)<', block, re.I)
        entries.append({'href': href, 'is_dir': is_dir,
                        'size': int(size_m.group(1)) if size_m else 0,
                        'modified': mod_m.group(1).strip() if mod_m else ''})
    return entries

@app.route('/api/diskstats')
def diskstats():
    conf = load_conf()
    if not conf.get('user'):
        return jsonify({'configured': False,
                        'error': NO_DISK})
    base = detect_base(conf)
    if not base:
        return jsonify({'configured': True, 'base': None,
                        'error': NO_DISK})
    result = {'configured': True, 'base': base, 'free_bytes': None,
              'used_bytes': None, 'total_bytes': None,
              'videos_bytes': 0, 'videos_files': 0, 'truncated': False}
    # Cuota (si el router la da)
    try:
        xml = dav_propfind(base, conf, depth='0')
        free = re.search(r'quota-available-bytes[^>]*>(\d+)<', xml, re.I)
        used = re.search(r'quota-used-bytes[^>]*>(\d+)<', xml, re.I)
        if free: result['free_bytes'] = int(free.group(1))
        if used: result['used_bytes'] = int(used.group(1))
        if result['free_bytes'] is not None and result['used_bytes'] is not None:
            result['total_bytes'] = result['free_bytes'] + result['used_bytes']
    except Exception:
        pass
    # Tamaño de la carpeta de vídeos (recorrido limitado)
    try:
        queue = ['']; seen = {''}
        while queue and len(seen) <= 300:
            rel_dir = queue.pop(0)
            url = base + ('/'.join(urllib.parse.quote(x) for x in rel_dir.split('/')) + '/' if rel_dir else '')
            for e in parse_dav_entries(dav_propfind(url, conf, depth='1')):
                rel = _rel_from_href(e['href'], base)
                if rel is None:
                    continue
                if e['is_dir']:
                    if rel in seen:
                        continue
                    seen.add(rel)
                    if len(seen) <= 300: queue.append(rel)
                    else: result['truncated'] = True
                else:
                    result['videos_bytes'] += e['size']
                    result['videos_files'] += 1
                    if result['videos_files'] >= 20000:
                        result['truncated'] = True; queue = []; break
    except Exception as ex:
        result['error'] = 'No se pudo medir la carpeta de vídeos: ' + str(ex)[:200]
    if result['free_bytes'] is None and 'error' not in result:
        result['note'] = 'El router no informa del espacio libre por WebDAV; solo se muestra el tamaño de la carpeta de vídeos.'
    return jsonify(result)

@app.route('/api/app-backup', methods=['GET', 'POST'])
def app_backup():
    if request.method == 'POST':
        body = request.get_json(force=True, silent=True)
        if not isinstance(body, dict) or not body:
            return jsonify({'error': 'copia vacía o no válida'}), 400
        # Nunca guardar credenciales aunque lleguen por error
        for k in list(body.keys()):
            if any(x in k.lower() for x in ('pass', 'token', 'credential')):
                body.pop(k, None)
        body['saved_at'] = int(time.time())
        os.makedirs(DATA, exist_ok=True)
        fd = os.open(BACKUP, os.O_WRONLY|os.O_CREAT|os.O_TRUNC, 0o600)
        with os.fdopen(fd, 'w') as f: json.dump(body, f)
        return jsonify({'ok': True, 'saved_at': body['saved_at']})
    try:
        return jsonify(json.load(open(BACKUP)))
    except Exception:
        return jsonify({'error': 'Todavía no hay copia guardada. En la app: Ajustes → Guardar copia.'}), 404



# --- Limpiar vistos y duplicados (borrado seguro, solo con confirmación) ---
VIDEO_EXTS = {'.mp4', '.m4v', '.mov', '.mkv', '.webm', '.avi'}
ASSOC_SUFFIXES = ['.jpg', '.jpeg', '.png', '.webp', '.txt', '.nfo',
                  '.es.srt', '.en.srt', '.srt', '.es.vtt', '.en.vtt', '.vtt',
                  '.description']

def _disk_or_error():
    conf = load_conf()
    if not conf.get('user'):
        return None, None, (jsonify({'configured': False, 'error': NO_DISK}), 400)
    base = detect_base(conf)
    if not base:
        return None, None, (jsonify({'configured': True, 'base': None,
            'error': NO_DISK}), 400)
    if not base.endswith('/'): base += '/'
    return conf, base, None

def _rel_from_href(href, base):
    """Ruta relativa decodificada de un href WebDAV dentro de base, o None."""
    base_path = urllib.parse.unquote(urllib.parse.urlsplit(base).path)
    path = urllib.parse.unquote(urllib.parse.urlsplit(href).path if '://' in href else href)
    if not path.startswith(base_path):
        return None
    rel = path[len(base_path):].strip('/')
    return rel or None

def scan_videos(conf, base, max_dirs=300, max_files=20000):
    videos, queue, visited, truncated = [], [base], 0, False
    seen_dirs = {''}
    while queue and visited < max_dirs:
        url = queue.pop(0); visited += 1
        for e in parse_dav_entries(dav_propfind(url, conf, depth='1')):
            rel = _rel_from_href(e['href'], base)
            if rel is None:
                continue
            if e['is_dir']:
                if rel in seen_dirs:
                    continue
                seen_dirs.add(rel)
                if visited + len(queue) < max_dirs:
                    queue.append(base + '/'.join(urllib.parse.quote(x) for x in rel.split('/')) + '/')
                else:
                    truncated = True
            elif os.path.splitext(rel)[1].lower() in VIDEO_EXTS:
                videos.append({'path': rel, 'name': rel.split('/')[-1],
                               'size': e['size'], 'modified': e.get('modified', '')})
                if len(videos) >= max_files:
                    truncated = True; queue = []; break
    return videos, truncated

def normalize_title(name):
    stem = os.path.splitext(name)[0]
    stem = re.sub(r'^\s*S\d{1,2}E\d{1,4}\s*[-–—_. ]*\s*', '', stem, flags=re.I)
    stem = unicodedata.normalize('NFKD', stem)
    stem = ''.join(c for c in stem if not unicodedata.combining(c)).lower()
    return re.sub(r'[^a-z0-9]+', ' ', stem).strip()

@app.route('/api/videos')
def api_videos():
    conf, base, err = _disk_or_error()
    if err: return err
    try:
        videos, truncated = scan_videos(conf, base)
    except Exception as ex:
        return jsonify({'error': 'No se pudo leer la carpeta de vídeos: ' + str(ex)[:200]}), 502
    return jsonify({'configured': True, 'base': base, 'videos': videos, 'truncated': truncated})


# --- Streaming de vídeos del disco para la app (sin credenciales en la app) ---
STREAM_TYPES = {'.mp4': 'video/mp4', '.m4v': 'video/x-m4v', '.mov': 'video/quicktime',
                '.mkv': 'video/x-matroska', '.webm': 'video/webm', '.avi': 'video/x-msvideo'}


# --- Remux MKV -> MP4 en caché (AVPlayer no reproduce MKV) ---
# Contrato: GET /api/videos/stream?path=<ruta .mkv>
#   - listo: 200/206 video/mp4 (Range soportado, vía send_file conditional)
#   - preparando: espera síncrona hasta ?wait=SEG (def. 20, 0..120); si no
#     termina, 202 JSON {status:'preparing', retry_after:5} + Retry-After.
#   - ?prepare=1: no streamea; 200 {status:'ready'} / 202 preparando /
#     422 {status:'error', code:'remux_failed', error}. La app puede sondear
#     prepare=1 cada retry_after segundos y luego pedir el stream.
#   - ?retry=1: olvida un error cacheado y reintenta.
# Solo -c copy (sin recodificar): si los códecs no caben en MP4, 422 claro.
import hashlib, socket
REMUX_JOBS = {}          # key -> {status, error, started_at, finished_at}
REMUX_LOCK = threading.Lock()

def remux_cache_dir():
    d = os.environ.get('REMUX_CACHE_DIR') or os.path.join(DATA, 'remux-cache')
    os.makedirs(d, exist_ok=True)
    return d

def _remux_max_bytes():
    try: return max(256, int(float(os.environ.get('REMUX_CACHE_MAX_GB', '3')) * 1024**3))
    except Exception: return 3 * 1024**3

def cleanup_remux_cache(keep=None, max_bytes=None, max_age_days=7):
    """LRU por mtime (se toca al servir) + antigüedad. Nunca borra `keep`."""
    d = remux_cache_dir(); now = time.time()
    max_bytes = _remux_max_bytes() if max_bytes is None else max_bytes
    files = []
    for name in os.listdir(d):
        p = os.path.join(d, name)
        if not os.path.isfile(p):
            continue
        try: st = os.stat(p)
        except OSError: continue
        if name.startswith('.part-') or name.startswith('.src-'):
            if now - st.st_mtime > 3600:
                try: os.unlink(p)
                except OSError: pass
            continue
        if name.endswith('.mp4'):
            files.append((st.st_mtime, st.st_size, p))
    files.sort()  # más antiguo primero
    total = sum(s for _m, s, _p in files)
    for mtime, size, p in files:
        if keep and os.path.abspath(p) == os.path.abspath(keep):
            continue
        if now - mtime > max_age_days * 86400 or total > max_bytes:
            try:
                os.unlink(p); total -= size
            except OSError:
                pass

def _remux_source_meta(conf, base, rel):
    """(size, modified) del .mkv en el disco, vía PROPFIND depth=0."""
    entries = parse_dav_entries(dav_propfind(_dav_url(base, rel), conf, depth='0'))
    for e in entries:
        if not e['is_dir']:
            return e['size'], e.get('modified', '')
    if entries:
        return entries[0]['size'], entries[0].get('modified', '')
    raise RuntimeError('El disco no devolvió datos del vídeo.')

def _remux_key(rel, size, modified):
    return hashlib.sha256(f'{rel}\0{size}\0{modified}'.encode()).hexdigest()

def _ffmpeg_remux(src, dst_part):
    """-c copy a MP4. Devuelve (ok, error). Sin recodificar nunca."""
    attempts = [
        ['-map', '0:v:0', '-map', '0:a?', '-c', 'copy'],
        # Segundo intento: solo la primera pista de audio (una pista extra
        # incompatible no debe impedir reproducir la principal).
        ['-map', '0:v:0', '-map', '0:a:0?', '-c', 'copy'],
    ]
    last = ''
    try:
        timeout = max(60, int(os.environ.get('REMUX_TIMEOUT', '1800')))
    except Exception:
        timeout = 1800
    for maps in attempts:
        cmd = (['ffmpeg', '-nostdin', '-v', 'error', '-y', '-i', src]
               + maps + ['-sn', '-dn', '-movflags', '+faststart', dst_part])
        try:
            r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        except subprocess.TimeoutExpired:
            return False, f'La conversión tardó más de {timeout} s y se canceló.'
        except FileNotFoundError:
            return False, 'ffmpeg no está instalado en el servicio.'
        if r.returncode == 0 and os.path.exists(dst_part) and os.path.getsize(dst_part) > 0:
            return True, ''
        last = (r.stderr or r.stdout or '').strip().splitlines()
        last = last[-1][:300] if last else f'ffmpeg salió con código {r.returncode}'
        try: os.unlink(dst_part)
        except OSError: pass
    return False, ('No se pudo convertir el MKV a MP4 sin recodificar '
                   '(códecs incompatibles con MP4/AVPlayer): ' + last)

def _remux_worker(key, conf, base, rel, size, final):
    d = remux_cache_dir()
    src = os.path.join(d, f'.src-{key}-{uuid.uuid4().hex[:8]}.mkv')
    part = os.path.join(d, f'.part-{key}-{uuid.uuid4().hex[:8]}.mp4')
    try:
        cleanup_remux_cache(keep=final)
        free = shutil.disk_usage(d).free
        need = (size or 0) * (1.1 if local_file(base, rel) else 2.2)
        if size and not disk_has_room(d, need):
            raise RuntimeError(
                f'Sin espacio en la caché del servicio para convertir este vídeo '
                f'({free // 1024**2} MB libres, hacen falta ~{int(need) // 1024**2} MB).')
        local = local_file(base, rel)
        if local and os.path.isfile(local):
            src_in = local  # el MKV está en el Mint: ffmpeg lo lee directamente
        else:
            with dav_request('GET', _dav_url(base, rel), conf) as upstream, open(src, 'wb') as fh:
                while True:
                    chunk = upstream.read(1048576)
                    if not chunk: break
                    fh.write(chunk)
            got = os.path.getsize(src)
            if size and got != size:
                raise RuntimeError(f'Descarga del disco incompleta ({got} de {size} bytes).')
            src_in = src
        ok, err = _ffmpeg_remux(src_in, part)
        if not ok:
            raise RuntimeError(err)
        os.replace(part, final)
        os.utime(final, None)
        cleanup_remux_cache(keep=final)
        with REMUX_LOCK:
            REMUX_JOBS[key] = {'status': 'ready', 'error': None,
                               'finished_at': time.time()}
    except Exception as ex:
        with REMUX_LOCK:
            REMUX_JOBS[key] = {'status': 'error', 'error': str(ex)[:400],
                               'finished_at': time.time()}
    finally:
        for p in (src, part):
            try: os.unlink(p)
            except OSError: pass

def ensure_remux(conf, base, rel, wait=0, retry=False):
    """Devuelve (status, info): ready|preparing|error. Arranca el remux en
    segundo plano si hace falta y espera hasta `wait` segundos."""
    size, modified = _remux_source_meta(conf, base, rel)
    key = _remux_key(rel, size, modified)
    final = os.path.join(remux_cache_dir(), key + '.mp4')
    deadline = time.time() + max(0, wait)
    while True:
        if os.path.exists(final) and os.path.getsize(final) > 0:
            try: os.utime(final, None)  # LRU: tocar al usar
            except OSError: pass
            return 'ready', {'path': rel, 'file': final,
                             'size': os.path.getsize(final), 'source_size': size}
        with REMUX_LOCK:
            job = REMUX_JOBS.get(key)
            if job and job['status'] == 'error' and not retry \
                    and time.time() - job.get('finished_at', 0) < 600:
                return 'error', {'path': rel, 'error': job['error']}
            if not job or job['status'] != 'preparing':
                REMUX_JOBS[key] = {'status': 'preparing', 'error': None,
                                   'started_at': time.time()}
                threading.Thread(target=_remux_worker,
                                 args=(key, conf, base, rel, size, final),
                                 daemon=True).start()
                retry = False
        if time.time() >= deadline:
            return 'preparing', {'path': rel, 'retry_after': 5,
                                 'source_size': size}
        time.sleep(0.25)

# --- Salud del servicio: GET /api/health ---
# 200 siempre que el servicio responda; ok=false + status='degraded' si algún
# componente falla. Sin secretos: de atvloadly solo se lee la caducidad.
SERVICE_STARTED_AT = time.time()

def _tcp_ok(host, port, timeout=3):
    t0 = time.time()
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True, int((time.time() - t0) * 1000), None
    except Exception as ex:
        return False, int((time.time() - t0) * 1000), f'{type(ex).__name__}: {ex}'[:200]

def _check_dir(path, writable=False):
    t0 = time.time()
    out = {'ok': False, 'path': path, 'latency_ms': 0, 'error': None,
           'free_bytes': None, 'used_bytes': None}
    problem = _sin_montar(path)
    if not problem and not os.path.isdir(path):
        problem = 'la carpeta no existe'
    if not problem and writable and not os.access(path, os.W_OK):
        problem = 'no se puede escribir'
    if not problem:
        try:
            du = shutil.disk_usage(path)
            out['free_bytes'], out['used_bytes'] = du.free, du.total - du.free
            os.listdir(path)
        except OSError as ex:
            problem = ex.strerror or str(ex)
    out['latency_ms'] = int((time.time() - t0) * 1000)
    out['ok'] = not problem
    out['error'] = f'{path}: {problem}' if problem else None
    return out

def _gb(n):
    return f"{n/1e9:.0f} GB" if isinstance(n,(int,float)) else '?'

def _health_router():
    """Disco del router, montado en el Mint (antes se miraba por WebDAV)."""
    out = _check_dir(tv_dir('videos'), writable=True)
    out.update(configured=True, base=local_url(tv_dir('videos')))
    out['detail'] = out['error'] or f"Libre {_gb(out.get('free_bytes'))} · {out['latency_ms']} ms"
    return out

def _health_media_pc():
    """Discos del Mint (Pelis, Series y Música): ahora son locales, sin SMB."""
    t0 = time.time()
    rd = rd_conf()
    folders = {'pelis': rd.get('pelis'), 'series': rd.get('series'), 'musica': sp_conf()['dest']}
    checks = {k: _check_dir(v, writable=True) for k, v in folders.items() if v}
    bad = [c['error'] for c in checks.values() if not c['ok']]
    err = '; '.join(bad)[:300] if bad else None
    return {'ok': not bad, 'host': 'local', 'latency_ms': int((time.time() - t0) * 1000),
            'smb_checked': False, 'folders': {k: v['ok'] for k, v in checks.items()},
            'error': err,
            'detail': err or 'Pelis, Series y Música accesibles'}

def _health_atvloadly():
    t0 = time.time()
    url = os.environ.get('ATVLOADLY_URL', 'http://192.168.8.165:5533') + '/api/apps'
    out = {'ok': False, 'latency_ms': None, 'signing_expires_at': None,
           'days_remaining': None, 'signing_auto_renew': None,
           'signing_warning': None, 'error': None}
    try:
        with urllib.request.urlopen(url, timeout=4) as r:
            data = json.loads(r.read().decode())
    except Exception as ex:
        out['latency_ms'] = int((time.time() - t0) * 1000)
        out['error'] = f'atvloadly no responde: {type(ex).__name__}'[:200]
        return out
    out['latency_ms'] = int((time.time() - t0) * 1000)
    items = data if isinstance(data, list) else (
        data.get('data') or data.get('apps') or [])
    app_item = None
    for it in items:
        if not isinstance(it, dict):
            continue
        if it.get('bundle_identifier') == 'es.edumu.musicaradiotv' or \
                'Música y Radio' in str(it.get('ipa_name') or ''):
            app_item = it
            break
    out['ok'] = True
    out['detail'] = 'Responde'
    if app_item is None:
        out['error'] = 'atvloadly responde pero no lista «Música y Radio».'
        return out
    exp = app_item.get('expiration_date') or app_item.get('expires_at')
    out['signing_expires_at'] = exp or None
    # Renovación automática: solo consta si atvloadly tiene la app
    # activada y el último refresco salió bien. Nunca se expone el
    # resto de campos de atvloadly (cuenta, contraseña...).
    enabled = app_item.get('enabled')
    refreshed_ok = app_item.get('refreshed_result')
    if isinstance(enabled, bool) or isinstance(refreshed_ok, bool):
        out['signing_auto_renew'] = bool(enabled) and refreshed_ok is not False
    if exp:
        try:
            dt = datetime.fromisoformat(str(exp).replace('Z', '+00:00'))
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=timezone.utc)
            seconds = (dt - datetime.now(timezone.utc)).total_seconds()
            out['days_remaining'] = round(seconds / 86400, 1)
            out['detail'] = f"Firma: quedan {out['days_remaining']:.0f} días"
            if seconds < 48 * 3600 and out['signing_auto_renew'] is not True:
                when = dt.astimezone().strftime('%d/%m/%Y %H:%M')
                out['signing_warning'] = (
                    f'La firma caduca el {when} y no consta renovación '
                    'automática. Deja el Apple TV y dockge encendidos de '
                    'madrugada para que atvloadly la renueve.')
                out['ok'] = False
                out['error'] = out['signing_warning']
                out['detail'] = out['signing_warning']
        except Exception:
            pass
    return out

@app.route('/api/health')
def api_health():
    t0 = time.time()
    checks = {}
    threads = []
    def run(name, fn):
        def target():
            try: checks[name] = fn()
            except Exception as ex:
                checks[name] = {'ok': False,
                                'error': f'{type(ex).__name__}: {ex}'[:200]}
        th = threading.Thread(target=target, daemon=True)
        th.start(); threads.append(th)
    run('router_disk', _health_router)
    run('media_pc', _health_media_pc)
    run('atvloadly', _health_atvloadly)
    def _backup():
        import copia_panel
        est = copia_panel.estado()
        return {'ok': est['ok'], 'error': est.get('error'),
                'detail': (f"Última copia {str(est.get('fecha') or '')[:16].replace('T',' ')}"
                           f" · {est['copias']} guardadas") if est['ok'] else est.get('error'),
                'last_backup_at': est.get('fecha'), 'copies': est.get('copias')}
    run('panel_backup', _backup)
    def _hls():
        est = hls_cache_estado()
        return {'ok': True, 'error': None, **est,
                'detail': (f"Caché HLS {_gb(est['bytes'])} de {_gb(est['max_bytes'])}"
                           f" · {est['videos']} vídeos · máx {est['max_age_hours']:.0f} h"
                           + (f" · {est['active']} en uso" if est['active'] else ''))}
    run('hls_cache', _hls)
    def _reinicios():
        import reinicios
        est = reinicios.estado()
        detalle = ('Apple TV vigilado: al reiniciar se instala la versión nueva'
                   if est['watching'] else 'Vigilancia de reinicios desactivada')
        if est.get('last_action'):
            detalle += ' · ' + str(est['last_action'])[:110]
        return {'ok': bool(est['watching']), 'error': None if est['watching'] else detalle,
                'detail': detalle, **est}
    run('restart_updates', _reinicios)
    run('autoprueba', autoprueba_estado)
    def _ytdlp():
        est = ytdlp_status()['yt_dlp']
        ok = est.get('status') not in ('rolled_back', 'update_failed',
                                       'check_failed')
        detail = est.get('message') or (
            f"yt-dlp {est.get('installed') or '?'}"
            + (f" · hay {est['latest']}" if est.get('update_available')
               else ' · al día'))
        return {'ok': ok, 'error': None if ok else detail,
                'detail': detail, **est}
    run('ytdlp', _ytdlp)
    for th in threads:
        th.join(timeout=12)
    for name in ('router_disk', 'media_pc', 'atvloadly', 'panel_backup', 'hls_cache', 'restart_updates', 'autoprueba', 'ytdlp'):
        checks.setdefault(name, {'ok': False, 'error': 'Comprobación agotó el tiempo.'})
    cache_files = cache_bytes = 0
    try:
        d = remux_cache_dir()
        for name in os.listdir(d):
            if name.endswith('.mp4'):
                cache_files += 1
                cache_bytes += os.path.getsize(os.path.join(d, name))
        disk_free = shutil.disk_usage(d).free
    except Exception:
        disk_free = None
    service = {'ok': True, 'uptime_seconds': int(time.time() - SERVICE_STARTED_AT),
               'jobs': len(JOBS), 'remux_cache_files': cache_files,
               'remux_cache_bytes': cache_bytes,
               'remux_cache_max_bytes': _remux_max_bytes(),
               'service_disk_free_bytes': disk_free,
               'ytdlp_version': _installed_version('yt-dlp'),
               'spotdl_version': _installed_version('spotdl'),
               'detail': f"Panel del Mint responde · libre {_gb(disk_free)}"}
    # La copia del panel avisa en su semáforo, pero no degrada la salud general.
    all_ok = all(checks[n].get('ok') for n in checks if n not in ('panel_backup', 'restart_updates'))
    return jsonify({
        'ok': all_ok,
        'status': 'ok' if all_ok else 'degraded',
        'checked_at': datetime.now(timezone.utc).isoformat().replace('+00:00', 'Z'),
        'duration_ms': int((time.time() - t0) * 1000),
        'signing_expires_at': checks['atvloadly'].get('signing_expires_at'),
        'signing_auto_renew': checks['atvloadly'].get('signing_auto_renew'),
        'signing_warning': checks['atvloadly'].get('signing_warning'),
        'components': {'service': service, **checks},
    })

@app.route('/api/panel-backup', methods=['GET', 'POST'])
def api_panel_backup():
    """Copia de la configuración del panel fuera del Mint (disco del router).

    GET estado; POST crea una ahora. Sin secretos en la copia.
    """
    import copia_panel
    if request.method == 'POST':
        r = copia_panel.crear()
        return jsonify(r), (201 if r.get('ok') else 502)
    return jsonify(copia_panel.estado())


@app.route('/api/videos/stream')
def api_videos_stream():
    conf, base, err = _disk_or_error()
    if err: return err
    rel, perr = safe_rel_path(request.args.get('path', ''), base)
    if perr:
        return jsonify({'error': 'Ruta no válida: ' + perr}), 400
    prepare = request.args.get('prepare') in ('1', 'true', 'yes')
    if os.path.splitext(rel)[1].lower() == '.mkv':
        # AVPlayer no reproduce MKV: remux -c copy a MP4 en caché (ver arriba).
        try:
            wait = float(request.args['wait']) if 'wait' in request.args else (0 if prepare else float(os.environ.get('REMUX_WAIT_SECONDS', '20')))
        except Exception:
            wait = 0 if prepare else 20
        wait = max(0, min(120, wait))
        try:
            status, info = ensure_remux(conf, base, rel, wait=wait,
                                        retry=request.args.get('retry') in ('1', 'true', 'yes'))
        except Exception as ex:
            return jsonify({'status': 'error', 'code': 'remux_source_error',
                            'path': rel,
                            'error': 'No se pudo leer el MKV del disco: ' + str(ex)[:200]}), 502
        if status == 'preparing':
            resp = jsonify({'status': 'preparing', 'path': rel,
                            'retry_after': info.get('retry_after', 5),
                            'source_size': info.get('source_size')})
            resp.status_code = 202
            resp.headers['Retry-After'] = str(info.get('retry_after', 5))
            return resp
        if status == 'error':
            return jsonify({'status': 'error', 'code': 'remux_failed',
                            'path': rel, 'error': info.get('error')}), 422
        if prepare:
            return jsonify({'status': 'ready', 'path': rel, 'remux': True,
                            'size': info.get('size'),
                            'source_size': info.get('source_size')})
        resp = send_file(info['file'], mimetype='video/mp4', conditional=True,
                         download_name=os.path.splitext(os.path.basename(rel))[0] + '.mp4')
        resp.headers['Accept-Ranges'] = 'bytes'
        resp.headers['X-Remux'] = 'mkv-to-mp4-copy'
        return resp
    if prepare:
        return jsonify({'status': 'ready', 'path': rel, 'remux': False})
    local = local_file(base, rel)
    if local:
        if not os.path.isfile(local):
            return jsonify({'error': 'El vídeo no está en el disco.'}), 404
        resp = send_file(local, mimetype=STREAM_TYPES.get(os.path.splitext(rel)[1].lower(),
                                                          'application/octet-stream'),
                         conditional=True)
        resp.headers['Accept-Ranges'] = 'bytes'
        return resp
    headers = {}
    rng = request.headers.get('Range')
    if rng: headers['Range'] = rng
    try:
        upstream = dav_request('GET', _dav_url(base, rel), conf, headers=headers)
    except urllib.error.HTTPError as ex:
        return jsonify({'error': f'El disco respondió {ex.code} al leer el vídeo.'}), 502
    except Exception as ex:
        return jsonify({'error': 'No se pudo leer el vídeo del disco: ' + str(ex)[:200]}), 502
    status = getattr(upstream, 'status', 200) or 200
    def gen():
        try:
            while True:
                chunk = upstream.read(262144)
                if not chunk: break
                yield chunk
        finally:
            try: upstream.close()
            except Exception: pass
    ext = os.path.splitext(rel)[1].lower()
    resp = Response(gen(), status=status,
                    content_type=STREAM_TYPES.get(ext, 'application/octet-stream'))
    resp.headers['Accept-Ranges'] = 'bytes'
    for h in ('Content-Length', 'Content-Range'):
        v = upstream.headers.get(h) if getattr(upstream, 'headers', None) else None
        if v: resp.headers[h] = v
    return resp

@app.route('/api/videos/subtitle')
def api_videos_subtitle():
    conf, base, err = _disk_or_error()
    if err: return err
    rel, perr = safe_rel_path(request.args.get('path', ''), base)
    if perr:
        return jsonify({'error': 'Ruta no válida: ' + perr}), 400
    stem = os.path.splitext(rel)[0]
    lang = re.sub(r'[^a-z]', '', (request.args.get('lang') or '').lower())[:3]
    suffixes = ((f'.{lang}.srt', f'.{lang}.vtt') if lang else
                ('.es.srt', '.srt', '.es.vtt', '.vtt'))
    for suf in suffixes:
        try:
            with dav_request('GET', _dav_url(base, stem + suf), conf) as r:
                data = r.read()
            if data:
                return Response(data, content_type='text/plain; charset=utf-8')
        except Exception:
            continue
    return jsonify({'error': 'Sin subtítulos junto al vídeo.'}), 404


# --- Subtítulos disponibles junto al vídeo (idiomas) y episodios podcast ---
SUB_LANGS = [('es', 'Español'), ('en', 'English'), ('ca', 'Català'),
             ('gl', 'Galego'), ('eu', 'Euskara'), ('fr', 'Français'),
             ('de', 'Deutsch'), ('it', 'Italiano'), ('pt', 'Português')]

@app.route('/api/videos/subtitles')
def api_videos_subtitles():
    conf, base, err = _disk_or_error()
    if err: return err
    rel, perr = safe_rel_path(request.args.get('path', ''), base)
    if perr:
        return jsonify({'error': 'Ruta no válida: ' + perr}), 400
    stem = os.path.splitext(rel)[0]
    found = []
    for lang, label in SUB_LANGS + [('', 'Subtítulos')]:
        for ext in ('.srt', '.vtt'):
            suf = (f'.{lang}' if lang else '') + ext
            try:
                with dav_request('GET', _dav_url(base, stem + suf), conf) as r:
                    data = r.read(64)
                if data:
                    found.append({'lang': lang or 'und', 'label': label,
                                  'suffix': suf})
                    break
            except Exception:
                continue
    return jsonify({'path': rel, 'subtitles': found})

PODCAST_CACHE = {}
@app.route('/api/podcast/episodes')
def api_podcast_episodes():
    url = (request.args.get('url') or '').strip()
    if not url.startswith(('http://', 'https://')):
        return jsonify({'error': 'URL de feed no válida.'}), 400
    now = time.time()
    hit = PODCAST_CACHE.get(url)
    if hit and now - hit[0] < 1800:
        return jsonify(hit[1])
    try:
        req = urllib.request.Request(url, headers={
            'User-Agent': 'MusicaRadioTV/1.0 (descargador de casa)',
            'Accept': 'application/rss+xml, application/xml, text/xml, */*'})
        with urllib.request.urlopen(req, timeout=25) as r:
            data = r.read(20 * 1024 * 1024)
    except Exception as ex:
        return jsonify({'error': 'No se pudo leer el feed: ' + str(ex)[:200]}), 502
    try:
        import xml.etree.ElementTree as ET
        root = ET.fromstring(data)
    except Exception as ex:
        return jsonify({'error': 'El feed no es XML válido: ' + str(ex)[:200]}), 502
    def local(tag): return tag.rsplit('}', 1)[-1]
    channel = next((e for e in root.iter() if local(e.tag) == 'channel'), root)
    title = image = ''
    episodes = []
    for child in channel:
        lt = local(child.tag)
        if lt == 'title' and not title:
            title = (child.text or '').strip()
        elif lt == 'image':
            href = child.get('href') or ''
            if href and not image: image = href
            for sub in child:
                if local(sub.tag) == 'url' and sub.text and not image:
                    image = sub.text.strip()
        elif lt == 'item':
            ep = {'title': '', 'audio': '', 'guid': '', 'date': '',
                  'duration': '', 'summary': ''}
            for f in child:
                lf = local(f.tag)
                txt = (f.text or '').strip()
                if lf == 'title': ep['title'] = txt
                elif lf == 'enclosure': ep['audio'] = f.get('url') or ep['audio']
                elif lf == 'guid': ep['guid'] = txt
                elif lf == 'pubDate': ep['date'] = txt
                elif lf == 'duration': ep['duration'] = txt
                elif lf in ('summary', 'description') and not ep['summary']:
                    ep['summary'] = re.sub(r'<[^>]+>', ' ', txt)[:400].strip()
                elif lf == 'image' and f.get('href') and not image:
                    image = f.get('href')
            if ep['audio'] and ep['title']:
                episodes.append(ep)
            if len(episodes) >= 200: break
    out = {'title': title, 'image': image, 'episodes': episodes}
    PODCAST_CACHE[url] = (now, out)
    return jsonify(out)

# --- Miniatura junto al vídeo para la app (sin credenciales en la app) ---
# Contrato: GET /api/videos/thumbnail?path=<ruta relativa del vídeo>
#   - 200 imagen (image/jpeg|png|webp) con Cache-Control y ETag (304 si
#     If-None-Match coincide). Busca junto al vídeo, mismo nombre base:
#     .jpg/.jpeg/.png/.webp y variantes -thumb/_thumb/-thumbnail/_thumbnail
#     (en el disco real es <stem>.jpg en canal/Season 01/).
#   - 404 JSON si no hay miniatura; 400 si la ruta sale de la carpeta de
#     vídeos (safe_rel_path); 400 configured:false sin credenciales;
#     502 JSON si el disco falla al leerla (distinto de un 404).
THUMB_TYPES = {'.jpg': 'image/jpeg', '.jpeg': 'image/jpeg',
               '.png': 'image/png', '.webp': 'image/webp'}
THUMB_SUFFIXES = ('', '-thumb', '_thumb', '-thumbnail', '_thumbnail')

def _thumb_content_type(data, ext):
    # Al descargar, un .webp puede guardarse renombrado a .jpg: manda el
    # contenido real, no la extensión.
    if data[:3] == b'\xff\xd8\xff':
        return 'image/jpeg'
    if data[:8] == b'\x89PNG\r\n\x1a\n':
        return 'image/png'
    if data[:4] == b'RIFF' and data[8:12] == b'WEBP':
        return 'image/webp'
    return THUMB_TYPES[ext]

@app.route('/api/videos/thumbnail')
def api_videos_thumbnail():
    conf, base, err = _disk_or_error()
    if err: return err
    rel, perr = safe_rel_path(request.args.get('path', ''), base)
    if perr:
        return jsonify({'error': 'Ruta no válida: ' + perr}), 400
    stem = os.path.splitext(rel)[0]
    last_err = None
    for suffix in THUMB_SUFFIXES:
        for ext in THUMB_TYPES:
            cand = stem + suffix + ext
            try:
                with dav_request('GET', _dav_url(base, cand), conf) as r:
                    data = r.read(15 * 1024 * 1024 + 1)
            except urllib.error.HTTPError as ex:
                if ex.code != 404:
                    last_err = f'el disco respondió {ex.code}'
                continue
            except Exception as ex:
                last_err = str(ex)[:200]
                continue
            if not data:
                continue
            if len(data) > 15 * 1024 * 1024:
                return jsonify({'error': 'La miniatura junto al vídeo es '
                                         'demasiado grande.', 'path': rel}), 502
            etag = '"' + hashlib.sha256(data).hexdigest()[:32] + '"'
            if request.headers.get('If-None-Match') == etag:
                resp = Response(status=304)
            else:
                resp = Response(data, content_type=_thumb_content_type(data, ext))
            resp.headers['Cache-Control'] = 'private, max-age=86400'
            resp.headers['ETag'] = etag
            resp.headers['X-Thumbnail-Path'] = urllib.parse.quote(cand)
            return resp
    if last_err:
        return jsonify({'error': 'No se pudo leer la miniatura del disco: '
                                 + last_err, 'path': rel}), 502
    return jsonify({'error': 'Sin miniatura junto al vídeo.', 'path': rel}), 404


# --- Descripción junto al vídeo para el panel de detalle de la app ---
# Contrato: GET /api/videos/description?path=<ruta relativa del vídeo>
#   - 200 JSON {path, description, source}; lee <stem>.txt (y como
#     reserva <stem>.description / <stem>.nfo) junto al vídeo.
#   - 404 JSON si no hay descripción; 400 si la ruta sale de la carpeta
#     de vídeos (safe_rel_path); 400 configured:false sin credenciales;
#     502 JSON si el disco falla al leerla (distinto de un 404).
DESC_SUFFIXES = ('.txt', '.description', '.nfo')
DESC_MAX_BYTES = 512 * 1024

def _description_text(data, suffix):
    text = data.decode('utf-8-sig', errors='replace').strip()
    if suffix == '.nfo' and text.startswith('<'):
        # NFO tipo Kodi/Plex: quedarse con plot/description, no el XML.
        try:
            import xml.etree.ElementTree as ET
            root = ET.fromstring(text)
            for tag in ('plot', 'description', 'outline'):
                for el in root.iter():
                    if el.tag.rsplit('}', 1)[-1].lower() == tag and (el.text or '').strip():
                        return el.text.strip()
            return ''
        except Exception:
            return ''
    return text

@app.route('/api/videos/description')
def api_videos_description():
    conf, base, err = _disk_or_error()
    if err: return err
    rel, perr = safe_rel_path(request.args.get('path', ''), base)
    if perr:
        return jsonify({'error': 'Ruta no válida: ' + perr}), 400
    stem = os.path.splitext(rel)[0]
    last_err = None
    for suffix in DESC_SUFFIXES:
        cand = stem + suffix
        try:
            with dav_request('GET', _dav_url(base, cand), conf) as r:
                data = r.read(DESC_MAX_BYTES + 1)
        except urllib.error.HTTPError as ex:
            if ex.code != 404:
                last_err = f'el disco respondió {ex.code}'
            continue
        except Exception as ex:
            last_err = str(ex)[:200]
            continue
        if not data:
            continue
        if len(data) > DESC_MAX_BYTES:
            data = data[:DESC_MAX_BYTES]
        text = _description_text(data, suffix)
        if not text:
            continue
        etag = '"' + hashlib.sha256(text.encode()).hexdigest()[:32] + '"'
        if request.headers.get('If-None-Match') == etag:
            resp = Response(status=304)
        else:
            resp = jsonify({'path': rel, 'description': text,
                            'source': cand.split('/')[-1]})
        resp.headers['Cache-Control'] = 'private, max-age=3600'
        resp.headers['ETag'] = etag
        return resp
    if last_err:
        return jsonify({'error': 'No se pudo leer la descripción del disco: '
                                 + last_err, 'path': rel}), 502
    return jsonify({'error': 'Sin descripción junto al vídeo.',
                    'path': rel}), 404

@app.route('/api/videos/info', methods=['POST'])
def api_videos_info():
    conf, base, err = _disk_or_error()
    if err: return err
    body = request.get_json(force=True, silent=True) or {}
    wanted = {}
    for raw in (body.get('paths') or [])[:500]:
        rel, _e = safe_rel_path(raw, base)
        if rel: wanted[raw] = rel
    try:
        videos, truncated = scan_videos(conf, base)
    except Exception as ex:
        return jsonify({'error': 'No se pudo leer la carpeta de vídeos: ' + str(ex)[:200]}), 502
    by_path = {v['path']: v for v in videos}
    out = []
    for raw, rel in wanted.items():
        v = by_path.get(rel)
        out.append({'input': raw, 'path': rel, 'exists': bool(v),
                    'size': v['size'] if v else None,
                    'name': v['name'] if v else rel.split('/')[-1],
                    'modified': v['modified'] if v else ''})
    return jsonify({'configured': True, 'videos': out, 'truncated': truncated})

@app.route('/api/duplicates')
def api_duplicates():
    conf, base, err = _disk_or_error()
    if err: return err
    try:
        videos, truncated = scan_videos(conf, base)
    except Exception as ex:
        return jsonify({'error': 'No se pudo leer la carpeta de vídeos: ' + str(ex)[:200]}), 502
    # Union-find: mismo título normalizado O mismo tamaño exacto (>0).
    parent = list(range(len(videos)))
    def find(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]; i = parent[i]
        return i
    def union(a, b):
        ra, rb = find(a), find(b)
        if ra != rb: parent[rb] = ra
    reasons = {}
    for keyfn, label in [(lambda v: normalize_title(v['name']) or None, 'mismo título'),
                         (lambda v: v['size'] if v['size'] > 0 else None, 'mismo tamaño exacto')]:
        seen = {}
        for i, v in enumerate(videos):
            k = keyfn(v)
            if k is None: continue
            if k in seen:
                union(seen[k], i)
                reasons.setdefault(find(i), set()).add(label)
            else:
                seen[k] = i
    groups = {}
    for i, v in enumerate(videos):
        groups.setdefault(find(i), []).append(v)
    out = []
    for root, files in groups.items():
        if len(files) < 2: continue
        # Conservar: mayor tamaño (mejor calidad probable); a igualdad, el más
        # antiguo por fecha WebDAV; a igualdad, ruta más corta.
        keep = sorted(files, key=lambda v: (-v['size'], v['modified'] or '9999', len(v['path'])))[0]
        files = sorted(files, key=lambda v: (v['path'] != keep['path'], v['path']))
        out.append({'title': normalize_title(keep['name']) or keep['name'],
                    'reason': ' y '.join(sorted(reasons.get(root, {'duplicado'}))),
                    'keep': keep['path'], 'files': files,
                    'reclaimable': sum(v['size'] for v in files if v['path'] != keep['path'])})
    out.sort(key=lambda g: -g['reclaimable'])
    return jsonify({'configured': True, 'base': base, 'groups': out,
                    'scanned': len(videos), 'truncated': truncated,
                    'criterion': 'Se propone conservar el de mayor tamaño (mejor calidad probable); si empatan, el más antiguo.'})

def safe_rel_path(raw, base):
    """Valida una ruta de vídeo dentro de la carpeta configurada.
    Acepta ruta relativa o href/URL WebDAV dentro de base. Devuelve (rel, error)."""
    if not isinstance(raw, str) or not raw.strip():
        return None, 'ruta vacía'
    if '\x00' in raw or '\\' in raw:
        return None, 'ruta no válida'
    rel = _rel_from_href(raw.strip(), base)
    if rel is None:
        # Relativa a la carpeta de vídeos (sin barra inicial).
        cand = urllib.parse.unquote(raw.strip())
        if cand.startswith('/') or '://' in cand:
            return None, 'fuera de la carpeta de vídeos'
        rel = cand
    parts = rel.split('/')
    if any(p in ('', '.', '..') for p in parts):
        return None, 'ruta no válida'
    rel = posixpath.normpath(rel)
    if rel.startswith('../') or rel == '..' or rel.startswith('/'):
        return None, 'fuera de la carpeta de vídeos'
    if os.path.splitext(rel)[1].lower() not in VIDEO_EXTS:
        return None, 'no es un archivo de vídeo'
    return rel, None

def _dav_url(base, rel):
    return base + '/'.join(urllib.parse.quote(x) for x in rel.split('/'))

@app.route('/api/videos/delete', methods=['POST'])
def api_videos_delete():
    body = request.get_json(force=True, silent=True) or {}
    if body.get('confirm') is not True:
        return jsonify({'error': 'Borrado no confirmado: hace falta confirm=true tras mostrar la lista.'}), 400
    conf, base, err = _disk_or_error()
    if err: return err
    paths = body.get('paths') or []
    if not isinstance(paths, list) or not paths:
        return jsonify({'error': 'No hay vídeos seleccionados.'}), 400
    if len(paths) > 200:
        return jsonify({'error': 'Demasiados vídeos de una vez (máx. 200).'}), 400
    try:
        videos, _t = scan_videos(conf, base)
    except Exception as ex:
        return jsonify({'error': 'No se pudo leer la carpeta de vídeos: ' + str(ex)[:200]}), 502
    by_path = {v['path']: v for v in videos}
    deleted, failed, freed = [], [], 0
    dir_cache = {}
    for raw in paths:
        rel, perr = safe_rel_path(raw, base)
        if perr:
            failed.append({'input': raw, 'error': perr}); continue
        if rel not in by_path:
            failed.append({'input': raw, 'path': rel, 'error': 'no existe en la carpeta de vídeos'}); continue
        # Asociados con el mismo nombre base en la misma carpeta.
        parent_dir = posixpath.dirname(rel)
        stem = os.path.splitext(posixpath.basename(rel))[0]
        if parent_dir not in dir_cache:
            names = []
            try:
                dir_url = _dav_url(base, parent_dir) + '/' if parent_dir else base
                for e in parse_dav_entries(dav_propfind(dir_url, conf, depth='1')):
                    r = _rel_from_href(e['href'], base)
                    if r and not e['is_dir'] and posixpath.dirname(r) == parent_dir:
                        names.append(posixpath.basename(r))
            except Exception:
                names = []
            dir_cache[parent_dir] = names
        assoc = [n for n in dir_cache[parent_dir]
                 if n != posixpath.basename(rel)
                 and any(n == stem + suf for suf in ASSOC_SUFFIXES)]
        removed_assoc = []
        for n in assoc:
            arel = (parent_dir + '/' + n) if parent_dir else n
            try:
                dav_request('DELETE', _dav_url(base, arel), conf); removed_assoc.append(n)
            except Exception:
                pass
        try:
            dav_request('DELETE', _dav_url(base, rel), conf)
        except Exception as ex:
            failed.append({'input': raw, 'path': rel, 'error': 'WebDAV DELETE falló: ' + str(ex)[:150]})
            continue
        size = by_path[rel]['size']; freed += size
        deleted.append({'input': raw, 'path': rel, 'size': size, 'associated': removed_assoc})
        by_path.pop(rel, None)
    return jsonify({'configured': True, 'deleted': deleted, 'failed': failed, 'freed_bytes': freed})


CACHE = os.environ.get('PLAY_CACHE_DIR', '/tmp/ytcache')
os.makedirs(CACHE, exist_ok=True)
PLAY_STATE = {}
PLAY_LOCK = threading.Lock()
PLAY_ACCESS = {}          # vid -> última vez que la tele pidió playlist/segmento
PRELOAD_TOKEN = {'seq': 0, 'token': None}
PLAY_CACHE_MAX = int(os.environ.get('PLAY_CACHE_MAX_BYTES', str(3*1024**3)))
VID_RE = re.compile(r'^[A-Za-z0-9_-]{6,20}$')

def _play_file(vid):
    return os.path.join(CACHE, vid + '.mp4')

def _hls_dir(vid):
    return os.path.join(CACHE, vid + '.hls')

def _hls_playlist(vid):
    return os.path.join(_hls_dir(vid), 'index.m3u8')

def _hls_segments(vid):
    try:
        return sum(1 for n in os.listdir(_hls_dir(vid))
                   if n.startswith('seg') and n.endswith('.ts'))
    except OSError:
        return 0

def _hls_done(vid):
    try:
        with open(_hls_playlist(vid), encoding='utf-8', errors='ignore') as f:
            return '#EXT-X-ENDLIST' in f.read()
    except OSError:
        return False

# Segmentos de 4 s: con 3 ya hay ~12 s de buffer para arrancar.
HLS_MIN_SEGMENTS = 3
HLS_SEGMENT_SECONDS = 4
# Precarga: solo los primeros ~24 s; luego ffmpeg se pausa (SIGSTOP)
# hasta que el usuario pulsa Ver (se reanuda) o busca otra cosa (se cancela).
PRELOAD_SEGMENTS = int(os.environ.get('PRELOAD_SEGMENTS', '6'))
HLS_ACTIVE_SECONDS = int(os.environ.get('HLS_ACTIVE_SECONDS', str(2 * 3600)))

def _hls_max_bytes():
    try: return max(64 * 1024**2, int(float(os.environ.get('HLS_CACHE_MAX_GB', '2')) * 1024**3))
    except Exception: return 2 * 1024**3

def _hls_max_age_seconds():
    try: return max(3600, int(float(os.environ.get('HLS_CACHE_MAX_AGE_HOURS', '24')) * 3600))
    except Exception: return 24 * 3600

def _dir_size_mtime(path):
    total = 0; newest = 0
    try:
        for name in os.listdir(path):
            fp = os.path.join(path, name)
            if os.path.isfile(fp):
                st = os.stat(fp); total += st.st_size; newest = max(newest, st.st_mtime)
    except OSError:
        pass
    if not newest:
        try: newest = os.path.getmtime(path)
        except OSError: newest = 0
    return total, newest

def _hls_entries():
    out = []
    try: names = os.listdir(CACHE)
    except OSError: return out
    for name in names:
        if not name.endswith('.hls'):
            continue
        fp = os.path.join(CACHE, name)
        if not os.path.isdir(fp):
            continue
        vid = name[:-4]
        size, mtime = _dir_size_mtime(fp)
        out.append({'vid': vid, 'path': fp, 'bytes': size, 'mtime': mtime})
    return out

def _hls_is_active(vid, now=None):
    """En preparación/reproducción reciente: nunca se borra."""
    now = now or time.time()
    st = PLAY_STATE.get(vid, {})
    if st.get('status') == 'preparing' and st.get('mode') != 'preload':
        return True
    if st.get('preloaded') and now - (st.get('preloaded_at') or 0) < 1800:
        return True
    return now - PLAY_ACCESS.get(vid, 0) < HLS_ACTIVE_SECONDS

def hls_cache_estado(now=None):
    now = now or time.time()
    entries = _hls_entries()
    return {'bytes': sum(e['bytes'] for e in entries),
            'max_bytes': _hls_max_bytes(), 'videos': len(entries),
            'max_age_hours': _hls_max_age_seconds() / 3600,
            'active': sum(1 for e in entries if _hls_is_active(e['vid'], now))}

def cleanup_hls_cache(now=None, keep=None):
    """Edad máxima + límite de tamaño (LRU). Protege lo activo/precargado."""
    now = now or time.time()
    entries = sorted(_hls_entries(), key=lambda e: e['mtime'])
    total = sum(e['bytes'] for e in entries)
    max_bytes, max_age = _hls_max_bytes(), _hls_max_age_seconds()
    removed = 0
    for e in entries:
        if keep and os.path.abspath(e['path']) == os.path.abspath(keep):
            continue
        if _hls_is_active(e['vid'], now):
            continue
        if now - e['mtime'] > max_age or total > max_bytes:
            shutil.rmtree(e['path'], ignore_errors=True)
            if not os.path.isdir(e['path']):
                total -= e['bytes']; removed += 1
                PLAY_ACCESS.pop(e['vid'], None)
                if PLAY_STATE.get(e['vid'], {}).get('status') == 'ready':
                    PLAY_STATE.pop(e['vid'], None)
    return {'removed': removed, 'bytes': max(total, 0)}

def _touch_play(vid):
    PLAY_ACCESS[vid] = time.time()


def _play_status(vid):
    segs = _hls_segments(vid)
    if segs >= HLS_MIN_SEGMENTS or _hls_done(vid):
        st = PLAY_STATE.get(vid, {})
        dur = st.get('duration') or 0
        done = _hls_done(vid)
        prog = 100 if done else (min(99, int(segs * HLS_SEGMENT_SECONDS * 100 / dur))
                                 if dur else 0)
        return {'id': vid, 'status': 'ready' if done else 'streaming',
                'progress': prog, 'cached': done, 'segments': segs,
                'stream_url': '/api/play/' + vid + '/index.m3u8',
                'preloaded': bool(st.get('preloaded')),
                'mode': st.get('mode', 'full'),
                'prepare_seconds': st.get('prepare_seconds'),
                'elapsed_seconds': round(time.time() - st['started_at'], 1)
                if st.get('started_at') else st.get('prepare_seconds')}
    f = _play_file(vid)
    if os.path.exists(f) and os.path.getsize(f) > 100000:
        st = PLAY_STATE.get(vid, {})
        return {'id': vid, 'status': 'ready', 'progress': 100,
                'size': os.path.getsize(f), 'cached': True,
                'prepare_seconds': st.get('prepare_seconds'),
                'elapsed_seconds': st.get('prepare_seconds')}
    st = PLAY_STATE.get(vid)
    if not st:
        return {'id': vid, 'status': 'idle', 'progress': 0, 'cached': False}
    out = {'id': vid, 'status': st.get('status', 'preparing'),
           'progress': st.get('progress', 0), 'cached': False,
           'preloaded': bool(st.get('preloaded')), 'mode': st.get('mode', 'full'),
           'elapsed_seconds': round(time.time() - st['started_at'], 1)
           if st.get('started_at') else None}
    if st.get('error'): out['error'] = st['error']
    if st.get('prepare_seconds') is not None:
        out['prepare_seconds'] = st['prepare_seconds']
    return out

def _is_play_leftover(name):
    # Restos de descargas a medias o fallidas (.part, .ytdl, pistas
    # sueltas .fNNN antes de unir): nunca se reproducen.
    base = os.path.basename(name)
    return (base.endswith(('.part', '.ytdl', '.temp', '.webm', '.m4a'))
            or re.search(r'\.f\d+\.', base) is not None
            or not base.endswith('.mp4'))

def _evict_play_cache(keep=None):
    try: cleanup_hls_cache(keep=keep)
    except Exception: pass
    try:
        files = []
        total = 0
        now = time.time()
        for name in os.listdir(CACHE):
            fp = os.path.join(CACHE, name)
            if os.path.isdir(fp):
                vid = name.split('.', 1)[0]
                if _hls_is_active(vid):
                    # Cuenta para el total, pero no es candidato a borrado.
                    sz, _mt = _dir_size_mtime(fp); total += sz
                    continue
                sz = sum(os.path.getsize(os.path.join(fp, n))
                         for n in os.listdir(fp)
                         if os.path.isfile(os.path.join(fp, n)))
                total += sz
                files.append((os.path.getmtime(fp), fp, sz))
                continue
            if not os.path.isfile(fp): continue
            sz = os.path.getsize(fp)
            vid = name.split('.', 1)[0]
            busy = PLAY_STATE.get(vid, {}).get('status') == 'preparing'
            if (_is_play_leftover(name) and not busy
                    and now - os.path.getmtime(fp) > 3600):
                try:
                    os.remove(fp); continue
                except OSError:
                    pass
            total += sz
            files.append((os.path.getmtime(fp), fp, sz))
        if total <= PLAY_CACHE_MAX: return
        for _, fp, sz in sorted(files):
            if total <= PLAY_CACHE_MAX: break
            if keep and os.path.abspath(fp) == os.path.abspath(keep): continue
            vid = os.path.basename(fp).split('.', 1)[0]
            if PLAY_STATE.get(vid, {}).get('status') == 'preparing': continue
            if os.path.isdir(fp) and _hls_is_active(vid): continue
            try:
                if os.path.isdir(fp): shutil.rmtree(fp, ignore_errors=True)
                else: os.remove(fp)
                total -= sz
            except OSError:
                pass
    except OSError:
        pass

# --- Conserje del disco ---------------------------------------------------
# El 19-12-2026 la caché de YouTube llenó el disco de dockge (7,4 GB): solo
# se recortaba tras una descarga correcta. Ahora, al arrancar y cada 10 min:
#  1. cachés a su límite (YouTube PLAY_CACHE_MAX, remux REMUX_CACHE_MAX_GB);
#  2. temporales de trabajos (/tmp/ytdl-*, pod-*, ytsub-*, rdtmp, spotdl-tmp)
#     sin tocar en STALE_TMP_HOURS se borran (un trabajo vivo los toca);
#  3. si quedan menos de MIN_FREE_GB libres, vacía las cachés (se regeneran).
# Y antes de descargas grandes se comprueba que caben (disk_has_room).
MIN_FREE_BYTES = int(float(os.environ.get('MIN_FREE_GB', '2')) * 1024**3)
STALE_TMP_SECONDS = int(float(os.environ.get('STALE_TMP_HOURS', '12')) * 3600)

def disk_free(path):
    try: return shutil.disk_usage(path).free
    except OSError: return 0

def disk_has_room(path, need_bytes):
    return disk_free(path) - int(need_bytes or 0) >= MIN_FREE_BYTES

def room_left(path):
    """Bytes que se pueden escribir dejando MIN_FREE_BYTES libres
    (antes limpia cachés si hace falta). Lanza si no queda sitio."""
    if not disk_has_room(path, 0):
        janitor_once()
    room = disk_free(path) - MIN_FREE_BYTES
    if room <= 0:
        raise RuntimeError('Disco del servicio casi lleno: descarga cancelada '
                           'para no llenarlo (mira el espacio libre del Mint)')
    return room

def _newest_mtime(path):
    newest = os.path.getmtime(path)
    if os.path.isdir(path):
        for root, _dirs, files in os.walk(path):
            for f in files:
                try: newest = max(newest, os.path.getmtime(os.path.join(root, f)))
                except OSError: pass
    return newest

def _stale_tmp_paths():
    out = []
    for name in os.listdir('/tmp') if os.path.isdir('/tmp') else []:
        if name.startswith(('ytdl-', 'pod-', 'ytsub-')):
            out.append(os.path.join('/tmp', name))
    for d in (os.path.join(DATA, 'rdtmp'), os.path.join(DATA, 'spotdl-tmp')):
        if os.path.isdir(d):
            out += [os.path.join(d, n) for n in os.listdir(d)]
    return out

def janitor_once(now=None):
    now = now or time.time()
    _evict_play_cache()
    try: cleanup_remux_cache()
    except Exception: pass
    for p in _stale_tmp_paths():
        try:
            if now - _newest_mtime(p) > STALE_TMP_SECONDS:
                if os.path.isdir(p): shutil.rmtree(p, ignore_errors=True)
                else: os.unlink(p)
        except OSError:
            pass
    if disk_free(CACHE) < MIN_FREE_BYTES:
        global PLAY_CACHE_MAX
        saved = PLAY_CACHE_MAX
        try:
            PLAY_CACHE_MAX = 0
            _evict_play_cache()
        finally:
            PLAY_CACHE_MAX = saved
    if disk_free(remux_cache_dir()) < MIN_FREE_BYTES:
        try: cleanup_remux_cache(max_bytes=0)
        except Exception: pass

def _janitor_loop():
    while True:
        try: janitor_once()
        except Exception: pass
        time.sleep(600)
threading.Thread(target=_janitor_loop, daemon=True).start()


def _extract_formats(vid):
    """URLs directas H.264 + AAC (sin descargar) con tv_embedded."""
    fmt = ('bestvideo[height<=1080][vcodec^=avc1]+bestaudio[ext=m4a]/'
           'best[height<=1080][vcodec^=avc1]/'
           'bestvideo[height<=720][vcodec^=avc1]+bestaudio[ext=m4a]')
    last = None
    for client in (['tv_embedded'], None):
        opts = {'quiet': True, 'no_warnings': True, 'format': fmt,
                'skip_download': True}
        if client:
            opts['extractor_args'] = {'youtube': {'player_client': client}}
        try:
            with _ydl(opts) as y:
                info = y.extract_info(
                    f'https://www.youtube.com/watch?v={vid}', download=False)
            req = info.get('requested_formats') or [info]
            urls = [r['url'] for r in req if r.get('url')]
            if urls:
                return info, urls, (req[0].get('http_headers')
                                    or info.get('http_headers') or {})
        except Exception as ex:
            last = ex
    raise last or RuntimeError('sin formatos H.264')

def _prepare_hls(vid, gen=None):
    """HLS al vuelo: ffmpeg copia vídeo+audio a segmentos de 4 s.
    La app arranca con los primeros segmentos sin esperar el total.
    En modo precarga, al llegar a PRELOAD_SEGMENTS ffmpeg se pausa
    (SIGSTOP): no se descarga el vídeo entero si nadie pulsa Ver.
    Al promover a reproducción se reanuda (SIGCONT) donde iba."""
    info, urls, headers = _extract_formats(vid)
    st = PLAY_STATE.get(vid, {})
    if gen is not None and st.get('gen') != gen:
        raise RuntimeError('precarga cancelada')
    st['duration'] = info.get('duration') or 0
    d = _hls_dir(vid)
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(d, exist_ok=True)
    hdr = ''.join(f'{k}: {v}\r\n' for k, v in headers.items()
                  if k.lower() not in ('host', 'content-length'))
    cmd = ['ffmpeg', '-hide_banner', '-loglevel', 'error', '-y']
    for u in urls:
        if hdr:
            cmd += ['-headers', hdr]
        cmd += ['-reconnect', '1', '-reconnect_streamed', '1',
                '-reconnect_delay_max', '5', '-i', u]
    cmd += ['-map', '0:v:0']
    if len(urls) > 1:
        cmd += ['-map', '1:a:0']
    cmd += ['-c', 'copy', '-f', 'hls', '-hls_time', str(HLS_SEGMENT_SECONDS),
            '-hls_playlist_type', 'event', '-hls_flags', 'independent_segments',
            '-hls_segment_filename', os.path.join(d, 'seg%05d.ts'),
            _hls_playlist(vid)]
    proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL,
                            stderr=subprocess.PIPE, text=True)
    st['process'] = proc
    deadline = time.time() + 3600
    while True:
        rc = proc.poll()
        if rc is not None:
            err = ''
            try: err = proc.stderr.read() if proc.stderr else ''
            except Exception: pass
            if st.get('cancelled'):
                raise RuntimeError('precarga cancelada')
            if rc != 0 or _hls_segments(vid) == 0:
                raise RuntimeError('HLS falló: ' + (err or '')[-200:])
            return
        if st.get('cancelled'):
            _kill_process(proc)
            raise RuntimeError('precarga cancelada')
        if (st.get('mode') == 'preload' and not st.get('preloaded')
                and _hls_segments(vid) >= PRELOAD_SEGMENTS):
            try: proc.send_signal(signal.SIGSTOP)
            except (OSError, ValueError): pass
            st['preloaded'] = True
            st['preloaded_at'] = time.time()
        if st.get('preloaded') and st.get('mode') == 'full':
            try: proc.send_signal(signal.SIGCONT)
            except (OSError, ValueError): pass
            st['preloaded'] = False
        if time.time() > deadline and st.get('mode') != 'preload':
            _kill_process(proc)
            raise RuntimeError('HLS tardó demasiado')
        time.sleep(0.25)

def _kill_process(proc):
    try: proc.send_signal(signal.SIGCONT)
    except Exception: pass
    try: proc.kill()
    except Exception: pass
    try: proc.wait(timeout=5)
    except Exception: pass

def _cancel_preload(vid):
    """Cancela una precarga que nadie ha promovido a reproducción."""
    st = PLAY_STATE.get(vid)
    if not st or st.get('mode') != 'preload':
        return False
    st['cancelled'] = True
    proc = st.get('process')
    if proc is not None:
        _kill_process(proc)
    PLAY_STATE.pop(vid, None)
    PLAY_ACCESS.pop(vid, None)
    shutil.rmtree(_hls_dir(vid), ignore_errors=True)
    return True

def _cancel_other_preloads(keep_vid):
    for vid in list(PLAY_STATE):
        if vid != keep_vid:
            _cancel_preload(vid)

def _prepare_mp4(vid, hook):
    base_opts = {'quiet': True, 'no_warnings': True,
            'outtmpl': CACHE + '/%(id)s.%(ext)s',
            'format': 'bestvideo[height<=1080][vcodec^=avc1]+bestaudio[ext=m4a]/best[height<=1080][vcodec^=avc1]/bestvideo[height<=720][vcodec^=avc1]+bestaudio[ext=m4a]',
            'merge_output_format': 'mp4', 'progress_hooks': [hook],
            'concurrent_fragment_downloads': 8}
    last = None
    for client in (['tv_embedded'], None):
        opts = dict(base_opts)
        if client:
            opts['extractor_args'] = {'youtube': {'player_client': client}}
        try:
            with _ydl(opts) as y:
                y.extract_info(f'https://www.youtube.com/watch?v={vid}',
                               download=True)
            last = None
            break
        except Exception as ex:
            last = ex
    if last is not None:
        raise last
    if not (os.path.exists(_play_file(vid))
            and os.path.getsize(_play_file(vid)) > 100000):
        raise RuntimeError('la preparación no dejó archivo reproducible')

def prepare_play(vid, preload=False, token=None):
    """Prepara un vídeo para streaming. Idempotente.
    preload=True: solo los primeros segmentos (ffmpeg se pausa) y
    cancela cualquier precarga anterior de otra búsqueda. Una llamada
    normal sobre una precarga la promueve y reanuda donde iba."""
    if not VID_RE.match(vid or ''):
        return {'id': vid, 'status': 'error', 'error': 'id no válido'}
    if preload:
        seq = 0
        try: seq = int(str(token or '').split('-', 1)[0])
        except ValueError: seq = 0
        with PLAY_LOCK:
            if seq and seq < PRELOAD_TOKEN['seq']:
                return {'id': vid, 'status': 'idle', 'progress': 0,
                        'cached': False, 'preloaded': False, 'stale': True}
            if seq:
                PRELOAD_TOKEN.update(seq=seq, token=token)
        _cancel_other_preloads(vid)
    else:
        # Pulsar Ver promueve la precarga de este vídeo y cancela las demás.
        _cancel_other_preloads(vid)
        st0 = PLAY_STATE.get(vid)
        if st0 and st0.get('mode') == 'preload':
            st0['mode'] = 'full'
            proc = st0.get('process')
            if proc is not None and st0.get('preloaded'):
                try: proc.send_signal(signal.SIGCONT)
                except Exception: pass
                st0['preloaded'] = False
    st = _play_status(vid)
    if st['status'] in ('ready', 'preparing'):
        return st
    if not disk_has_room(CACHE, 0):
        janitor_once()
        if not disk_has_room(CACHE, 0):
            return {'id': vid, 'status': 'error',
                    'error': 'Disco del servicio casi lleno: no se prepara el vídeo'}
    with PLAY_LOCK:
        st = _play_status(vid)
        if st['status'] in ('ready', 'preparing'):
            return st
        gen = uuid.uuid4().hex
        PLAY_STATE[vid] = {'status': 'preparing', 'progress': 0,
                           'started_at': time.time(), 'gen': gen,
                           'mode': 'preload' if preload else 'full',
                           'token': token, 'preloaded': False}
    def hook(d):
        if d.get('status') == 'downloading':
            total = d.get('total_bytes') or d.get('total_bytes_estimate') or 0
            done = d.get('downloaded_bytes') or 0
            if total:
                PLAY_STATE[vid]['progress'] = min(99, int(done * 100 / total))
        elif d.get('status') == 'finished':
            PLAY_STATE[vid]['progress'] = 99
    gen = PLAY_STATE[vid]['gen']
    def dl():
        started = PLAY_STATE[vid]['started_at']
        def mine():
            return PLAY_STATE.get(vid, {}).get('gen') == gen
        try:
            _prepare_hls(vid, gen=gen)
            if mine():
                PLAY_STATE[vid].update(status='ready', progress=100, preloaded=False,
                                       prepare_seconds=round(time.time() - started, 1))
        except Exception as ex:
            if not mine() or PLAY_STATE.get(vid, {}).get('cancelled'):
                return
            if PLAY_STATE[vid].get('mode') == 'preload':
                # Precarga fallida: no descargar el vídeo entero de reserva.
                PLAY_STATE[vid].update(
                    status='error', error=str(ex)[:200],
                    prepare_seconds=round(time.time() - started, 1))
                return
            # Reserva: descarga completa a MP4 como antes.
            try:
                _prepare_mp4(vid, hook)
                if mine():
                    PLAY_STATE[vid].update(
                        status='ready', progress=100,
                        prepare_seconds=round(time.time() - started, 1))
            except Exception:
                if mine():
                    PLAY_STATE[vid].update(
                        status='error', error=str(ex)[:200],
                        prepare_seconds=round(time.time() - started, 1))
        finally:
            if mine():
                _evict_play_cache(keep=_hls_dir(vid))
    threading.Thread(target=dl, daemon=True).start()
    return _play_status(vid)

@app.route('/api/youtube/diagnostico')
def youtube_diagnostico():
    """Prueba a sacar los formatos de un vídeo por IPv4 y por IPv6 (sin descargar nada).
    Sirve para ver por qué YouTube pide «confirmar que no eres un bot»."""
    vid = re.sub(r'[^A-Za-z0-9_-]', '', request.args.get('id') or 'jNQXAC9IVRw')[:20]
    out = {'id': vid, 'cookies': bool(ytopts.archivo_cookies()),
           'yt_dlp': getattr(yt_dlp.version, '__version__', '?')}
    for nombre, src in (('ipv4', '0.0.0.0'), ('ipv6', '::')):
        t0 = time.time()
        opts = ytopts.con_comunes({'quiet': True, 'no_warnings': True, 'skip_download': True,
                                   'source_address': src})
        try:
            with yt_dlp.YoutubeDL(opts) as y:
                info = y.extract_info(f'https://www.youtube.com/watch?v={vid}', download=False)
            out[nombre] = {'ok': True, 'formatos': len(info.get('formats') or []),
                           'segundos': round(time.time() - t0, 1)}
        except Exception as ex:
            out[nombre] = {'ok': False, 'error': str(ex)[:300], 'segundos': round(time.time() - t0, 1)}
    return jsonify(out)

@app.route('/api/play/prepare', methods=['POST'])
def play_prepare():
    body = request.get_json(silent=True) or {}
    ids = body.get('ids') or ([body['id']] if body.get('id') else [])
    if not isinstance(ids, list) or not ids:
        return jsonify({'error': 'Falta ids: [id, ...]'}), 400
    items = [prepare_play(str(v)) for v in ids[:10]]
    code = 200 if all(i['status'] == 'ready' for i in items) else 202
    return jsonify({'items': items}), code

@app.route('/api/play/preload', methods=['POST'])
def play_preload():
    """Precarga solo el arranque del primer resultado de una búsqueda.

    Cancela la precarga anterior (otra búsqueda) y pausa ffmpeg tras
    unos segmentos: no se descarga el vídeo entero si nadie pulsa Ver.
    """
    body = request.get_json(silent=True) or {}
    vid = str(body.get('id') or '')
    if not VID_RE.match(vid):
        return jsonify({'error': 'id no válido'}), 400
    item = prepare_play(vid, preload=True, token=body.get('token'))
    return jsonify(item), 200 if item['status'] in ('ready', 'streaming') else 202

@app.route('/api/play/<vid>/status')
def play_status(vid):
    if not VID_RE.match(vid or ''):
        return jsonify({'error': 'id no válido'}), 400
    return jsonify(_play_status(vid))

@app.route('/api/play/<vid>/index.m3u8')
def play_playlist(vid):
    if not VID_RE.match(vid or ''):
        return jsonify({'error': 'id no válido'}), 400
    f = _hls_playlist(vid)
    if os.path.exists(f):
        _touch_play(vid)
        r = send_file(f, mimetype='application/vnd.apple.mpegurl',
                      conditional=False, max_age=0)
        r.headers['Cache-Control'] = 'no-cache'
        return r
    st = prepare_play(vid)
    return jsonify(st), 202 if st['status'] != 'error' else 502

@app.route('/api/play/<vid>/<seg>')
def play_segment(vid, seg):
    if not VID_RE.match(vid or '') or not re.match(r'^seg\d{5}\.ts$', seg):
        return jsonify({'error': 'no válido'}), 400
    f = os.path.join(_hls_dir(vid), seg)
    if os.path.exists(f):
        _touch_play(vid)
        return send_file(f, mimetype='video/mp2t', conditional=True)
    return jsonify({'error': 'segmento aún no listo'}), 404

@app.route('/api/play/<vid>')
def play(vid):
    if not VID_RE.match(vid or ''):
        return jsonify({'error': 'id no válido'}), 400
    f = _play_file(vid)
    if os.path.exists(f) and os.path.getsize(f) > 100000:
        return send_file(f, mimetype='video/mp4', conditional=True)
    st = prepare_play(vid)
    return jsonify(st), 202 if st['status'] != 'error' else 502

# --- Shorts de YouTube: verticales cortos para pasar con flechas ---
SHORTS_CACHE = {}
@app.route('/api/youtube/shorts')
def youtube_shorts():
    q = (request.args.get('q') or '').strip()
    try:
        limit = max(1, min(30, int(request.args.get('limit') or 20)))
    except ValueError:
        limit = 20
    key = (q.lower(), limit)
    hit = SHORTS_CACHE.get(key)
    if hit and time.time() - hit[0] < 600:
        return jsonify(hit[1])
    query = f'{q} #shorts' if q else '#shorts'
    try:
        # Búsqueda con el filtro «menos de 4 minutos» de YouTube (sp=EgIYAQ==):
        # casi todo son Shorts. Si falla, búsqueda normal ampliada.
        entries = []
        try:
            url = ('https://www.youtube.com/results?search_query='
                   + urllib.parse.quote(query) + '&sp=EgIYAQ%3D%3D')
            with _ydl(ydl_opts({'extract_flat': True,
                                            'playlistend': limit * 4})) as y:
                entries = list((y.extract_info(url, download=False) or {})
                               .get('entries') or [])
        except Exception:
            entries = []
        if len(entries) < limit:
            with _ydl(ydl_opts({'extract_flat': True})) as y:
                info = y.extract_info(f'ytsearch{limit*5}:{query}', download=False)
            entries += list(info.get('entries') or [])
        out = []
        seen = set()
        for e in entries:
            if not e or not e.get('id') or e['id'] in seen: continue
            seen.add(e['id'])
            if not e or not e.get('id'): continue
            dur = e.get('duration') or 0
            if dur and dur > 180: continue
            w, h = e.get('width') or 0, e.get('height') or 0
            if w and h and w > h: continue
            out.append({'id': e['id'], 'title': e.get('title') or '?',
                        'channel': e.get('channel') or e.get('uploader') or '',
                        'channel_id': e.get('channel_id') or '',
                        'duration': dur, 'width': w, 'height': h,
                        'is_short': True,
                        'thumbnail': f"https://i.ytimg.com/vi/{e['id']}/hqdefault.jpg"})
            if len(out) >= limit: break
        SHORTS_CACHE[key] = (time.time(), out)
        return jsonify(out)
    except Exception as ex:
        return jsonify({'error': str(ex)[:300]}), 502

# --- Letra sincronizada (LRCLIB, API pública sin clave) ---
LYRICS_CACHE = {}
LRC_RE = re.compile(r'\[(\d+):(\d+(?:[.,]\d+)?)\]\s*(.*)')
def parse_lrc(text):
    lines = []
    for raw in (text or '').splitlines():
        m = LRC_RE.match(raw.strip())
        if not m: continue
        t = int(m.group(1)) * 60 + float(m.group(2).replace(',', '.'))
        lines.append({'time': round(t, 2), 'text': m.group(3).strip()})
    lines.sort(key=lambda x: x['time'])
    return lines

def _lrclib_get(path, params):
    url = 'https://lrclib.net/api/' + path + '?' + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={
        'User-Agent': 'MusicaRadioTV/0.6 (app tvOS de casa)'})
    with urllib.request.urlopen(req, timeout=15) as r:
        return json.loads(r.read().decode())

@app.route('/api/lyrics')
def api_lyrics():
    artist = (request.args.get('artist') or '').strip()
    title = (request.args.get('title') or '').strip()
    album = (request.args.get('album') or '').strip()
    try:
        duration = int(float(request.args.get('duration') or 0))
    except ValueError:
        duration = 0
    if not title:
        return jsonify({'error': 'Falta title'}), 400
    key = (artist.lower(), title.lower(), album.lower(), duration)
    hit = LYRICS_CACHE.get(key)
    if hit and time.time() - hit[0] < 86400:
        return jsonify(hit[1])
    rec = None
    try:
        params = {'track_name': title}
        if artist: params['artist_name'] = artist
        if album: params['album_name'] = album
        if duration: params['duration'] = duration
        try:
            rec = _lrclib_get('get', params)
        except Exception:
            rec = None
        if not rec:
            found = _lrclib_get('search', {'track_name': title,
                                           'artist_name': artist} if artist
                                else {'track_name': title})
            if isinstance(found, list) and found:
                def score(r):
                    s = 0
                    if r.get('syncedLyrics'): s -= 1000
                    if duration and r.get('duration'):
                        s += abs(r['duration'] - duration)
                    return s
                rec = sorted(found, key=score)[0]
    except Exception as ex:
        return jsonify({'error': 'LRCLIB no responde: ' + str(ex)[:200]}), 502
    if not rec:
        out = {'found': False, 'synced': False, 'lines': [], 'plain': ''}
        LYRICS_CACHE[key] = (time.time(), out)
        return jsonify(out)
    lines = parse_lrc(rec.get('syncedLyrics') or '')
    plain = rec.get('plainLyrics') or '\n'.join(l['text'] for l in lines)
    out = {'found': bool(lines or plain), 'synced': bool(lines),
           'lines': lines, 'plain': plain, 'source': 'lrclib',
           'artist': rec.get('artistName') or artist,
           'title': rec.get('trackName') or title,
           'album': rec.get('albumName') or album,
           'duration': rec.get('duration') or duration}
    LYRICS_CACHE[key] = (time.time(), out)
    return jsonify(out)


# --- Comentarios y subtítulos de YouTube para la ficha/streaming ---
YT_COMMENTS_CACHE = {}
@app.route('/api/youtube/comments/<vid>')
def api_youtube_comments(vid):
    now = time.time()
    hit = YT_COMMENTS_CACHE.get(vid)
    if hit and now - hit[0] < 3600:
        return jsonify(hit[1])
    try:
        opts = ydl_opts({'getcomments': True, 'extractor_args': {'youtube': {
            'max_comments': ['100', 'all', '50', '0'], 'comment_sort': ['top']}}})
        with _ydl(opts) as y:
            i = y.extract_info(f'https://www.youtube.com/watch?v={vid}', download=False)
        comments = [{'author': c.get('author') or '?',
                     'text': (c.get('text') or '').strip(),
                     'likes': c.get('like_count') or 0,
                     'time': c.get('time_text') or ''}
                    for c in (i.get('comments') or [])[:100]
                    if (c.get('text') or '').strip()]
        out = {'id': vid, 'comments': comments}
        YT_COMMENTS_CACHE[vid] = (now, out)
        return jsonify(out)
    except Exception as ex:
        return jsonify({'error': 'Sin comentarios: ' + str(ex)[:200]}), 502

YT_CHAPTERS_CACHE = {}

def _chapters_from_description(text):
    """Capítulos escritos en la descripción: '0:00 Intro', '12:34 Tema'."""
    out = []
    for line in (text or '').splitlines():
        m = re.match(r"^\s*(?:[-•*]\s*)?(?:\[(\d{1,2}:\d{2}(?::\d{2})?)\]"
                     r"|(\d{1,2}:\d{2}(?::\d{2})?))\s*[-–—|:·]?\s+(.+)$",
                     line.strip())
        if not m:
            continue
        stamp = m.group(1) or m.group(2)
        title = m.group(3).strip()
        parts = [int(p) for p in stamp.split(':')]
        start = parts[0] * 60 + parts[1] if len(parts) == 2 else \
            parts[0] * 3600 + parts[1] * 60 + parts[2]
        if title:
            out.append({'start': float(start), 'title': title})
    if not out or out[0]['start'] > 30:
        return []
    dedup = []
    for ch in sorted(out, key=lambda c: c['start']):
        if dedup and ch['start'] - dedup[-1]['start'] < 5:
            continue
        dedup.append(ch)
    return dedup if len(dedup) >= 2 else []

def _normalize_chapters(raw, duration=0):
    out = []
    for ch in sorted(raw or [], key=lambda c: c.get('start') or 0):
        start = ch.get('start')
        if start is None or start < 0:
            continue
        if duration and start >= duration:
            continue
        if out and start - out[-1]['start'] < 5:
            continue
        title = (ch.get('title') or '').strip()
        out.append({'start': float(start),
                    'title': title or f"Capítulo {len(out) + 1}"})
    return out if len(out) >= 2 else []

@app.route('/api/youtube/chapters/<vid>')
def api_youtube_chapters(vid):
    """Capítulos de YouTube: los de yt-dlp o los de la descripción."""
    now = time.time()
    hit = YT_CHAPTERS_CACHE.get(vid)
    if hit and now - hit[0] < 3600:
        return jsonify(hit[1])
    try:
        with _ydl(ydl_opts()) as y:
            i = y.extract_info(f'https://www.youtube.com/watch?v={vid}',
                               download=False)
        chapters = _normalize_chapters(
            [{'start': c.get('start_time'), 'title': c.get('title')}
             for c in (i.get('chapters') or [])],
            duration=i.get('duration') or 0)
        if not chapters:
            chapters = _chapters_from_description(i.get('description'))
        out = {'id': vid, 'chapters': chapters}
        YT_CHAPTERS_CACHE[vid] = (now, out)
        return jsonify(out)
    except Exception as ex:
        return jsonify({'error': 'Sin capítulos: ' + str(ex)[:200]}), 502

@app.route('/api/youtube/subtitles/<vid>')
def api_youtube_subtitles(vid):
    lang = re.sub(r'[^a-z]', '', (request.args.get('lang') or 'es').lower())[:3] or 'es'
    try:
        opts = {'quiet': True, 'no_warnings': True, 'skip_download': True,
                'writesubtitles': True, 'writeautomaticsub': True,
                'subtitleslangs': [lang], 'subtitlesformat': 'srt',
                'outtmpl': f'/tmp/ytsub-{vid}.%(ext)s'}
        with _ydl(opts) as y:
            y.extract_info(f'https://www.youtube.com/watch?v={vid}', download=True)
        data = b''
        for cand in (f'/tmp/ytsub-{vid}.{lang}.srt', f'/tmp/ytsub-{vid}.srt'):
            if os.path.exists(cand) and not data:
                with open(cand, 'rb') as fh:
                    data = fh.read()
        for f in os.listdir('/tmp'):
            if f.startswith(f'ytsub-{vid}.'):
                try: os.unlink(os.path.join('/tmp', f))
                except OSError: pass
        if data:
            return Response(data, content_type='text/plain; charset=utf-8')
        return jsonify({'error': 'Sin subtítulos en ' + lang}), 404
    except Exception as ex:
        return jsonify({'error': 'Sin subtítulos: ' + str(ex)[:200]}), 502

# --- Podcasts: descarga al disco + EPG TDT (añadido 2026-12-19) ---
import gzip, xml.etree.ElementTree as ET
from datetime import datetime, timezone, timedelta

EPG_CACHE = {'ts': 0, 'data': {}}

def _parse_epg_time(s):
    # 20261219200000 +0100
    try:
        return datetime.strptime(s.strip(), '%Y%m%d%H%M%S %z')
    except Exception:
        try:
            return datetime.strptime(s.strip()[:14], '%Y%m%d%H%M%S').replace(tzinfo=timezone.utc)
        except Exception:
            return None

@app.route('/api/epg')
def api_epg():
    now = time.time()
    if now - EPG_CACHE['ts'] < 1800 and EPG_CACHE['data']:
        return jsonify(EPG_CACHE['data'])
    try:
        req = urllib.request.Request('https://www.tdtchannels.com/epg/TV.xml.gz',
                                     headers={'User-Agent': 'MusicaRadioTV/1.0'})
        raw = urllib.request.urlopen(req, timeout=60).read()
        xml = gzip.decompress(raw)
        root = ET.fromstring(xml)
        current = datetime.now(timezone.utc)
        by_channel = {}
        for prog in root.iter('programme'):
            ch = prog.get('channel') or ''
            start = _parse_epg_time(prog.get('start') or '')
            stop = _parse_epg_time(prog.get('stop') or '')
            if not ch or not start or not stop:
                continue
            title_el = prog.find('title')
            title = (title_el.text or '').strip() if title_el is not None else ''
            if not title:
                continue
            entry = by_channel.setdefault(ch, {})
            if start <= current < stop:
                entry['now'] = title
            elif current < start <= current + timedelta(hours=12):
                prev = entry.get('_next_start')
                if prev is None or start < prev:
                    entry['_next_start'] = start
                    entry['next'] = title
        data = {ch: {k: v for k, v in e.items() if not k.startswith('_')}
                for ch, e in by_channel.items() if e.get('now') or e.get('next')}
        EPG_CACHE.update(ts=now, data=data)
        return jsonify(data)
    except Exception as ex:
        if EPG_CACHE['data']:
            return jsonify(EPG_CACHE['data'])
        return jsonify({'error': f'EPG no disponible: {ex}'[:200]}), 502

def run_podcast_job(job_id, url, title, podcast, artwork):
    job = JOBS[job_id]
    conf = load_conf()
    if not conf.get('user'):
        job.update(status='error', error=NO_DISK)
        return
    base = detect_base(conf)
    if not base:
        job.update(status='error', error=NO_DISK)
        return
    pod_base = local_url(tv_dir('podcasts'))
    try:
        job['status'] = 'descargando'
        tmp = f'/tmp/pod-{job_id}'
        os.makedirs(tmp, exist_ok=True)
        ext = os.path.splitext(urllib.parse.urlsplit(url).path)[1].lower()
        if ext not in ('.mp3', '.m4a', '.aac', '.ogg', '.opus', '.wav'):
            ext = '.mp3'
        src = os.path.join(tmp, 'episodio' + ext)
        req = urllib.request.Request(url, headers={'User-Agent': 'MusicaRadioTV/1.0'})
        room = room_left(tmp) // 2  # original + copia etiquetada
        with urllib.request.urlopen(req, timeout=300) as r:
            total = int(r.headers.get('Content-Length') or 0)
            if total > room:
                raise RuntimeError('El episodio no cabe en el disco del servicio')
            done = 0
            with open(src, 'wb') as f:
                while True:
                    chunk = r.read(1 << 20)
                    if not chunk:
                        break
                    f.write(chunk); done += len(chunk)
                    if done > room:
                        raise RuntimeError('El episodio no cabe en el disco del servicio')
                    if total:
                        job['progress'] = int(done * 100 / total)
        # Metadatos con ffmpeg (título, podcast como artista/álbum); si falla, original.
        tagged = os.path.join(tmp, 'tagged' + ext)
        cmd = ['ffmpeg', '-y', '-i', src,
               '-metadata', f'title={title}',
               '-metadata', f'artist={podcast}',
               '-metadata', f'album={podcast}',
               '-c', 'copy', tagged]
        r = subprocess.run(cmd, capture_output=True, timeout=300)
        final = tagged if r.returncode == 0 and os.path.getsize(tagged) > 0 else src
        channel = sanitize(podcast or 'Podcast')
        chan_url = pod_base + urllib.parse.quote(channel) + '/'
        dav_mkdir_p(chan_url, conf)
        try:
            existing = dav_list(chan_url, conf)
        except Exception:
            existing = []
        stem = sanitize(title)
        name = stem + ext
        if any(name.lower() == urllib.parse.unquote(e).rsplit('/', 1)[-1].lower()
               for e in existing):
            job.update(status='ya existe', progress=100); return
        job['status'] = 'subiendo al disco'
        with open(final, 'rb') as fh:
            data = fh.read()
        dav_request('PUT', chan_url + urllib.parse.quote(name), conf, data=data)
        job.update(status='hecho', progress=100,
                   file=f'{channel}/{name}')
    except Exception as ex:
        job.update(status='error', error=str(ex)[:300])
    finally:
        shutil.rmtree(f'/tmp/pod-{job_id}', ignore_errors=True)
        if job.get('status') in ('hecho', 'error'):
            _historial('Podcast', f"{podcast} · {title}", job.get('error') or job.get('file') or '',
                       'error' if job['status'] == 'error' else 'ok')

@app.route('/api/podcast/download', methods=['POST'])
def podcast_download():
    body = request.get_json(force=True, silent=True) or {}
    url = body.get('url') or ''
    if not url.startswith('http'):
        return jsonify({'error': 'falta url del episodio'}), 400
    job_id = uuid.uuid4().hex[:8]
    JOBS[job_id] = {'id': job_id, 'url': url, 'status': 'en cola', 'progress': 0,
                    'title': body.get('title', ''), 'type': 'podcast',
                    'done': 0, 'total': 0}
    threading.Thread(target=run_podcast_job,
                     args=(job_id, url, body.get('title', ''),
                           body.get('podcast', ''), body.get('artwork', '')),
                     daemon=True).start()
    return jsonify(JOBS[job_id])

# --- Real-Debrid: lo hace el panel ------------------------------------------
# Token, clave de TMDB, carpetas y cola son los del panel (pestaña Real-Debrid).
# Estas rutas solo traducen lo que pide la app al gestor del panel (GestorRD).
RD_NO_TOKEN = ('Falta el token de Real-Debrid: mételo en el panel del Mint '
               f'({PANEL_URL} → Real-Debrid → Cuenta).')
RD_NO_PANEL = 'El panel de descargas no está conectado.'
RD_MEDIA_EXT = ('.mkv', '.mp4', '.avi', '.m4v', '.mov', '.wmv', '.ts', '.iso',
                '.srt', '.ass', '.ssa', '.sub', '.idx', '.vtt')
RD_STATES = {'queued': 'en cola', 'running': 'descargando', 'done': 'hecho',
             'error': 'error', 'paused': 'pausado'}

class RDError(Exception):
    pass

def rd_norm(s):
    s = unicodedata.normalize('NFKD', s or '')
    s = ''.join(c for c in s if not unicodedata.combining(c)).lower()
    s = re.sub(r'^(the|el|la|los|las|le|les|il|der|die|das)\s+', '', s)
    return re.sub(r'[^a-z0-9]+', '', s.replace('&', 'and'))

def _rdmod():
    import realdebrid
    return realdebrid

def rd_conf():
    c = _ajustes().get('realdebrid') or {}
    return {'token': (c.get('token') or '').strip(), 'tmdb_key': (c.get('tmdb_key') or '').strip(),
            'pelis': c.get('pelis') or '', 'series': c.get('series') or '', 'otra': c.get('otra') or '',
            'simultaneas': c.get('simultaneas') or 2, 'plex': c.get('plex', True) is not False,
            'identificar': c.get('identificar', True) is not False,
            'subcarpeta': bool(c.get('subcarpeta'))}

def rd_public_conf(conf):
    return {'configured': bool(conf['token']), 'tmdb_configured': bool(conf['tmdb_key']),
            'pelis': conf['pelis'], 'series': conf['series'], 'otra': conf['otra'],
            # Ya no hace falta SMB: los discos son del propio Mint.
            'smb_user': '', 'smb_configured': True,
            'simultaneas': conf['simultaneas'], 'plex': conf['plex'],
            'identificar': conf['identificar'], 'subcarpeta': conf['subcarpeta'],
            'panel': PANEL_URL}

def _rd_jobs():
    """Descargas de Real-Debrid del panel en el formato de /api/jobs."""
    if PANEL is None or getattr(PANEL, 'rd', None) is None:
        return []
    out = []
    with PANEL.rd.lock:
        jobs = list(PANEL.rd.jobs)[-40:]
    for j in jobs:
        size = j.size or 0
        speed = int(j.speed or 0) if j.state == 'running' else 0
        d = {'id': 'rd-' + j.iid, 'type': 'realdebrid', 'destination': j.kind,
             'title': j.name, 'status': RD_STATES.get(j.state, j.state),
             'progress': int(j.done * 100 / size) if size else (100 if j.state == 'done' else 0),
             'size': size or None, 'done_bytes': j.done, 'speed': speed,
             'eta': int((size - j.done) / speed) if speed and size else None,
             '_folder': j.dest_dir}
        if j.state == 'error':
            d['error'] = j.msg
        elif j.msg:
            d['note'] = j.msg
        if j.state == 'done' and j.path:
            d['file'] = os.path.basename(j.path)
        out.append(d)
    return out

@app.route('/api/rd/config', methods=['GET', 'POST'])
def rd_config():
    if request.method == 'POST':
        if PANEL is None:
            return jsonify({'error': RD_NO_PANEL}), 503
        body = request.get_json(force=True, silent=True) or {}
        nuevos = {}
        if body.get('clear_token'): nuevos['token'] = ''
        elif (body.get('token') or '').strip(): nuevos['token'] = body['token'].strip()
        if body.get('clear_tmdb'): nuevos['tmdb_key'] = ''
        elif (body.get('tmdb_key') or '').strip(): nuevos['tmdb_key'] = body['tmdb_key'].strip()
        for k in ('pelis', 'series', 'otra'):
            v = body.get(k)
            if v is not None and (not str(v).strip() or str(v).strip().startswith('/')):
                nuevos[k] = str(v).strip()
        if body.get('simultaneas') is not None:
            try: nuevos['simultaneas'] = max(1, min(6, int(body['simultaneas'])))
            except Exception: pass
        for k in ('plex', 'identificar', 'subcarpeta'):
            if body.get(k) is not None: nuevos[k] = bool(body[k])
        if nuevos:
            PANEL.ajustes.guardar_seccion('realdebrid', nuevos)
    return jsonify(rd_public_conf(rd_conf()))

def _rd_client():
    conf = rd_conf()
    if not conf['token']:
        return None, (jsonify({'configured': False, 'error': RD_NO_TOKEN}), 400)
    return _rdmod().RD(conf['token']), None

@app.route('/api/rd/status')
def rd_status():
    conf = rd_conf()
    out = rd_public_conf(conf)
    if not conf['token']:
        out['error'] = RD_NO_TOKEN
        return jsonify(out), 400
    try:
        u = _rdmod().RD(conf['token']).user()
    except Exception as e:
        out['error'] = str(e)[:200]
        return jsonify(out), 502
    exp = (u.get('expiration') or '')[:10]
    days = None
    try:
        days = (datetime.strptime(exp, '%Y-%m-%d').date() - datetime.now().date()).days
    except Exception:
        pass
    out.update(username=u.get('username'), type=u.get('type'), expiration=exp, premium_days=days)
    return jsonify(out)

@app.route('/api/rd/torrents')
def rd_torrents():
    rd, err = _rd_client()
    if err: return err
    q = unicodedata.normalize('NFKD', request.args.get('q', '')).lower()
    q = ''.join(c for c in q if not unicodedata.combining(c))
    try:
        ts = rd.torrents()
    except Exception as e:
        return jsonify({'error': str(e)[:200]}), 502
    if PANEL is not None and getattr(PANEL, 'rd', None) is not None:
        with PANEL.rd.lock:  # la lista de la web también queda al día
            PANEL.rd.torrents = {t['id']: t for t in ts}
    out = []
    for t in ts:
        name = t.get('filename', '')
        if q:
            n = ''.join(c for c in unicodedata.normalize('NFKD', name).lower() if not unicodedata.combining(c))
            if q not in n: continue
        out.append({'id': t['id'], 'filename': name, 'bytes': t.get('bytes'),
                    'status': t.get('status'), 'progress': t.get('progress'),
                    'links': len(t.get('links') or []), 'added': t.get('added')})
    return jsonify(out)

@app.route('/api/rd/torrents/<tid>')
def rd_torrent_detail(tid):
    rd, err = _rd_client()
    if err: return err
    try:
        info = rd.torrent_info(tid)
    except Exception as e:
        return jsonify({'error': str(e)[:200]}), 502
    files = [f for f in info.get('files', []) if f.get('selected')]
    links = info.get('links') or []
    if len(files) != len(links):
        files = [{'path': f'Enlace {i + 1}', 'bytes': None} for i in range(len(links))]
    return jsonify({'id': tid, 'filename': info.get('filename'), 'status': info.get('status'),
                    'files': [{'index': i, 'path': (f.get('path') or '').lstrip('/'),
                               'bytes': f.get('bytes')} for i, f in enumerate(files)]})

def _rd_parse(name):
    m = _rdmod()
    stem, ext = os.path.splitext(name)
    return m.parse_release(stem if ext.lower() in RD_MEDIA_EXT else name)

@app.route('/api/rd/identify', methods=['POST'])
def rd_identify():
    conf = rd_conf()
    body = request.get_json(force=True, silent=True) or {}
    name = body.get('override') or body.get('torrent_name') or body.get('title') or ''
    m = _rdmod()
    p = _rd_parse(name)
    db = m.MovieDB(conf['tmdb_key'])
    try:
        cands = db.search(p['title'], p['year'])
    except Exception as e:
        return jsonify({'parsed': p, 'candidates': [], 'pick': None, 'source': db.source, 'error': str(e)[:200]})
    pick = m.auto_pick(cands, p['title'], p['year'])
    return jsonify({'parsed': p, 'candidates': cands, 'pick': pick, 'source': db.source})

@app.route('/api/rd/download', methods=['POST'])
def rd_download():
    if PANEL is None or getattr(PANEL, 'rd', None) is None:
        return jsonify({'error': RD_NO_PANEL}), 503
    rd, err = _rd_client()
    if err: return err
    conf = rd_conf()
    body = request.get_json(force=True, silent=True) or {}
    destination = body.get('destination') or 'pelis'
    if destination not in ('pelis', 'series', 'otra'):
        return jsonify({'error': 'destino no válido'}), 400
    base = (conf.get(destination) or '').strip()
    if not base.startswith('/'):
        return jsonify({'error': f'La carpeta «{destination}» no está elegida en el panel ({PANEL_URL} → Real-Debrid).'}), 400
    plex = body.get('plex', conf['plex']) is not False
    identificar = body.get('identificar', conf['identificar']) is not False
    subcarpeta = bool(body.get('subcarpeta', conf['subcarpeta']))
    torrent_name = body.get('torrent_name', '')
    links, labels = [], []
    try:
        if body.get('torrent_id'):
            info = rd.torrent_info(body['torrent_id'])
            torrent_name = torrent_name or info.get('filename', '')
            if info.get('status') != 'downloaded':
                return jsonify({'error': 'Este torrent aún no está listo en Real-Debrid.'}), 400
            all_links = info.get('links') or []
            files = [f for f in info.get('files', []) if f.get('selected')]
            idx = body.get('file_indexes')
            if idx is None:
                idx = list(range(len(all_links)))
            for i in idx:
                i = int(i)
                if 0 <= i < len(all_links):
                    links.append(all_links[i])
                    labels.append(os.path.basename(files[i]['path']) if len(files) == len(all_links) else torrent_name)
        elif body.get('links'):
            links = [l for l in body['links'] if str(l).startswith('http')]
            labels = [torrent_name or l for l in links]
        elif body.get('link'):
            links = [body['link']]; labels = [torrent_name or body['link']]
    except Exception as e:
        return jsonify({'error': str(e)[:200]}), 502
    if not links:
        return jsonify({'error': 'No hay enlaces que descargar.'}), 400
    movie = body.get('movie')
    # Identificación de película: si hay dudas, que elija la app.
    if destination == 'pelis' and plex and identificar and not movie and not body.get('skip_identify'):
        m = _rdmod()
        p = _rd_parse(body.get('override') or torrent_name or labels[0])
        db = m.MovieDB(conf['tmdb_key'])
        try:
            cands = db.search(p['title'], p['year'])
            pick = m.auto_pick(cands, p['title'], p['year'])
        except Exception:
            cands, pick = [], None
        if pick:
            movie = pick
        elif cands:
            return jsonify({'needs_choice': True, 'parsed': p, 'candidates': cands,
                            'source': db.source,
                            'error': 'No está claro qué película es: elige una o descarga sin identificar.'}), 409
    dest = base
    if subcarpeta and torrent_name:
        dest = os.path.join(base, _rdmod().folder_name(torrent_name))
    nuevos = PANEL.rd.anadir_lote({'links': links, 'labels': labels, 'dest': dest,
                                   'torrent_name': torrent_name,
                                   'override': body.get('override', '')},
                                  kind=destination, plex=plex, movie=movie)
    jobs = [{'id': 'rd-' + iid, 'title': label, 'status': 'en cola', 'destination': destination}
            for iid, label in zip(nuevos, labels)]
    return jsonify({'jobs': jobs, 'movie': movie})


# --- Spotify: álbumes con spotDL, como el programa de Eduardo ---
SPOTIFY_CACHE = {}

def sp_conf():
    c = load_conf()
    # La música va a la misma carpeta que la pestaña Spotify del panel.
    dest = ((_ajustes().get('spotify') or {}).get('carpeta') or '/mnt/nas/musica').rstrip('/')
    return {'client_id': c.get('spotify_client_id', ''), 'client_secret': c.get('spotify_client_secret', ''),
            'dest': dest,
            'market': c.get('spotify_market') or 'ES',
            'min_tracks': max(1, int(c.get('spotify_min_tracks') or 3)),
            'format': c.get('spotify_format') or 'mp3',
            'bitrate': c.get('spotify_bitrate', '')}

def sp_public(conf):
    return {'configured': bool(conf['dest']), 'dest': conf['dest'], 'market': conf['market'],
            'min_tracks': conf['min_tracks'], 'format': conf['format'], 'bitrate': conf['bitrate'],
            'api_configured': bool(conf['client_id'] and conf['client_secret']),
            'smb_configured': True}

@app.route('/api/spotify/config', methods=['GET', 'POST'])
def sp_config():
    if request.method == 'POST':
        c = load_conf(); body = request.get_json(force=True, silent=True) or {}
        if body.get('clear_secret'): c['spotify_client_secret'] = ''
        elif (body.get('client_secret') or '').strip(): c['spotify_client_secret'] = body['client_secret'].strip()
        for src, dst in (('client_id', 'spotify_client_id'),
                         ('market', 'spotify_market'), ('format', 'spotify_format'),
                         ('bitrate', 'spotify_bitrate')):
            if body.get(src) is not None: c[dst] = str(body[src]).strip()
        if body.get('min_tracks') is not None:
            try: c['spotify_min_tracks'] = max(1, int(body['min_tracks']))
            except Exception: pass
        save_conf(c)
    return jsonify(sp_public(sp_conf()))

def sp_official_token(conf):
    cred = base64.b64encode(f"{conf['client_id']}:{conf['client_secret']}".encode()).decode()
    req = urllib.request.Request('https://accounts.spotify.com/api/token',
                                 data=b'grant_type=client_credentials', method='POST',
                                 headers={'Authorization': 'Basic ' + cred,
                                          'Content-Type': 'application/x-www-form-urlencoded'})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read())['access_token']

def sp_official_get(conf, path):
    tok = sp_official_token(conf)
    req = urllib.request.Request('https://api.spotify.com/v1' + path,
                                 headers={'Authorization': 'Bearer ' + tok})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read())

def sp_web_page(url, scroll=False):
    """Lee la web pública de open.spotify.com con Chromium headless (sin cuenta)."""
    from playwright.sync_api import sync_playwright
    with sync_playwright() as p:
        b = p.chromium.launch(headless=True)
        try:
            pg = b.new_page(viewport={'width': 1400, 'height': 1000},
                            user_agent='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/131 Safari/537.36')
            pg.goto(url, wait_until='domcontentloaded', timeout=60000)
            pg.wait_for_timeout(5000)
            seen = {}
            rounds = 30 if scroll else 1
            for _ in range(rounds):
                links = pg.eval_on_selector_all(
                    'a[href*="/artist/"], a[href*="/album/"]',
                    """els => els.map(e => {
                        let card = e;
                        for (let i = 0; i < 5 && card.parentElement; i++) card = card.parentElement;
                        return [e.href, e.textContent, card ? card.textContent : ''];
                    })""")
                before = len(seen)
                for href, text, card in links:
                    href = href.split('?')[0]
                    if href not in seen or len(card or '') > len(seen[href][1] or ''):
                        seen[href] = (text, card)
                if not scroll:
                    break
                pg.evaluate("""() => {document.querySelectorAll('*').forEach(e => {
                    if (e.scrollHeight > e.clientHeight + 200) e.scrollTop += 2500;});
                    window.scrollBy(0, 2500);}""")
                pg.wait_for_timeout(700)
                if len(seen) == before and _ > 8:
                    break
            return seen
        finally:
            b.close()

def sp_album_embed(album_id):
    try:
        req = urllib.request.Request(f'https://open.spotify.com/embed/album/{album_id}',
                                     headers={'User-Agent': 'Mozilla/5.0'})
        data = urllib.request.urlopen(req, timeout=20).read().decode('utf-8', 'ignore')
        m = re.search(r'id="__NEXT_DATA__"[^>]*>(.*?)</script>', data, re.S)
        e = json.loads(m.group(1))['props']['pageProps']['state']['data']['entity']
        imgs = (e.get('visualIdentity') or {}).get('image') or []
        return {'tracks': len(e.get('trackList') or []),
                'image': imgs[0]['url'] if imgs else ''}
    except Exception:
        return {'tracks': None, 'image': ''}

@app.route('/api/spotify/search')
def sp_search():
    q = request.args.get('q', '').strip()
    if not q: return jsonify([])
    conf = sp_conf()
    # API oficial si hay credenciales; si falla (p. ej. Premium), web pública
    if conf['client_id'] and conf['client_secret']:
        try:
            data = sp_official_get(conf, '/search?' + urllib.parse.urlencode(
                {'q': q, 'type': 'artist', 'limit': 10, 'market': conf['market']}))
            return jsonify([{'id': a['id'], 'name': a['name'],
                             'image': (a.get('images') or [{}])[0].get('url', ''),
                             'url': a['external_urls']['spotify'], 'source': 'api'}
                            for a in data['artists']['items']])
        except Exception:
            pass
    try:
        seen = sp_web_page('https://open.spotify.com/search/' + urllib.parse.quote(q) + '/artists')
    except Exception as ex:
        return jsonify({'error': f'Web pública de Spotify: {str(ex)[:200]}'}), 502
    out, used = [], set()
    for href, (text, _card) in seen.items():
        m = re.search(r'/artist/([A-Za-z0-9]{22})', href)
        if not m or m.group(1) in used or not text.strip():
            continue
        used.add(m.group(1))
        out.append({'id': m.group(1), 'name': text.strip(), 'image': '', 'url': href, 'source': 'web'})
        if len(out) >= 10: break
    # Primero los que coinciden con lo buscado (la web mezcla parecidos).
    nq = rd_norm(q)
    out.sort(key=lambda a: (rd_norm(a['name']) != nq,
                            not rd_norm(a['name']).startswith(nq), nq not in rd_norm(a['name'])))
    # Foto del artista por oEmbed (público, sin cuenta), en paralelo.
    from concurrent.futures import ThreadPoolExecutor
    def _thumb(a):
        try:
            u = 'https://open.spotify.com/oembed?url=' + urllib.parse.quote(
                f"https://open.spotify.com/artist/{a['id']}", safe='')
            with urllib.request.urlopen(urllib.request.Request(
                    u, headers={'User-Agent': 'Mozilla/5.0'}), timeout=8) as r:
                return json.loads(r.read()).get('thumbnail_url', '')
        except Exception:
            return ''
    with ThreadPoolExecutor(max_workers=8) as ex:
        for a, img in zip(out, ex.map(_thumb, out)):
            a['image'] = img
    return jsonify(out)

@app.route('/api/spotify/artist/<aid>/albums')
def sp_albums(aid):
    if not re.fullmatch(r'[A-Za-z0-9]{22}', aid):
        return jsonify({'error': 'id de artista no válido'}), 400
    conf = sp_conf()
    cache_key = aid
    cached = SPOTIFY_CACHE.get(cache_key)
    if cached and time.time() - cached[0] < 3600:
        return jsonify(cached[1])
    albums = None
    if conf['client_id'] and conf['client_secret']:
        try:
            items, offset = [], 0
            while True:
                data = sp_official_get(conf, f'/artists/{aid}/albums?' + urllib.parse.urlencode(
                    {'include_groups': 'album,single,compilation', 'limit': 50,
                     'offset': offset, 'market': conf['market']}))
                items += data['items']
                if not data.get('next'): break
                offset += 50
            albums = [{'id': a['id'], 'name': a['name'], 'url': a['external_urls']['spotify'],
                       'year': int(a['release_date'][:4]) if a.get('release_date') else None,
                       'tracks': a.get('total_tracks'), 'type': a.get('album_type', ''),
                       'image': (a.get('images') or [{}])[0].get('url', '')} for a in items]
        except Exception:
            albums = None
    if albums is None:
        try:
            seen = sp_web_page(f'https://open.spotify.com/artist/{aid}/discography/all', scroll=True)
        except Exception as ex:
            return jsonify({'error': f'Web pública de Spotify: {str(ex)[:200]}'}), 502
        raw, used = [], set()
        for href, (text, card) in seen.items():
            m = re.search(r'/album/([A-Za-z0-9]{22})', href)
            if not m or m.group(1) in used or not text.strip():
                continue
            used.add(m.group(1))
            year_m = re.search(r'\b(19|20)\d{2}\b', card or '')
            raw.append({'id': m.group(1), 'name': text.strip(), 'url': href,
                        'year': int(year_m.group(0)) if year_m else None,
                        'tracks': None, 'type': '', 'image': ''})
        # Nº de pistas e imagen desde la página embed de cada álbum, en paralelo
        from concurrent.futures import ThreadPoolExecutor
        with ThreadPoolExecutor(max_workers=8) as ex:
            infos = list(ex.map(lambda a: sp_album_embed(a['id']), raw))
        for a, info in zip(raw, infos):
            a['tracks'] = info['tracks']; a['image'] = info['image']
        albums = raw
    # Descartar lanzamientos de menos de MIN_TRACKS pistas y duplicados por nombre+año
    out, seen_keys = [], set()
    for a in albums:
        if a.get('tracks') is not None and a['tracks'] < conf['min_tracks']:
            continue
        key = (rd_norm(a['name']), a.get('year'))
        if key in seen_keys: continue
        seen_keys.add(key); out.append(a)
    out.sort(key=lambda a: (-(a.get('year') or 0), a['name'].lower()))
    SPOTIFY_CACHE[cache_key] = (time.time(), out)
    return jsonify(out)

def sp_existing_albums(dest):
    """Álbumes que ya hay: <carpeta>/<Artista>/<Álbum> (como el panel) o <carpeta>/<Álbum>."""
    names = []
    try:
        for top in os.scandir(dest):
            if not top.is_dir() or top.name.startswith('.'):
                continue
            names.append(top.name)
            try:
                names += [d.name for d in os.scandir(top.path) if d.is_dir()]
            except OSError:
                pass
    except OSError:
        pass
    return names

def _historial(tipo, que, detalle, resultado=None):
    if PANEL is not None:
        try:
            PANEL.historial.registrar(tipo, '📺 ' + (que or '')[:200], detalle, resultado)
        except Exception:
            pass

def sp_run_job(job_id, albums):
    job = JOBS[job_id]
    conf = sp_conf()
    try:
        _sp_run(job, conf, albums)
    finally:
        if job.get('status') in ('hecho', 'error', 'ya existe'):
            _historial('Spotify', job.get('title'),
                       job.get('error') or job.get('note') or job['status'],
                       'error' if job['status'] == 'error' else 'ok')

def _sp_run(job, conf, albums):
    job_id = job['id']
    if _sin_montar(conf['dest']) or not os.path.isdir(conf['dest']):
        job.update(status='error', error=f"La carpeta de música {conf['dest']} no está disponible en el Mint."); return
    try:
        existing = sp_existing_albums(conf['dest'])
        todo = []
        for a in albums:
            if any(rd_norm(a['name']) == rd_norm(e) for e in existing):
                job.setdefault('skipped', []).append(a['name'])
            else:
                todo.append(a)
        if not todo:
            job.update(status='ya existe', progress=100,
                       note='Álbumes ya presentes: ' + ', '.join(job.get('skipped', []))); return
        total_tracks = sum(a.get('tracks') or 0 for a in todo) or len(todo)
        job['total'] = total_tracks
        # ~40 MB por canción en el peor caso (FLAC): si no cabe, no empieza.
        if room_left(DATA) < total_tracks * 40 * 1024**2:
            raise RuntimeError('No cabe en el disco del Mint: descarga menos '
                               'álbumes a la vez')
        tmp = os.path.join(DATA, 'spotdl-tmp', job_id)
        os.makedirs(tmp, exist_ok=True)
        # Cada URL como argumento separado, nunca un .txt (spotDL 4.6).
        # Misma estructura que el panel: <Artista>/<Álbum>/<nº> - <título>
        cmd = ['spotdl', 'download'] + [a['url'] for a in todo] + [
            '--output', os.path.join(tmp, '{album-artist}', '{album}', '{track-number} - {title}'),
            '--format', conf['format'] or 'mp3', '--overwrite', 'skip',
            '--simple-tui', '--log-level', 'INFO']
        if conf['bitrate']:
            cmd += ['--bitrate', conf['bitrate']]
        if conf['client_id'] and conf['client_secret']:
            cmd += ['--client-id', conf['client_id'], '--client-secret', conf['client_secret'],
                    '--use-official-api']
        job['status'] = 'descargando'
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        done_tracks = 0
        for line in proc.stdout:
            line = line.strip()
            if not line: continue
            job['note'] = line[:160]
            if re.search(r'Downloaded|Skipping|already exists', line, re.I):
                done_tracks += 1
                job['done'] = min(done_tracks, total_tracks)
                job['progress'] = int(job['done'] * 100 / max(total_tracks, 1))
        proc.wait(timeout=60)
        files = []
        for root, _dirs, names in os.walk(tmp):
            for n in names:
                if os.path.splitext(n)[1].lower() in ('.mp3', '.flac', '.ogg', '.opus', '.m4a', '.wav'):
                    files.append(os.path.join(root, n))
        if not files:
            job.update(status='error',
                       error='spotDL no descargó nada. ' + (job.get('note') or '')[:200]); return
        job['status'] = 'copiando'
        for i, local in enumerate(sorted(files)):
            rel = os.path.relpath(local, tmp)
            target = os.path.join(conf['dest'], rel)
            os.makedirs(os.path.dirname(target), exist_ok=True)
            if not os.path.exists(target):
                shutil.copyfile(local, target + '.copiando')
                os.replace(target + '.copiando', target)
            job['progress'] = int((i + 1) * 100 / len(files))
        shutil.rmtree(tmp, ignore_errors=True)
        job.update(status='hecho', progress=100,
                   note=f"{len(files)} pistas en {conf['dest']}" +
                        (f"; ya existían: {', '.join(job['skipped'])}" if job.get('skipped') else ''))
    except Exception as e:
        job.update(status='error', error=str(e)[:300])

@app.route('/api/spotify/download', methods=['POST'])
def sp_download():
    body = request.get_json(force=True, silent=True) or {}
    albums = []
    for a in (body.get('albums') or [])[:50]:
        url = a.get('url') or ''
        if re.fullmatch(r'https://open\.spotify\.com/album/[A-Za-z0-9]{22}', url.split('?')[0]):
            albums.append({'name': a.get('name') or url, 'url': url.split('?')[0],
                           'tracks': a.get('tracks')})
    if not albums:
        return jsonify({'error': 'No hay álbumes seleccionados.'}), 400
    job_id = uuid.uuid4().hex[:8]
    JOBS[job_id] = {'id': job_id, 'type': 'spotify', 'status': 'en cola', 'progress': 0,
                    'title': ', '.join(a['name'] for a in albums)[:160],
                    'done': 0, 'total': sum(a.get('tracks') or 0 for a in albums)}
    threading.Thread(target=sp_run_job, args=(job_id, albums), daemon=True).start()
    return jsonify({k: JOBS[job_id].get(k) for k in ('id', 'title', 'status', 'total')})



# --- Fiabilidad: registro de errores de la app y actualización de yt-dlp ---
# Sin autenticación nueva (excluida expresamente): servicio solo LAN, igual
# que el resto de endpoints. Nada de esto se expone a internet.
import sys as _sys
from importlib import metadata as _metadata

# -- Registro de errores del cliente (app tvOS) ------------------------------
# POST /api/client-log {ts?, tab, level, message, app_version?} (o
# {"entries": [...]}, máx. 50). Solo se guardan esos campos: cualquier otro
# (password, token, cabeceras...) se descarta, y el texto se limpia de
# patrones sensibles. Rotación: últimos CLIENT_LOG_MAX (def. 500) en
# /data/client-log.jsonl (volumen persistente, 0600).
# GET /api/client-log?limit=100 -> {entries: [...más recientes primero...],
# count, max}.
CLIENT_LOG_LOCK = threading.Lock()
_CLIENT_LOG_LEVELS = {'debug', 'info', 'warn', 'warning', 'error', 'fatal'}
_SENSITIVE_SUBS = [
    (re.compile(r'(://)[^/@\s]+@'), r'\1[oculto]@'),
    # Bearer/Basic antes que clave=valor: si no, "Authorization: Basic XXX"
    # se comería solo "Basic" y dejaría el token.
    (re.compile(r'(?i)\bBearer\s+\S+'), 'Bearer [oculto]'),
    (re.compile(r'(?i)\bBasic\s+[A-Za-z0-9+/=]{8,}'), 'Basic [oculto]'),
    (re.compile(r'(?i)\b(password|passwd|pwd|token|secret|client_secret|'
                r'api[_-]?key|authorization|cookie)\b\s*[:=]\s*\S+'),
     r'\1=[oculto]'),
]

def _scrub_sensitive(text):
    out = str(text or '')
    for rx, rep in _SENSITIVE_SUBS:
        out = rx.sub(rep, out)
    return ''.join(ch for ch in out if ch in '\n\t' or ord(ch) >= 32)

def _client_log_path():
    return os.path.join(DATA, 'client-log.jsonl')

def _client_log_max():
    try:
        return max(10, min(5000, int(os.environ.get('CLIENT_LOG_MAX', '500'))))
    except Exception:
        return 500

def _clean_client_entry(body):
    """(entry, error): valida y deja solo campos conocidos y truncados."""
    if not isinstance(body, dict):
        return None, 'Se esperaba un objeto JSON.'
    def pick(*names):
        for n in names:
            if body.get(n) is not None:
                return body[n]
        return None
    message = pick('message', 'mensaje', 'error', 'text')
    if not isinstance(message, str) or not message.strip():
        return None, 'Falta "message" (texto no vacío).'
    level = pick('level', 'nivel', 'severity')
    if level is None:
        level = 'error'
    if not isinstance(level, str) or level.strip().lower() not in _CLIENT_LOG_LEVELS:
        return None, 'level debe ser debug|info|warn|error|fatal.'
    level = level.strip().lower()
    if level == 'warning':
        level = 'warn'
    tab = pick('tab', 'pestaña', 'pestana', 'section', 'screen')
    tab = _scrub_sensitive(tab).strip()[:60] if isinstance(tab, str) else ''
    ts = pick('ts', 'timestamp', 'time', 'hora', 'fecha')
    ts = ts.strip()[:40] if isinstance(ts, str) and \
        re.match(r'^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}', ts.strip()) else None
    ver = pick('app_version', 'appVersion', 'version')
    entry = {
        'ts': ts,
        'received_at': datetime.now(timezone.utc).isoformat().replace('+00:00', 'Z'),
        'tab': tab,
        'level': level,
        'message': _scrub_sensitive(message).strip()[:1000],
    }
    if isinstance(ver, str) and ver.strip():
        entry['app_version'] = _scrub_sensitive(ver).strip()[:30]
    return entry, None

def _read_client_log():
    out = []
    try:
        with open(_client_log_path()) as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    e = json.loads(line)
                except Exception:
                    continue
                if isinstance(e, dict):
                    out.append(e)
    except FileNotFoundError:
        pass
    return out

def _append_client_log(entries):
    with CLIENT_LOG_LOCK:
        rows = (_read_client_log() + list(entries))[-_client_log_max():]
        os.makedirs(DATA, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=DATA, prefix='.client-log-')
        try:
            with os.fdopen(fd, 'w') as f:
                for e in rows:
                    f.write(json.dumps(e, ensure_ascii=False) + '\n')
            os.chmod(tmp, 0o600)
            os.replace(tmp, _client_log_path())
        except Exception:
            try:
                os.unlink(tmp)
            except Exception:
                pass
            raise
        return len(rows)

@app.route('/api/client-log', methods=['GET', 'POST'])
def api_client_log():
    if request.method == 'GET':
        try:
            limit = int(request.args.get('limit', '100'))
        except Exception:
            limit = 100
        limit = max(1, min(_client_log_max(), limit))
        rows = _read_client_log()
        return jsonify({'entries': rows[-limit:][::-1],
                        'count': len(rows), 'max': _client_log_max()})
    if (request.content_length or 0) > 65536:
        return jsonify({'error': 'Cuerpo demasiado grande (máx. 64 KB).'}), 413
    body = request.get_json(force=True, silent=True)
    if body is None:
        return jsonify({'error': 'JSON no válido.'}), 400
    if isinstance(body, dict) and isinstance(body.get('entries'), list):
        raw = body['entries'][:50]
        entries, errors = [], []
        for item in raw:
            entry, err = _clean_client_entry(item)
            if entry:
                entries.append(entry)
            else:
                errors.append(err)
        if not entries:
            return jsonify({'error': errors[0] if errors else 'Sin entradas.'}), 400
        total = _append_client_log(entries)
        return jsonify({'ok': True, 'stored': len(entries),
                        'rejected': len(errors), 'count': total}), 201
    entry, err = _clean_client_entry(body)
    if err:
        return jsonify({'error': err}), 400
    total = _append_client_log([entry])
    return jsonify({'ok': True, 'stored': 1, 'count': total, 'entry': entry}), 201


# -- Estadísticas de uso (solo en casa) -------------------------------------
# POST /api/usage {tab, channel?}: suma 1 a la pestaña y, si viene, al
# canal/emisora/podcast. GET /api/usage: rankings para Ajustes e Inicio.
# Se guarda en datos-tv/usage.json (0600); nada sale de casa y no se
# guarda ningún identificador de usuario ni historial de títulos.
USAGE_LOCK = threading.Lock()
_USAGE_TABS = {'Inicio', 'Buscar', 'Música', 'Radio', 'Vídeos', 'YouTube',
               'TV', 'Podcasts', 'Descargas', 'Ajustes'}

def _usage_path():
    return os.path.join(DATA, 'usage.json')

def _read_usage():
    try:
        with open(_usage_path()) as f:
            data = json.load(f)
    except Exception:
        data = {}
    if not isinstance(data, dict):
        data = {}
    for key in ('tabs', 'channels'):
        if not isinstance(data.get(key), dict):
            data[key] = {}
    data.setdefault('total', 0)
    data.setdefault('updated_at', None)
    return data

def _usage_public(data):
    def ranking(counts):
        rows = [{'name': str(k), 'count': int(v)}
                for k, v in counts.items()
                if str(k).strip() and isinstance(v, (int, float)) and v > 0]
        return sorted(rows, key=lambda r: (-r['count'], r['name'].lower()))[:30]
    return {'tabs': ranking(data.get('tabs') or {}),
            'channels': ranking(data.get('channels') or {}),
            'total': int(data.get('total') or 0),
            'updated_at': data.get('updated_at')}

@app.route('/api/usage', methods=['GET', 'POST'])
def api_usage():
    if request.method == 'GET':
        with USAGE_LOCK:
            return jsonify(_usage_public(_read_usage()))
    if (request.content_length or 0) > 4096:
        return jsonify({'error': 'Cuerpo demasiado grande (máx. 4 KB).'}), 413
    body = request.get_json(force=True, silent=True)
    if not isinstance(body, dict):
        return jsonify({'error': 'JSON no válido.'}), 400
    tab = _scrub_sensitive(body.get('tab')).strip()[:60]
    channel = _scrub_sensitive(body.get('channel')).strip()[:120]
    if tab not in _USAGE_TABS:
        return jsonify({'error': 'Pestaña no conocida.'}), 400
    with USAGE_LOCK:
        data = _read_usage()
        data['tabs'][tab] = int(data['tabs'].get(tab) or 0) + 1
        if channel:
            data['channels'][channel] = int(data['channels'].get(channel) or 0) + 1
            # Tope de canales guardados: fuera los menos usados.
            if len(data['channels']) > 200:
                keep = sorted(data['channels'].items(),
                              key=lambda kv: -kv[1])[:200]
                data['channels'] = dict(keep)
        data['total'] = int(data.get('total') or 0) + 1
        data['updated_at'] = datetime.now(timezone.utc).isoformat().replace('+00:00', 'Z')
        os.makedirs(DATA, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=DATA, prefix='.usage-')
        try:
            with os.fdopen(fd, 'w') as f:
                json.dump(data, f, ensure_ascii=False)
            os.chmod(tmp, 0o600)
            os.replace(tmp, _usage_path())
        except Exception:
            try:
                os.unlink(tmp)
            except Exception:
                pass
            raise
        return jsonify({'ok': True, **_usage_public(data)}), 201

# -- Autoprueba diaria con datos reales -------------------------------------
# Una vez al día (y a mano con POST /api/autoprueba) el panel se prueba a
# sí mismo con un vídeo corto y conocido («Me at the zoo», 19 s):
#   1. búsqueda en YouTube (ytsearch) y que salga el vídeo;
#   2. preparación/reproducción: prepare_play hasta streaming/ready y un
#      segmento HLS (o el MP4) con bytes de verdad;
#   3. descarga pequeña a un temporal (peor calidad, tope 20 MB).
# Lo de prueba se borra al terminar (si el vídeo ya estaba en caché no se
# toca). El resultado queda en datos-tv/autoprueba.json, se ve en
# Ajustes de la app y en el panel, y si algo falla se apunta además en
# el registro de errores (visible en Ajustes → Últimos errores).
AUTOPRUEBA_VIDEO_ID = os.environ.get('AUTOPRUEBA_VIDEO_ID', 'jNQXAC9IVRw')
AUTOPRUEBA_QUERY = os.environ.get('AUTOPRUEBA_QUERY', 'Me at the zoo')
_AUTOPRUEBA_LOCK = threading.Lock()
_AUTOPRUEBA_RUNNING = {'running': False, 'started_at': None}

def _autoprueba_path():
    return os.path.join(DATA, 'autoprueba.json')

def _load_autoprueba():
    try:
        with open(_autoprueba_path()) as f:
            d = json.load(f)
        return d if isinstance(d, dict) else {}
    except Exception:
        return {}

def _save_autoprueba(state):
    os.makedirs(DATA, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=DATA, prefix='.autoprueba-')
    try:
        with os.fdopen(fd, 'w') as f:
            json.dump(state, f, ensure_ascii=False)
        os.chmod(tmp, 0o600)
        os.replace(tmp, _autoprueba_path())
    except Exception:
        try:
            os.unlink(tmp)
        except Exception:
            pass
        raise

def autoprueba_estado():
    """Estado para /api/health, Ajustes y el panel. Sin secretos."""
    st = _load_autoprueba()
    checked = st.get('checked_at')
    age_h = None
    if checked:
        try:
            dt = datetime.fromisoformat(str(checked).replace('Z', '+00:00'))
            age_h = (datetime.now(timezone.utc) - dt).total_seconds() / 3600
        except Exception:
            age_h = None
    cuando = str(checked)[:16].replace('T', ' ')
    if checked:
        try:
            from zoneinfo import ZoneInfo
            dt = datetime.fromisoformat(str(checked).replace('Z', '+00:00'))
            cuando = dt.astimezone(ZoneInfo('Europe/Madrid')) \
                .strftime('%Y-%m-%d %H:%M')
        except Exception:
            pass
    running = bool(_AUTOPRUEBA_RUNNING.get('running'))
    if running:
        detail = 'Autoprueba en marcha…'
        ok = True
    elif not checked:
        detail = 'Autoprueba diaria pendiente de la primera pasada'
        ok = False
    elif st.get('ok') and (age_h is None or age_h <= 48):
        detail = (f'Autoprueba OK el {cuando}'
                  f" · búsqueda, reproducción y descarga")
        ok = True
    elif st.get('ok'):
        detail = f'Autoprueba OK pero vieja ({age_h:.0f} h): toca repetirla'
        ok = False
    else:
        fallos = [p.get('nombre') for p in st.get('pasos') or []
                  if not p.get('ok')]
        detail = ('Autoprueba FALLÓ el '
                  f"{str(checked)[:16].replace('T', ' ')}"
                  + (': ' + ', '.join(f for f in fallos if f) if fallos else ''))
        ok = False
    return {'ok': ok, 'error': None if ok else detail, 'detail': detail,
            'running': running, 'checked_at': checked,
            'age_hours': round(age_h, 1) if age_h is not None else None,
            'pasos': st.get('pasos') or [],
            'video_id': st.get('video_id') or AUTOPRUEBA_VIDEO_ID}

def _paso(nombre, fn):
    t0 = time.time()
    try:
        detail = fn()
        return {'nombre': nombre, 'ok': True,
                'detail': str(detail)[:300],
                'seconds': round(time.time() - t0, 1)}
    except Exception as ex:
        return {'nombre': nombre, 'ok': False,
                'detail': f'{type(ex).__name__}: {ex}'[:300],
                'seconds': round(time.time() - t0, 1)}

def _autoprueba_busqueda():
    with _ydl(ydl_opts({'extract_flat': True})) as y:
        info = y.extract_info(f'ytsearch5:{AUTOPRUEBA_QUERY}', download=False)
    ids = [e.get('id') for e in (info.get('entries') or []) if e]
    if AUTOPRUEBA_VIDEO_ID not in ids:
        raise RuntimeError(f'la búsqueda no devolvió el vídeo de prueba '
                           f'({len(ids)} resultados)')
    return f'{len(ids)} resultados, vídeo de prueba entre ellos'

def _autoprueba_reproduccion():
    vid = AUTOPRUEBA_VIDEO_ID
    ya_estaba = _hls_segments(vid) > 0 or os.path.exists(_play_file(vid))
    try:
        st = prepare_play(vid)
        deadline = time.time() + 180
        while st.get('status') not in ('streaming', 'ready', 'error'):
            if time.time() > deadline:
                raise RuntimeError(f"preparación no terminó ({st.get('status')})")
            time.sleep(2)
            st = _play_status(vid)
        if st.get('status') == 'error':
            raise RuntimeError(st.get('error') or 'error preparando')
        seg_bytes = 0
        try:
            for n in os.listdir(_hls_dir(vid)):
                if n.startswith('seg') and n.endswith('.ts'):
                    seg_bytes += os.path.getsize(os.path.join(_hls_dir(vid), n))
        except OSError:
            pass
        mp4 = os.path.getsize(_play_file(vid)) if os.path.exists(_play_file(vid)) else 0
        if seg_bytes <= 0 and mp4 <= 100000:
            raise RuntimeError('sin segmentos ni MP4 con bytes')
        return (f"{st.get('status')} · {st.get('segments') or 0} segmentos"
                f" · {max(seg_bytes, mp4) // 1024} KB listos")
    finally:
        if not ya_estaba:
            # Limpiar lo de prueba: no llenar la caché con el vídeo diario.
            shutil.rmtree(_hls_dir(vid), ignore_errors=True)
            try:
                os.unlink(_play_file(vid))
            except OSError:
                pass
            PLAY_STATE.pop(vid, None)
            PLAY_ACCESS.pop(vid, None)

def _autoprueba_descarga():
    vid = AUTOPRUEBA_VIDEO_ID
    tmp = tempfile.mkdtemp(prefix='autoprueba-')
    try:
        opts = ytopts.con_comunes({
            'quiet': True, 'no_warnings': True, 'skip_download': False,
            'format': 'worst[ext=mp4]/worst',
            'outtmpl': os.path.join(tmp, 'prueba.%(ext)s'),
            'max_filesize': 20 * 1024 * 1024,
            'noplaylist': True,
        })
        with yt_dlp.YoutubeDL(opts) as y:
            y.download([f'https://www.youtube.com/watch?v={vid}'])
        files = [os.path.join(tmp, n) for n in os.listdir(tmp)
                 if not n.endswith(('.part', '.ytdl'))]
        size = max((os.path.getsize(f) for f in files), default=0)
        if size <= 10000:
            raise RuntimeError(f'descarga vacía o casi ({size} bytes)')
        return f'descargados {size // 1024} KB a temporal y borrados'
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

def run_autoprueba():
    """Ejecuta la autoprueba completa y guarda el resultado."""
    if not _AUTOPRUEBA_LOCK.acquire(blocking=False):
        return autoprueba_estado()
    _AUTOPRUEBA_RUNNING.update(running=True,
                               started_at=datetime.now(timezone.utc)
                               .isoformat().replace('+00:00', 'Z'))
    try:
        pasos = [
            _paso('búsqueda', _autoprueba_busqueda),
            _paso('reproducción', _autoprueba_reproduccion),
            _paso('descarga', _autoprueba_descarga),
        ]
        state = {
            'ok': all(p['ok'] for p in pasos),
            'checked_at': datetime.now(timezone.utc)
            .isoformat().replace('+00:00', 'Z'),
            'video_id': AUTOPRUEBA_VIDEO_ID,
            'pasos': pasos,
        }
        _save_autoprueba(state)
        if not state['ok']:
            fallos = '; '.join(f"{p['nombre']}: {p['detail']}"
                                for p in pasos if not p['ok'])
            try:
                _append_client_log([{
                    'ts': None,
                    'received_at': state['checked_at'],
                    'tab': 'Autoprueba', 'level': 'error',
                    'message': _scrub_sensitive(
                        'Autoprueba diaria FALLÓ — ' + fallos)[:1000],
                }])
            except Exception:
                pass
        _AUTOPRUEBA_RUNNING.update(running=False, started_at=None)
        return autoprueba_estado()
    finally:
        _AUTOPRUEBA_RUNNING.update(running=False, started_at=None)
        _AUTOPRUEBA_LOCK.release()

def _autoprueba_toca():
    st = _load_autoprueba()
    checked = st.get('checked_at')
    if not checked:
        return True
    try:
        dt = datetime.fromisoformat(str(checked).replace('Z', '+00:00'))
    except Exception:
        return True
    return (datetime.now(timezone.utc) - dt).total_seconds() >= 24 * 3600

def _autoprueba_loop():
    # Primera pasada al minuto de arrancar si toca; luego, cada hora se
    # mira si ya pasaron 24 h. Sin descargas en marcha, para no competir.
    time.sleep(60)
    while True:
        try:
            if _autoprueba_toca() and _active_jobs_count() == 0 \
                    and not ocupado():
                run_autoprueba()
        except Exception:
            pass
        time.sleep(3600)

@app.route('/api/autoprueba', methods=['GET', 'POST'])
def api_autoprueba():
    if request.method == 'POST':
        if _AUTOPRUEBA_RUNNING.get('running'):
            return jsonify(autoprueba_estado()), 202
        threading.Thread(target=run_autoprueba, daemon=True,
                         name='autoprueba-manual').start()
        return jsonify({**autoprueba_estado(), 'running': True}), 202
    return jsonify(autoprueba_estado())

# -- Actualización automática de yt-dlp (spotDL: solo comprobación) ----------
# Hilo interno (arranca en al_arrancar, también en el Mint): primera comprobación a los
# YTDL_UPDATE_INITIAL_DELAY_S (def. 120 s) y luego cada
# YTDL_UPDATE_INTERVAL_HOURS (def. 24 h). Si hay versión nueva en PyPI:
#   1. guarda la rueda (wheel) de la versión actual en /data/ytdlp-backup/
#      como copia para la vuelta atrás (si falla, rollback por pip ==versión);
#   2. instala la nueva fijada (yt-dlp==X);
#   3. prueba básica en subproceso: `yt-dlp --version` y extracción
#      `--simulate --print id` de un vídeo conocido (sin descargar);
#   4. si algo falla, reinstala la copia anterior y lo deja anotado;
#   5. si va bien, el proceso debe reiniciar para cargar la librería nueva
#      (yt_dlp ya está importado): reinicia solo cuando no hay trabajos en
#      marcha (el contenedor, restart: unless-stopped, lo levanta de nuevo).
# spotDL NO se actualiza solo: arrastra dependencias pesadas y un salto
# podría romper las descargas de Spotify; solo se avisa si hay versión nueva
# y se actualiza al reconstruir la imagen. YTDL_AUTOUPDATE=0 desactiva la
# instalación automática (la comprobación y el aviso siguen funcionando).
_YTDLP_UPDATE_LOCK = threading.Lock()
_YTDLP_ERROR_PATTERNS = [re.compile(p, re.I) for p in (
    r'unable to extract',
    r'failed to extract (any )?player response',
    r'nsig extraction failed',
    r'signature extraction failed',
    r'please (update|upgrade) yt-dlp',
    r'yt-dlp.{0,40}(outdated|out of date)',
    r"sign in to confirm you'?re not a bot",
    r'requested format is not available',
    r'no video formats found',
)]

def _installed_version(pkg):
    try:
        return _metadata.version(pkg)
    except Exception:
        if pkg == 'yt-dlp':
            try:
                return yt_dlp.version.__version__
            except Exception:
                return None
        return None

def _ytdlp_error_hint(text):
    if not text:
        return None
    if any(rx.search(str(text)) for rx in _YTDLP_ERROR_PATTERNS):
        v = _installed_version('yt-dlp') or '?'
        return (f'Puede ser yt-dlp desactualizado (instalado {v}): se '
                'comprueba a diario y se actualiza solo si pasa la prueba; '
                'también puedes forzar la comprobación en la página del '
                'servicio (:8090).')
    return None

def _version_tuple(v):
    parts = []
    for chunk in re.split(r'[^0-9]+', str(v or '')):
        if chunk:
            parts.append(int(chunk))
    return tuple(parts) or (0,)

def _fetch_latest_version(pkg):
    req = urllib.request.Request(
        f'https://pypi.org/pypi/{pkg}/json',
        headers={'User-Agent': 'MusicaRadioTV-descargador/1.0'})
    with urllib.request.urlopen(req, timeout=15) as r:
        return json.loads(r.read().decode())['info']['version']

def _ytdlp_state_path():
    return os.path.join(DATA, 'ytdlp-update.json')

def _load_ytdlp_state():
    try:
        with open(_ytdlp_state_path()) as f:
            d = json.load(f)
        return d if isinstance(d, dict) else {}
    except Exception:
        return {}

def _save_ytdlp_state(state):
    os.makedirs(DATA, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=DATA, prefix='.ytdlp-state-')
    try:
        with os.fdopen(fd, 'w') as f:
            json.dump(state, f, ensure_ascii=False)
        os.chmod(tmp, 0o600)
        os.replace(tmp, _ytdlp_state_path())
    except Exception:
        try:
            os.unlink(tmp)
        except Exception:
            pass
        raise

def _run_cmd(cmd, timeout=120):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)

def _autoupdate_enabled():
    return os.environ.get('YTDL_AUTOUPDATE', '1').strip().lower() \
        not in ('0', 'false', 'no', 'off')

def _update_interval_hours():
    try:
        return max(1.0, float(os.environ.get('YTDL_UPDATE_INTERVAL_HOURS', '24')))
    except Exception:
        return 24.0

def _active_jobs_count():
    final = {'hecho', 'error', 'ya existe'}
    return sum(1 for j in list(JOBS.values())
               if (j.get('status') or '') not in final)

def _schedule_restart(delay=10):
    # El contenedor (restart: unless-stopped) levanta el proceso de nuevo,
    # ya con la librería yt_dlp nueva cargada.
    threading.Timer(delay, lambda: os._exit(0)).start()

def _ytdlp_smoke_test(expected=None):
    """(ok, detalle): --version + extracción --simulate sin descargar."""
    try:
        r = _run_cmd([_sys.executable, '-m', 'yt_dlp', '--version'], timeout=60)
    except Exception as ex:
        return False, f'yt-dlp --version no respondió: {type(ex).__name__}'
    ver = (r.stdout or '').strip().splitlines()[-1].strip() if r.stdout else ''
    if r.returncode != 0 or not ver:
        return False, f'yt-dlp --version falló: {(r.stderr or "")[-200:]}'
    if expected and _version_tuple(ver) != _version_tuple(expected):
        return False, f'Versión inesperada tras actualizar: {ver} (esperada {expected}).'
    vid = os.environ.get('YTDL_SMOKE_VIDEO_ID', 'jNQXAC9IVRw')
    try:
        r = _run_cmd([_sys.executable, '-m', 'yt_dlp', '--simulate',
                      '--no-warnings', '--print', 'id',
                      f'https://www.youtube.com/watch?v={vid}'], timeout=90)
    except Exception as ex:
        return False, f'Extracción de prueba no respondió: {type(ex).__name__}'
    if r.returncode != 0 or vid not in (r.stdout or ''):
        detail = ((r.stderr or '') + (r.stdout or '')).strip()[-200:]
        return False, f'Extracción de prueba (--simulate) falló: {detail}'
    return True, f'Prueba OK: yt-dlp {ver} extrae el vídeo de prueba (--simulate).'

def _pip_install(spec, timeout=600):
    return _run_cmd([_sys.executable, '-m', 'pip', 'install', '-q',
                     '--disable-pip-version-check', spec], timeout=timeout)

def _backup_current_wheel(current):
    """Descarga la rueda de la versión actual a /data/ytdlp-backup/."""
    backup_dir = os.path.join(DATA, 'ytdlp-backup')
    os.makedirs(backup_dir, exist_ok=True)
    r = _run_cmd([_sys.executable, '-m', 'pip', 'download', '-q',
                  '--disable-pip-version-check', '--no-deps',
                  '-d', backup_dir, f'yt-dlp=={current}'], timeout=300)
    if r.returncode != 0:
        return None
    wheels = sorted(f for f in os.listdir(backup_dir)
                    if f.startswith('yt_dlp-') and f.endswith('.whl'))
    mine = [w for w in wheels if w.startswith(f'yt_dlp-{current}')]
    for w in wheels:
        if w not in mine:
            try:
                os.unlink(os.path.join(backup_dir, w))
            except Exception:
                pass
    return os.path.join(backup_dir, mine[-1]) if mine else None

def _rollback_ytdlp(previous, wheel):
    if wheel and os.path.exists(wheel):
        r = _run_cmd([_sys.executable, '-m', 'pip', 'install', '-q',
                      '--disable-pip-version-check', '--force-reinstall',
                      wheel], timeout=600)
        if r.returncode == 0:
            return True
    r = _pip_install(f'yt-dlp=={previous}')
    return r.returncode == 0

def _panel_ocupado():
    try:
        return bool(PANEL is not None and PANEL.ocupado())
    except Exception:
        return False

def check_ytdlp_update(dry_run=False, allow_restart=True, force=False):
    """Comprobación (y actualización si procede). Devuelve el estado."""
    if not _YTDLP_UPDATE_LOCK.acquire(blocking=False):
        return ytdlp_status()
    try:
        state = _load_ytdlp_state()
        now = datetime.now(timezone.utc).isoformat().replace('+00:00', 'Z')
        current = _installed_version('yt-dlp')
        loaded = None
        try:
            loaded = yt_dlp.version.__version__
        except Exception:
            pass
        try:
            latest = _fetch_latest_version('yt-dlp')
        except Exception as ex:
            state.update(last_check=now, status='check_failed',
                         message=f'No se pudo consultar PyPI: {type(ex).__name__}.')
            _save_ytdlp_state(state)
            return ytdlp_status()
        try:
            state['spotdl_latest_version'] = _fetch_latest_version('spotdl')
        except Exception:
            pass
        state.update(last_check=now, latest_version=latest)
        if loaded and current and _version_tuple(loaded) == _version_tuple(current):
            state['pending_restart'] = False
        update_available = bool(current and latest and
                                _version_tuple(latest) > _version_tuple(current))
        if not update_available:
            state.update(status='up_to_date',
                         message=f'yt-dlp {current} está al día.')
            _save_ytdlp_state(state)
            return ytdlp_status()
        if dry_run or (not _autoupdate_enabled() and not force):
            state.update(status='update_available',
                         message=(f'Hay yt-dlp {latest} (instalado {current}); '
                                  + ('comprobación en seco, sin instalar.'
                                     if dry_run else
                                     'actualización automática desactivada '
                                     '(YTDL_AUTOUPDATE=0).')))
            _save_ytdlp_state(state)
            return ytdlp_status()
        wheel = None
        try:
            wheel = _backup_current_wheel(current)
        except Exception:
            wheel = None
        state['backup_wheel'] = os.path.basename(wheel) if wheel else None
        ok, detail = False, ''
        try:
            r = _pip_install(f'yt-dlp=={latest}')
            if r.returncode != 0:
                detail = f'pip install falló: {(r.stderr or "")[-200:]}'
            else:
                ok, detail = _ytdlp_smoke_test(expected=latest)
        except Exception as ex:
            detail = f'Actualización interrumpida: {type(ex).__name__}: {ex}'[:300]
        if not ok:
            rolled = False
            try:
                rolled = _rollback_ytdlp(current, wheel)
            except Exception:
                rolled = False
            state.update(
                status='rolled_back' if rolled else 'update_failed',
                message=(f'yt-dlp {latest} no pasó la prueba ({detail}) '
                         + (f'Vuelta atrás a {current} hecha.'
                            if rolled else
                            f'¡La vuelta atrás a {current} también falló!')))
            _save_ytdlp_state(state)
            return ytdlp_status()
        state.update(status='updated', last_update=now,
                     previous_version=current, pending_restart=True,
                     message=(f'yt-dlp actualizado {current} → {latest}. '
                              f'{detail}'))
        _save_ytdlp_state(state)
        if allow_restart and _active_jobs_count() == 0 and not _panel_ocupado():
            state['message'] += ' Reiniciando el servicio para cargarlo.'
            _save_ytdlp_state(state)
            _schedule_restart()
        else:
            state['message'] += (' Reiniciará cuando no haya trabajos '
                                 'en marcha.')
            _save_ytdlp_state(state)
        return ytdlp_status()
    finally:
        _YTDLP_UPDATE_LOCK.release()

def ytdlp_status():
    state = _load_ytdlp_state()
    installed = _installed_version('yt-dlp')
    loaded = None
    try:
        loaded = yt_dlp.version.__version__
    except Exception:
        pass
    latest = state.get('latest_version')
    spot_installed = _installed_version('spotdl')
    spot_latest = state.get('spotdl_latest_version')
    return {
        'yt_dlp': {
            'installed': installed,
            'loaded': loaded,
            'latest': latest,
            'update_available': bool(installed and latest and
                                     _version_tuple(latest) > _version_tuple(installed)),
            'autoupdate': _autoupdate_enabled(),
            'interval_hours': _update_interval_hours(),
            'last_check': state.get('last_check'),
            'last_update': state.get('last_update'),
            'previous_version': state.get('previous_version'),
            'pending_restart': bool(state.get('pending_restart')) and
                               bool(loaded and installed and
                                    _version_tuple(loaded) != _version_tuple(installed)),
            'status': state.get('status') or 'sin comprobar',
            'message': state.get('message'),
        },
        'spotdl': {
            'installed': spot_installed,
            'latest': spot_latest,
            'update_available': bool(spot_installed and spot_latest and
                                     _version_tuple(spot_latest) > _version_tuple(spot_installed)),
            'autoupdate': False,
            'note': ('spotDL no se actualiza solo (dependencias pesadas); '
                     'solo se avisa y se actualiza al reconstruir la imagen.'),
        },
    }

@app.route('/api/ytdlp/status')
def api_ytdlp_status():
    return jsonify(ytdlp_status())

@app.route('/api/ytdlp/check', methods=['POST'])
def api_ytdlp_check():
    body = request.get_json(force=True, silent=True) or {}
    # Vía segura siempre (también en el Mint): copia de la versión
    # anterior, prueba real y vuelta atrás automática si falla.
    return jsonify(check_ytdlp_update(dry_run=bool(body.get('dry_run')),
                                      force=not body.get('dry_run')))

def _ytdlp_update_loop():
    try:
        delay = max(5.0, float(os.environ.get('YTDL_UPDATE_INITIAL_DELAY_S', '120')))
    except Exception:
        delay = 120.0
    time.sleep(delay)
    while True:
        try:
            check_ytdlp_update()
        except Exception:
            pass
        # Espera el intervalo en tramos, vigilando un reinicio pendiente
        # (actualizado con trabajos en marcha: reinicia al quedar libre).
        waited = 0.0
        interval = _update_interval_hours() * 3600
        while waited < interval:
            time.sleep(min(300.0, interval - waited))
            waited += 300.0
            try:
                st = ytdlp_status()['yt_dlp']
                if st['pending_restart'] and _active_jobs_count() == 0 and not _panel_ocupado():
                    _schedule_restart()
                    return
            except Exception:
                pass

def _start_ytdlp_update_loop():
    if not _autoupdate_enabled():
        return False
    threading.Thread(target=_ytdlp_update_loop, daemon=True).start()
    return True


# --- Actualización del panel desde GitHub ----------------------------------
# La app pide «¿hay versión nueva?» al abrirse y con el botón «Buscar actualización
# ahora». actualizar-desde-github.sh mira la carpeta mint/ de la rama main, pasa los
# tests y copia los archivos; luego el panel se reinicia solo cuando no hay descargas
# (systemd lo vuelve a arrancar). Registro corto en DATA/autoupdate.log.
UPDATE_SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'actualizar-desde-github.sh')
_UPDATE = {'running': False, 'last': 0.0}
UPDATE_INSTALLED = 10  # código de salida del script cuando instala una versión nueva

def _run_self_update():
    try:
        r = subprocess.run(['bash', UPDATE_SCRIPT], timeout=1800,
                           env={**os.environ, 'MANUAL': '1', 'YTDL_DATA': DATA})
        if r.returncode == UPDATE_INSTALLED and PANEL is not None:
            PANEL.reiniciar_cuando_libre()
    except Exception:
        pass
    finally:
        _UPDATE['running'] = False

@app.route('/api/self-update', methods=['GET', 'POST'])
def self_update():
    if request.method == 'POST' and os.path.exists(UPDATE_SCRIPT):
        with LOCK:
            start = not _UPDATE['running'] and time.time() - _UPDATE['last'] > 60
            if start:
                _UPDATE.update(running=True, last=time.time())
        if start:
            threading.Thread(target=_run_self_update, daemon=True).start()
    def _read(name):
        try:
            with open(os.path.join(DATA, name), encoding='utf-8', errors='replace') as f:
                return f.read().strip()
        except OSError:
            return ''
    log = _read('autoupdate.log').splitlines()[-8:]
    return jsonify({'requested': _UPDATE['running'],
                    'deployed': _read('deployed-sha')[:7],
                    'log': log,
                    'installed': os.path.exists(UPDATE_SCRIPT)})

# --- Versión nueva de la app: aviso en pantalla y reintento al cerrar ---
# La app pregunta al abrir si hay Release nueva (para avisar en la tele
# «cierra la app para instalarla») y avisa al panel cuando se cierra;
# el panel pide entonces la instalación a atvloadly, sin paralelismos.
@app.route('/api/app-update')
def api_app_update():
    import reinicios
    try:
        return jsonify(reinicios.estado_version())
    except Exception as ex:  # noqa: BLE001  sin atvloadly no hay aviso, no error
        return jsonify({'installed': None, 'latest': None,
                        'update_available': False, 'installing': False,
                        'error': type(ex).__name__})

@app.route('/api/app-closed', methods=['POST'])
def api_app_closed():
    import reinicios
    reinicios.programar_actualizacion(_log_update)
    return jsonify({'scheduled': True})

def _log_update(msg):
    try:
        with open(os.path.join(DATA, 'autoupdate.log'), 'a', encoding='utf-8') as f:
            f.write(time.strftime('%Y-%m-%d %H:%M:%S ') + msg + '\n')
    except OSError:
        pass

def _update_on_boot(wait=90):
    """Al arrancar el panel (p. ej. al encender el Mint) busca versión nueva una vez."""
    time.sleep(wait)
    with LOCK:
        if _UPDATE['running'] or not os.path.exists(UPDATE_SCRIPT):
            return
        _UPDATE.update(running=True, last=time.time())
    _log_update('Arranque del PC: buscando actualización del panel…')
    _run_self_update()

def al_arrancar():
    """Lo llama app.py al arrancar: actualización del panel y vigilancia del Apple TV."""
    import reinicios
    threading.Thread(target=_update_on_boot, daemon=True, name='actualizar-al-arrancar').start()
    try:
        import copia_panel
        threading.Thread(target=copia_panel.hilo_diario, daemon=True,
                         name='copia-panel-diaria').start()
    except Exception:
        pass
    # Autoprueba diaria con datos reales y actualización segura de
    # yt-dlp (copia anterior + prueba real + vuelta atrás si falla).
    threading.Thread(target=_autoprueba_loop, daemon=True,
                     name='autoprueba-diaria').start()
    _start_ytdlp_update_loop()
    reinicios.arrancar(_log_update)

def ocupado():
    """¿Hay descargas propias (Spotify, podcasts) en marcha? (para no reiniciar)"""
    return any(j.get('status') not in ('hecho', 'error', 'ya existe') and not j.get('cola_id')
               for j in list(JOBS.values()))


if __name__ == '__main__':
    # Normalmente lo arranca app.py del panel. Así solo sirve para pruebas.
    app.run(host='0.0.0.0', port=int(os.environ.get('TV_PUERTO') or 8090))
