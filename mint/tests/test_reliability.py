"""Tests de fiabilidad: /api/client-log y actualización de yt-dlp.

Sin red real ni pip real: PyPI, pip y el reinicio van con mocks. El
directorio de datos apunta a un temporal (nunca /data con credenciales).
"""
import json
import os

import pytest

import tv_api as svc


@pytest.fixture()
def client(tmp_path, monkeypatch):
    monkeypatch.setattr(svc, 'DATA', str(tmp_path))
    svc.app.config.update(TESTING=True)
    return svc.app.test_client()


# --- /api/client-log ---------------------------------------------------------

def test_client_log_post_y_get(client):
    r = client.post('/api/client-log', json={
        'ts': '2026-12-19T19:00:00Z', 'tab': 'YouTube', 'level': 'error',
        'message': 'No carga el vídeo', 'app_version': '1.2.3'})
    assert r.status_code == 201
    assert r.get_json()['stored'] == 1
    r = client.get('/api/client-log')
    d = r.get_json()
    assert d['count'] == 1 and d['max'] == 500
    e = d['entries'][0]
    assert e['tab'] == 'YouTube' and e['level'] == 'error'
    assert e['message'] == 'No carga el vídeo'
    assert e['ts'] == '2026-12-19T19:00:00Z' and e['received_at']
    assert e['app_version'] == '1.2.3'


def test_client_log_descarta_sensibles_y_limpia_texto(client):
    r = client.post('/api/client-log', json={
        'tab': 'Ajustes', 'level': 'warn',
        'message': 'fallo password=hunter2 token: abc123 '
                   'http://user:pass@192.168.8.1:6008/x Authorization: Basic AAAABBBBCCCC',
        'password': 'hunter2', 'token': 'abc123',
        'headers': {'Authorization': 'Basic AAAABBBBCCCC'}})
    assert r.status_code == 201
    body = client.get('/api/client-log').get_data(as_text=True)
    assert 'hunter2' not in body and 'abc123' not in body
    assert 'user:pass' not in body and 'AAAABBBBCCCC' not in body
    assert '[oculto]' in body


def test_client_log_valida_y_trunca(client):
    assert client.post('/api/client-log', json={'tab': 'X'}).status_code == 400
    assert client.post('/api/client-log', json={
        'message': '   '}).status_code == 400
    assert client.post('/api/client-log', json={
        'message': 'x', 'level': 'catastrofe'}).status_code == 400
    assert client.post('/api/client-log', data='no-json',
                       content_type='application/json').status_code == 400
    r = client.post('/api/client-log', json={
        'tab': 'T' * 200, 'level': 'WARNING', 'message': 'm' * 5000})
    assert r.status_code == 201
    e = client.get('/api/client-log').get_json()['entries'][0]
    assert len(e['tab']) == 60 and len(e['message']) == 1000
    assert e['level'] == 'warn'


def test_client_log_rotacion_y_limit(client, monkeypatch):
    monkeypatch.setenv('CLIENT_LOG_MAX', '10')
    for i in range(15):
        r = client.post('/api/client-log', json={
            'tab': 'Radio', 'level': 'info', 'message': f'evento {i}'})
        assert r.status_code == 201
    d = client.get('/api/client-log?limit=3').get_json()
    assert d['count'] == 10 and d['max'] == 10
    assert [e['message'] for e in d['entries']] == \
        ['evento 14', 'evento 13', 'evento 12']  # más recientes primero
    # el archivo en disco también rota (no crece sin límite)
    lines = open(os.path.join(svc.DATA, 'client-log.jsonl')).readlines()
    assert len(lines) == 10
    assert json.loads(lines[0])['message'] == 'evento 5'


def test_client_log_lote(client):
    r = client.post('/api/client-log', json={'entries': [
        {'tab': 'Vídeos', 'message': 'uno'},
        {'tab': 'Vídeos'},  # inválida: se rechaza sin tumbar el lote
        {'tab': 'Música', 'message': 'dos', 'level': 'fatal'}]})
    assert r.status_code == 201
    d = r.get_json()
    assert d['stored'] == 2 and d['rejected'] == 1
    assert client.get('/api/client-log').get_json()['count'] == 2


# --- Detección de error por yt-dlp viejo ------------------------------------

@pytest.mark.parametrize('msg', [
    'ERROR: [youtube] abc: Unable to extract player response',
    'Failed to extract any player response',
    'nsig extraction failed: Some formats may be missing',
    'Please update yt-dlp to the latest version',
    "Sign in to confirm you're not a bot",
    'Requested format is not available',
])
def test_hint_detecta_patrones(msg):
    hint = svc._ytdlp_error_hint(msg)
    assert hint and 'yt-dlp' in hint


