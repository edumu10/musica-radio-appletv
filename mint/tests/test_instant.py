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
