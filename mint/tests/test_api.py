"""Tests mínimos del Descargador (:8090). Sin red real ni credenciales:
todo lo externo (disco WebDAV, radio-browser, atvloadly, SMB) va con mock.
Ver README.md de esta carpeta para ejecutarlos en el LXC dockge.
"""
import io
import json
import os
import shutil
import subprocess

import pytest

import tv_api as svc

BASE = 'http://192.168.8.1:6008/disk1_part1/Videos/Youtube/'


@pytest.fixture()
def client():
    svc.app.config.update(TESTING=True)
    return svc.app.test_client()


@pytest.fixture()
def disk(monkeypatch):
    """Disco configurado y alcanzable (mock)."""
    monkeypatch.setattr(svc, '_disk_or_error',
                        lambda: ({'user': 'u', 'password': 'x'}, BASE, None))


class FakeUpstream:
    def __init__(self, data=b'', status=200, headers=None):
        self._buf = io.BytesIO(data)
        self.status = status
        self.headers = headers or {}

    def read(self, n=-1):
        return self._buf.read(n)

    def close(self):
        pass

    def __enter__(self):
        return self

    def __exit__(self, *a):
        pass


# --- /api/health -----------------------------------------------------------

def test_health_ok_y_sin_secretos(client, monkeypatch):
    monkeypatch.setattr(svc, '_health_router', lambda: {
        'ok': True, 'configured': True, 'latency_ms': 3, 'error': None,
        'free_bytes': 123, 'used_bytes': 45})
    monkeypatch.setattr(svc, '_health_media_pc', lambda: {
        'ok': True, 'host': '192.168.8.113', 'port': 445, 'latency_ms': 2,
        'smb_checked': False, 'error': None})
    monkeypatch.setattr(svc, '_health_atvloadly', lambda: {
        'ok': True, 'latency_ms': 4, 'error': None,
        'signing_expires_at': '2026-12-26T17:01:48Z', 'days_remaining': 6.9})
    monkeypatch.setattr(svc, 'autoprueba_estado', lambda: {
        'ok': True, 'error': None, 'detail': 'Autoprueba OK'})
    monkeypatch.setattr(svc, 'ytdlp_status', lambda: {
        'yt_dlp': {'installed': '2026.12.12', 'status': 'up_to_date',
                   'message': 'yt-dlp al día'}, 'spotdl': {}})
    r = client.get('/api/health')
    assert r.status_code == 200
    d = r.get_json()
    assert d['ok'] is True and d['status'] == 'ok'
    assert d['signing_expires_at'] == '2026-12-26T17:01:48Z'
    assert d['components']['service']['ok'] is True
    assert d['components']['router_disk']['free_bytes'] == 123
    assert 'password' not in r.get_data(as_text=True).lower()


def test_health_degraded_si_falla_un_componente(client, monkeypatch):
    monkeypatch.setattr(svc, '_health_router', lambda: {'ok': True, 'error': None})
    monkeypatch.setattr(svc, '_health_media_pc', lambda: {
        'ok': False, 'error': 'Puerto SMB 445 no alcanzable'})
    monkeypatch.setattr(svc, '_health_atvloadly', lambda: {
        'ok': False, 'signing_expires_at': None, 'error': 'atvloadly no responde'})
    r = client.get('/api/health')
    assert r.status_code == 200  # el servicio responde; el semáforo va en el JSON
    d = r.get_json()
    assert d['ok'] is False and d['status'] == 'degraded'
    assert d['signing_expires_at'] is None


def test_health_atvloadly_solo_lee_caducidad(monkeypatch):
    from datetime import datetime, timedelta, timezone
    exp = (datetime.now(timezone.utc) + timedelta(days=6)).isoformat()
    payload = {'data': [{
        'ipa_name': 'Música y Radio',
        'bundle_identifier': 'es.edumu.musicaradiotv',
        'expiration_date': exp,
        'password': 'NO-DEBE-SALIR', 'account': 'secreto@example.com'}]}

    def fake_urlopen(url, timeout=None):
        return FakeUpstream(json.dumps(payload).encode())

    monkeypatch.setattr(svc.urllib.request, 'urlopen', fake_urlopen)
    out = svc._health_atvloadly()
    assert out['ok'] is True
    assert out['signing_expires_at'] == exp
    assert out['days_remaining'] is not None
    assert 'NO-DEBE-SALIR' not in json.dumps(out)
    assert 'secreto@example.com' not in json.dumps(out)


