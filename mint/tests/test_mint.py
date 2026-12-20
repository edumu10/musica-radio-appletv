"""El descargador dentro del panel del Mint: disco local y colas del panel."""
import os
import threading
import time
import types

import pytest

import tv_api as svc


@pytest.fixture()
def disco(tmp_path, monkeypatch):
    """Carpetas de la app en tmp: vídeos, música de YouTube y podcasts."""
    raiz = tmp_path / 'router'
    dirs = {'videos': raiz / 'Videos' / 'Youtube', 'musica_youtube': raiz / 'Musica' / 'YouTube',
            'podcasts': raiz / 'Musica' / 'Podcasts'}
    for clave, d in dirs.items():
        d.mkdir(parents=True)
        monkeypatch.setenv('TV_' + clave.upper(), str(d))
    monkeypatch.setattr(svc, 'PANEL', None)
    return dirs


@pytest.fixture()
def client():
    svc.app.config['TESTING'] = True
    with svc.app.test_client() as c:
        yield c


def _video(d, rel, data=b'0123456789'):
    p = d / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_bytes(data)
    return p


# --------------------------------------------------------------------------- disco local

def test_conf_apunta_a_carpetas_del_mint(disco):
    c = svc.load_conf()
    assert svc.url_path(c['base']).rstrip('/') == str(disco['videos'])
    assert svc.detect_base(c) == c['base']


def test_sin_carpeta_de_videos_avisa(disco, client, monkeypatch):
    monkeypatch.setenv('TV_VIDEOS', str(disco['videos'] / 'no-existe'))
    r = client.get('/api/videos')
    assert r.status_code == 400
    assert 'disco del router' in r.get_json()['error']


def test_lista_videos_locales(disco, client):
    _video(disco['videos'], 'Canal/Season 2024/Canal - 2024-05-03 - Uno.mp4')
    _video(disco['videos'], 'Otro/Season 01/Otro - S01E001 - Dos.mkv')
    _video(disco['videos'], 'Canal/Season 2024/Canal - 2024-05-03 - Uno.es.srt')
    j = client.get('/api/videos').get_json()
    paths = sorted(v['path'] for v in j['videos'])
    assert paths == ['Canal/Season 2024/Canal - 2024-05-03 - Uno.mp4',
                     'Otro/Season 01/Otro - S01E001 - Dos.mkv']
    assert all(v['size'] == 10 for v in j['videos'])


def test_stream_local_con_range(disco, client):
    _video(disco['videos'], 'Canal/v í.mp4', b'abcdefghij')
    r = client.get('/api/videos/stream?path=Canal/v%20%C3%AD.mp4', headers={'Range': 'bytes=2-5'})
    assert r.status_code == 206
    assert r.data == b'cdef'
    assert r.headers['Content-Range'] == 'bytes 2-5/10'
    r = client.get('/api/videos/stream?path=Canal/v%20%C3%AD.mp4')
    assert r.status_code == 200 and r.data == b'abcdefghij'


def test_stream_no_sale_de_la_carpeta(disco, client, tmp_path):
    (tmp_path / 'secreto.mp4').write_bytes(b'x')
    r = client.get('/api/videos/stream?path=../../../secreto.mp4')
    assert r.status_code == 400


def test_subtitulo_local(disco, client):
    _video(disco['videos'], 'Canal/v.mp4')
    (disco['videos'] / 'Canal' / 'v.es.srt').write_text('1\n00:00:01,000 --> 00:00:02,000\nHola\n')
    r = client.get('/api/videos/subtitle?path=Canal/v.mp4')
    assert r.status_code == 200 and 'Hola' in r.get_data(as_text=True)