@pytest.mark.parametrize('msg', [
    'No se encuentra la carpeta Videos/Youtube en el disco',
    'HTTP Error 404: Not Found',
    '',
    None,
])
def test_hint_no_salta_con_otros_errores(msg):
    assert svc._ytdlp_error_hint(msg) is None


def test_jobs_incluye_aviso_ytdlp(client, monkeypatch):
    monkeypatch.setattr(svc, 'load_conf', lambda: {})
    monkeypatch.setattr(svc, 'detect_base', lambda conf: 'Videos/Youtube/')
    monkeypatch.setitem(svc.JOBS, 'testhint', {
        'id': 'testhint', 'status': 'error', 'progress': 0, 'title': 'X',
        'error': 'Unable to extract uploader id'})
    monkeypatch.setitem(svc.JOBS, 'testok', {
        'id': 'testok', 'status': 'error', 'progress': 0, 'title': 'Y',
        'error': 'Disco sin configurar'})
    jobs = {j['id']: j for j in client.get('/api/jobs').get_json()}
    assert 'yt-dlp' in jobs['testhint']['ytdlp_hint']
    assert 'ytdlp_hint' not in jobs['testok']


# --- Comprobación / actualización de yt-dlp (mocks) --------------------------

class FakeRun:
    def __init__(self, returncode=0, stdout='', stderr=''):
        self.returncode = returncode
        self.stdout = stdout
        self.stderr = stderr


@pytest.fixture()
def updater(tmp_path, monkeypatch):
    """Entorno de actualización con pip/PyPI/reinicio mockeados."""
    monkeypatch.setattr(svc, 'DATA', str(tmp_path))
    monkeypatch.setattr(svc.yt_dlp.version, '__version__', '2026.01.01')
    versions = {'yt-dlp': '2026.01.01', 'spotdl': '4.6.0'}
    latest = {'yt-dlp': '2026.01.01', 'spotdl': '4.6.0'}
    calls = []
    monkeypatch.setattr(svc, '_installed_version', lambda p: versions.get(p))
    monkeypatch.setattr(svc, '_fetch_latest_version', lambda p: latest[p])
    monkeypatch.setattr(svc, '_backup_current_wheel',
                        lambda cur: os.path.join(str(tmp_path), 'yt_dlp-old.whl'))
    monkeypatch.setattr(svc, '_schedule_restart',
                        lambda delay=10: calls.append(('restart', delay)))
    monkeypatch.setattr(svc, '_active_jobs_count', lambda: 0)
    return {'versions': versions, 'latest': latest, 'calls': calls,
            'tmp': tmp_path, 'monkeypatch': monkeypatch}


def test_check_al_dia_no_instala_nada(updater, monkeypatch):
    monkeypatch.setattr(svc, '_pip_install',
                        lambda *a, **k: pytest.fail('no debe instalar'))
    out = svc.check_ytdlp_update()
    assert out['yt_dlp']['status'] == 'up_to_date'
    assert out['yt_dlp']['update_available'] is False
    assert out['yt_dlp']['last_check']
    assert updater['calls'] == []


def test_check_dry_run_avisa_sin_instalar(updater, monkeypatch):
    updater['latest']['yt-dlp'] = '2026.02.02'
    updater['latest']['spotdl'] = '9.9.9'
    monkeypatch.setattr(svc, '_pip_install',
                        lambda *a, **k: pytest.fail('dry-run no instala'))
    out = svc.check_ytdlp_update(dry_run=True)
    assert out['yt_dlp']['status'] == 'update_available'
    assert out['yt_dlp']['update_available'] is True
    # spotDL solo avisa, nunca se actualiza solo
    assert out['spotdl']['update_available'] is True
    assert out['spotdl']['autoupdate'] is False


def test_actualizacion_ok_con_prueba_y_reinicio(updater, monkeypatch):
    updater['latest']['yt-dlp'] = '2026.02.02'
    installed = []
    monkeypatch.setattr(svc, '_pip_install',
                        lambda spec, timeout=600: installed.append(spec) or FakeRun())
    monkeypatch.setattr(svc, '_ytdlp_smoke_test',
                        lambda expected=None: (True, 'prueba OK'))
    out = svc.check_ytdlp_update()
    assert installed == ['yt-dlp==2026.02.02']  # spotdl ni tocarlo
    assert out['yt_dlp']['status'] == 'updated'
    assert out['yt_dlp']['previous_version'] == '2026.01.01'
    assert out['yt_dlp']['last_update']
    assert ('restart', 10) in updater['calls']