def test_health_atvloadly_avisa_firma_sin_renovacion(monkeypatch):
    from datetime import datetime, timedelta, timezone
    exp = (datetime.now(timezone.utc) + timedelta(hours=12)).isoformat()
    payload = {'data': [{
        'ipa_name': 'Música y Radio',
        'bundle_identifier': 'es.edumu.musicaradiotv',
        'expiration_date': exp,
        'enabled': False, 'refreshed_result': True,
        'password': 'NO-DEBE-SALIR', 'account': 'secreto@example.com'}]}
    monkeypatch.setattr(svc.urllib.request, 'urlopen',
                        lambda url, timeout=None: FakeUpstream(json.dumps(payload).encode()))
    out = svc._health_atvloadly()
    assert out['ok'] is False
    assert out['signing_auto_renew'] is False
    assert 'no consta renovación automática' in out['signing_warning']
    assert 'dockge' in out['signing_warning']
    assert 'NO-DEBE-SALIR' not in json.dumps(out)
    assert 'secreto@example.com' not in json.dumps(out)


def test_health_atvloadly_sin_aviso_con_renovacion(monkeypatch):
    from datetime import datetime, timedelta, timezone
    exp = (datetime.now(timezone.utc) + timedelta(hours=12)).isoformat()
    payload = {'data': [{
        'ipa_name': 'Música y Radio',
        'bundle_identifier': 'es.edumu.musicaradiotv',
        'expiration_date': exp,
        'enabled': True, 'refreshed_result': True}]}
    monkeypatch.setattr(svc.urllib.request, 'urlopen',
                        lambda url, timeout=None: FakeUpstream(json.dumps(payload).encode()))
    out = svc._health_atvloadly()
    assert out['ok'] is True
    assert out['signing_auto_renew'] is True
    assert out['signing_warning'] is None


# --- /api/usage -------------------------------------------------------------

def test_usage_registra_y_ranking(client, tmp_path, monkeypatch):
    monkeypatch.setattr(svc, 'DATA', str(tmp_path))
    assert client.post('/api/usage', json={'tab': 'Radio', 'channel': 'Café del Mar'}).status_code == 201
    assert client.post('/api/usage', json={'tab': 'Radio', 'channel': 'Café del Mar'}).status_code == 201
    assert client.post('/api/usage', json={'tab': 'Vídeos', 'channel': 'Etymology'}).status_code == 201
    assert client.post('/api/usage', json={'tab': 'Nope'}).status_code == 400
    d = client.get('/api/usage').get_json()
    assert d['total'] == 3
    assert d['tabs'][0] == {'name': 'Radio', 'count': 2}
    assert d['channels'][0] == {'name': 'Café del Mar', 'count': 2}
    assert (tmp_path / 'usage.json').exists()


# --- /api/radio/search -----------------------------------------------------

def test_radio_search_sin_query(client):
    r = client.get('/api/radio/search')
    assert r.status_code == 200 and r.get_json() == []


def test_radio_search_con_mock(client, monkeypatch):
    payload = [{'name': 'Radio Prueba', 'country': 'Spain',
                'url_resolved': 'http://example.invalid/stream'}]
    monkeypatch.setattr(svc.urllib.request, 'urlopen',
                        lambda req, timeout=None: FakeUpstream(
                            json.dumps(payload).encode()))
    r = client.get('/api/radio/search?q=prueba')
    assert r.status_code == 200
    assert r.get_json() == [{'name': 'Radio Prueba (Spain)',
                             'url': 'http://example.invalid/stream'}]


# --- /api/videos -----------------------------------------------------------

def test_videos_sin_credenciales(client, monkeypatch):
    monkeypatch.setattr(svc, 'load_conf', lambda: {})
    r = client.get('/api/videos')
    assert r.status_code == 400
    assert r.get_json()['configured'] is False


def test_videos_con_mock(client, disk, monkeypatch):
    monkeypatch.setattr(svc, 'scan_videos', lambda conf, base: (
        [{'path': 'Canal/Season 01/v.mp4', 'name': 'v.mp4', 'size': 10,
          'modified': ''}], False))
    r = client.get('/api/videos')
    assert r.status_code == 200
    assert r.get_json()['videos'][0]['path'].endswith('v.mp4')


# --- streaming Range (no MKV) ----------------------------------------------

def test_stream_range_se_reenvia(client, disk, monkeypatch):
    seen = {}

    def fake_dav(method, url, conf, data=None, headers=None):
        seen['headers'] = headers
        return FakeUpstream(b'0123456789', status=206, headers={
            'Content-Length': '10', 'Content-Range': 'bytes 0-9/100'})

    monkeypatch.setattr(svc, 'dav_request', fake_dav)
    r = client.get('/api/videos/stream?path=Canal/v.mp4',
                   headers={'Range': 'bytes=0-9'})
    assert r.status_code == 206
    assert seen['headers'] == {'Range': 'bytes=0-9'}
    assert r.headers['Content-Range'] == 'bytes 0-9/100'
    assert r.get_data() == b'0123456789'