def test_dav_shim_get_range_put_y_limites(disco, tmp_path):
    base = svc.local_url(str(disco['videos']))
    _video(disco['videos'], 'a/b.mp4', b'0123456789')
    with svc.dav_request('GET', base + 'a/b.mp4', {}, headers={'Range': 'bytes=-3'}) as r:
        assert r.status == 206 and r.read() == b'789'
    with svc.dav_request('GET', base + 'a/b.mp4', {}) as r:
        assert r.read(4) == b'0123' and r.read() == b'456789'
    pod = svc.local_url(str(disco['podcasts']))
    svc.dav_mkdir_p(pod + 'Mi%20podcast/', {})
    svc.dav_request('PUT', pod + 'Mi%20podcast/ep.mp3', {}, data=b'audio')
    assert (disco['podcasts'] / 'Mi podcast' / 'ep.mp3').read_bytes() == b'audio'
    assert any(n.endswith('/Mi podcast/ep.mp3') for n in svc.dav_list(pod + 'Mi%20podcast/', {}))
    # Fuera de las carpetas de la app: prohibido
    with pytest.raises(PermissionError):
        svc.dav_request('PUT', svc.local_url(str(tmp_path)) + 'x.mp3', {}, data=b'x')
    with pytest.raises(PermissionError):
        svc.dav_request('GET', base + '..%2F..%2F..%2Fx', {})
    # Borrar solo dentro de la carpeta de vídeos
    with pytest.raises(PermissionError):
        svc.dav_request('DELETE', pod + 'Mi%20podcast/ep.mp3', {})
    svc.dav_request('DELETE', base + 'a/b.mp4', {})
    assert not (disco['videos'] / 'a' / 'b.mp4').exists()


def test_diskstats_local(disco, client):
    _video(disco['videos'], 'Canal/v.mp4', b'x' * 100)
    j = client.get('/api/diskstats').get_json()
    assert j['configured'] and j['free_bytes'] and j['total_bytes']
    assert j['videos_bytes'] == 100 and j['videos_files'] == 1


def test_borrar_vistos_local(disco, client):
    v = _video(disco['videos'], 'Canal/v.mp4')
    (disco['videos'] / 'Canal' / 'v.jpg').write_bytes(b'j')
    r = client.post('/api/videos/delete', json={'paths': ['Canal/v.mp4'], 'confirm': True})
    assert r.status_code == 200, r.get_json()
    assert not v.exists() and not (disco['videos'] / 'Canal' / 'v.jpg').exists()


def test_salud_local(disco, monkeypatch):
    monkeypatch.setattr(svc, 'rd_conf', lambda: {'pelis': str(disco['videos']), 'series': '/no/existe'})
    monkeypatch.setattr(svc, 'sp_conf', lambda: {'dest': str(disco['podcasts'])})
    assert svc._health_router()['ok']
    m = svc._health_media_pc()
    assert not m['ok'] and m['folders'] == {'pelis': True, 'series': False, 'musica': True}


# --------------------------------------------------------------------------- YouTube -> cola del panel

class FakeCola:
    def __init__(self):
        self.items = []
        self.llamadas = []

    def anadir_ids(self, urls, carpeta, calidad, lista, subs, **extra):
        self.llamadas.append((urls, carpeta, calidad, lista, subs, extra))
        ids = []
        for u in urls:
            ident = f'id{len(self.items)}'
            self.items.append({'id': ident, 'url': u, 'carpeta': carpeta, 'estado': 'en cola',
                               'resultado': '', 'origen': extra.get('origen', 'web'),
                               'titulo': extra.get('titulo', '')})
            ids.append(ident)
        return ids

    def buscar(self, ident):
        return next((dict(i) for i in self.items if i['id'] == ident), None)


@pytest.fixture()
def panel(disco, monkeypatch):
    p = types.SimpleNamespace(
        cola_yt=FakeCola(),
        yt=types.SimpleNamespace(progreso=42.5, estado='42% · 3 MB/s', etiqueta='Vídeo'),
        rd=None, historial=types.SimpleNamespace(registrar=lambda *a: None),
        ajustes=types.SimpleNamespace(cargar=lambda: {}))
    monkeypatch.setattr(svc, 'PANEL', p)
    svc.JOBS.clear()
    return p