def test_actualizacion_con_trabajos_espera_reinicio(updater, monkeypatch):
    updater['latest']['yt-dlp'] = '2026.02.02'
    monkeypatch.setattr(svc, '_active_jobs_count', lambda: 2)
    monkeypatch.setattr(svc, '_pip_install', lambda spec, timeout=600: FakeRun())
    monkeypatch.setattr(svc, '_ytdlp_smoke_test',
                        lambda expected=None: (True, 'prueba OK'))
    out = svc.check_ytdlp_update()
    assert out['yt_dlp']['status'] == 'updated'
    assert updater['calls'] == []  # no reinicia con trabajos en marcha
    assert 'trabajos' in out['yt_dlp']['message']


def test_prueba_falla_vuelta_atras(updater, monkeypatch):
    updater['latest']['yt-dlp'] = '2026.02.02'
    # la rueda de copia existe para que el rollback la use
    wheel = os.path.join(str(updater['tmp']), 'yt_dlp-old.whl')
    open(wheel, 'wb').write(b'wheel')
    cmds = []
    monkeypatch.setattr(svc, '_pip_install',
                        lambda spec, timeout=600: cmds.append(spec) or FakeRun())
    monkeypatch.setattr(svc, '_ytdlp_smoke_test',
                        lambda expected=None: (False, 'extracción falló'))
    monkeypatch.setattr(svc, '_run_cmd',
                        lambda cmd, timeout=120: cmds.append(cmd) or FakeRun())
    out = svc.check_ytdlp_update()
    assert out['yt_dlp']['status'] == 'rolled_back'
    assert 'Vuelta atrás a 2026.01.01' in out['yt_dlp']['message']
    # rollback desde la rueda guardada, con --force-reinstall
    assert any(isinstance(c, list) and '--force-reinstall' in c and wheel in c
               for c in cmds)
    assert updater['calls'] == []  # sin reinicio tras rollback


def test_pip_falla_vuelta_atras_por_version(updater, monkeypatch):
    updater['latest']['yt-dlp'] = '2026.02.02'
    monkeypatch.setattr(svc, '_backup_current_wheel', lambda cur: None)
    specs = []

    def fake_pip(spec, timeout=600):
        specs.append(spec)
        return FakeRun(returncode=1, stderr='sin red') \
            if spec == 'yt-dlp==2026.02.02' else FakeRun()

    monkeypatch.setattr(svc, '_pip_install', fake_pip)
    out = svc.check_ytdlp_update()
    assert out['yt_dlp']['status'] == 'rolled_back'
    assert specs == ['yt-dlp==2026.02.02', 'yt-dlp==2026.01.01']


def test_autoupdate_desactivado_solo_avisa(updater, monkeypatch):
    updater['latest']['yt-dlp'] = '2026.02.02'
    monkeypatch.setenv('YTDL_AUTOUPDATE', '0')
    monkeypatch.setattr(svc, '_pip_install',
                        lambda *a, **k: pytest.fail('desactivado: no instala'))
    out = svc.check_ytdlp_update()
    assert out['yt_dlp']['status'] == 'update_available'
    assert out['yt_dlp']['autoupdate'] is False


def test_status_endpoint_y_pagina(client, monkeypatch):
    monkeypatch.setattr(svc, 'load_conf', lambda: {})
    d = client.get('/api/ytdlp/status').get_json()
    assert set(d) == {'yt_dlp', 'spotdl'}
    assert d['spotdl']['autoupdate'] is False
    html = client.get('/').get_data(as_text=True)
    assert 'Descargador de la tele' in html
    assert 'Errores de la app' in html
    assert "fetch('/api/client-log?limit=20')" in html
    assert "fetch('/api/self-update')" in html
    # el JS va en un f-string: no deben quedar llaves dobladas sin renderizar
    assert 'load(){{' not in html
    assert 'async function load(){' in html


def test_cache_play_limpia_restos_y_respeta_limite(tmp_path, monkeypatch):
    # Restos viejos de descargas fallidas se borran; la caché no pasa del límite.
    monkeypatch.setattr(svc, 'CACHE', str(tmp_path))
    monkeypatch.setattr(svc, 'PLAY_CACHE_MAX', 250_000)
    old = 1_000_000_000
    for name, size, mtime in [('aaaaaaa.f137.mp4', 50_000, old),
                              ('bbbbbbb.mp4.part', 50_000, old),
                              ('ccccccc.mp4', 150_000, old),
                              ('ddddddd.mp4', 150_000, old + 10),
                              ('eeeeeee.f140.m4a', 10, None)]:
        p = tmp_path / name
        p.write_bytes(b'x' * size)
        if mtime:
            os.utime(p, (mtime, mtime))
    svc._evict_play_cache()
    left = sorted(os.listdir(tmp_path))
    assert left == ['ddddddd.mp4', 'eeeeeee.f140.m4a']