def test_stream_prepare_no_mkv(client, disk):
    r = client.get('/api/videos/stream?path=Canal/v.mp4&prepare=1')
    assert r.status_code == 200
    assert r.get_json() == {'status': 'ready', 'path': 'Canal/v.mp4',
                            'remux': False}


# --- remux MKV -> MP4 -------------------------------------------------------

def _make_mkv(path):
    subprocess.run(
        ['ffmpeg', '-nostdin', '-v', 'error', '-y',
         '-f', 'lavfi', '-i', 'testsrc=duration=2:size=320x240:rate=10',
         '-f', 'lavfi', '-i', 'sine=frequency=440:duration=2',
         '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-c:a', 'aac',
         '-shortest', str(path)],
        check=True, capture_output=True, timeout=120)


@pytest.mark.skipif(not shutil.which('ffmpeg'), reason='sin ffmpeg')
def test_remux_mkv_a_mp4_con_range(client, disk, monkeypatch, tmp_path):
    mkv = tmp_path / 'prueba.mkv'
    _make_mkv(mkv)
    data = mkv.read_bytes()
    monkeypatch.setenv('REMUX_CACHE_DIR', str(tmp_path / 'cache'))
    monkeypatch.setattr(svc, 'dav_propfind', lambda url, conf, depth='1': (
        '<multistatus><response><href>/disk1_part1/Videos/Youtube/prueba.mkv'
        f'</href><prop><getcontentlength>{len(data)}</getcontentlength>'
        '<getlastmodified>Sat, 19 Dec 2026 18:00:00 GMT</getlastmodified>'
        '</prop></response></multistatus>'))
    mkv_bytes = data
    monkeypatch.setattr(svc, 'dav_request',
                        lambda method, url, conf, data=None, headers=None:
                        FakeUpstream(mkv_bytes))

    r = client.get('/api/videos/stream?path=prueba.mkv&prepare=1&wait=60')
    assert r.status_code == 200, r.get_data(as_text=True)
    assert r.get_json()['status'] == 'ready'
    assert r.get_json()['remux'] is True

    r = client.get('/api/videos/stream?path=prueba.mkv',
                   headers={'Range': 'bytes=0-99'})
    assert r.status_code == 206
    assert r.mimetype == 'video/mp4'
    assert r.headers['Content-Range'].startswith('bytes 0-99/')
    assert len(r.get_data()) == 100


@pytest.mark.skipif(not shutil.which('ffmpeg'), reason='sin ffmpeg')
def test_remux_invalido_da_422_claro(client, disk, monkeypatch, tmp_path):
    data = b'esto no es un mkv' * 100
    monkeypatch.setenv('REMUX_CACHE_DIR', str(tmp_path / 'cache'))
    monkeypatch.setattr(svc, 'dav_propfind', lambda url, conf, depth='1': (
        '<multistatus><response><href>/x/roto.mkv</href><prop>'
        f'<getcontentlength>{len(data)}</getcontentlength>'
        '<getlastmodified>Sat, 19 Dec 2026 18:00:00 GMT</getlastmodified>'
        '</prop></response></multistatus>'))
    roto_bytes = data
    monkeypatch.setattr(svc, 'dav_request',
                        lambda method, url, conf, data=None, headers=None:
                        FakeUpstream(roto_bytes))
    r = client.get('/api/videos/stream?path=roto.mkv&prepare=1&wait=60')
    assert r.status_code == 422
    assert r.get_json()['code'] == 'remux_failed'


def test_cleanup_cache_lru(tmp_path, monkeypatch):
    monkeypatch.setenv('REMUX_CACHE_DIR', str(tmp_path))
    viejo = tmp_path / 'viejo.mp4'
    nuevo = tmp_path / 'nuevo.mp4'
    viejo.write_bytes(b'x' * 1000)
    nuevo.write_bytes(b'x' * 1000)
    os.utime(viejo, (1000000, 1000000))
    svc.cleanup_remux_cache(keep=str(nuevo), max_bytes=1500)
    assert not viejo.exists() and nuevo.exists()


# --- anti-traversal: stream y borrado ---------------------------------------

@pytest.mark.parametrize('raw', [
    '../fuera.mp4', 'Canal/../../fuera.mp4', '/etc/passwd.mp4',
    'http://192.168.8.1:6008/otro/v.mp4', 'Canal\\v.mp4', '', 'Canal/v.txt',
])
def test_safe_rel_path_rechaza(raw):
    rel, err = svc.safe_rel_path(raw, BASE)
    assert rel is None and err


