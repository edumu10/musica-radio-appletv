"""1.0: red local, autoprueba diaria y copia con guía de rescate.

Sin red real: búsqueda/reproducción/descarga de la autoprueba van con
mocks; lo que se comprueba es el estado, la limpieza y el aviso.
"""
import json
import os

import pytest

import copia_panel
import red_local
import tv_api as svc


@pytest.fixture()
def client(tmp_path, monkeypatch):
    monkeypatch.setattr(svc, 'DATA', str(tmp_path))
    svc.app.config.update(TESTING=True)
    return svc.app.test_client()


# --- Solo red local --------------------------------------------------------

def test_es_ip_local():
    for ip in ('192.168.8.105', '10.0.0.5', '172.16.3.4', '127.0.0.1',
               '100.101.2.3', '::1', 'fe80::1', '::ffff:192.168.8.105'):
        assert red_local.es_ip_local(ip), ip
    for ip in ('8.8.8.8', '1.2.3.4', '203.0.113.9', '', None, 'basura'):
        assert not red_local.es_ip_local(ip), ip


def test_guardia_rechaza_fuera_de_casa(client):
    r = client.get('/api/health',
                   environ_base={'REMOTE_ADDR': '8.8.8.8'})
    assert r.status_code == 403
    r = client.get('/api/autoprueba',
                   environ_base={'REMOTE_ADDR': '192.168.8.105'})
    assert r.status_code == 200


# --- Autoprueba diaria -----------------------------------------------------

def _mock_pasos(monkeypatch, falla=None):
    def paso(nombre):
        def fn():
            if falla == nombre:
                raise RuntimeError('roto de prueba')
            return f'{nombre} bien'
        return fn
    monkeypatch.setattr(svc, '_autoprueba_busqueda', paso('búsqueda'))
    monkeypatch.setattr(svc, '_autoprueba_reproduccion', paso('reproducción'))
    monkeypatch.setattr(svc, '_autoprueba_descarga', paso('descarga'))


def test_autoprueba_ok(client, monkeypatch):
    _mock_pasos(monkeypatch)
    est = svc.run_autoprueba()
    assert est['ok'] and not est['running']
    assert [p['nombre'] for p in est['pasos']] == [
        'búsqueda', 'reproducción', 'descarga']
    assert all(p['ok'] for p in est['pasos'])
    d = client.get('/api/autoprueba').get_json()
    assert d['ok'] and 'Autoprueba OK' in d['detail']
    assert svc._autoprueba_toca() is False  # no toca hasta mañana


def test_autoprueba_fallo_avisa_en_errores(client, monkeypatch):
    _mock_pasos(monkeypatch, falla='descarga')
    est = svc.run_autoprueba()
    assert not est['ok']
    assert 'descarga' in est['detail']
    errores = client.get('/api/client-log').get_json()['entries']
    assert errores and errores[0]['tab'] == 'Autoprueba'
    assert 'descarga' in errores[0]['message']


def test_autoprueba_pendiente_y_vieja(client, tmp_path):
    est = svc.autoprueba_estado()
    assert not est['ok'] and 'pendiente' in est['detail']
    svc._save_autoprueba({'ok': True, 'checked_at': '2026-01-01T00:00:00Z',
                          'pasos': []})
    est = svc.autoprueba_estado()
    assert not est['ok'] and 'vieja' in est['detail']
    assert svc._autoprueba_toca() is True


def test_salud_incluye_autoprueba_y_ytdlp(client, monkeypatch):
    _mock_pasos(monkeypatch)
    svc.run_autoprueba()
    d = client.get('/api/health').get_json()
    assert d['components']['autoprueba']['ok'] is True
    assert 'ytdlp' in d['components']
    assert 'installed' in d['components']['ytdlp']


# --- Copia del panel con guía de rescate -----------------------------------

def test_copia_deja_rescate_en_destino(tmp_path, monkeypatch):
    raiz = tmp_path / 'panel'
    datos = raiz / 'datos-tv'
    datos.mkdir(parents=True)
    (raiz / 'ajustes.json').write_text(json.dumps({'a': 1}))
    (raiz / 'RESCATE.md').write_text('# Rescate de prueba\n')
    monkeypatch.setattr(copia_panel, 'ROOT', raiz)
    dest = tmp_path / 'router'
    r = copia_panel.crear(dest=dest, raiz=raiz, datos_tv=datos)
    assert r['ok'] and r['rescate'] is True
    assert (dest / 'RESCATE.md').read_text() == '# Rescate de prueba\n'
    assert list(dest.glob('panel-*.json'))


# --- yt-dlp con red de seguridad -------------------------------------------

def _mock_ytdlp(monkeypatch, smoke_ok):
    monkeypatch.setattr(svc, '_fetch_latest_version',
                        lambda pkg: '2099.01.01' if pkg == 'yt-dlp' else '4.6.0')
    monkeypatch.setattr(svc, '_installed_version',
                        lambda pkg: '2026.12.12' if pkg == 'yt-dlp' else '4.6.0')
    monkeypatch.setattr(svc, '_backup_current_wheel',
                        lambda current: '/tmp/yt_dlp-2026.12.12.whl')
    monkeypatch.setattr(svc, '_pip_install',
                        lambda spec, timeout=600: type('R', (), {
                            'returncode': 0, 'stderr': '', 'stdout': ''})())
    monkeypatch.setattr(svc, '_ytdlp_smoke_test',
                        lambda expected=None: (smoke_ok,
                                               'prueba bien' if smoke_ok
                                               else 'prueba mal'))


def test_ytdlp_vuelta_atras_si_falla_la_prueba(client, monkeypatch):
    _mock_ytdlp(monkeypatch, smoke_ok=False)
    vueltas = []
    monkeypatch.setattr(svc, '_rollback_ytdlp',
                        lambda prev, wheel: vueltas.append((prev, wheel)) or True)
    est = svc.check_ytdlp_update(allow_restart=False, force=True)['yt_dlp']
    assert est['status'] == 'rolled_back'
    assert vueltas == [('2026.12.12', '/tmp/yt_dlp-2026.12.12.whl')]
    assert 'Vuelta atrás' in est['message']


def test_ytdlp_actualiza_si_pasa_la_prueba(client, monkeypatch):
    _mock_ytdlp(monkeypatch, smoke_ok=True)
    est = svc.check_ytdlp_update(allow_restart=False, force=True)['yt_dlp']
    assert est['status'] == 'updated'
    assert est['previous_version'] == '2026.12.12'