def test_descarga_youtube_va_a_la_cola_del_panel(panel, disco, client):
    j = client.post('/api/download', json={'id': 'abc', 'title': 'T', 'quality': '720'}).get_json()
    assert j['status'] == 'en cola' and 'cola_id' not in j
    urls, carpeta, calidad, lista, subs, extra = panel.cola_yt.llamadas[0]
    assert urls == ['https://www.youtube.com/watch?v=abc']
    assert carpeta == str(disco['videos']) and calidad == '720p' and lista is False and subs is True
    assert extra == {'audio': False, 'preguntar': False, 'origen': 'tele', 'titulo': 'T'}
    # en marcha
    panel.cola_yt.items[0]['estado'] = 'descargando'
    jobs = client.get('/api/jobs').get_json()
    mine = next(x for x in jobs if x['id'] == j['id'])
    assert mine['status'] == 'descargando' and mine['progress'] == 42 and mine['kind'] == 'youtube'
    # terminado
    panel.cola_yt.items[0].update(estado='hecho', resultado='¡Descarga terminada!')
    mine = next(x for x in client.get('/api/jobs').get_json() if x['id'] == j['id'])
    assert mine['status'] == 'hecho' and mine['progress'] == 100


def test_audio_va_a_musica_youtube_y_errores(panel, disco, client):
    j = client.post('/api/download', json={'url': 'https://youtu.be/x', 'audio': True}).get_json()
    _u, carpeta, _c, _l, subs, extra = panel.cola_yt.llamadas[0]
    assert carpeta == str(disco['musica_youtube']) and subs is False and extra['audio'] is True
    panel.cola_yt.items[0].update(estado='error', resultado='Terminado con errores')
    mine = next(x for x in client.get('/api/jobs').get_json() if x['id'] == j['id'])
    assert mine['status'] == 'error' and 'errores' in mine['error']


def test_playlist_se_marca_y_jobs_de_la_web_tambien_salen(panel, client):
    client.post('/api/download', json={'url': 'https://www.youtube.com/playlist?list=PL1'})
    assert panel.cola_yt.llamadas[0][3] is True
    panel.cola_yt.anadir_ids(['https://youtu.be/web'], '/x', '1080p', False, True)
    jobs = client.get('/api/jobs').get_json()
    web = [x for x in jobs if x['id'].startswith('yt-')]
    assert len(web) == 1 and web[0]['origin'] == 'web' and web[0]['folder'] == '/x'


def test_canal_automatico_usa_la_cola(panel, monkeypatch):
    monkeypatch.setattr(svc, 'load_channels', lambda: [
        {'url': 'u', 'auto': True, 'seen': [], 'new': [], 'quality': '1080'}])
    monkeypatch.setattr(svc, 'save_channels', lambda ch: None)
    monkeypatch.setattr(svc, 'fetch_channel_videos', lambda url: ('C', 'cid', [{'id': 'v1', 'title': 'Nuevo'}]))
    svc.check_channels()
    assert panel.cola_yt.llamadas[0][0] == ['https://www.youtube.com/watch?v=v1']


# --------------------------------------------------------------------------- Real-Debrid -> gestor del panel

class FakeRD:
    def __init__(self, token): self.token = token
    def user(self): return {'username': 'edu', 'type': 'premium', 'expiration': '2099-01-01T00:00:00'}
    def torrents(self): return [{'id': 'T1', 'filename': 'Dune.2021.1080p.mkv', 'bytes': 5, 'status': 'downloaded', 'links': ['l1']}]
    def torrent_info(self, tid):
        return {'filename': 'Dune.2021.1080p', 'status': 'downloaded', 'links': ['l1', 'l2'],
                'files': [{'path': '/Dune.2021.1080p.mkv', 'selected': 1, 'bytes': 5},
                          {'path': '/Dune.2021.1080p.es.srt', 'selected': 1, 'bytes': 1}]}


class FakeGestor:
    def __init__(self):
        self.lock = threading.RLock()
        self.jobs = []
        self.torrents = {}
        self.lotes = []
    def anadir_lote(self, b, kind, plex, movie=None):
        self.lotes.append((b, kind, plex, movie))
        return [f'job{i}' for i in range(len(b['links']))]


@pytest.fixture()
def rdpanel(panel, tmp_path, monkeypatch):
    import realdebrid
    conf = {'realdebrid': {'token': 'tok', 'tmdb_key': '', 'pelis': str(tmp_path / 'Pelis'),
                           'series': str(tmp_path / 'Series'), 'otra': '', 'plex': True,
                           'identificar': True, 'subcarpeta': False}}
    panel.ajustes = types.SimpleNamespace(cargar=lambda: conf)
    panel.rd = FakeGestor()
    monkeypatch.setattr(realdebrid, 'RD', FakeRD)
    return panel


