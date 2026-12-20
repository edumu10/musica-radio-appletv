import reinicios
from reinicios import Vigilante, actualizar_app


def test_reinicio_corto_dispara_y_reposo_largo_no():
    v = Vigilante()
    assert not v.paso(True, 0)
    assert not v.paso(False, 10)
    assert not v.paso(False, 40)
    assert v.paso(True, 70)          # 60 s fuera: reinicio
    assert not v.paso(True, 80)
    assert not v.paso(False, 100)
    assert not v.paso(True, 105)     # 5 s: un parpadeo de la wifi
    assert not v.paso(False, 200)
    assert not v.paso(True, 200 + 3 * 3600)   # horas fuera: reposo/apagado


def test_sin_haberlo_visto_nunca_no_dispara():
    v = Vigilante()
    assert not v.paso(False, 0)
    assert not v.paso(True, 60)      # el panel arrancó con el Apple TV apagado


def _api(apps, installing=None):
    llamadas = []

    def api(metodo, ruta, cuerpo=None, timeout=60):
        llamadas.append((metodo, ruta, cuerpo))
        if ruta == '/api/apps/installing':
            return installing or []
        if ruta == '/api/sources/check':
            return apps
        return {'version': '0.9.0'}
    return api, llamadas


def _app(build, latest, **kw):
    return {'ID': 7, 'bundle_identifier': reinicios.BUNDLE, 'version': '0.8.1', 'password': 'x',
            'source': {'kind': 'github', 'filter': r'\.ipa$', 'build_id': build,
                       'latest_build_id': latest, **kw}}


def test_instala_si_hay_version_nueva():
    api, ll = _api([_app('150', '151')])
    assert 'instalando la versión 0.9.0' == actualizar_app(api)
    assert ll[-1] == ('POST', '/api/apps/7/source/update', {'build_id': '151', 'filter': r'\.ipa$'})


def test_no_instala_si_esta_al_dia_o_ocupado_o_sin_vincular():
    api, ll = _api([_app('150', '')])
    assert 'ya tiene la última versión' in actualizar_app(api)
    assert not any('source/update' in r for _, r, _ in ll)

    api, ll = _api([_app('150', '151')], installing=[{'ID': 3}])
    assert 'ya está instalando' in actualizar_app(api)
    assert len(ll) == 1

    sin = _app('', '')
    sin['source']['kind'] = ''
    api, _ = _api([sin])
    assert 'no está vinculada' in actualizar_app(api)

    api, _ = _api([])
    assert 'no tiene la app' in actualizar_app(api)


def test_al_arrancar_busca_actualizacion_una_vez(monkeypatch):
    import tv_api
    llamadas = []
    monkeypatch.setattr(tv_api, '_run_self_update',
                        lambda: (llamadas.append(1), tv_api._UPDATE.update(running=False)))
    monkeypatch.setattr(tv_api.os.path, 'exists', lambda p: True)
    tv_api._UPDATE.update(running=False)
    tv_api._update_on_boot(wait=0)
    assert llamadas == [1]


def test_estado_version_sin_instalar_ni_secretos():
    from reinicios import estado_version
    api, ll = _api([_app('150', '151', latest_version='0.9.0')])
    estado = estado_version(api)
    assert estado == {'installed': '0.8.1', 'latest': '0.9.0',
                      'update_available': True, 'installing': False}
    assert not any('source/update' in r for _, r, _ in ll)
    assert 'password' not in str(estado)

    api, _ = _api([_app('151', '151', latest_version='0.9.0')],
                  installing=[{'ID': 3}])
    estado = estado_version(api)
    assert estado['update_available'] is False
    assert estado['installing'] is True


def test_programar_actualizacion_un_solo_intento():
    import time as _time
    from reinicios import programar_actualizacion
    api, ll = _api([_app('150', '151')])
    logs = []
    # Dos avisos seguidos: solo queda un intento pendiente.
    programar_actualizacion(logs.append, espera=0.05, api=api)
    programar_actualizacion(logs.append, espera=0.05, api=api)
    _time.sleep(0.4)
    updates = [r for _, r, _ in ll if 'source/update' in r]
    assert len(updates) == 1
    assert any('instalando' in m for m in logs)


def test_paso_vigilante_simula_reinicio_e_instala():
    from reinicios import Vigilante, paso_vigilante, estado
    api, ll = _api([_app('150', '151')])
    logs, esperas = [], []
    v = Vigilante()
    assert not paso_vigilante(v, True, 0, logs.append, api, esperas.append)
    assert not paso_vigilante(v, False, 10, logs.append, api, esperas.append)
    # Vuelve a los 70 s: reinicio simulado, sin tocar la tele real.
    assert paso_vigilante(v, True, 70, logs.append, api, esperas.append)
    assert esperas == [reinicios.ESPERA]
    assert any('source/update' in r for _, r, _ in ll)
    est = estado()
    assert est['last_reboot_at'] == 70
    assert 'instalando' in est['last_action']
    # Reposo largo no dispara otra instalación.
    assert not paso_vigilante(v, False, 100, logs.append, api, esperas.append)
    assert not paso_vigilante(v, True, 100 + 3 * 3600, logs.append, api, esperas.append)


def test_arrancar_idempotente(monkeypatch):
    import reinicios as r
    monkeypatch.setattr(r, 'vigilar', lambda log: __import__('time').sleep(0.2))
    r._HILO = None
    assert r.arrancar(lambda m: None) is True
    hilo = r._HILO
    assert r.arrancar(lambda m: None) is True
    assert r._HILO is hilo          # no duplica el vigilante
    assert r.estado()['watching'] is True
