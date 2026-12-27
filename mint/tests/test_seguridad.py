"""Otras webs, clave en el puerto 8090 y ajustes.json dañado."""
import base64
import json
import os
import types

import pytest
from flask import Flask

import ajustes
import red_local
import tv_api as svc


@pytest.fixture()
def client(tmp_path, monkeypatch):
    monkeypatch.setattr(svc, 'DATA', str(tmp_path))
    monkeypatch.setattr(svc, 'BACKUP', str(tmp_path / 'app-backup.json'))
    monkeypatch.setattr(svc, 'PANEL', None)
    monkeypatch.delenv('PANEL_ALLOW_REMOTE', raising=False)
    monkeypatch.delenv('PANEL_HOSTS', raising=False)
    return svc.app.test_client()


# --------------------------------------------------------------------------- otras webs

def test_nombres_de_casa(monkeypatch):
    monkeypatch.setenv('PANEL_HOSTS', 'panel.ejemplo.com')
    for h in ('192.168.8.113:8090', 'localhost', 'mint:8080', 'mint.local', '[::1]:8090',
              'mint.red.ts.net', 'PANEL.ejemplo.com:8080'):
        assert red_local.es_host_de_casa(h), h
    for h in ('web.example', '8.8.8.8:8090', 'web.example:8090', '', None, '[2001:db8::1]:80'):
        assert not red_local.es_host_de_casa(h), h


@pytest.mark.parametrize('cabeceras', [
    {'Host': 'web.example'},
    {'Host': '192.168.8.113:8090', 'Origin': 'https://web.example'},
    {'Host': '192.168.8.113:8090', 'Origin': 'null'},
    {'Host': '192.168.8.113:8090', 'Sec-Fetch-Site': 'cross-site'},
])
def test_otra_web_no_puede_escribir(client, cabeceras):
    r = client.post('/api/app-backup', data='{"stations":[]}', content_type='text/plain', headers=cabeceras)
    assert r.status_code == 403
    assert not os.path.exists(svc.BACKUP)


def test_la_app_y_la_propia_pagina_si_pueden(client):
    for extra in ({}, {'Origin': 'http://192.168.8.113:8090', 'Sec-Fetch-Site': 'same-origin'}):
        r = client.post('/api/app-backup', json={'stations': []}, headers={'Host': '192.168.8.113:8090', **extra})
        assert r.status_code == 200


def test_la_guardia_vale_para_cualquier_app(monkeypatch):
    """El panel (8080) usa la misma guardia. No se importa app.py: arrancaría las colas."""
    monkeypatch.delenv('PANEL_ALLOW_REMOTE', raising=False)
    web = Flask('prueba')
    red_local.registrar_guardia(web)
    web.add_url_rule('/', 'portada', lambda: 'ok')
    web.add_url_rule('/api/x', 'x', lambda: 'ok', methods=['GET', 'POST'])
    c = web.test_client()
    assert c.post('/api/x').status_code == 200
    assert c.post('/api/x', headers={'Origin': 'https://web.example'}).status_code == 403
    assert c.get('/', headers={'Sec-Fetch-Site': 'cross-site'}).status_code == 200  # abrir desde un enlace


# --------------------------------------------------------------------------- clave en el 8090

def _basic(texto):
    return {'Authorization': 'Basic ' + base64.b64encode(texto.encode()).decode()}


def test_borrar_y_cambiar_claves_piden_la_del_panel(client, monkeypatch):
    conf = {'usuario': 'prueba', 'clave': 'ñandú'}
    monkeypatch.setattr(svc, 'PANEL', types.SimpleNamespace(
        ajustes=types.SimpleNamespace(cargar=lambda: conf)))
    for ruta in sorted(svc.RUTAS_CON_CLAVE):
        assert client.post(ruta, json={}).status_code == 401
        assert client.post(ruta, json={}, headers=_basic('prueba:mal')).status_code == 401
    # Con la clave buena pasa (400: falta confirmar el borrado).
    assert client.post('/api/videos/delete', json={}, headers=_basic('prueba:ñandú')).status_code == 400
    assert client.get('/api/app-backup').status_code == 404  # leer no la pide
    conf.clear()
    assert client.post('/api/videos/delete', json={}).status_code == 400  # sin clave puesta, como siempre


# --------------------------------------------------------------------------- ajustes.json dañado

@pytest.fixture()
def archivo(tmp_path, monkeypatch):
    f = tmp_path / 'ajustes.json'
    monkeypatch.setattr(ajustes, 'ARCHIVO', f)
    return f


@pytest.mark.parametrize('roto', ['', '{"realdebrid": {"tok', '[]'])
def test_ajustes_danados_se_recuperan(archivo, roto):
    ajustes.guardar_seccion('realdebrid', {'token': 'FICTICIO'})
    archivo.write_text(roto)
    assert ajustes.cargar()['realdebrid']['token'] == 'FICTICIO'
    ajustes.guardar_seccion('youtube', {'calidad': '720p'})
    guardado = json.loads(archivo.read_text(encoding='utf-8'))
    assert guardado == {'realdebrid': {'token': 'FICTICIO'}, 'youtube': {'calidad': '720p'}}
    assert [p.read_text() for p in archivo.parent.glob('*.danado-*')] == [roto]


def test_ajustes_de_antes_ganan_copia_al_leerlos(archivo):
    archivo.write_text('{"clave": "x"}')
    ajustes.cargar()
    archivo.write_text('')
    assert ajustes.cargar()['clave'] == 'x'


def test_sin_copia_el_danado_se_aparta(archivo):
    archivo.write_text('{"clave": "x"')
    ajustes.guardar_seccion('youtube', {'calidad': '720p'})
    assert [p.read_text() for p in archivo.parent.glob('*.danado-*')] == ['{"clave": "x"']


def test_si_no_se_puede_leer_no_se_pisa(archivo, monkeypatch):
    archivo.write_text('{"clave": "x"}')

    def falla(_a):
        raise PermissionError('disco')
    monkeypatch.setattr(ajustes, '_leer', falla)
    with pytest.raises(PermissionError):
        ajustes.guardar_seccion('youtube', {'calidad': '720p'})
    assert archivo.read_text() == '{"clave": "x"}'


@pytest.mark.skipif(os.name == 'nt', reason='permisos de Linux')
def test_ajustes_y_copia_solo_los_lee_el_dueno(archivo):
    ajustes.guardar_seccion('realdebrid', {'token': 'FICTICIO'})
    for f in (archivo, ajustes._respaldo()):
        assert f.stat().st_mode & 0o777 == 0o600
