import asyncio, hashlib, json, os, shutil, subprocess, tempfile, posixpath, re, threading, time, unicodedata, uuid, urllib.request, urllib.parse, base64
from datetime import datetime, timezone, timedelta
from flask import Flask, request, jsonify, send_file, Response
import yt_dlp

app = Flask(__name__)
DATA = os.environ.get('YTDL_DATA', '/data')
CONF = os.path.join(DATA, 'config.json')
JOBS = {}
LOCK = threading.Lock()

def normalize_base(u):
    u=(u or '').strip()
    if u.startswith('davs://'): u='https://'+u[7:]
    elif u.startswith('dav://'): u='http://'+u[6:]
    if u and not u.endswith('/'): u+='/'
    # Si apunta a la raíz del disco, completar a la carpeta de vídeos
    if re.search(r'/disk\d+_part\d+/$', u): u+='Videos/Youtube/'
    return u

def load_conf():
    try:
        c=json.load(open(CONF))
        for k in ('base','music_base'):
            if c.get(k): c[k]=normalize_base(c[k])
        return c
    except Exception: return {}
def save_conf(c):
    os.makedirs(DATA, exist_ok=True)
    fd = os.open(CONF, os.O_WRONLY|os.O_CREAT|os.O_TRUNC, 0o600)
    with os.fdopen(fd,'w') as f: json.dump(c,f)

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
        with yt_dlp.YoutubeDL(ydl_opts({'extract_flat': True})) as y:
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
        with yt_dlp.YoutubeDL(ydl_opts()) as y:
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
    with yt_dlp.YoutubeDL(ydl_opts({'extract_flat': True, 'playlistend': limit})) as y:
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
                    jid = uuid.uuid4().hex[:8]
                    JOBS[jid] = {'id': jid, 'url': f"https://www.youtube.com/watch?v={v['id']}",
                                 'status': 'en cola', 'progress': 0, 'title': v['title']}
                    threading.Thread(target=run_job, args=(jid, JOBS[jid]['url'], c.get('quality','1080'), False), daemon=True).start()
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

def smb_write(method, url, conf, data=None):
    # El WebDAV del router es de solo lectura para este usuario; SMB sí escribe.
    parts = urllib.parse.urlsplit(url)
    segs = [urllib.parse.unquote(x) for x in parts.path.split('/') if x]
    share, rel = segs[0], '/'.join(segs[1:])
    fd, cred = tempfile.mkstemp(); os.chmod(cred, 0o600)
    with os.fdopen(fd, 'w') as f: f.write(f"username={conf.get('user','')}\npassword={conf.get('password','')}\n")
    tmp = None
    try:
        if method == 'PUT':
            fd, tmp = tempfile.mkstemp()
            with os.fdopen(fd, 'wb') as f: f.write(data or b'')
            cmd = f'put "{tmp}" "{rel}"'
        elif method == 'MKCOL':
            cmd = f'mkdir "{rel}"'
        elif method == 'DELETE':
            cmd = f'del "{rel}"'
        else:
            raise ValueError(method)
        r = subprocess.run(['smbclient', f'//{parts.hostname}/{share}', '-A', cred, '-c', cmd],
                           capture_output=True, text=True, timeout=600)
        out = r.stdout + r.stderr
        if r.returncode != 0 or 'NT_STATUS' in out:
            if method == 'MKCOL' and 'OBJECT_NAME_COLLISION' in out: return
            raise RuntimeError(f'SMB {method} {rel}: {out.strip()[-200:]}')
    finally:
        os.unlink(cred)
        if tmp: os.unlink(tmp)

def dav_request(method, url, conf, data=None, headers=None):
    if method in ('PUT', 'MKCOL', 'DELETE'):
        smb_write(method, url, conf, data)
        class R:
            status = 200
            def read(self): return b''
            def __enter__(self): return self
            def __exit__(self, *a): pass
        return R()
    req = urllib.request.Request(url, data=data, method=method)
    if conf.get('user'):
        tok = base64.b64encode(f"{conf['user']}:{conf.get('password','')}".encode()).decode()
        req.add_header('Authorization', 'Basic ' + tok)
    for k,v in (headers or {}).items(): req.add_header(k,v)
    return urllib.request.urlopen(req, timeout=120)

def dav_list(url, conf):
    with dav_request('PROPFIND', url, conf, headers={'Depth':'1'}) as r:
        body = r.read().decode('utf-8','ignore')
    names = re.findall(r'<[^>]*href[^>]*>([^<]+)</', body)
    return [urllib.parse.unquote(n) for n in names]

def dav_mkdir_p(url, conf):
    # url http://host/a/b/c/ -> MKCOL each level
    parts = urllib.parse.urlsplit(url)
    segs = [x for x in parts.path.split('/') if x]
    cur = f'{parts.scheme}://{parts.netloc}'
    for seg in segs:
        cur += '/' + seg
        try: dav_request('MKCOL', cur + '/', conf)
        except Exception: pass

def detect_base(conf):
    if conf.get('base'): return conf['base']
    for cand in ['http://192.168.8.1:6008/disk1_part1/Videos/Youtube/',
                 'http://192.168.8.1:6008/disk2_part1/Videos/Youtube/']:
        try:
            dav_list(cand, conf); return cand
        except Exception: pass
    return None

def sanitize(s):
    s = re.sub(r'[\\/:*?"<>|]', '', s or 'video').strip()
    return s[:120] or 'video'

def run_job(job_id, url, quality='1080', audio=False):
    job = JOBS[job_id]
    conf = load_conf()
    if not conf.get('user'):
        job.update(status='error', error='Falta configurar el disco: abre http://192.168.8.165:8090 y mete usuario y contraseña del disco del router.')
        return
    base = detect_base(conf)
    if audio and base:
        base = conf.get('music_base') or base.replace('Videos/Youtube', 'Musica/YouTube')
        if not base.endswith('/'): base += '/'
        dav_mkdir_p(base, conf)
    if not base:
        job.update(status='error', error='No se encuentra la carpeta Videos/Youtube en el disco. Revisa credenciales y ruta en http://192.168.8.165:8090')
        return
    try:
        job['status'] = 'descargando'
        tmp = f'/tmp/ytdl-{job_id}'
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
                    'writedescription': True}
        # Nunca más de lo que cabe dejando el margen libre (con fusión
        # vídeo+audio se usa hasta ~2× el tamaño: de ahí el /2).
        opts['max_filesize'] = room_left('/tmp') // 2
        with yt_dlp.YoutubeDL(opts) as y:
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
        shutil.rmtree(f'/tmp/ytdl-{job_id}', ignore_errors=True)

def run_playlist(job_id, url, quality, audio):
    job = JOBS[job_id]
    conf = load_conf()
    if not conf.get('user'):
        job.update(status='error', error='Falta configurar el disco: abre http://192.168.8.165:8090 y mete usuario y contraseña del disco del router.')
        return
    try:
        job['status'] = 'leyendo lista'
        with yt_dlp.YoutubeDL(ydl_opts({'extract_flat': True})) as y:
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

@app.route('/api/download', methods=['POST'])
def download():
    body = request.get_json(force=True, silent=True) or {}
    url = body.get('url') or (f"https://www.youtube.com/watch?v={body['id']}" if body.get('id') else '')
    if not url: return jsonify({'error':'falta url o id'}), 400
    quality = str(body.get('quality') or '1080')
    audio = bool(body.get('audio'))
    is_playlist = bool(body.get('playlist')) or ('list=' in url and 'watch' not in url) or '/playlist' in url
    job_id = uuid.uuid4().hex[:8]
    JOBS[job_id] = {'id': job_id, 'url': url, 'status': 'en cola', 'progress': 0,
                    'title': body.get('title',''), 'quality': quality, 'audio': audio,
                    'type': 'playlist' if is_playlist else 'video', 'done': 0, 'total': 0}
    if is_playlist:
        threading.Thread(target=run_playlist, args=(job_id, url, quality, audio), daemon=True).start()
    else:
        threading.Thread(target=run_job, args=(job_id, url, quality, audio), daemon=True).start()
    return jsonify(JOBS[job_id])