def test_rd_status_y_torrents(rdpanel, client):
    s = client.get('/api/rd/status').get_json()
    assert s['username'] == 'edu' and s['smb_configured'] and s['premium_days'] > 1000
    t = client.get('/api/rd/torrents').get_json()
    assert t[0]['id'] == 'T1' and t[0]['links'] == 1
    assert 'T1' in rdpanel.rd.torrents  # la lista de la web también se actualiza
    d = client.get('/api/rd/torrents/T1').get_json()
    assert [f['index'] for f in d['files']] == [0, 1]


def test_rd_sin_token(rdpanel, client):
    rdpanel.ajustes.cargar()['realdebrid']['token'] = ''
    r = client.get('/api/rd/torrents')
    assert r.status_code == 400 and 'panel' in r.get_json()['error']


def test_rd_pelicula_dudosa_pide_eleccion_y_luego_encola(rdpanel, client, monkeypatch):
    import realdebrid
    cands = [{'source': 'imdb', 'id': 'tt1', 'title': 'Dune', 'year': 2021},
             {'source': 'imdb', 'id': 'tt2', 'title': 'Dune', 'year': 1984}]
    monkeypatch.setattr(realdebrid.MovieDB, 'search', lambda self, t, y=None: cands)
    monkeypatch.setattr(realdebrid, 'auto_pick', lambda c, t, y: None)
    r = client.post('/api/rd/download', json={'torrent_id': 'T1', 'destination': 'pelis'})
    assert r.status_code == 409 and r.get_json()['needs_choice']
    assert rdpanel.rd.lotes == []
    r = client.post('/api/rd/download', json={'torrent_id': 'T1', 'destination': 'pelis',
                                              'movie': cands[0], 'file_indexes': [0]})
    j = r.get_json()
    assert r.status_code == 200 and [x['id'] for x in j['jobs']] == ['rd-job0']
    b, kind, plex, movie = rdpanel.rd.lotes[0]
    assert b['links'] == ['l1'] and b['labels'] == ['Dune.2021.1080p.mkv']
    assert kind == 'pelis' and plex is True and movie == cands[0]


def test_rd_series_con_subcarpeta(rdpanel, client, tmp_path):
    r = client.post('/api/rd/download', json={'torrent_id': 'T1', 'destination': 'series',
                                              'plex': False, 'subcarpeta': True})
    assert r.status_code == 200
    b, kind, plex, movie = rdpanel.rd.lotes[0]
    assert kind == 'series' and plex is False and movie is None
    assert b['dest'] == str(tmp_path / 'Series' / 'Dune.2021.1080p')


def test_rd_jobs_en_api_jobs(rdpanel, client):
    j = types.SimpleNamespace(iid='job7', kind='series', name='Ep.mkv', state='running', size=1000,
                              done=250, speed=100.0, msg='Descargando', path=None, dest_dir='/S')
    rdpanel.rd.jobs.append(j)
    jobs = client.get('/api/jobs').get_json()
    x = next(x for x in jobs if x['id'] == 'rd-job7')
    assert x['status'] == 'descargando' and x['progress'] == 25 and x['eta'] == 7
    assert x['kind'] == 'rd-series' and x['folder'] == '/S'


def test_gestor_rd_anadir_lote_respeta_destino(tmp_path):
    import realdebrid
    conf = {'token': '', 'destino': 'pelis', 'pelis': '/P', 'series': '/S', 'plex': True}
    g = realdebrid.GestorRD(tmp_path / 'cola.json', lambda: conf)
    ids = g.anadir_lote({'links': ['a', 'b'], 'labels': ['A', 'B'], 'dest': '/S/x'},
                        kind='series', plex=False)
    assert len(ids) == 2
    jobs = [j for j in g.jobs if j.iid in ids]
    assert {j.kind for j in jobs} == {'series'} and not any(j.plex for j in jobs)
    assert {j.base for j in jobs} == {'/S'}


# --------------------------------------------------------------------------- Spotify, podcasts, cola de YouTube

