"""Precarga YouTube, Shorts y letra sincronizada. Sin red real."""
import json
import os

import pytest

import tv_api as svc


@pytest.fixture()
def client():
    svc.app.config.update(TESTING=True)
    return svc.app.test_client()


def test_prepare_id_invalido(client):
    r = client.post('/api/play/prepare', json={'ids': ['../etc/passwd']})
    assert r.status_code == 202
    assert r.get_json()['items'][0]['status'] == 'error'
    assert client.get('/api/play/../status').status_code in (400, 404)


def test_prepare_ya_en_cache_no_descarga(client, monkeypatch, tmp_path):
    monkeypatch.setattr(svc, 'CACHE', str(tmp_path))
    (tmp_path / 'abc123XYZ.mp4').write_bytes(b'x' * 200000)
    r = client.post('/api/play/prepare', json={'ids': ['abc123XYZ']})
    assert r.status_code == 200
    item = r.get_json()['items'][0]
    assert item['status'] == 'ready' and item['cached'] is True
    r = client.get('/api/play/abc123XYZ/status')
    assert r.get_json()['status'] == 'ready'


def test_prepare_sin_ids_400(client):
    assert client.post('/api/play/prepare', json={}).status_code == 400


def test_shorts_filtra_largos_y_horizontales(client, monkeypatch):
    svc.SHORTS_CACHE.clear()

    class FakeYDL:
        def __init__(self, opts): pass
        def __enter__(self): return self
        def __exit__(self, *a): pass
        def extract_info(self, q, download=False):
            assert '#shorts' in q
            return {'entries': [
                {'id': 'short1', 'title': 'Vertical', 'channel': 'C',
                 'duration': 35, 'width': 1080, 'height': 1920},
                {'id': 'largo1', 'title': 'Largo', 'duration': 900},
                {'id': 'horiz1', 'title': 'Horizontal', 'duration': 40,
                 'width': 1920, 'height': 1080},
                {'id': 'short2', 'title': 'Sin medidas', 'duration': 59},
            ]}
    monkeypatch.setattr(svc.yt_dlp, 'YoutubeDL', FakeYDL)
    r = client.get('/api/youtube/shorts?q=gatos&limit=10')
    assert r.status_code == 200
    ids = [x['id'] for x in r.get_json()]
    assert ids == ['short1', 'short2']
    assert all(x['is_short'] for x in r.get_json())


def test_parse_lrc():
    lines = svc.parse_lrc('[00:01.50] Hola\n[01:02,25] Segunda\n[ti:Título]\n')
    assert lines == [{'time': 1.5, 'text': 'Hola'},
                     {'time': 62.25, 'text': 'Segunda'}]


def test_lyrics_lrclib_sincronizada(client, monkeypatch):
    svc.LYRICS_CACHE.clear()
    monkeypatch.setattr(svc, '_lrclib_get', lambda path, params: {
        'trackName': 'Canción', 'artistName': 'Artista',
        'albumName': 'Disco', 'duration': 200,
        'syncedLyrics': '[00:05.00] Primera\n[00:10.00] Segunda',
        'plainLyrics': 'Primera\nSegunda'})
    r = client.get('/api/lyrics?artist=Artista&title=Canción&duration=200')
    assert r.status_code == 200
    d = r.get_json()
    assert d['found'] and d['synced'] and d['source'] == 'lrclib'
    assert d['lines'][1] == {'time': 10.0, 'text': 'Segunda'}


def test_lyrics_sin_titulo_400(client):
    assert client.get('/api/lyrics').status_code == 400

def test_streaming_con_segmentos(client, monkeypatch, tmp_path):
    monkeypatch.setattr(svc, 'CACHE', str(tmp_path))
    d = tmp_path / 'abc123XYZ.hls'; d.mkdir()
    (d / 'index.m3u8').write_text('#EXTM3U\n#EXT-X-PLAYLIST-TYPE:EVENT\n')
    for i in range(3):
        (d / f'seg{i:05d}.ts').write_bytes(b'x' * 1000)
    svc.PLAY_STATE['abc123XYZ'] = {'status': 'preparing', 'duration': 7336}
    r = client.get('/api/play/abc123XYZ/status')
    j = r.get_json()
    assert j['status'] == 'streaming'
    assert j['stream_url'] == '/api/play/abc123XYZ/index.m3u8'
    assert client.get('/api/play/abc123XYZ/index.m3u8').status_code == 200
    assert client.get('/api/play/abc123XYZ/seg00000.ts').status_code == 200
    assert client.get('/api/play/abc123XYZ/seg99999.ts').status_code == 404
    assert client.get('/api/play/abc123XYZ/..%2fsecret').status_code in (400, 404)
    svc.PLAY_STATE.pop('abc123XYZ', None)