def test_conserje_borra_temporales_viejos_y_respeta_vivos(tmp_path, monkeypatch):
    monkeypatch.setattr(svc, 'DATA', str(tmp_path))
    monkeypatch.setattr(svc, 'CACHE', str(tmp_path / 'ytcache'))
    os.makedirs(svc.CACHE, exist_ok=True)
    old = tmp_path / 'rdtmp' / 'viejo'; old.mkdir(parents=True)
    (old / 'peli.mkv.part').write_bytes(b'x' * 10)
    os.utime(old / 'peli.mkv.part', (1_000, 1_000)); os.utime(old, (1_000, 1_000))
    vivo = tmp_path / 'rdtmp' / 'vivo'; vivo.mkdir()
    (vivo / 'serie.mkv.part').write_bytes(b'x' * 10)
    svc.janitor_once()
    assert not old.exists()
    assert vivo.exists()


def test_conserje_vacia_caches_si_queda_poco_disco(tmp_path, monkeypatch):
    monkeypatch.setattr(svc, 'CACHE', str(tmp_path))
    (tmp_path / 'aaaaaaa.mp4').write_bytes(b'x' * 1000)
    monkeypatch.setattr(svc, 'disk_free', lambda _p: 0)
    svc.janitor_once()
    assert not (tmp_path / 'aaaaaaa.mp4').exists()
    assert svc.PLAY_CACHE_MAX > 0


def test_sin_espacio_no_prepara_video(monkeypatch):
    monkeypatch.setattr(svc, 'disk_free', lambda _p: 0)
    monkeypatch.setattr(svc, 'janitor_once', lambda: None)
    st = svc.prepare_play('zzzzzzzzzzz')
    assert st['status'] == 'error' and 'lleno' in st['error']


def test_room_left_cancela_si_no_hay_margen(monkeypatch):
    monkeypatch.setattr(svc, 'disk_free', lambda _p: svc.MIN_FREE_BYTES - 1)
    monkeypatch.setattr(svc, 'janitor_once', lambda: None)
    with pytest.raises(RuntimeError, match='casi lleno'):
        svc.room_left('/tmp')
    monkeypatch.setattr(svc, 'disk_free', lambda _p: svc.MIN_FREE_BYTES + 500)
    assert svc.room_left('/tmp') == 500


def test_pagina_js_sin_errores_y_formularios_sin_get(client):
    # Un error de JS dejó «Comprobando…» colgado y el navegador mandó el
    # token de Real-Debrid en la URL (GET). Ni lo uno ni lo otro.
    import re, shutil, subprocess, tempfile
    html = client.get('/').get_data(as_text=True)
    for tag in re.findall(r'<form[^>]*>', html):
        assert 'method="post"' in tag
    if not shutil.which('node'):
        pytest.skip('sin node para comprobar el JS')
    js = '\n'.join(re.findall(r'<script>(.*?)</script>', html, re.S))
    with tempfile.NamedTemporaryFile('w', suffix='.js', delete=False) as f:
        f.write(js)
    r = subprocess.run(['node', '--check', f.name], capture_output=True, text=True)
    assert r.returncode == 0, r.stderr[-400:]


def test_actualizacion_manual_lanza_script_y_reinicia_si_instala(client, tmp_path, monkeypatch):
    import time, types
    monkeypatch.setattr(svc, 'DATA', str(tmp_path))
    script = tmp_path / 'actualizar.sh'
    script.write_text('echo "$MANUAL" > "$YTDL_DATA/manual"; exit 10\n')
    monkeypatch.setattr(svc, 'UPDATE_SCRIPT', str(script))
    monkeypatch.setattr(svc, '_UPDATE', {'running': False, 'last': 0.0})
    reinicios = []
    monkeypatch.setattr(svc, 'PANEL', types.SimpleNamespace(
        reiniciar_cuando_libre=lambda: reinicios.append(1)))
    (tmp_path / 'autoupdate.log').write_text('a\nInstalada versión abc1234\n')
    (tmp_path / 'deployed-sha').write_text('abc1234deadbeef')
    j = client.post('/api/self-update').get_json()
    assert j['deployed'] == 'abc1234' and j['installed']
    assert j['log'][-1] == 'Instalada versión abc1234'
    for _ in range(50):
        if reinicios: break
        time.sleep(0.05)
    assert reinicios == [1]
    assert (tmp_path / 'manual').read_text().strip() == '1'
    # Un segundo aviso seguido (la app al abrirse) no lanza otra vez el script.
    client.post('/api/self-update')
    time.sleep(0.2)
    assert reinicios == [1]