def test_spotify_reconoce_albumes_ya_presentes(tmp_path):
    (tmp_path / 'Artista' / 'Disco Uno').mkdir(parents=True)
    (tmp_path / 'Suelto').mkdir()
    names = svc.sp_existing_albums(str(tmp_path))
    assert 'Disco Uno' in names and 'Suelto' in names


def test_spotify_destino_es_el_del_panel(panel):
    panel.ajustes = types.SimpleNamespace(cargar=lambda: {'spotify': {'carpeta': '/mnt/nas/musica/'}})
    assert svc.sp_conf()['dest'] == '/mnt/nas/musica'


def test_cola_youtube_guarda_origen_y_audio(tmp_path):
    import youtube
    t = types.SimpleNamespace(corriendo=True)  # el bucle no arranca descargas
    cola = youtube.ColaYouTube(t, tmp_path / 'cola.json')
    ids = cola.anadir_ids(['https://youtu.be/x'], '/m', '1080p', False, False,
                          audio=True, preguntar=False, origen='tele', titulo='X')
    item = cola.buscar(ids[0])
    assert item['audio'] and item['preguntar'] is False and item['origen'] == 'tele'
    assert cola.anadir(['https://youtu.be/y'], '/v', '720p', True, True) == 1
    assert cola.pendientes() == 2


def test_opciones_solo_audio(tmp_path):
    import youtube
    t = types.SimpleNamespace(cancelado=False, poner=lambda **k: None, log=lambda *a: None)
    o = youtube._build_opts(t, tmp_path, 1080, False, True, audio=True)
    assert o['format'] == 'bestaudio/best'
    assert o['outtmpl']['default'] == youtube.PLANTILLA_AUDIO
    assert 'writesubtitles' not in o and 'merge_output_format' not in o
    v = youtube._build_opts(t, tmp_path, 1080, False, True)
    assert v['merge_output_format'] == 'mp4' and v['writesubtitles']


def test_ocupado_cuenta_trabajos_propios(panel):
    svc.JOBS.clear()
    svc.JOBS['a'] = {'id': 'a', 'status': 'descargando', 'type': 'podcast'}
    svc.JOBS['b'] = {'id': 'b', 'status': 'en cola', 'cola_id': 'x'}  # lo cuenta el panel
    assert svc.ocupado()
    svc.JOBS['a']['status'] = 'hecho'
    assert not svc.ocupado()


# --------------------------------------------------------------------------- opciones comunes de yt-dlp

def test_ytdlp_ipv4_y_cookies(tmp_path, monkeypatch):
    import ytopts
    monkeypatch.delenv('YTDLP_IPV6', raising=False)
    monkeypatch.setenv('YTDLP_COOKIES', str(tmp_path / 'no.txt'))
    o = ytopts.comunes()
    assert o['source_address'] == '0.0.0.0' and 'cookiefile' not in o
    (tmp_path / 'c.txt').write_text('# Netscape HTTP Cookie File\n')
    monkeypatch.setenv('YTDLP_COOKIES', str(tmp_path / 'c.txt'))
    monkeypatch.setenv('YTDLP_IPV6', '1')
    o = ytopts.comunes()
    assert 'source_address' not in o and o['cookiefile'] == str(tmp_path / 'c.txt')
    assert ytopts.con_comunes({'source_address': '::'})['source_address'] == '::'


def test_api_usa_opciones_comunes(monkeypatch):
    vistos = []

    class FakeYDL:
        def __init__(self, opts): vistos.append(opts)
        def __enter__(self): return self
        def __exit__(self, *a): pass
        def extract_info(self, url, download=False): return {'entries': []}
    monkeypatch.delenv('YTDLP_IPV6', raising=False)
    monkeypatch.setattr(svc.yt_dlp, 'YoutubeDL', FakeYDL)
    with svc._ydl(svc.ydl_opts()) as y:
        y.extract_info('x')
    assert vistos[0]['source_address'] == '0.0.0.0' and vistos[0]['skip_download']


def test_opciones_de_descarga_salen_por_ipv4(tmp_path, monkeypatch):
    import youtube
    monkeypatch.delenv('YTDLP_IPV6', raising=False)
    t = types.SimpleNamespace(cancelado=False, poner=lambda **k: None, log=lambda *a: None)
    assert youtube._build_opts(t, tmp_path, 1080, False, True)['source_address'] == '0.0.0.0'