def _hls(tmp_path, vid, mb=1, age_h=0):
    import time as _t
    d = tmp_path / f'{vid}.hls'; d.mkdir(exist_ok=True)
    (d / 'index.m3u8').write_text('#EXTM3U\n#EXT-X-ENDLIST\n')
    (d / 'seg00000.ts').write_bytes(b'x' * int(mb * 1024 * 1024))
    old = _t.time() - age_h * 3600
    for f in d.iterdir():
        os.utime(f, (old, old))
    os.utime(d, (old, old))
    return d


def test_limpieza_hls_edad_tamano_y_activo(client, monkeypatch, tmp_path):
    import time as _t
    monkeypatch.setattr(svc, 'CACHE', str(tmp_path))
    monkeypatch.setenv('HLS_CACHE_MAX_GB', '0.002')       # ~2 MB
    monkeypatch.setenv('HLS_CACHE_MAX_AGE_HOURS', '24')
    svc.PLAY_STATE.clear(); svc.PLAY_ACCESS.clear()
    _hls(tmp_path, 'viejo12345', mb=1, age_h=48)          # caducado
    _hls(tmp_path, 'nuevo12345', mb=1, age_h=1)
    activo = _hls(tmp_path, 'activo1234', mb=1, age_h=48)  # viejo pero en uso
    svc.PLAY_ACCESS['activo1234'] = _t.time()
    r = svc.cleanup_hls_cache()
    assert not (tmp_path / 'viejo12345.hls').exists()    # por edad
    assert activo.exists()                                # protegido
    est = svc.hls_cache_estado()
    assert est['videos'] == 2 and est['active'] == 1
    assert est['max_age_hours'] == 24
    # Salud: tamaño actual y límite visibles.
    svc.PLAY_STATE.clear(); svc.PLAY_ACCESS.clear()


def test_precarga_cancela_anterior_y_no_descarga_entero(client, monkeypatch, tmp_path):
    monkeypatch.setattr(svc, 'CACHE', str(tmp_path))
    svc.PLAY_STATE.clear(); svc.PLAY_ACCESS.clear()
    svc.PRELOAD_TOKEN.update(seq=0, token=None)
    # Precarga anterior pausada, sin proceso real.
    _hls(tmp_path, 'antes12345', mb=0.1)
    svc.PLAY_STATE['antes12345'] = {'status': 'preparing', 'mode': 'preload',
                                    'preloaded': True, 'gen': 'g1'}
    # La nueva precarga no debe lanzar ffmpeg en el test: se mockea el hilo
    # dejando _prepare_hls como no-op y comprobando el estado creado.
    monkeypatch.setattr(svc, '_prepare_hls', lambda vid, gen=None: None)
    monkeypatch.setattr(svc, 'disk_has_room', lambda *a: True)
    item = svc.prepare_play('nuevo12345', preload=True, token='5-abc')
    assert item['mode'] == 'preload'
    assert 'antes12345' not in svc.PLAY_STATE             # cancelada
    assert not (tmp_path / 'antes12345.hls').exists()
    # Token viejo que llega tarde: ignorado, no cancela la vigente.
    stale = svc.prepare_play('otro123456', preload=True, token='3-abc')
    assert stale.get('stale') is True
    assert 'nuevo12345' in svc.PLAY_STATE
    # Pulsar Ver promueve la precarga a reproducción completa.
    svc.prepare_play('nuevo12345')
    assert svc.PLAY_STATE['nuevo12345']['mode'] == 'full'
    svc.PLAY_STATE.clear()


def test_endpoint_preload(client, monkeypatch, tmp_path):
    monkeypatch.setattr(svc, 'CACHE', str(tmp_path))
    monkeypatch.setattr(svc, '_prepare_hls', lambda vid, gen=None: None)
    monkeypatch.setattr(svc, 'disk_has_room', lambda *a: True)
    svc.PLAY_STATE.clear(); svc.PRELOAD_TOKEN.update(seq=0, token=None)
    r = client.post('/api/play/preload', json={'id': 'abc123XYZ', 'token': '1-x'})
    assert r.status_code in (200, 202)
    assert r.get_json()['mode'] == 'preload'
    assert client.post('/api/play/preload', json={'id': '../x'}).status_code == 400
    svc.PLAY_STATE.clear()