def test_stream_traversal_400(client, disk):
    r = client.get('/api/videos/stream?path=../fuera.mp4')
    assert r.status_code == 400


def test_delete_exige_confirmacion(client):
    r = client.post('/api/videos/delete', json={'paths': ['Canal/v.mp4']})
    assert r.status_code == 400


def test_delete_traversal_no_borra(client, disk, monkeypatch):
    borrados = []
    monkeypatch.setattr(svc, 'scan_videos', lambda conf, base: ([], False))
    monkeypatch.setattr(svc, 'dav_request',
                        lambda *a, **k: borrados.append(a) or FakeUpstream())
    r = client.post('/api/videos/delete', json={
        'confirm': True, 'paths': ['../fuera.mp4', 'Canal/../../fuera.mp4']})
    assert r.status_code == 200
    d = r.get_json()
    assert d['deleted'] == [] and len(d['failed']) == 2
    assert borrados == []


# --- miniatura junto al vídeo ----------------------------------------------

def _fake_dav_files(files, seen=None):
    """dav_request mock: sirve `files` {url_sufijo: bytes}, 404 el resto."""
    def fake(method, url, conf, data=None, headers=None):
        if seen is not None:
            seen.append(url)
        for suf, blob in files.items():
            if url.endswith(suf):
                return FakeUpstream(blob)
        raise svc.urllib.error.HTTPError(url, 404, 'Not Found', None, None)
    return fake


def test_thumbnail_jpg_junto_al_video(client, disk, monkeypatch):
    jpg = b'\xff\xd8\xff\xe0' + b'x' * 100
    seen = []
    monkeypatch.setattr(svc, 'dav_request', _fake_dav_files(
        {'Season%2001/v.jpg': jpg}, seen))
    r = client.get('/api/videos/thumbnail?path=Canal/Season 01/v.mp4')
    assert r.status_code == 200
    assert r.content_type == 'image/jpeg'
    assert r.get_data() == jpg
    assert 'max-age=86400' in r.headers['Cache-Control']
    assert r.headers['ETag']
    assert seen[0].endswith('Canal/Season%2001/v.jpg')  # primer candidato
    # Revalidación con ETag -> 304 sin cuerpo
    r2 = client.get('/api/videos/thumbnail?path=Canal/Season 01/v.mp4',
                    headers={'If-None-Match': r.headers['ETag']})
    assert r2.status_code == 304 and r2.get_data() == b''


def test_thumbnail_variante_thumb_png(client, disk, monkeypatch):
    png = b'\x89PNG\r\n\x1a\n' + b'y' * 50
    monkeypatch.setattr(svc, 'dav_request', _fake_dav_files(
        {'v-thumb.png': png}))
    r = client.get('/api/videos/thumbnail?path=Canal/Season 01/v.mkv')
    assert r.status_code == 200
    assert r.content_type == 'image/png'
    assert r.get_data() == png


def test_thumbnail_webp_renombrado_a_jpg(client, disk, monkeypatch):
    # Al descargar, un .webp puede quedar guardado como <stem>.jpg.
    webp = b'RIFF' + b'\x10\x00\x00\x00' + b'WEBP' + b'z' * 20
    monkeypatch.setattr(svc, 'dav_request', _fake_dav_files({'v.jpg': webp}))
    r = client.get('/api/videos/thumbnail?path=Canal/v.mp4')
    assert r.status_code == 200
    assert r.content_type == 'image/webp'


def test_thumbnail_sin_miniatura_404_json(client, disk, monkeypatch):
    monkeypatch.setattr(svc, 'dav_request', _fake_dav_files({}))
    r = client.get('/api/videos/thumbnail?path=Canal/Season 01/v.mp4')
    assert r.status_code == 404
    assert 'Sin miniatura' in r.get_json()['error']


def test_thumbnail_traversal_400_sin_tocar_disco(client, disk, monkeypatch):
    seen = []
    monkeypatch.setattr(svc, 'dav_request', _fake_dav_files({}, seen))
    for raw in ('../fuera.mp4', 'Canal/../../fuera.mp4', '/etc/v.mp4', ''):
        r = client.get('/api/videos/thumbnail', query_string={'path': raw})
        assert r.status_code == 400, raw
    assert seen == []


def test_thumbnail_sin_credenciales_400(client, monkeypatch):
    monkeypatch.setattr(svc, 'load_conf', lambda: {})
    r = client.get('/api/videos/thumbnail?path=Canal/v.mp4')
    assert r.status_code == 400
    assert r.get_json()['configured'] is False