JOB_KINDS = {
    'youtube': ('YouTube', 'Disco del router · Videos/Youtube/<canal>/Season 01'),
    'rd-pelis': ('Películas RD', '//192.168.8.113/Pelis'),
    'rd-series': ('Series RD', '//192.168.8.113/Series'),
    'rd-otra': ('Real-Debrid (otra)', 'Carpeta otra configurada'),
    'spotify': ('Canciones Spotify', '//192.168.8.113/Musica/<álbum>'),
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
    kind = job_kind(j)
    if kind == 'youtube':
        return (detect_base(conf) or 'Videos/Youtube/') + '<canal>/Season 01'
    if kind.startswith('rd-'):
        key = kind[3:]
        return conf.get('rd_' + key) or JOB_KINDS[kind][1]
    if kind == 'spotify':
        return (conf.get('spotify_dest') or '//192.168.8.113/Musica') + '/<álbum>'
    return 'Musica/Podcasts/<podcast> (disco del router)'
@app.route('/api/jobs')
def jobs():
    conf = load_conf()
    out = []
    for j in list(JOBS.values())[-40:]:
        d = {k: v for k, v in j.items() if k != 'link'}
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
    if request.method == 'POST':
        c = load_conf(); body = request.get_json(force=True, silent=True) or request.form
        for k in ('user','password','base','music_base'):
            if body.get(k) is not None: c[k] = normalize_base(body[k]) if k in ('base','music_base') else body[k]
        save_conf(c)
    c = load_conf()
    base = detect_base(c) if c.get('user') else None
    return jsonify({'user': c.get('user',''), 'base': c.get('base',''),
                    'detected_base': base, 'music_base': c.get('music_base',''), 'configured': bool(c.get('user'))})

@app.route('/')
def index():
    c = load_conf()
    base = detect_base(c) if c.get('user') else None
    estado = ('Disco configurado · ' + str(base)) if base else 'Disco sin configurar o sin acceso'
    return f"""<!doctype html><html lang="es"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Descargar YouTube</title>
<link rel="icon" href="/icon.svg"><link rel="apple-touch-icon" href="/icon.svg">
<meta name="mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-title" content="Descargar YouTube">
<meta name="theme-color" content="#111827">
<style>
*{{box-sizing:border-box}} body{{font-family:system-ui,sans-serif;margin:0;background:#0b1220;color:#f3f4f6}}
main{{max-width:640px;margin:0 auto;padding:20px 16px 48px}}
h1{{font-size:24px;margin:8px 0}} h2{{font-size:18px;margin:28px 0 10px}}
.card{{background:#151f33;border-radius:14px;padding:16px;margin:12px 0}}
input,select,button{{width:100%;padding:14px;font-size:17px;border-radius:10px;border:1px solid #334155;margin:6px 0;background:#0f172a;color:#f3f4f6}}
button{{background:#dc2626;border:0;font-weight:700}} button.sec{{background:#334155}}
label{{font-size:14px;color:#cbd5e1}} .muted{{color:#94a3b8;font-size:14px}}
.job{{padding:10px 0;border-bottom:1px solid #263449}} .bar{{height:8px;background:#263449;border-radius:4px;overflow:hidden}}
.bar i{{display:block;height:100%;background:#22c55e}} details summary{{cursor:pointer;padding:8px 0;font-weight:600}}
</style></head><body><main>
<h1>⬇ Descargar YouTube</h1>
<p class="muted">{estado}</p>
<div class="card">
<label>Enlace de vídeo o playlist</label>
<input id="url" type="url" inputmode="url" placeholder="Pega aquí el enlace de YouTube">
<label>Calidad</label>
<select id="quality"><option value="720">720p</option><option value="1080" selected>1080p</option><option value="best">Mejor</option></select>
<label>Tipo</label>
<select id="kind"><option value="video">Vídeo al disco</option><option value="audio">Solo audio MP3</option></select>
<button id="go">Descargar</button>
<p id="msg" class="muted"></p>
<p class="muted">Consejo: en el móvil, menú ⋮ → «Añadir a pantalla de inicio» y queda como una app.</p>
</div>
<h2>Trabajos</h2><div class="card" id="jobs"><p class="muted">Cargando…</p></div>
<h2>Música Spotify</h2>
<div class="card">
<input id="spq" placeholder="Nombre del artista">
<button class="sec" id="spsearch">Buscar artista</button>
<p id="spmsg" class="muted"></p>
<div id="spartists"></div>
<div id="spalbums"></div>
<button id="spgo" style="display:none">⬇ Descargar álbumes marcados</button>
</div>
<details class="card"><summary>Configuración Spotify</summary>
<form id="spf" method="post" action="javascript:void(0)">
<p><input name="dest" placeholder="Carpeta de música SMB"></p>
<p><input name="client_id" placeholder="Spotify Client ID (opcional)"></p>
<p><input name="client_secret" type="password" placeholder="Spotify Client Secret (opcional, vacío = conservar)"></p>
<p class="muted">Sin credenciales usa la web pública. Las credenciales SMB son las de Real-Debrid.</p>
<button class="sec">Guardar Spotify</button></form></details>
<h2>Real-Debrid</h2>
<div class="card">
<p id="rdstatus" class="muted">Comprobando…</p>
<input id="rdq" placeholder="Buscar en tus torrents">
<button class="sec" id="rdsearch">Buscar / actualizar</button>
<label>Destino</label>
<select id="rddest"><option value="pelis">Películas</option><option value="series">Series</option><option value="otra">Otra</option></select>
<label><input type="checkbox" id="rdplex" checked style="width:auto"> Renombrar para Plex</label><br>
<label><input type="checkbox" id="rdident" checked style="width:auto"> Identificar película (pregunta si hay dudas)</label>
<p id="rdmsg" class="muted"></p>
<div id="rdlist"></div>
<div id="rdchoice"></div>
</div>
<details class="card"><summary>Configuración Real-Debrid</summary>
<form id="rdf" method="post" action="javascript:void(0)">
<p><input name="token" type="password" placeholder="API token de Real-Debrid (vacío = conservar)"></p>
<p class="muted">Token en real-debrid.com/apitoken</p>
<p><input name="tmdb_key" type="password" placeholder="Clave TMDB opcional (vacío = conservar)"></p>
<p><input name="pelis" placeholder="Películas SMB"></p>
<p><input name="series" placeholder="Series SMB"></p>
<p><input name="otra" placeholder="Otra carpeta SMB o local (opcional)"></p>
<p><input name="smb_user" placeholder="Usuario SMB de 192.168.8.113"></p>
<p><input name="smb_password" type="password" placeholder="Contraseña SMB (vacío = conservar)"></p>
<label>Descargas simultáneas</label>
<select name="simultaneas"><option>1</option><option selected>2</option><option>3</option><option>4</option></select>
<button class="sec">Guardar Real-Debrid</button></form></details>
<details class="card"><summary>Configuración del disco del router</summary>
<form id="f" method="post" action="javascript:void(0)">
<p><input name="user" placeholder="Usuario del disco" value="{c.get('user','')}"></p>
<p><input name="password" type="password" placeholder="Contraseña del disco"></p>
<p><input name="base" placeholder="Ruta WebDAV vídeos (vacío = detectar)" value="{c.get('base','')}"></p>
<p><input name="music_base" placeholder="Ruta WebDAV música MP3 (vacío = automática)" value="{c.get('music_base','')}"></p>
<button class="sec">Guardar configuración</button></form></details>
<h2>Estado yt-dlp / spotDL</h2><div class="card" id="ytdlp"><p class="muted">Comprobando…</p></div>
<h2>Actualizar el descargador</h2><div class="card"><p class="muted" id="suinfo">Se actualiza solo al abrir la app en la tele (pasando los tests antes).</p>
<button class="sec" id="subtn">Buscar actualización ahora</button><pre id="sulog" class="muted" style="white-space:pre-wrap"></pre></div>
<h2>Errores de la app</h2><div class="card" id="clientlog"><p class="muted">Cargando…</p></div>
<script>
const $=id=>document.getElementById(id);
$('go').onclick=async()=>{{
  const url=$('url').value.trim(); if(!url){{$('msg').textContent='Pega primero un enlace.';return;}}
  $('msg').textContent='Encolando…';
  const r=await fetch('/api/download',{{method:'POST',headers:{{'Content-Type':'application/json'}},
    body:JSON.stringify({{url:url,quality:$('quality').value,audio:$('kind').value==='audio',title:url}})}});
  const j=await r.json();
  $('msg').textContent=j.error?('Error: '+j.error):'En cola. Se verá abajo el progreso.';
  if(!j.error)$('url').value=''; loadJobs();
}};
async function loadJobs(){{
  try{{
    const jobs=(await (await fetch('/api/jobs')).json()).slice(-30).reverse();
    const order=['youtube','rd-pelis','rd-series','spotify','podcast','rd-otra'];
    let html='';
    for(const kind of order){{
      const group=jobs.filter(j=>(j.kind||'youtube')===kind);
      if(!group.length)continue;
      html+='<h3>'+escapeHtml(group[0].kind_label||kind)+'</h3>'
        +'<p class="muted">📁 '+escapeHtml(group[0].folder||'')+'</p>'
        +group.map(j=>
        '<div class="job"><b>'+escapeHtml(j.title||j.url||'')+'</b><br><span class="muted">'
        +escapeHtml(j.status||'')+' '+(j.progress||0)+'%'
        +(j.total?(' · '+(j.done||0)+' de '+j.total):'')
        +(j.file?(' · 📁 '+escapeHtml(j.file)):'')
         +(j.error?(' · '+escapeHtml(j.error)):'')
        +(j.ytdlp_hint?('<br>⚠ '+escapeHtml(j.ytdlp_hint)):'')+'</span>'
        +'<div class="bar"><i style="width:'+(j.progress||0)+'%"></i></div></div>').join('');
    }}
    $('jobs').innerHTML=html||'<p class="muted">Ningún trabajo todavía.</p>';
  }}catch(e){{$('jobs').innerHTML='<p class="muted">No responde el descargador.</p>';}}
}}
function escapeHtml(s){{return String(s).replace(/[&<>"']/g,c=>({{'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}}[c]));}}
document.getElementById('f').onsubmit=async e=>{{e.preventDefault();
  const d=Object.fromEntries(new FormData(e.target));
  await fetch('/api/config',{{method:'POST',headers:{{'Content-Type':'application/json'}},body:JSON.stringify(d)}});
  location.reload();}};
loadJobs(); setInterval(loadJobs,3000);
async function loadSU(){{try{{const j=await (await fetch('/api/self-update')).json();
  $('suinfo').textContent=(j.deployed?'Versión instalada: '+j.deployed+'. ':'')+(j.requested?'Comprobando… (tarda 1-2 min; si se actualiza, la página se reinicia)':'Se actualiza solo al abrir la app en la tele (pasando los tests antes).');
  $('sulog').textContent=(j.log||[]).join('\\n');}}catch(e){{}}}}
$('subtn').onclick=async()=>{{await fetch('/api/self-update',{{method:'POST'}});loadSU();}};
loadSU(); setInterval(loadSU,10000);
let rdPending=null;
function humanBytes(n){{if(!n&&n!==0)return '?';const u=['B','KB','MB','GB','TB'];let i=0;while(n>=1024&&i<4){{n/=1024;i++;}}return n.toFixed(i?2:0)+' '+u[i];}}
async function loadRDStatus(){{
  try{{const r=await fetch('/api/rd/status');const j=await r.json();
    $('rdstatus').textContent=j.error?j.error:('👤 '+j.username+' · '+j.type+' · caduca '+j.expiration+(j.premium_days!=null?(' ('+j.premium_days+' días)'):''));}}
  catch(e){{$('rdstatus').textContent='No responde el descargador.';}}
  try{{const c=await (await fetch('/api/rd/config')).json();const f=document.getElementById('rdf');
    f.pelis.value=c.pelis||'';f.series.value=c.series||'';f.otra.value=c.otra||'';f.smb_user.value=c.smb_user||'';
    f.simultaneas.value=String(c.simultaneas||2);$('rdplex').checked=!!c.plex;$('rdident').checked=!!c.identificar;}}catch(e){{}}
}}
async function loadRDTorrents(){{
  $('rdmsg').textContent='Cargando torrents…';
  const q=encodeURIComponent($('rdq').value.trim());
  const r=await fetch('/api/rd/torrents?q='+q);const j=await r.json();
  if(j.error){{$('rdmsg').textContent=j.error;$('rdlist').innerHTML='';return;}}
  $('rdmsg').textContent=j.length+' torrents';
  $('rdlist').innerHTML=j.slice(0,100).map(t=>'<div class="job"><b>'+escapeHtml(t.filename)+'</b><br><span class="muted">'
    +humanBytes(t.bytes)+' · '+(t.status==='downloaded'?'listo':escapeHtml(t.status||''))+' · '+t.links+' enlaces</span>'
    +(t.status==='downloaded'?'<br><button class="sec" data-id="'+escapeHtml(t.id)+'" onclick="rdDownload(this.dataset.id)">⬇ Descargar</button>':'')
    +'</div>').join('')+(j.length>100?'<p class="muted">Se muestran 100; busca para afinar.</p>':'');
}}
async function rdDownload(tid,movie,skip){{
  const body={{torrent_id:tid,destination:$('rddest').value,plex:$('rdplex').checked,identificar:$('rdident').checked}};
  if(movie)body.movie=movie; if(skip)body.skip_identify=true;
  $('rdmsg').textContent='Encolando…';
  const r=await fetch('/api/rd/download',{{method:'POST',headers:{{'Content-Type':'application/json'}},body:JSON.stringify(body)}});
  const j=await r.json();
  if(r.status===409&&j.needs_choice){{
    rdPending=tid;
    $('rdchoice').innerHTML='<p><b>¿Qué película es?</b></p>'+j.candidates.slice(0,10).map((c,i)=>
      '<div class="job"><b>'+escapeHtml(c.title)+'</b> <span class="muted">'+(c.year||'')+' · '+escapeHtml(c.original_title||'')+'</span><br>'
      +'<button class="sec" onclick="rdChoose('+i+')">Usar esta</button></div>').join('')
      +'<button class="sec" onclick="rdDownload(rdPending,null,true)">Descargar sin identificar</button>';
    window.rdCandidates=j.candidates; $('rdmsg').textContent=j.error; return;
  }}
  $('rdchoice').innerHTML='';
  $('rdmsg').textContent=j.error?('Error: '+j.error):('En cola: '+j.jobs.length+' archivo(s)'+(j.movie?(' · '+j.movie.title+' ('+(j.movie.year||'')+')'):''));
  loadJobs();
}}
function rdChoose(i){{rdDownload(rdPending,window.rdCandidates[i],false);}}
document.getElementById('rdsearch').onclick=loadRDTorrents;
document.getElementById('rdf').onsubmit=async e=>{{e.preventDefault();
  const d=Object.fromEntries(new FormData(e.target));d.simultaneas=parseInt(d.simultaneas);
  await fetch('/api/rd/config',{{method:'POST',headers:{{'Content-Type':'application/json'}},body:JSON.stringify(d)}});
  $('rdmsg').textContent='Configuración guardada.';loadRDStatus();}};
loadRDStatus();
let spAlbums=[];
async function loadSPConfig(){{
  try{{const c=await (await fetch('/api/spotify/config')).json();
    document.getElementById('spf').dest.value=c.dest||'';}}catch(e){{}}
}}
document.getElementById('spsearch').onclick=async()=>{{
  const q=$('spq').value.trim(); if(!q)return;
  $('spmsg').textContent='Buscando artista… (puede tardar unos segundos)';
  const r=await fetch('/api/spotify/search?q='+encodeURIComponent(q));const j=await r.json();
  if(j.error){{$('spmsg').textContent=j.error;return;}}
  $('spmsg').textContent=j.length?'Elige el artista:':'Sin resultados';
  $('spartists').innerHTML=j.map(a=>'<div class="job"><button class="sec" data-id="'+escapeHtml(a.id)+'" data-name="'+escapeHtml(a.name)+'" onclick="spLoadAlbums(this.dataset.id,this.dataset.name)">'+escapeHtml(a.name)+'</button></div>').join('');
}};
async function spLoadAlbums(id,name){{
  $('spmsg').textContent='Leyendo discografía de '+name+'…';
  const r=await fetch('/api/spotify/artist/'+id+'/albums');const j=await r.json();
  if(j.error){{$('spmsg').textContent=j.error;return;}}
  spAlbums=j;
  $('spmsg').textContent=j.length+' álbumes (sin lanzamientos de menos de 3 pistas)';
  $('spalbums').innerHTML=j.map((a,i)=>'<div class="job"><label><input type="checkbox" class="spalb" value="'+i+'" style="width:auto"> <b>'+escapeHtml(a.name)+'</b> <span class="muted">'+(a.year||'')+' · '+(a.tracks!=null?a.tracks+' pistas':'')+'</span></label></div>').join('');
  $('spgo').style.display=j.length?'block':'none';
}}
document.getElementById('spgo').onclick=async()=>{{
  const sel=[...document.querySelectorAll('.spalb:checked')].map(c=>spAlbums[parseInt(c.value)]);
  if(!sel.length){{$('spmsg').textContent='Marca algún álbum.';return;}}
  const r=await fetch('/api/spotify/download',{{method:'POST',headers:{{'Content-Type':'application/json'}},body:JSON.stringify({{albums:sel}})}});
  const j=await r.json();
  $('spmsg').textContent=j.error?('Error: '+j.error):'En cola. Se verá en Trabajos.';
  loadJobs();
}};
document.getElementById('spf').onsubmit=async e=>{{e.preventDefault();
  const d=Object.fromEntries(new FormData(e.target));
  await fetch('/api/spotify/config',{{method:'POST',headers:{{'Content-Type':'application/json'}},body:JSON.stringify(d)}});
  $('spmsg').textContent='Configuración guardada.';}};
loadSPConfig();
async function loadReliability(){{
  try{{const s=await (await fetch('/api/ytdlp/status')).json();const y=s.yt_dlp||{{}};const sp=s.spotdl||{{}};
    $('ytdlp').innerHTML='<div class="job"><b>yt-dlp '+escapeHtml(y.installed||'?')+'</b> <span class="muted">'
    +(y.update_available?('· hay actualización a '+escapeHtml(y.latest||'')):'· al día según la última comprobación')
    +'<br>Última comprobación: '+escapeHtml(y.last_check||'todavía ninguna')
    +(y.last_update?('<br>Última actualización: '+escapeHtml(y.last_update)+(y.previous_version?(' (antes '+escapeHtml(y.previous_version)+')'):'')):'')
    +(y.message?('<br>'+escapeHtml(y.message)):'')
    +(y.pending_restart?'<br>⚠ Actualizado: reiniciará cuando no haya trabajos en marcha.':'')
    +'<br>spotDL '+escapeHtml(sp.installed||'?')+(sp.update_available?(' · hay '+escapeHtml(sp.latest||'')+' (no se actualiza solo: se revisa al reconstruir la imagen)'):' · al día según la última comprobación')
    +'</span><br><button class="sec" id="ytdlpcheck">Comprobar actualización ahora</button></div>';
    $('ytdlpcheck').onclick=async()=>{{ $('ytdlpcheck').textContent='Comprobando… (si actualiza, puede tardar)';
      try{{await fetch('/api/ytdlp/check',{{method:'POST',headers:{{'Content-Type':'application/json'}},body:'{{}}'}});}}catch(e){{}}
      loadReliability(); }};
  }}catch(e){{$('ytdlp').innerHTML='<p class="muted">No responde el descargador.</p>';}}
  try{{const d=await (await fetch('/api/client-log?limit=20')).json();const rows=d.entries||[];
    $('clientlog').innerHTML=rows.length?rows.map(e=>'<div class="job"><b>'+escapeHtml(e.level||'error')+'</b> <span class="muted">'
      +escapeHtml(e.received_at||e.ts||'')+' · '+escapeHtml(e.tab||'sin pestaña')
      +(e.app_version?(' · app '+escapeHtml(e.app_version)):'')+'</span><br>'+escapeHtml(e.message||'')+'</div>').join('')
      :'<p class="muted">Sin errores registrados de la app.</p>';
  }}catch(e){{$('clientlog').innerHTML='<p class="muted">No se pudo leer el registro.</p>';}}
}}
loadReliability(); setInterval(loadReliability,60000);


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
                        'error': 'Falta configurar el disco: abre http://192.168.8.165:8090 y mete usuario y contraseña del disco del router.'})
    base = detect_base(conf)
    if not base:
        return jsonify({'configured': True, 'base': None,
                        'error': 'No se encuentra la carpeta Videos/Youtube en el disco. Revisa credenciales y ruta.'})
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
NO_DISK = 'Falta configurar el disco: abre http://192.168.8.165:8090 y mete usuario y contraseña del disco del router.'

def _disk_or_error():
    conf = load_conf()
    if not conf.get('user'):
        return None, None, (jsonify({'configured': False, 'error': NO_DISK}), 400)
    base = detect_base(conf)
    if not base:
        return None, None, (jsonify({'configured': True, 'base': None,
            'error': 'No se encuentra la carpeta Videos/Youtube en el disco. Revisa credenciales y ruta en http://192.168.8.165:8090'}), 400)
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
        if size and not disk_has_room(d, size * 2.2):
            raise RuntimeError(
                f'Sin espacio en la caché del servicio para convertir este vídeo '
                f'({free // 1024**2} MB libres, hacen falta ~{int(size * 2.2) // 1024**2} MB).')
        with dav_request('GET', _dav_url(base, rel), conf) as upstream, open(src, 'wb') as fh:
            while True:
                chunk = upstream.read(1048576)
                if not chunk: break
                fh.write(chunk)
        got = os.path.getsize(src)
        if size and got != size:
            raise RuntimeError(f'Descarga del disco incompleta ({got} de {size} bytes).')
        ok, err = _ffmpeg_remux(src, part)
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

def _health_router():
    t0 = time.time()
    conf = load_conf()
    if not conf.get('user'):
        return {'ok': False, 'configured': False, 'latency_ms': 0,
                'error': 'Disco del router sin configurar en la página del servicio.'}
    bases = [conf['base']] if conf.get('base') else [
        'http://192.168.8.1:6008/disk1_part1/Videos/Youtube/',
        'http://192.168.8.1:6008/disk2_part1/Videos/Youtube/']
    last = None
    for base in bases:
        try:
            req = urllib.request.Request(
                base, method='PROPFIND',
                data=(b'<?xml version="1.0"?><propfind xmlns="DAV:"><prop>'
                      b'<quota-available-bytes/><quota-used-bytes/>'
                      b'</prop></propfind>'),
                headers={'Depth': '0', 'Content-Type': 'application/xml',
                         'Authorization': 'Basic ' + base64.b64encode(
                             f"{conf['user']}:{conf.get('password','')}".encode()).decode()})
            with urllib.request.urlopen(req, timeout=4) as r:
                xml = r.read().decode('utf-8', 'ignore')
            out = {'ok': True, 'configured': True, 'base': base,
                   'latency_ms': int((time.time() - t0) * 1000), 'error': None,
                   'free_bytes': None, 'used_bytes': None}
            free = re.search(r'quota-available-bytes[^>]*>(\d+)<', xml, re.I)
            used = re.search(r'quota-used-bytes[^>]*>(\d+)<', xml, re.I)
            if free: out['free_bytes'] = int(free.group(1))
            if used: out['used_bytes'] = int(used.group(1))
            return out
        except Exception as ex:
            last = ex
    return {'ok': False, 'configured': True, 'base': bases[0],
            'latency_ms': int((time.time() - t0) * 1000),
            'error': f'WebDAV no responde: {type(last).__name__}: {last}'[:200]}

def _health_media_pc():
    host = os.environ.get('MEDIA_PC_HOST', '192.168.8.113')
    ok, ms, err = _tcp_ok(host, 445, timeout=3)
    out = {'ok': ok, 'host': host, 'port': 445, 'latency_ms': ms,
           'smb_checked': False, 'error': err}
    if not ok:
        out['error'] = f'Puerto SMB 445 no alcanzable: {err}'
        return out
    rd = rd_conf()
    if rd.get('smb_user'):
        out['smb_checked'] = True
        try:
            r = rd_smb_cmd(f'//{host}/Pelis', rd, 'ls', timeout=8)
            text = (r.stdout or '') + (r.stderr or '')
            if r.returncode != 0 or 'NT_STATUS' in text:
                out['ok'] = False
                out['error'] = 'SMB responde pero el acceso a Pelis falló (credenciales o share).'
        except Exception as ex:
            out['ok'] = False
            out['error'] = f'SMB falló: {type(ex).__name__}'[:200]
    else:
        out['note'] = 'Solo TCP 445: sin credenciales SMB guardadas no se prueba el acceso.'
    return out

def _health_atvloadly():
    t0 = time.time()
    url = os.environ.get('ATVLOADLY_URL', 'http://192.168.8.165:5533') + '/api/apps'
    out = {'ok': False, 'latency_ms': None, 'signing_expires_at': None,
           'days_remaining': None, 'error': None}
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
    if app_item is None:
        out['error'] = 'atvloadly responde pero no lista «Música y Radio».'
        return out
    exp = app_item.get('expiration_date') or app_item.get('expires_at')
    out['signing_expires_at'] = exp or None
    if exp:
        try:
            dt = datetime.fromisoformat(str(exp).replace('Z', '+00:00'))
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=timezone.utc)
            out['days_remaining'] = round(
                (dt - datetime.now(timezone.utc)).total_seconds() / 86400, 1)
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
    for th in threads:
        th.join(timeout=12)
    for name in ('router_disk', 'media_pc', 'atvloadly'):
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
               'spotdl_version': _installed_version('spotdl')}
    all_ok = all(checks[n].get('ok') for n in checks)
    return jsonify({
        'ok': all_ok,
        'status': 'ok' if all_ok else 'degraded',
        'checked_at': datetime.now(timezone.utc).isoformat().replace('+00:00', 'Z'),
        'duration_ms': int((time.time() - t0) * 1000),
        'signing_expires_at': checks['atvloadly'].get('signing_expires_at'),
        'components': {'service': service, **checks},
    })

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
PLAY_CACHE_MAX = int(os.environ.get('PLAY_CACHE_MAX_BYTES', str(3*1024**3)))
VID_RE = re.compile(r'^[A-Za-z0-9_-]{6,20}$')

def _play_file(vid):
    return os.path.join(CACHE, vid + '.mp4')

def _play_status(vid):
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
    try:
        files = []
        total = 0
        now = time.time()
        for name in os.listdir(CACHE):
            fp = os.path.join(CACHE, name)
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
            vid = os.path.splitext(os.path.basename(fp))[0]
            if PLAY_STATE.get(vid, {}).get('status') == 'preparing': continue
            try:
                os.remove(fp); total -= sz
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
                           'para no llenarlo (mira la caché en dockge)')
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

def prepare_play(vid):
    """Prepara (descarga a caché H.264/AAC) un vídeo para streaming.
    Idempotente: si ya está listo o preparándose no duplica trabajo."""
    if not VID_RE.match(vid or ''):
        return {'id': vid, 'status': 'error', 'error': 'id no válido'}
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
        PLAY_STATE[vid] = {'status': 'preparing', 'progress': 0,
                           'started_at': time.time()}
    def hook(d):
        if d.get('status') == 'downloading':
            total = d.get('total_bytes') or d.get('total_bytes_estimate') or 0
            done = d.get('downloaded_bytes') or 0
            if total:
                PLAY_STATE[vid]['progress'] = min(99, int(done * 100 / total))
        elif d.get('status') == 'finished':
            PLAY_STATE[vid]['progress'] = 99
    def dl():
        started = PLAY_STATE[vid]['started_at']
        try:
            # tv_embedded extrae en ~4 s con H.264 hasta 1080p; el
            # cliente por defecto tarda ~18 s. Si falla, reserva normal.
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
                    with yt_dlp.YoutubeDL(opts) as y:
                        y.extract_info(f'https://www.youtube.com/watch?v={vid}',
                                       download=True)
                    last = None
                    break
                except Exception as ex:
                    last = ex
            if last is not None:
                raise last
            if not (os.path.exists(_play_file(vid)) and os.path.getsize(_play_file(vid)) > 100000):
                raise RuntimeError('la preparación no dejó archivo reproducible')
            PLAY_STATE[vid].update(status='ready', progress=100,
                                   prepare_seconds=round(time.time() - started, 1))
            _evict_play_cache(keep=_play_file(vid))
        except Exception as ex:
            PLAY_STATE[vid].update(status='error', error=str(ex)[:200],
                                   prepare_seconds=round(time.time() - started, 1))
        finally:
            _evict_play_cache(keep=_play_file(vid))
    threading.Thread(target=dl, daemon=True).start()
    return _play_status(vid)

@app.route('/api/play/prepare', methods=['POST'])
def play_prepare():
    body = request.get_json(silent=True) or {}
    ids = body.get('ids') or ([body['id']] if body.get('id') else [])
    if not isinstance(ids, list) or not ids:
        return jsonify({'error': 'Falta ids: [id, ...]'}), 400
    items = [prepare_play(str(v)) for v in ids[:10]]
    code = 200 if all(i['status'] == 'ready' for i in items) else 202
    return jsonify({'items': items}), code

@app.route('/api/play/<vid>/status')
def play_status(vid):
    if not VID_RE.match(vid or ''):
        return jsonify({'error': 'id no válido'}), 400
    return jsonify(_play_status(vid))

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
            with yt_dlp.YoutubeDL(ydl_opts({'extract_flat': True,
                                            'playlistend': limit * 4})) as y:
                entries = list((y.extract_info(url, download=False) or {})
                               .get('entries') or [])
        except Exception:
            entries = []
        if len(entries) < limit:
            with yt_dlp.YoutubeDL(ydl_opts({'extract_flat': True})) as y:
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
        with yt_dlp.YoutubeDL(opts) as y:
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

@app.route('/api/youtube/subtitles/<vid>')
def api_youtube_subtitles(vid):
    lang = re.sub(r'[^a-z]', '', (request.args.get('lang') or 'es').lower())[:3] or 'es'
    try:
        opts = {'quiet': True, 'no_warnings': True, 'skip_download': True,
                'writesubtitles': True, 'writeautomaticsub': True,
                'subtitleslangs': [lang], 'subtitlesformat': 'srt',
                'outtmpl': f'/tmp/ytsub-{vid}.%(ext)s'}
        with yt_dlp.YoutubeDL(opts) as y:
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
        job.update(status='error', error='Falta configurar el disco: abre http://192.168.8.165:8090 y mete usuario y contraseña del disco del router.')
        return
    base = detect_base(conf)
    if not base:
        job.update(status='error', error='No se encuentra la carpeta de vídeos en el disco. Revisa credenciales y ruta en http://192.168.8.165:8090')
        return
    # Musica/Podcasts junto a Musica/YouTube
    music = conf.get('music_base') or base.replace('Videos/Youtube', 'Musica/YouTube')
    if not music.endswith('/'):
        music += '/'
    pod_base = music.replace('Musica/YouTube/', 'Musica/Podcasts/')
    if 'Musica/Podcasts' not in pod_base:
        pod_base = base.replace('Videos/Youtube/', 'Musica/Podcasts/')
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
                   file=f'Musica/Podcasts/{channel}/{name}')
    except Exception as ex:
        job.update(status='error', error=str(ex)[:300])
    finally:
        shutil.rmtree(f'/tmp/pod-{job_id}', ignore_errors=True)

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

# --- Real-Debrid: descargador como el programa de PC de Eduardo ---
import difflib, shutil, string
from xml.sax.saxutils import escape as _xml_escape

RD_API = 'https://api.real-debrid.com/rest/1.0'
RD_UA = 'RDDownloader/1.0'
RD_NO_TOKEN = 'Falta el token de Real-Debrid: mételo en http://192.168.8.165:8090 (sección Real-Debrid).'
RD_VIDEO_EXT = ('.mkv', '.mp4', '.avi', '.m4v', '.mov', '.wmv', '.ts', '.iso')
RD_SUB_EXT = ('.srt', '.ass', '.ssa', '.sub', '.idx', '.vtt')
RD_MEDIA_EXT = RD_VIDEO_EXT + RD_SUB_EXT
RD_LANGS = {'es','spa','esp','en','eng','fr','fre','fra','it','ita','de','ger','deu','pt','por','ca','cat','lat','ja','jpn'}
RD_JUNK_RE = re.compile(r'(?i)(?<![a-z0-9])(?:2160p|1080[pi]|720p|576p|480p|4k|uhd|hdr(?:10)?|bluray|blu-ray|bdrip|brrip|bdremux|remux|web-?dl|web-?rip|webrip|hdtv|hdrip|dvdrip|dvdscr|xvid|divx|x264|x265|h\.?26[45]|hevc|aac|ac3|eac3|dts(?:-hd)?|truehd|ddp?5|atmos|10bit|proper|repack|unrated|remastered|castellano|spanish|español|latino|vose|microhd|screener|amzn|dsnp|hmax|atvp|temporada)(?![a-z0-9])')
RD_EP_SE_RE = re.compile(r'(?i)(?<![a-z0-9])S(\d{1,2})[ ._-]?E(\d{1,3})(?:-?E(\d{1,3})|-(\d{1,3})(?!\d))?(?!\d)')
RD_EP_X_RE = re.compile(r'(?i)(?<![a-z0-9])(\d{1,2})x(\d{2,3})(?!\d)')
RD_EP_CAP_RE = re.compile(r'(?i)(?<![a-z])Cap[ií]?(?:tulo)?\.?\s*(\d{3,4})(?:[_-](\d{3,4}))?')
RD_SEASON_RE = re.compile(r'(?i)(?<![a-z0-9])(?:S\d{1,2}(?![a-z0-9])|(?:season|temporada)\s*\d{1,2}(?!\d))')
RD_YEAR_RE = re.compile(r'(?<!\d)(19[2-9]\d|20[0-3]\d)(?!\d)')
RD_JUNK_EXT = ('.nfo', '.txt', '.url', '.jpg', '.jpeg', '.png', '.exe', '.html', '.htm', '.lnk', '.sfv', '.md5')
RD_CLAIMED = set()
RD_CLAIM_LOCK = threading.Lock()
RD_TMP = os.path.join(DATA, 'rdtmp')

def rd_conf():
    c = load_conf()
    return {
        'token': c.get('rd_token', ''), 'tmdb_key': c.get('tmdb_key', ''),
        'pelis': c.get('rd_pelis') or '//192.168.8.113/Pelis',
        'series': c.get('rd_series') or '//192.168.8.113/Series',
        'otra': c.get('rd_otra', ''),
        'smb_user': c.get('rd_smb_user', ''), 'smb_password': c.get('rd_smb_password', ''),
        'simultaneas': max(1, min(6, int(c.get('rd_simultaneas') or 2))),
        'plex': c.get('rd_plex', True) is not False,
        'identificar': c.get('rd_identificar', True) is not False,
        'subcarpeta': bool(c.get('rd_subcarpeta')),
    }

def rd_safe_name(name):
    name = re.sub(r'[<>:"/\\|?*\x00-\x1f]', '_', name or '').strip().rstrip('.')
    return name or 'archivo'

def rd_folder_name(torrent_name):
    base = torrent_name or ''
    if base.lower().endswith(RD_VIDEO_EXT):
        base = os.path.splitext(base)[0]
    return rd_safe_name(base)

def rd_parse_release(name):
    s = re.sub(r'(?i)www\.[^\s\[\]()]+', ' ', name or '')
    s = re.sub(r'^\s*(?:\[[^\]]*\]\s*)+', '', s)
    s = re.sub(r'[._]', ' ', s) if ' ' not in s.strip() else s.replace('_', ' ')
    season, eps, cuts = None, [], [len(s)]
    m = RD_EP_SE_RE.search(s)
    if m:
        season, first = int(m.group(1)), int(m.group(2))
        last = m.group(3) or m.group(4)
        eps = [first] + ([int(last)] if last and int(last) > first else [])
    else:
        m = RD_EP_X_RE.search(s)
        if m:
            season, eps = int(m.group(1)), [int(m.group(2))]
        else:
            m = RD_EP_CAP_RE.search(s)
            if m:
                n = int(m.group(1)); season, eps = n // 100, [n % 100]
                if m.group(2) and int(m.group(2)) % 100 > n % 100:
                    eps.append(int(m.group(2)) % 100)
    if m: cuts.append(m.start())
    sm = RD_SEASON_RE.search(s)
    if sm: cuts.append(sm.start())
    j = RD_JUNK_RE.search(s)
    if j: cuts.append(j.start())
    if '[' in s: cuts.append(s.index('['))
    cut = min(cuts); year = None
    for y in RD_YEAR_RE.finditer(s):
        if 0 < y.start() <= cut:
            year = int(y.group(1)); ycut = y.start()
    if year: cut = min(cut, ycut)
    title = re.sub(r'\s+', ' ', s[:cut])
    title = re.sub(r'[\s\-–(\[{.,]+$', '', title).strip(' -.')
    if title and (title.islower() or title.isupper()):
        title = string.capwords(title)
    return {'title': title, 'year': year, 'season': season, 'eps': eps}

def rd_plex_target(kind, filename, torrent_name='', override='', movie=None):
    """(carpeta_relativa, nombre) según convención Plex, o None."""
    stem, ext = os.path.splitext(filename); ext = ext.lower()
    if kind not in ('pelis', 'series') or ext not in RD_MEDIA_EXT or 'sample' in stem.lower():
        return None
    lang = ''
    if ext in RD_SUB_EXT:
        m = re.search(r'(?i)[ .]([a-z]{2,3})((?:[ .]forced)?)$', stem)
        if m and m.group(1).lower() in RD_LANGS:
            lang = '.' + m.group(1).lower() + ('.forced' if m.group(2) else '')
    if kind == 'pelis' and movie:
        full = rd_safe_name(f"{movie['title']} ({movie['year']})" if movie.get('year') else movie['title'])
        folder = f"{full} {{{movie['source']}-{movie['id']}}}"
        return folder, f'{full}{lang}{ext}'
    f = rd_parse_release(stem); t = rd_parse_release(torrent_name)
    o = rd_parse_release(override) if override.strip() else None
    if o and not o['title']: o = None
    title = (o and o['title']) or f['title'] or t['title']
    year = (o and o['year']) or f['year'] or (t['year'] if not o or o['title'] == t['title'] else None)
    if not title: return None
    full = rd_safe_name(f'{title} ({year})' if year else title)
    if kind == 'series':
        if f['season'] is None: return None
        e = f['eps']
        ep = f"S{f['season']:02d}E{e[0]:02d}" + (f'-E{e[-1]:02d}' if len(e) > 1 else '')
        return f"{full}/Season {f['season']:02d}", f'{full} - {ep}{lang}{ext}'
    return full, f'{full}{lang}{ext}'

class RDError(Exception): pass

def rd_http_get(url, headers=None, timeout=20):
    req = urllib.request.Request(url, headers={'User-Agent': RD_UA, **(headers or {})})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()

def rd_norm(s):
    s = unicodedata.normalize('NFKD', s or '')
    s = ''.join(c for c in s if not unicodedata.combining(c)).lower()
    s = re.sub(r'^(the|el|la|los|las|le|les|il|der|die|das)\s+', '', s)
    return re.sub(r'[^a-z0-9]+', '', s.replace('&', 'and'))

class RDMovieDB:
    TMDB_API = 'https://api.themoviedb.org/3'
    TMDB_IMG = 'https://image.tmdb.org/t/p/'
    def __init__(self, tmdb_key=''):
        self.key = (tmdb_key or '').strip()
    @property
    def source(self): return 'tmdb' if self.key else 'imdb'
    def _tmdb(self, path, **params):
        params.setdefault('language', 'es-ES')
        headers = {'accept': 'application/json'}
        if self.key.startswith('eyJ'):
            headers['Authorization'] = 'Bearer ' + self.key
        else:
            params['api_key'] = self.key
        try:
            return json.loads(rd_http_get(f"{self.TMDB_API}{path}?{urllib.parse.urlencode(params)}", headers))
        except urllib.error.HTTPError as e:
            raise RDError('La clave de TMDB no es válida' if e.code == 401 else f'TMDB {e.code}')
        except urllib.error.URLError as e:
            raise RDError(f'TMDB: {e.reason}')
    def search(self, title, year=None):
        if not title.strip(): return []
        if self.key:
            res = self._tmdb('/search/movie', query=title, include_adult='false').get('results', [])
            if year and not any(str(year) == (r.get('release_date') or '')[:4] for r in res):
                res += self._tmdb('/search/movie', query=title, year=year).get('results', [])
            out, seen = [], set()
            for r in res:
                if r['id'] in seen: continue
                seen.add(r['id'])
                y = (r.get('release_date') or '')[:4]
                out.append({'source': 'tmdb', 'id': str(r['id']), 'title': r.get('title') or '',
                            'original_title': r.get('original_title') or '',
                            'year': int(y) if y.isdigit() else None,
                            'overview': r.get('overview') or '',
                            'poster': r.get('poster_path') and self.TMDB_IMG + 'w500' + r['poster_path'],
                            'popularity': r.get('popularity') or 0})
            return out
        q = urllib.parse.quote(re.sub(r'\s+', ' ', re.sub(r'[^\w\s]', ' ', title.lower(), flags=re.U).strip()))
        first = (unicodedata.normalize('NFKD', title.strip().lower()) or 'x')[0]
        first = first if first.isalnum() and first.isascii() else 'x'
        try:
            data = json.loads(rd_http_get(f'https://v3.sg.media-imdb.com/suggestion/{first}/{q}.json'))
        except Exception as e:
            raise RDError(f'IMDb: {e}')
        out = []
        for r in data.get('d', []):
            if r.get('qid') not in ('movie', 'tvMovie', 'video') or not str(r.get('id', '')).startswith('tt'):
                continue
            out.append({'source': 'imdb', 'id': r['id'], 'title': r.get('l', ''), 'original_title': '',
                        'year': r.get('y'), 'overview': 'Reparto: ' + r.get('s', ''), 'actors': r.get('s', ''),
                        'poster': (r.get('i') or {}).get('imageUrl'), 'popularity': 0})
        return out
    def details(self, m):
        m = dict(m)
        if m['source'] == 'tmdb' and self.key:
            d = self._tmdb(f"/movie/{m['id']}", append_to_response='credits,external_ids')
            crew = d.get('credits', {}).get('crew', [])
            m.update({'title': d.get('title') or m['title'], 'original_title': d.get('original_title') or '',
                      'overview': d.get('overview') or '', 'tagline': d.get('tagline') or '',
                      'genres': [g['name'] for g in d.get('genres', [])],
                      'director': ', '.join(c['name'] for c in crew if c.get('job') == 'Director'),
                      'actors': ', '.join(c['name'] for c in d.get('credits', {}).get('cast', [])[:8]),
                      'studio': ', '.join(c['name'] for c in d.get('production_companies', [])[:2]),
                      'date': d.get('release_date') or '',
                      'imdb': (d.get('external_ids') or {}).get('imdb_id') or d.get('imdb_id') or '',
                      'poster': d.get('poster_path') and self.TMDB_IMG + 'original' + d['poster_path'],
                      'fanart': d.get('backdrop_path') and self.TMDB_IMG + 'original' + d['backdrop_path']})
        elif m['source'] == 'imdb':
            m['imdb'] = m['id']; m['overview'] = ''
        return m

def rd_auto_pick(cands, title, year):
    nt = rd_norm(title)
    if not nt: return None
    def sim(c):
        return max(difflib.SequenceMatcher(None, nt, rd_norm(c['title'])).ratio(),
                   difflib.SequenceMatcher(None, nt, rd_norm(c.get('original_title'))).ratio() if c.get('original_title') else 0)
    good = [c for c in cands if sim(c) >= 0.9]
    if year:
        exact = [c for c in good if c.get('year') == year]
        if len(exact) == 1: return exact[0]
        near = [c for c in good if c.get('year') and abs(c['year'] - year) <= 1]
        return near[0] if len(near) == 1 else None
    return good[0] if len(good) == 1 else None

class RDClient:
    def __init__(self, token): self.token = token.strip()
    def _req(self, method, path, data=None, params=None):
        url = RD_API + path
        if params: url += '?' + urllib.parse.urlencode(params)
        body = urllib.parse.urlencode(data).encode() if data is not None else None
        req = urllib.request.Request(url, data=body, method=method,
                                     headers={'Authorization': 'Bearer ' + self.token, 'User-Agent': RD_UA})
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                raw = r.read()
                return json.loads(raw) if raw else None
        except urllib.error.HTTPError as e:
            try: msg = json.loads(e.read()).get('error', e.reason)
            except Exception: msg = e.reason
            if e.code == 401: msg = 'Token incorrecto o caducado'
            raise RDError(f'{e.code}: {msg}')
        except urllib.error.URLError as e:
            raise RDError(f'Error de conexión: {e.reason}')
    def user(self): return self._req('GET', '/user')
    def torrents(self):
        out, page = [], 1
        while True:
            chunk = self._req('GET', '/torrents', params={'page': page, 'limit': 100}) or []
            out += chunk
            if len(chunk) < 100: return out
            page += 1
    def torrent_info(self, tid): return self._req('GET', '/torrents/info/' + urllib.parse.quote(str(tid), safe=''))
    def unrestrict(self, link): return self._req('POST', '/unrestrict/link', data={'link': link})

# --- SMB genérico para Pelis/Series (192.168.8.113) ---
def rd_parse_smb(dest):
    m = re.match(r'^(?://|\\\\)([^/\\]+)[/\\]([^/\\]+)(?:[/\\](.*))?$', (dest or '').strip())
    if not m: return None
    sub = (m.group(3) or '').replace('\\', '/').strip('/')
    return m.group(1), m.group(2), sub

def rd_smb_cmd(dest, conf, cmd, timeout=3600):
    parsed = rd_parse_smb(dest)
    if not parsed: raise RDError(f'Destino SMB no válido: {dest}')
    host, share, _sub = parsed
    cred = None
    args = ['smbclient', f'//{host}/{share}']
    if conf.get('smb_user'):
        fd, cred = tempfile.mkstemp(); os.chmod(cred, 0o600)
        with os.fdopen(fd, 'w') as f:
            f.write(f"username={conf['smb_user']}\npassword={conf.get('smb_password','')}\n")
        args += ['-A', cred]
    else:
        args += ['-N']
    try:
        r = subprocess.run(args + ['-c', cmd], capture_output=True, text=True, timeout=timeout)
    finally:
        if cred: os.unlink(cred)
    return r

def rd_smb_check(r, what):
    out = (r.stdout or '') + (r.stderr or '')
    if r.returncode != 0 or 'NT_STATUS' in out:
        if 'LOGON_FAILURE' in out or 'ACCESS_DENIED' in out:
            raise RDError('SMB: acceso denegado. Mete usuario y contraseña de 192.168.8.113 en http://192.168.8.165:8090 (sección Real-Debrid).')
        raise RDError(f'SMB {what}: {out.strip()[-200:]}')
    return out

def rd_dest_rel(dest, rel):
    _h, _s, sub = rd_parse_smb(dest)
    return '/'.join(x for x in [sub, rel] if x)

def rd_smb_mkdir_p(dest, conf, rel_dir):
    full = rd_dest_rel(dest, rel_dir)
    if not full: return
    cur = ''
    for seg in full.split('/'):
        cur = f'{cur}/{seg}' if cur else seg
        r = rd_smb_cmd(dest, conf, f'mkdir "{cur}"', timeout=120)
        out = (r.stdout or '') + (r.stderr or '')
        if 'OBJECT_NAME_COLLISION' in out: continue
        rd_smb_check(r, f'mkdir {cur}')

def rd_smb_size(dest, conf, rel):
    full = rd_dest_rel(dest, rel)
    r = rd_smb_cmd(dest, conf, f'ls "{full}"', timeout=120)
    out = (r.stdout or '') + (r.stderr or '')
    if 'NT_STATUS' in out: return None
    # línea:  nombre   A   123456  fecha
    for line in out.splitlines():
        m = re.search(r'\s(\d{2,})\s+\w{3}\s+\w{3}\s+\d', line)
        if m: return int(m.group(1))
    return None

def rd_smb_put(dest, conf, local, rel):
    full = rd_dest_rel(dest, rel)
    parent = posixpath.dirname(full)
    if parent: rd_smb_mkdir_p(dest, conf, posixpath.dirname(rel))
    r = rd_smb_cmd(dest, conf, f'put "{local}" "{full}"')
    rd_smb_check(r, f'put {full}')

def rd_write_metadata(job, db, local_path, dest, conf, rel_dir):
    m = db.details(job['movie'])
    done = []
    tmpdir = os.path.dirname(local_path)
    poster_local = None
    for key, fname in (('poster', 'poster.jpg'), ('fanart', 'fanart.jpg')):
        if m.get(key):
            try:
                data = rd_http_get(m[key], timeout=60)
                lp = os.path.join(tmpdir, fname)
                with open(lp, 'wb') as f: f.write(data)
                if fname == 'poster.jpg': poster_local = lp
                if rd_parse_smb(dest):
                    if rd_smb_size(dest, conf, f'{rel_dir}/{fname}') is None:
                        rd_smb_put(dest, conf, lp, f'{rel_dir}/{fname}')
                else:
                    target = os.path.join(dest, rel_dir, fname)
                    if not os.path.exists(target): shutil.copyfile(lp, target)
                done.append(fname.split('.')[0])
            except Exception:
                pass
    year = str(m.get('year') or '')
    tags = {'TITLE': m['title'], 'ORIGINAL_TITLE': m.get('original_title', ''),
            'DATE_RELEASED': m.get('date') or year, 'GENRE': ', '.join(m.get('genres', [])),
            'DIRECTOR': m.get('director', ''), 'ACTOR': m.get('actors', ''),
            'PRODUCTION_STUDIO': m.get('studio', ''), 'SUMMARY': m.get('overview', ''),
            'DESCRIPTION': m.get('tagline', ''), 'IMDB': m.get('imdb', ''),
            'TMDB': f"movie/{m['id']}" if m['source'] == 'tmdb' else ''}
    tags = {k: v for k, v in tags.items() if v}
    ext = os.path.splitext(local_path)[1].lower()
    full_title = f"{m['title']} ({year})" if year else m['title']
    mkvpropedit = shutil.which('mkvpropedit'); ffmpeg = shutil.which('ffmpeg')
    if ext == '.mkv' and mkvpropedit:
        xml = ['<?xml version="1.0" encoding="UTF-8"?>', '<Tags><Tag><Targets><TargetTypeValue>50</TargetTypeValue></Targets>']
        for k, v in tags.items():
            xml.append(f'<Simple><Name>{k}</Name><String>{_xml_escape(v)}</String></Simple>')
        xml.append('</Tag></Tags>')
        tmp = os.path.join(tmpdir, 'rdtags.xml')
        with open(tmp, 'w', encoding='utf-8') as f: f.write('\n'.join(xml))
        cmd = [mkvpropedit, local_path, '--edit', 'info', '--set', f'title={full_title}', '--tags', f'global:{tmp}']
        if poster_local and os.path.exists(poster_local):
            cmd += ['--attachment-name', 'cover.jpg', '--attachment-mime-type', 'image/jpeg', '--add-attachment', poster_local]
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=1800)
        if r.returncode not in (0, 1):
            raise RDError('mkvpropedit: ' + ((r.stdout or r.stderr).strip().splitlines() or ['error'])[-1])
        done.append('etiquetas')
    elif ext in ('.mp4', '.m4v', '.mov') and ffmpeg:
        out = local_path + '.tmp' + ext
        meta = {'title': full_title, 'date': tags.get('DATE_RELEASED', ''), 'genre': tags.get('GENRE', ''),
                'description': tags.get('SUMMARY', ''), 'synopsis': tags.get('SUMMARY', ''),
                'artist': tags.get('DIRECTOR', ''), 'comment': tags.get('IMDB', '')}
        cmd = [ffmpeg, '-y', '-v', 'error', '-i', local_path, '-map', '0', '-c', 'copy']
        for k, v in meta.items():
            if v: cmd += ['-metadata', f'{k}={v}']
        r = subprocess.run(cmd + [out], capture_output=True, text=True, timeout=1800)
        if r.returncode != 0:
            if os.path.exists(out): os.remove(out)
            raise RDError('ffmpeg: ' + r.stderr.strip()[-200:])
        os.replace(out, local_path)
        done.append('etiquetas')
    return done

def rd_download_file(url, part, job):
    start = os.path.getsize(part) if os.path.exists(part) else 0
    if job.get('size') and start >= job['size']:
        job['done_bytes'] = start; return
    headers = {'User-Agent': RD_UA}
    if start: headers['Range'] = f'bytes={start}-'
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=60) as r:
        if start and r.status != 206: start = 0
        if not job.get('size'):
            cl = r.headers.get('Content-Length')
            if cl: job['size'] = int(cl) + start
        job['done_bytes'] = start
        job['status'] = 'descargando' if not start else 'reanudando'
        t0, b0 = time.time(), job['done_bytes']
        with open(part, 'ab' if start else 'wb') as f:
            while True:
                buf = r.read(1024 * 1024)
                if not buf: break
                f.write(buf); job['done_bytes'] += len(buf)
                if job.get('size'):
                    job['progress'] = int(job['done_bytes'] * 100 / job['size'])
                now = time.time()
                if now - t0 >= 1:
                    job['speed'] = int((job['done_bytes'] - b0) / (now - t0))
                    if job['speed'] and job.get('size'):
                        job['eta'] = int((job['size'] - job['done_bytes']) / job['speed'])
                    t0, b0 = now, job['done_bytes']
    if job.get('size') and job['done_bytes'] < job['size']:
        raise ConnectionError('Descarga incompleta')

def rd_run_job(job_id):
    job = JOBS[job_id]
    conf = rd_conf()
    # Respetar descargas simultáneas configuradas
    while True:
        active = sum(1 for j in JOBS.values()
                      if j.get('type') == 'realdebrid' and j.get('status') in ('descargando', 'reanudando', 'subiendo', 'generando enlace', 'metadatos')
                      and j['id'] != job_id)
        if active < conf['simultaneas']: break
        job['status'] = 'en cola'
        time.sleep(3)
    try:
        if not conf['token']:
            job.update(status='error', error=RD_NO_TOKEN); return
        rd = RDClient(conf['token'])
        job['status'] = 'generando enlace'
        info = rd.unrestrict(job['link'])
        url = info['download']
        original = rd_safe_name(info.get('filename') or job['title'])
        job['title'] = original
        job['size'] = info.get('filesize') or None
        kind = job['destination']
        dest = conf[kind] if kind in ('pelis', 'series', 'otra') else ''
        if not dest:
            job.update(status='error', error='Destino «Otra» sin configurar en http://192.168.8.165:8090'); return
        rel_dir, name = '', original
        if job.get('subcarpeta') and job.get('torrent_name'):
            rel_dir = rd_folder_name(job['torrent_name'])
        renamed = False
        if job.get('plex', True):
            target = rd_plex_target(kind, original, job.get('torrent_name', ''),
                                    job.get('override', ''), job.get('movie'))
            if target:
                key = f"{kind}/{target[0]}/{target[1]}".lower()
                with RD_CLAIM_LOCK:
                    if key in RD_CLAIMED:
                        target = None
                    else:
                        RD_CLAIMED.add(key)
            if target:
                rel_dir, name = target; renamed = name != original
            elif kind in ('pelis', 'series'):
                stem, ext = os.path.splitext(original)
                if ext.lower() in RD_JUNK_EXT or 'sample' in stem.lower():
                    job.update(status='hecho', progress=100, note='Omitido (no es vídeo)'); return
        rel = f'{rel_dir}/{name}' if rel_dir else name
        job['file'] = rel
        # ¿Ya existe con el mismo tamaño?
        try:
            if rd_parse_smb(dest):
                existing = rd_smb_size(dest, conf, rel)
            else:
                lp = os.path.join(dest, rel)
                existing = os.path.getsize(lp) if os.path.exists(lp) else None
        except RDError:
            raise
        except Exception:
            existing = None
        if existing is not None and (job['size'] is None or existing == job['size']):
            job.update(status='ya existe', progress=100); return
        os.makedirs(RD_TMP, exist_ok=True)
        if job.get('size') and not disk_has_room(RD_TMP, job['size']):
            raise RDError('No cabe en el disco del servicio: '
                          f"hacen falta {job['size'] / 1024**3:.1f} GB y deja "
                          f'{MIN_FREE_BYTES / 1024**3:.0f} GB de margen')
        tmpdir = os.path.join(RD_TMP, job_id)
        os.makedirs(tmpdir, exist_ok=True)
        local = os.path.join(tmpdir, name)
        part = local + '.part'
        attempts = 0
        while True:
            try:
                rd_download_file(url, part, job); break
            except Exception as e:
                attempts += 1
                if attempts >= 5: raise RDError(f'Fallo de red: {e}')
                job['status'] = f'reintentando ({attempts}/5)'
                time.sleep(3 * attempts)
                info = rd.unrestrict(job['link']); url = info['download']
        os.replace(part, local)
        job['speed'] = 0; job['eta'] = 0
        extra = []
        if renamed and job.get('movie') and os.path.splitext(name)[1].lower() in RD_VIDEO_EXT:
            job['status'] = 'metadatos'
            try:
                extra = rd_write_metadata(job, RDMovieDB(conf['tmdb_key']), local, dest, conf, rel_dir)
            except Exception as e:
                job['note'] = f'metadatos fallaron: {e}'
        job['status'] = 'subiendo'
        if rd_parse_smb(dest):
            rd_smb_put(dest, conf, local, rel)
            final_size = rd_smb_size(dest, conf, rel)
        else:
            target_path = os.path.join(dest, rel)
            os.makedirs(os.path.dirname(target_path), exist_ok=True)
            shutil.copyfile(local, target_path)
            final_size = os.path.getsize(target_path)
        if job.get('size') and final_size is not None and final_size != job['size'] and not extra:
            raise RDError(f'Tamaño final no coincide: {final_size} ≠ {job["size"]}')
        shutil.rmtree(tmpdir, ignore_errors=True)
        job.update(status='hecho', progress=100,
                   note=('Renombrado para Plex' + (' + ' + ' + '.join(extra) if extra else '')) if renamed else job.get('note', ''))
    except Exception as e:
        job.update(status='error', error=str(e)[:300], speed=0)
        # El .part se guarda para reanudar; el conserje lo borra a las 12 h.

def rd_public_conf(conf):
    return {'configured': bool(conf['token']), 'tmdb_configured': bool(conf['tmdb_key']),
            'pelis': conf['pelis'], 'series': conf['series'], 'otra': conf['otra'],
            'smb_user': conf['smb_user'], 'smb_configured': bool(conf['smb_user']),
            'simultaneas': conf['simultaneas'], 'plex': conf['plex'],
            'identificar': conf['identificar'], 'subcarpeta': conf['subcarpeta']}

@app.route('/api/rd/config', methods=['GET', 'POST'])
def rd_config():
    if request.method == 'POST':
        c = load_conf()
        body = request.get_json(force=True, silent=True) or {}
        # Secretos: vacío = conservar el guardado; para borrar, clear_*=true
        if body.get('clear_token'): c['rd_token'] = ''
        elif (body.get('token') or '').strip(): c['rd_token'] = body['token'].strip()
        if body.get('clear_tmdb'): c['tmdb_key'] = ''
        elif (body.get('tmdb_key') or '').strip(): c['tmdb_key'] = body['tmdb_key'].strip()
        if body.get('clear_smb_password'): c['rd_smb_password'] = ''
        elif body.get('smb_password'): c['rd_smb_password'] = body['smb_password']
        for src, dst in (('pelis', 'rd_pelis'), ('series', 'rd_series'), ('otra', 'rd_otra'),
                         ('smb_user', 'rd_smb_user')):
            if body.get(src) is not None: c[dst] = str(body[src]).strip()
        if body.get('simultaneas') is not None:
            try: c['rd_simultaneas'] = max(1, min(6, int(body['simultaneas'])))
            except Exception: pass
        for src, dst in (('plex', 'rd_plex'), ('identificar', 'rd_identificar'), ('subcarpeta', 'rd_subcarpeta')):
            if body.get(src) is not None: c[dst] = bool(body[src])
        save_conf(c)
    return jsonify(rd_public_conf(rd_conf()))

@app.route('/api/rd/status')
def rd_status():
    conf = rd_conf()
    out = rd_public_conf(conf)
    if not conf['token']:
        out['error'] = RD_NO_TOKEN
        return jsonify(out), 400
    try:
        u = RDClient(conf['token']).user()
    except RDError as e:
        out['error'] = str(e)
        return jsonify(out), 502
    exp = (u.get('expiration') or '')[:10]
    days = None
    try:
        days = (datetime.strptime(exp, '%Y-%m-%d').date() - datetime.now().date()).days
    except Exception:
        pass
    out.update(username=u.get('username'), type=u.get('type'), expiration=exp, premium_days=days)
    return jsonify(out)

def _rd_or_error():
    conf = rd_conf()
    if not conf['token']:
        return None, None, (jsonify({'configured': False, 'error': RD_NO_TOKEN}), 400)
    return conf, RDClient(conf['token']), None

@app.route('/api/rd/torrents')
def rd_torrents():
    conf, rd, err = _rd_or_error()
    if err: return err
    q = unicodedata.normalize('NFKD', request.args.get('q', '')).lower()
    q = ''.join(c for c in q if not unicodedata.combining(c))
    try:
        ts = rd.torrents()
    except RDError as e:
        return jsonify({'error': str(e)}), 502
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
    conf, rd, err = _rd_or_error()
    if err: return err
    try:
        info = rd.torrent_info(tid)
    except RDError as e:
        return jsonify({'error': str(e)}), 502
    files = [f for f in info.get('files', []) if f.get('selected')]
    links = info.get('links') or []
    if len(files) != len(links):
        files = [{'path': f'Enlace {i + 1}', 'bytes': None} for i in range(len(links))]
    return jsonify({'id': tid, 'filename': info.get('filename'), 'status': info.get('status'),
                    'files': [{'index': i, 'path': (f.get('path') or '').lstrip('/'),
                               'bytes': f.get('bytes')} for i, f in enumerate(files)]})

@app.route('/api/rd/identify', methods=['POST'])
def rd_identify():
    conf = rd_conf()
    body = request.get_json(force=True, silent=True) or {}
    name = body.get('override') or body.get('torrent_name') or body.get('title') or ''
    stem, ext = os.path.splitext(name)
    p = rd_parse_release(stem if ext.lower() in RD_MEDIA_EXT else name)
    db = RDMovieDB(conf['tmdb_key'])
    try:
        cands = db.search(p['title'], p['year'])
    except RDError as e:
        return jsonify({'parsed': p, 'candidates': [], 'pick': None, 'source': db.source, 'error': str(e)})
    pick = rd_auto_pick(cands, p['title'], p['year'])
    return jsonify({'parsed': p, 'candidates': cands, 'pick': pick, 'source': db.source})

@app.route('/api/rd/download', methods=['POST'])
def rd_download():
    conf, rd, err = _rd_or_error()
    if err: return err
    body = request.get_json(force=True, silent=True) or {}
    destination = body.get('destination') or 'pelis'
    if destination not in ('pelis', 'series', 'otra'):
        return jsonify({'error': 'destino no válido'}), 400
    if destination == 'otra' and not conf['otra']:
        return jsonify({'error': 'Destino «Otra» sin configurar en http://192.168.8.165:8090'}), 400
    plex = body.get('plex', conf['plex']) is not False
    identificar = body.get('identificar', conf['identificar']) is not False
    subcarpeta = bool(body.get('subcarpeta', conf['subcarpeta'] or destination == 'series'))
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
                if 0 <= int(i) < len(all_links):
                    links.append(all_links[int(i)])
                    labels.append(os.path.basename(files[int(i)]['path']) if int(i) < len(files) else torrent_name)
        elif body.get('links'):
            links = [l for l in body['links'] if str(l).startswith('http')]
            labels = [torrent_name or l for l in links]
        elif body.get('link'):
            links = [body['link']]; labels = [torrent_name or body['link']]
    except RDError as e:
        return jsonify({'error': str(e)}), 502
    if not links:
        return jsonify({'error': 'No hay enlaces que descargar.'}), 400
    movie = body.get('movie')
    # Identificación de película: si hay dudas, que elija la app/web
    if destination == 'pelis' and plex and identificar and not movie and not body.get('skip_identify'):
        name = body.get('override') or torrent_name or labels[0]
        stem, ext = os.path.splitext(name)
        p = rd_parse_release(stem if ext.lower() in RD_MEDIA_EXT else name)
        db = RDMovieDB(conf['tmdb_key'])
        try:
            cands = db.search(p['title'], p['year'])
            pick = rd_auto_pick(cands, p['title'], p['year'])
        except RDError:
            cands, pick = [], None
        if pick:
            movie = pick
        elif cands:
            return jsonify({'needs_choice': True, 'parsed': p, 'candidates': cands,
                            'source': db.source,
                            'error': 'No está claro qué película es: elige una o descarga sin identificar.'}), 409
    jobs = []
    for link, label in zip(links, labels):
        job_id = uuid.uuid4().hex[:8]
        JOBS[job_id] = {'id': job_id, 'type': 'realdebrid', 'link': link, 'status': 'en cola',
                        'progress': 0, 'title': label, 'destination': destination,
                        'torrent_name': torrent_name, 'override': body.get('override', ''),
                        'plex': plex, 'subcarpeta': subcarpeta, 'movie': movie,
                        'size': None, 'done_bytes': 0, 'speed': 0, 'eta': None, 'done': 0, 'total': 0}
        threading.Thread(target=rd_run_job, args=(job_id,), daemon=True).start()
        jobs.append({k: JOBS[job_id].get(k) for k in ('id', 'title', 'status', 'destination')})
    return jsonify({'jobs': jobs, 'movie': movie})


# --- Spotify: álbumes con spotDL, como el programa de Eduardo ---
SPOTIFY_CACHE = {}

def sp_conf():
    c = load_conf(); rd = rd_conf()
    return {'client_id': c.get('spotify_client_id', ''), 'client_secret': c.get('spotify_client_secret', ''),
            'dest': c.get('spotify_dest') or '//192.168.8.113/Musica',
            'market': c.get('spotify_market') or 'ES',
            'min_tracks': max(1, int(c.get('spotify_min_tracks') or 3)),
            'format': c.get('spotify_format') or 'mp3',
            'bitrate': c.get('spotify_bitrate', ''),
            'smb_user': rd['smb_user'], 'smb_password': rd['smb_password']}

def sp_public(conf):
    return {'configured': bool(conf['dest']), 'dest': conf['dest'], 'market': conf['market'],
            'min_tracks': conf['min_tracks'], 'format': conf['format'], 'bitrate': conf['bitrate'],
            'api_configured': bool(conf['client_id'] and conf['client_secret']),
            'smb_configured': bool(conf['smb_user'])}

@app.route('/api/spotify/config', methods=['GET', 'POST'])
def sp_config():
    if request.method == 'POST':
        c = load_conf(); body = request.get_json(force=True, silent=True) or {}
        if body.get('clear_secret'): c['spotify_client_secret'] = ''
        elif (body.get('client_secret') or '').strip(): c['spotify_client_secret'] = body['client_secret'].strip()
        for src, dst in (('client_id', 'spotify_client_id'), ('dest', 'spotify_dest'),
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

def sp_smb_ls(conf, rel=''):
    dest = conf['dest']
    full = rd_dest_rel(dest, rel)
    r = rd_smb_cmd(dest, conf, f'ls "{full}"' if full else 'ls', timeout=120)
    out = rd_smb_check(r, 'ls')
    names = []
    for line in out.splitlines():
        m = re.match(r'\s{2}(.+?)\s+[A-Z]*\s+\d+\s+\w{3}\s+\w{3}\s+\d', line)
        if m and m.group(1).strip() not in ('.', '..'):
            names.append(m.group(1).strip())
    return names

def sp_run_job(job_id, albums):
    job = JOBS[job_id]
    conf = sp_conf()
    if not conf['dest']:
        job.update(status='error', error='Falta configurar la carpeta de música en http://192.168.8.165:8090'); return
    try:
        existing = []
        if rd_parse_smb(conf['dest']):
            try:
                existing = sp_smb_ls(conf)
            except RDError as e:
                job.update(status='error', error=str(e)); return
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
            raise RuntimeError('No cabe en el disco del servicio: descarga menos '
                               'álbumes a la vez')
        tmp = os.path.join(DATA, 'spotdl-tmp', job_id)
        os.makedirs(tmp, exist_ok=True)
        # Cada URL como argumento separado, nunca un .txt (spotDL 4.6)
        cmd = ['spotdl', 'download'] + [a['url'] for a in todo] + [
            '--output', os.path.join(tmp, '{album}', '{track-number} - {title}'),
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
        job['status'] = 'subiendo'
        for i, local in enumerate(sorted(files)):
            rel = os.path.relpath(local, tmp)
            if rd_parse_smb(conf['dest']):
                rd_smb_put(conf['dest'], conf, local, rel)
            else:
                target = os.path.join(conf['dest'], rel)
                os.makedirs(os.path.dirname(target), exist_ok=True)
                if not os.path.exists(target):
                    shutil.copyfile(local, target)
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
    conf = sp_conf()
    if not conf['dest']:
        return jsonify({'error': 'Falta configurar la carpeta de música en http://192.168.8.165:8090'}), 400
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

# -- Actualización automática de yt-dlp (spotDL: solo comprobación) ----------
# Hilo interno (arranca en __main__): primera comprobación a los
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

def check_ytdlp_update(dry_run=False, allow_restart=True):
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
        if dry_run or not _autoupdate_enabled():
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
        if allow_restart and _active_jobs_count() == 0:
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
    return jsonify(check_ytdlp_update(dry_run=bool(body.get('dry_run'))))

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
                if st['pending_restart'] and _active_jobs_count() == 0:
                    _schedule_restart()
                    return
            except Exception:
                pass

def _start_ytdlp_update_loop():
    if not _autoupdate_enabled():
        return False
    threading.Thread(target=_ytdlp_update_loop, daemon=True).start()
    return True


# --- Actualización manual del descargador ---------------------------------
# El contenedor no puede reconstruirse a sí mismo: deja una marca en /data
# (carpeta compartida con dockge) y el cron de dockge la ve en menos de un
# minuto y lanza autoupdate.sh, que escribe su resultado en /data.
UPDATE_FLAG = os.path.join(DATA, 'update-now')

@app.route('/api/self-update', methods=['GET', 'POST'])
def self_update():
    if request.method == 'POST':
        os.makedirs(DATA, exist_ok=True)
        with open(UPDATE_FLAG, 'w') as f:
            f.write(str(time.time()))
    def _read(name):
        try:
            with open(os.path.join(DATA, name), encoding='utf-8', errors='replace') as f:
                return f.read().strip()
        except OSError:
            return ''
    log = _read('autoupdate.log').splitlines()[-8:]
    return jsonify({'requested': os.path.exists(UPDATE_FLAG),
                    'deployed': _read('deployed-sha')[:7],
                    'log': log,
                    'installed': bool(_read('autoupdate.log') or _read('deployed-sha'))})


if __name__ == '__main__':
    _start_ytdlp_update_loop()
    app.run(host='0.0.0.0', port=8090)