def test_thumbnail_disco_falla_502_no_404(client, disk, monkeypatch):
    def fake(method, url, conf, data=None, headers=None):
        raise svc.urllib.error.HTTPError(url, 401, 'Unauthorized', None, None)
    monkeypatch.setattr(svc, 'dav_request', fake)
    r = client.get('/api/videos/thumbnail?path=Canal/v.mp4')
    assert r.status_code == 502
    assert 'miniatura' in r.get_json()['error']

# --- /api/podcast/episodes y /api/videos/subtitles -------------------------

def test_podcast_episodes_parsea_rss(client, monkeypatch):
    rss = (b'<?xml version="1.0"?><rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">'
           b'<channel><title>Mi Podcast</title><itunes:image href="https://x/img.jpg"/>'
           b'<item><title>Ep 1</title><guid>g1</guid>'
           b'<pubDate>Mon, 01 Dec 2026 10:00:00 +0100</pubDate>'
           b'<itunes:duration>30:00</itunes:duration>'
           b'<enclosure url="https://x/ep1.mp3" type="audio/mpeg"/></item>'
           b'</channel></rss>')
    monkeypatch.setattr(svc.urllib.request, 'urlopen',
                        lambda req, timeout=0: FakeUpstream(rss))
    svc.PODCAST_CACHE.clear()
    r = client.get('/api/podcast/episodes?url=https://x/feed.xml')
    assert r.status_code == 200
    d = r.get_json()
    assert d['title'] == 'Mi Podcast' and len(d['episodes']) == 1
    assert d['episodes'][0]['audio'] == 'https://x/ep1.mp3'

def test_podcast_episodes_url_invalida(client):
    assert client.get('/api/podcast/episodes?url=ftp://x').status_code == 400

def test_subtitles_lista_idiomas(client, disk, monkeypatch):
    def fake_dav(method, url, conf, headers=None):
        if url.endswith('.es.srt') or url.endswith('.en.vtt'):
            return FakeUpstream(b'1\n00:00:01,000 --> 00:00:02,000\nHola\n')
        raise svc.urllib.error.HTTPError(url, 404, 'nf', None, None)
    monkeypatch.setattr(svc, 'dav_request', fake_dav)
    r = client.get('/api/videos/subtitles?path=Canal/Season%2001/video.mp4')
    assert r.status_code == 200
    langs = [s['lang'] for s in r.get_json()['subtitles']]
    assert langs == ['es', 'en']

# --- /api/videos/description ----------------------------------------------

def test_description_txt_junto_al_video(client, disk, monkeypatch):
    seen = []
    monkeypatch.setattr(svc, 'dav_request', _fake_dav_files(
        {'Season%2001/v.txt': 'Descripción de prueba.\nSegunda línea.'.encode()}, seen))
    r = client.get('/api/videos/description?path=Canal/Season 01/v.mp4')
    assert r.status_code == 200
    d = r.get_json()
    assert d['description'] == 'Descripción de prueba.\nSegunda línea.'
    assert d['source'] == 'v.txt'
    assert seen[0].endswith('Canal/Season%2001/v.txt')
    r2 = client.get('/api/videos/description?path=Canal/Season 01/v.mp4',
                    headers={'If-None-Match': r.headers['ETag']})
    assert r2.status_code == 304 and r2.get_data() == b''


def test_description_sin_archivo_404_json(client, disk, monkeypatch):
    monkeypatch.setattr(svc, 'dav_request', _fake_dav_files({}))
    r = client.get('/api/videos/description?path=Canal/Season 01/v.mp4')
    assert r.status_code == 404
    assert 'Sin descripción' in r.get_json()['error']


def test_description_traversal_400_sin_tocar_disco(client, disk, monkeypatch):
    seen = []
    monkeypatch.setattr(svc, 'dav_request', _fake_dav_files({}, seen))
    for raw in ('../fuera.mp4', 'Canal/../../fuera.mp4', '/etc/v.mp4', ''):
        r = client.get('/api/videos/description', query_string={'path': raw})
        assert r.status_code == 400, raw
    assert seen == []


def test_description_disco_falla_502_no_404(client, disk, monkeypatch):
    def fake(method, url, conf, data=None, headers=None):
        raise svc.urllib.error.HTTPError(url, 401, 'Unauthorized', None, None)
    monkeypatch.setattr(svc, 'dav_request', fake)
    r = client.get('/api/videos/description?path=Canal/v.mp4')
    assert r.status_code == 502
    assert 'descripción' in r.get_json()['error']
